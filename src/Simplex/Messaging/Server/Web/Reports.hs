{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TupleSections #-}

module Simplex.Messaging.Server.Web.Reports
  ( ReportsWeb (..),
    AdminCommand (..),
    AdminResponse (..),
    AdminError (..),
    ReportRequest (..),
    ReportResponse (..),
    LinkState (..),
    newReportsWeb,
    reportsMiddleware,
    processAdminCommand,
    processReport,
    getLinkState,
    escapeHtml,
  ) where

import Control.Applicative ((<|>))
import Control.Concurrent (threadDelay)
import Control.Concurrent.STM
import Control.Monad
import Control.Monad.Except
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Reader (runReaderT)
import Control.Monad.Trans.Except
import Data.Bifunctor (first)
import qualified Data.ByteArray as BA
import Data.ByteString.Char8 (ByteString)
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy.Char8 as LB
import Data.Functor (($>))
import Data.Int (Int64)
import Data.List (find)
import qualified Data.Map.Strict as M
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import qualified Data.Text as T
import Data.Text.Encoding (encodeUtf8)
import Data.Time.Format (defaultTimeLocale, formatTime)
import qualified Network.HTTP.Types as N
import Network.Wai (Middleware, Request (..), Response, getRequestBodyChunk, responseLBS)
import Simplex.Messaging.Agent.Protocol (AConnShortLink (..))
import qualified Simplex.Messaging.Crypto as C
import Simplex.Messaging.Encoding.String
import Simplex.Messaging.Protocol (BlockingInfo (..), BlockingReason (..), ErrorType (..), LinkId, SParty (..))
import Simplex.Messaging.Server (BlockQueueError (..), blockSenderQueue, unblockSenderQueue)
import Simplex.Messaging.Server.Env.STM (Env (..), msgStore)
import Simplex.Messaging.Server.MsgStore.Types (MsgStoreClass (..), getQueueRec)
import Simplex.Messaging.Server.QueueStore (QueueRec (..), ServerEntityStatus (..))
import Simplex.Messaging.Server.QueueStore.Types (QueueStoreClass (..))
import Simplex.Messaging.Server.Reports
import Simplex.Messaging.Server.Web (render)
import Simplex.Messaging.SystemTime
import Simplex.Messaging.TMap (TMap)
import qualified Simplex.Messaging.TMap as TM
import Simplex.Messaging.Util (safeDecodeUtf8, tshow)

data ReportsWeb = ReportsWeb
  { pageHtml :: ByteString,
    adminPassword :: Maybe ByteString,
    reportStore :: ReportStore,
    sessions :: TMap ByteString SystemSeconds
  }

data AdminCommand
  = ACLogin ByteString
  | ACLogout
  | ACReview AConnShortLink
  | ACBlock AConnShortLink BlockingReason
  | ACUnblock AConnShortLink
  | ACDismiss AConnShortLink
  | ACDelete AConnShortLink

data AdminResponse
  = ARLoggedIn ByteString
  | ARLoggedOut
  | ARLinkStatus LinkStatus
  | ARLinkDeleted
  | ARError AdminError
  deriving (Eq, Show)

data AdminError
  = AELogin
  | AESession
  | AENotFound
  | AEStatus (Maybe LinkStatus)
  | AEQuota Int
  | AEStore ErrorType
  deriving (Eq, Show)

data ReportRequest = ReportRequest
  { link :: AConnShortLink,
    reason :: Maybe BlockingReason,
    comment :: Text
  }

data ReportResponse
  = RRAccepted
  | RRBlocked BlockingReason
  | RRNotHosted
  | RRBusy
  deriving (Eq, Show)

data LinkState = LinkState
  { queueStatus :: ServerEntityStatus,
    content :: Either String LinkContent
  }
  deriving (Show)

data AdminView = AVList LinkList | AVLink

newReportsWeb :: ByteString -> Maybe ByteString -> ReportStore -> IO ReportsWeb
newReportsWeb pageHtml adminPassword reportStore = do
  sessions <- TM.emptyIO
  pure ReportsWeb {pageHtml, adminPassword, reportStore, sessions}

sessionTTL :: Int64
sessionTTL = 43200

maxShownLinks :: Int
maxShownLinks = 100

sessionCookie :: ByteString
sessionCookie = "smp_admin"

maxFormSize :: Int
maxFormSize = 16384

failedLoginDelay :: Int
failedLoginDelay = 1000000

blockedPostLink :: Text
blockedPostLink = "https://simplex.chat/blog/20250114-simplex-network-large-groups-privacy-preserving-content-moderation.html#preventing-server-abuse-without-compromising-e2e-encryption"

reportsMiddleware :: MsgStoreClass s => ReportsWeb -> Env s -> Middleware
reportsMiddleware w env app req respond = case pathInfo req of
  ["report"] -> respond =<< reportRoute w env req
  ["admin"] -> respond =<< adminRoute w env req
  _ -> app req respond

reportRoute :: MsgStoreClass s => ReportsWeb -> Env s -> Request -> IO Response
reportRoute w env req = case requestMethod req of
  "GET" -> do
    admin <- hasSession w req
    case queryParam "link" req of
      Nothing -> pure $ page w N.ok200 "Report a link" $ reportForm Nothing Nothing
      Just s -> case strDecode s of
        Left _ -> pure $ page w N.badRequest400 "Report a link" $ reportForm (Just invalidLinkText) Nothing
        Right l -> linkPage admin l
  "POST" -> withForm req $ \form -> case reportRequest form of
    Left err -> pure $ page w N.badRequest400 "Report a link" $ reportForm (Just err) (formLink form)
    Right r@ReportRequest {link} ->
      processReport (reportStore w) (msgStore env) r >>= \case
        RRAccepted -> pure $ page w N.ok200 "Report sent" $ par "Thank you for your report, we will review it and act as appropriate."
        RRBlocked reason -> pure $ page w N.ok200 "Connection blocked" $ blockedText reason
        RRNotHosted -> pure $ page w N.notFound404 "Report a link" $ par notHostedText
        RRBusy -> pure $ page w N.serviceUnavailable503 "Report a link" $ reportForm (Just "Reports are not accepted now, please try again later.") (Just link)
  _ -> pure methodNotAllowed
  where
    linkPage admin l = do
      state_ <- getLinkState (msgStore env) l
      rl_ <- if admin then getReportedLink (reportStore w) (shortLinkId l) else pure Nothing
      let operator = if admin then operatorView l state_ rl_ else ""
      pure $ case state_ of
        Left _ -> page w N.notFound404 "Report a link" $ par notHostedText <> operator
        Right LinkState {queueStatus = EntityBlocked BlockingInfo {reason}} -> page w N.ok200 "Connection blocked" $ blockedText reason <> operator
        Right LinkState {queueStatus = EntityOff} -> page w N.notFound404 "Report a link" $ par notHostedText <> operator
        Right LinkState {queueStatus = EntityActive} -> page w N.ok200 "Report a link" $ reportForm Nothing (Just l) <> operator

adminRoute :: MsgStoreClass s => ReportsWeb -> Env s -> Request -> IO Response
adminRoute w env req = case adminPassword w of
  Nothing -> pure $ page w N.notFound404 "Administration" $ par "Administration is not configured on this server."
  Just _ -> case requestMethod req of
    "GET" ->
      hasSession w req >>= \case
        False -> pure $ page w N.ok200 "Log in" $ loginForm Nothing
        True -> do
          let list = fromMaybe LLNew $ listParam =<< queryParam "list" req
          groups <- getReportedLinks (reportStore w)
          entries <- mapM withState $ take maxShownLinks $ M.findWithDefault [] list groups
          pure $ page w N.ok200 "Reports" $ adminPage list groups entries
    "POST" -> withForm req $ \form -> case adminCommand form of
      Left err -> pure $ page w N.badRequest400 "Reports" $ errorText err
      Right cmd -> do
        r <- processAdminCommand w env (cookieToken req) cmd
        pure $ case r of
          ARLoggedIn token -> redirect "/admin" [("Set-Cookie", sessionCookie <> "=" <> token <> "; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=" <> B.pack (show sessionTTL))]
          ARLoggedOut -> redirect "/admin" [("Set-Cookie", sessionCookie <> "=; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=0")]
          ARLinkStatus _ -> redirect (returnPath form) []
          ARLinkDeleted -> redirect (returnPath form) []
          ARError AELogin -> page w N.forbidden403 "Log in" $ loginForm (Just "Wrong password.")
          ARError AESession -> redirect "/admin" []
          ARError e -> page w N.conflict409 "Reports" $ errorText (adminErrorText e) <> par (anchor (safeDecodeUtf8 $ returnPath form) "Back")
    _ -> pure methodNotAllowed
  where
    withState (_, rl@ReportedLink {link}) = (rl,) <$> getLinkState (msgStore env) link

processAdminCommand :: MsgStoreClass s => ReportsWeb -> Env s -> Maybe ByteString -> AdminCommand -> IO AdminResponse
processAdminCommand w env token_ = \case
  ACLogin password
    | maybe False (samePassword password) (adminPassword w) -> do
        token <- strEncode <$> atomically (C.randomBytes 32 $ random env)
        expiry <- (\(RoundedSystemTime t) -> RoundedSystemTime $ t + sessionTTL) <$> getSystemSeconds
        atomically $ TM.insert token expiry (sessions w)
        pure $ ARLoggedIn token
    | otherwise -> threadDelay failedLoginDelay $> ARError AELogin
  ACLogout -> do
    mapM_ (atomically . (`TM.delete` sessions w)) token_
    pure ARLoggedOut
  cmd ->
    validSession w token_ >>= \case
      False -> pure $ ARError AESession
      True -> either ARError id <$> runExceptT (linkCommand cmd)
  where
    rs = reportStore w
    samePassword p p' = BA.constEq (C.sha256Hash p) (C.sha256Hash p')
    linkCommand = \case
      ACReview l -> transition l [LSNew] LSReview
      ACDismiss l -> transition l [LSNew, LSReview] LSDismissed
      ACBlock l reason -> do
        status_ <- currentStatus l
        case status_ of
          Just (LSBlocked _) -> throwE $ AEStatus status_
          _ -> do
            r <- liftIO $ runReaderT (blockSenderQueue (shortLinkId l) BlockingInfo {reason, notice = Nothing}) env
            case r of
              Left (BQEQuota n) -> throwE $ AEQuota n
              Left (BQEStore AUTH) -> throwE AENotFound
              Left (BQEStore e) -> throwE $ AEStore e
              Right _ -> setStatus l $ LSBlocked reason
      ACUnblock l -> do
        status_ <- currentStatus l
        case status_ of
          Just (LSBlocked _) ->
            liftIO (runReaderT (unblockSenderQueue $ shortLinkId l) env) >>= \case
              Left AUTH -> throwE AENotFound
              Left e -> throwE $ AEStore e
              Right _ -> setStatus l LSUnblocked
          _ -> throwE $ AEStatus status_
      ACDelete l -> do
        status_ <- currentStatus l
        case status_ of
          Just (LSBlocked _) -> throwE $ AEStatus status_
          Just _ -> liftIO (deleteReportedLink rs $ shortLinkId l) $> ARLinkDeleted
          Nothing -> throwE AENotFound
      ACLogin _ -> throwE AESession
      ACLogout -> throwE AESession
    currentStatus l = liftIO $ fmap linkStatus <$> getReportedLink rs (shortLinkId l)
    transition l from to = do
      status_ <- currentStatus l
      case status_ of
        Just s | s `elem` from -> setStatus l to
        Nothing -> throwE AENotFound
        _ -> throwE $ AEStatus status_
    setStatus l s = liftIO $ do
      setLinkStatus rs l s =<< getSystemSeconds
      pure $ ARLinkStatus s

processReport :: MsgStoreClass s => ReportStore -> s -> ReportRequest -> IO ReportResponse
processReport rs st ReportRequest {link, reason, comment} =
  getQueueRec st SSenderLink (shortLinkId link) >>= \case
    Right (_, QueueRec {status = EntityActive}) -> do
      reportedAt <- getSystemSeconds
      added <- addReport rs link LinkReport {reason, comment, reportedAt}
      pure $ if added then RRAccepted else RRBusy
    Right (_, QueueRec {status = EntityBlocked BlockingInfo {reason = r}}) -> pure $ RRBlocked r
    _ -> pure RRNotHosted

getLinkState :: MsgStoreClass s => s -> AConnShortLink -> IO (Either ErrorType LinkState)
getLinkState st l = runExceptT $ do
  let lnkId = shortLinkId l
  (q, QueueRec {status}) <- ExceptT $ getQueueRec st SSenderLink lnkId
  d <- liftIO $ getQueueLinkData (queueStore st) q lnkId
  pure LinkState {queueStatus = status, content = linkContent l =<< first show d}

validSession :: ReportsWeb -> Maybe ByteString -> IO Bool
validSession w = \case
  Nothing -> pure False
  Just token -> do
    now <- getSystemSeconds
    atomically $
      TM.lookup token (sessions w) >>= \case
        Just expiry | expiry > now -> pure True
        Just _ -> TM.delete token (sessions w) $> False
        Nothing -> pure False

hasSession :: ReportsWeb -> Request -> IO Bool
hasSession w req = validSession w $ cookieToken req

cookieToken :: Request -> Maybe ByteString
cookieToken req = lookup "Cookie" (requestHeaders req) >>= lookup sessionCookie . map cookie . B.split ';'
  where
    cookie = fmap (B.drop 1) . B.break (== '=') . B.dropWhile (== ' ')

queryParam :: ByteString -> Request -> Maybe ByteString
queryParam name req = join $ lookup name $ queryString req

listParam :: ByteString -> Maybe LinkList
listParam s = find ((== s) . listName) [minBound .. maxBound]

listName :: LinkList -> ByteString
listName = \case
  LLNew -> "new"
  LLReview -> "review"
  LLBlocked -> "blocked"
  LLProcessed -> "processed"

withForm :: Request -> ([(ByteString, ByteString)] -> IO Response) -> IO Response
withForm req action
  | not sameOrigin = pure $ responseLBS N.forbidden403 textHeaders "Forbidden"
  | (B.takeWhile (/= ';') <$> lookup "Content-Type" (requestHeaders req)) /= Just formType = pure $ responseLBS N.unsupportedMediaType415 textHeaders "Unsupported media type"
  | otherwise =
      readBody "" >>= \case
        Nothing -> pure $ responseLBS N.requestEntityTooLarge413 textHeaders "Request too large"
        Just body -> action $ N.parseSimpleQuery body
  where
    formType = "application/x-www-form-urlencoded"
    sameOrigin = case lookup "Origin" (requestHeaders req) of
      Nothing -> True
      Just origin -> (B.stripPrefix "https://" origin <|> B.stripPrefix "http://" origin) == requestHeaderHost req
    readBody acc
      | B.length acc > maxFormSize = pure Nothing
      | otherwise =
          getRequestBodyChunk req >>= \case
            "" -> pure $ Just acc
            chunk -> readBody $ acc <> chunk

reportRequest :: [(ByteString, ByteString)] -> Either Text ReportRequest
reportRequest form = do
  link <- maybe (Left invalidLinkText) (first (const invalidLinkText) . strDecode) $ lookup "link" form
  reason <- maybe (Left "Choose a reason.") reasonP $ lookup "reason" form
  let comment = T.strip $ safeDecodeUtf8 $ fromMaybe "" $ lookup "comment" form
  if T.length comment > maxCommentLength
    then Left $ "The comment is longer than " <> tshow maxCommentLength <> " characters."
    else Right ReportRequest {link, reason, comment}
  where
    reasonP = \case
      "other" -> Right Nothing
      s -> first (const "Choose a reason.") $ Just <$> strDecode s

formLink :: [(ByteString, ByteString)] -> Maybe AConnShortLink
formLink form = either (const Nothing) Just . strDecode =<< lookup "link" form

adminCommand :: [(ByteString, ByteString)] -> Either Text AdminCommand
adminCommand form = case lookup "command" form of
  Just "login" -> Right $ ACLogin $ fromMaybe "" $ lookup "password" form
  Just "logout" -> Right ACLogout
  Just "review" -> ACReview <$> link
  Just "block" -> ACBlock <$> link <*> (first (const "Choose a reason.") . strDecode =<< field "reason")
  Just "unblock" -> ACUnblock <$> link
  Just "dismiss" -> ACDismiss <$> link
  Just "delete" -> ACDelete <$> link
  _ -> Left "Unknown command."
  where
    field name = maybe (Left $ "Missing " <> safeDecodeUtf8 name <> ".") Right $ lookup name form
    link = first (const invalidLinkText) . strDecode =<< field "link"

returnView :: [(ByteString, ByteString)] -> AdminView
returnView form = case lookup "return" form of
  Just "link" -> AVLink
  r -> AVList $ fromMaybe LLNew $ listParam =<< r

returnPath :: [(ByteString, ByteString)] -> ByteString
returnPath form = case returnView form of
  AVLink -> "/report?link=" <> N.urlEncode True (fromMaybe "" $ lookup "link" form)
  AVList l -> "/admin?list=" <> listName l

redirect :: ByteString -> [N.Header] -> Response
redirect path headers = responseLBS N.seeOther303 (("Location", path) : headers <> securityHeaders) ""

methodNotAllowed :: Response
methodNotAllowed = responseLBS N.methodNotAllowed405 textHeaders "Method not allowed"

textHeaders :: [N.Header]
textHeaders = ("Content-Type", "text/plain; charset=utf-8") : securityHeaders

securityHeaders :: [N.Header]
securityHeaders =
  [ ("Content-Security-Policy", "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'"),
    ("X-Content-Type-Options", "nosniff"),
    ("Referrer-Policy", "no-referrer"),
    ("Cache-Control", "no-store")
  ]

page :: ReportsWeb -> N.Status -> Text -> Text -> Response
page w status title content =
  responseLBS status (("Content-Type", "text/html; charset=utf-8") : securityHeaders)
    $ LB.fromStrict
    $ render (pageHtml w) [("title", Just $ encodeUtf8 $ escapeHtml title), ("content", Just $ encodeUtf8 content)]

escapeHtml :: Text -> Text
escapeHtml = T.concatMap $ \case
  '&' -> "&amp;"
  '<' -> "&lt;"
  '>' -> "&gt;"
  '"' -> "&quot;"
  '\'' -> "&#39;"
  c -> T.singleton c

el :: Text -> Text -> Text -> Text
el tag cls inner = "<" <> tag <> (if T.null cls then "" else " class=\"" <> cls <> "\"") <> ">" <> inner <> "</" <> tag <> ">"

par :: Text -> Text
par = el "p" "reports-text" . escapeHtml

anchor :: Text -> Text -> Text
anchor href text = "<a href=\"" <> escapeHtml href <> "\">" <> escapeHtml text <> "</a>"

errorText :: Text -> Text
errorText = el "p" "reports-error" . escapeHtml

hidden :: Text -> Text -> Text
hidden name value = "<input type=\"hidden\" name=\"" <> name <> "\" value=\"" <> escapeHtml value <> "\">"

button :: Text -> Text -> Text -> Text
button cls command label = "<button type=\"submit\" class=\"" <> cls <> "\" name=\"command\" value=\"" <> command <> "\">" <> escapeHtml label <> "</button>"

postForm :: Text -> Text -> Text
postForm action inner = "<form method=\"post\" action=\"" <> action <> "\" class=\"reports-form\">" <> inner <> "</form>"

linkText :: AConnShortLink -> Text
linkText = safeDecodeUtf8 . strEncode

reasonText :: Maybe BlockingReason -> Text
reasonText = \case
  Just BRSpam -> "Spam"
  Just BRContent -> "Content violates conditions of use"
  Nothing -> "Other"

reasonValue :: Maybe BlockingReason -> Text
reasonValue = maybe "other" (safeDecodeUtf8 . strEncode)

invalidLinkText :: Text
invalidLinkText = "This is not a SimpleX short link."

notHostedText :: Text
notHostedText = "This link is not hosted on this server."

blockedText :: BlockingReason -> Text
blockedText reason =
  par ("Connection is blocked by server operator: " <> reasonText (Just reason) <> ".")
    <> el "p" "reports-text" (anchor blockedPostLink "How it works")

reportForm :: Maybe Text -> Maybe AConnShortLink -> Text
reportForm err_ link_ =
  maybe "" errorText err_
    <> postForm "/report" (linkField <> reasons <> comment <> el "div" "" (button "reports-button" "report" "Send report"))
  where
    linkField = case link_ of
      Just l -> el "p" "reports-label" "Link" <> el "p" "reports-link" (escapeHtml $ linkText l) <> hidden "link" (linkText l)
      Nothing -> "<label class=\"reports-label\" for=\"link\">Link</label><input class=\"reports-input\" id=\"link\" name=\"link\" required>"
    reasons = el "fieldset" "reports-reasons" $ el "legend" "reports-label" "Reason" <> T.concat (map reasonRadio [Just BRSpam, Just BRContent, Nothing])
    reasonRadio r = "<label><input type=\"radio\" name=\"reason\" value=\"" <> reasonValue r <> "\" required> " <> escapeHtml (reasonText r) <> "</label>"
    comment = "<label class=\"reports-label\" for=\"comment\">Comment</label><textarea class=\"reports-input\" id=\"comment\" name=\"comment\" rows=\"4\" maxlength=\"" <> tshow maxCommentLength <> "\"></textarea>"

loginForm :: Maybe Text -> Text
loginForm err_ =
  maybe "" errorText err_
    <> postForm "/admin" ("<label class=\"reports-label\" for=\"password\">Password</label><input class=\"reports-input\" id=\"password\" name=\"password\" type=\"password\" autocomplete=\"current-password\" required>" <> el "div" "" (button "reports-button" "login" "Log in"))

operatorView :: AConnShortLink -> Either ErrorType LinkState -> Maybe ReportedLink -> Text
operatorView l state_ rl_ =
  el "section" "reports-operator" $
    el "h2" "reports-heading" "Operator"
      <> linkEntry AVLink l state_ rl_

adminPage :: LinkList -> M.Map LinkList [(LinkId, ReportedLink)] -> [(ReportedLink, Either ErrorType LinkState)] -> Text
adminPage list groups entries =
  el "nav" "reports-tabs" (T.concat $ map tab [minBound .. maxBound])
    <> postForm "/admin" (button "reports-button" "logout" "Log out")
    <> if null entries then par "No links in this list." else T.concat (map entry entries)
  where
    tab l
      | l == list = el "span" "reports-tab reports-tab-current" (tabText l)
      | otherwise = "<a class=\"reports-tab\" href=\"/admin?list=" <> safeDecodeUtf8 (listName l) <> "\">" <> tabText l <> "</a>"
    tabText l = listTitle l <> " (" <> tshow (length $ M.findWithDefault [] l groups) <> ")"
    entry (rl@ReportedLink {link}, state_) = linkEntry (AVList list) link state_ (Just rl)

listTitle :: LinkList -> Text
listTitle = \case
  LLNew -> "New"
  LLReview -> "In review"
  LLBlocked -> "Blocked"
  LLProcessed -> "Processed"

adminErrorText :: AdminError -> Text
adminErrorText = \case
  AELogin -> "Wrong password."
  AESession -> "Log in again."
  AENotFound -> "This link is not hosted on this server."
  AEStatus s -> "This action is not available for a link " <> maybe "without reports" statusText s <> "."
  AEQuota n -> "The daily limit of " <> tshow n <> " blocked links is reached."
  AEStore e -> "Server error: " <> tshow e <> "."

statusText :: LinkStatus -> Text
statusText = \case
  LSNew -> "new"
  LSReview -> "in review"
  LSBlocked r -> "blocked (" <> reasonText (Just r) <> ")"
  LSDismissed -> "dismissed"
  LSUnblocked -> "unblocked"

linkEntry :: AdminView -> AConnShortLink -> Either ErrorType LinkState -> Maybe ReportedLink -> Text
linkEntry view l state_ rl_ =
  el "article" "reports-entry" $
    contentView
      <> el "p" "reports-link" (escapeHtml $ linkText l)
      <> el "p" "reports-meta" (escapeHtml $ queueText <> maybe "" (\rl -> " · " <> statusText (linkStatus rl) <> " " <> timeText (statusAt rl)) rl_)
      <> maybe "" reportsView rl_
      <> actions
  where
    contentView = case state_ of
      Right LinkState {content = Right LinkContent {displayName, fullName, description, image, message}} ->
        el "div" "reports-content" $
          maybe "" (\i -> "<img class=\"reports-image\" alt=\"\" src=\"" <> escapeHtml i <> "\">") image
            <> el "div" "" (el "p" "reports-name" (escapeHtml displayName <> (if T.null fullName || fullName == displayName then "" else " (" <> escapeHtml fullName <> ")")) <> maybe "" par description <> maybe "" par message)
      Right LinkState {content = Left e} -> par ("Link data is not available: " <> T.pack e)
      Left _ -> ""
    queueText = case state_ of
      Right LinkState {queueStatus = EntityActive} -> "Active"
      Right LinkState {queueStatus = EntityBlocked BlockingInfo {reason}} -> "Blocked: " <> reasonText (Just reason)
      Right LinkState {queueStatus = EntityOff} -> "Off"
      Left _ -> "Deleted"
    reportsView ReportedLink {reportCount, reports} =
      el "p" "reports-meta" (tshow reportCount <> (if reportCount == 1 then " report" else " reports"))
        <> el "ul" "reports-list" (T.concat $ map reportItem reports)
    reportItem LinkReport {reason, comment, reportedAt} =
      el "li" "" $ el "span" "reports-meta" (escapeHtml $ reasonText reason <> " · " <> timeText reportedAt) <> (if T.null comment then "" else el "span" "reports-comment" (escapeHtml comment))
    actions = postForm "/admin" (hidden "link" (linkText l) <> hidden "return" returnValue <> T.concat buttons)
    returnValue = case view of
      AVLink -> "link"
      AVList list -> safeDecodeUtf8 $ listName list
    status_ = linkStatus <$> rl_
    blockButtons = [reasonSelect, button "reports-button reports-danger" "block" "Block"]
    buttons = case status_ of
      Nothing -> blockButtons
      Just LSNew -> [button "reports-button" "review" "Review"] <> blockButtons <> [button "reports-button" "dismiss" "Dismiss", button "reports-button" "delete" "Delete"]
      Just LSReview -> blockButtons <> [button "reports-button" "dismiss" "Dismiss", button "reports-button" "delete" "Delete"]
      Just (LSBlocked _) -> [button "reports-button" "unblock" "Unblock"]
      Just LSDismissed -> blockButtons <> [button "reports-button" "delete" "Delete"]
      Just LSUnblocked -> blockButtons <> [button "reports-button" "delete" "Delete"]
    reasonSelect = "<select class=\"reports-select\" name=\"reason\" aria-label=\"Reason\">" <> T.concat (map reasonOption [BRSpam, BRContent]) <> "</select>"
    reasonOption r = "<option value=\"" <> reasonValue (Just r) <> "\">" <> escapeHtml (reasonText $ Just r) <> "</option>"

timeText :: SystemSeconds -> Text
timeText = T.pack . formatTime defaultTimeLocale "%Y-%m-%d %H:%M UTC" . roundedToUTCTime
