{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TupleSections #-}
{-# LANGUAGE TypeApplications #-}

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
import Data.Either (isRight)
import Data.Functor (($>))
import Data.Int (Int64)
import Data.List (find)
import qualified Data.Map.Strict as M
import Data.Maybe (fromMaybe, isJust, isNothing)
import Data.Text (Text)
import qualified Data.Text as T
import Data.Text.Encoding (encodeUtf8)
import Data.Time.Format (defaultTimeLocale, formatTime)
import qualified Network.HTTP.Types as N
import Network.Wai (Middleware, Request (..), Response, getRequestBodyChunk, responseLBS)
import Simplex.Messaging.Agent.Protocol (AConnShortLink (..))
import qualified Simplex.Messaging.Crypto as C
import Simplex.Messaging.Encoding.String
import Simplex.Messaging.Protocol (BlockingInfo (..), BlockingReason (..), ErrorType (..), RecipientId, SParty (..))
import Simplex.Messaging.Server (BlockQueueError (..), blockStoreQueue, unblockStoreQueue)
import Simplex.Messaging.Server.Env.STM (Env (..), msgStore)
import Simplex.Messaging.Server.MsgStore.Types (MsgStoreClass (..), getQueueRec)
import Simplex.Messaging.Server.QueueStore
import Simplex.Messaging.Server.QueueStore.Types (QueueStoreClass (..), StoreQueueClass (..))
import Simplex.Messaging.Server.Reports
import Simplex.Messaging.Server.Web (render)
import Simplex.Messaging.SystemTime
import Simplex.Messaging.TMap (TMap)
import qualified Simplex.Messaging.TMap as TM
import Simplex.Messaging.Util (safeDecodeUtf8, tshow)

data ReportsWeb = ReportsWeb
  { pageHtml :: ByteString,
    adminPassword :: Maybe ByteString,
    sessions :: TMap ByteString SystemSeconds
  }

data AdminCommand
  = ACLogin ByteString
  | ACLogout
  | ACReview ReportedQueueId
  | ACBlock RecipientId BlockingReason
  | ACUnblock RecipientId
  | ACDismiss ReportedQueueId
  | ACDelete ReportedQueueId

data AdminResponse
  = ARLoggedIn ByteString
  | ARLoggedOut
  | ARReportStatus ReportStatus
  | ARReportsDeleted
  | ARError AdminError
  deriving (Eq, Show)

data AdminError
  = AELogin
  | AESession
  | AENotFound
  | AEList ReportList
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
  { queueId :: RecipientId,
    queueStatus :: ServerEntityStatus,
    content :: Either String LinkContent
  }
  deriving (Show)

data AdminView = AVList ReportList | AVQueue | AVLink

newReportsWeb :: ByteString -> Maybe ByteString -> IO ReportsWeb
newReportsWeb pageHtml adminPassword = do
  sessions <- TM.emptyIO
  pure ReportsWeb {pageHtml, adminPassword, sessions}

sessionTTL :: Int64
sessionTTL = 43200

maxShownQueues :: Int
maxShownQueues = 100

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

reportRoute :: forall s. MsgStoreClass s => ReportsWeb -> Env s -> Request -> IO Response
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
      processReport st r >>= \case
        RRAccepted -> pure $ page w N.ok200 "Report sent" $ par "Thank you for your report, we will review it and act as appropriate."
        RRBlocked reason -> pure $ page w N.ok200 "Connection blocked" $ blockedText reason
        RRNotHosted -> pure $ page w N.notFound404 "Report a link" $ par notHostedText
        RRBusy -> pure $ page w N.serviceUnavailable503 "Report a link" $ reportForm (Just "Reports are not accepted now, please try again later.") (Just link)
  _ -> pure methodNotAllowed
  where
    st = msgStore env
    linkPage admin l = do
      state_ <- getLinkState st l
      operator <- if admin then operatorView l state_ <$> operatorQueue state_ else pure ""
      pure $ case state_ of
        Left _ -> page w N.notFound404 "Report a link" $ par notHostedText <> operator
        Right LinkState {queueStatus = EntityBlocked BlockingInfo {reason}} -> page w N.ok200 "Connection blocked" $ blockedText reason <> operator
        Right LinkState {queueStatus = EntityOff} -> page w N.notFound404 "Report a link" $ par notHostedText <> operator
        Right LinkState {queueStatus = EntityActive} -> page w N.ok200 "Report a link" $ reportForm Nothing (Just l) <> operator
    operatorQueue = \case
      Right LinkState {queueId} -> either (const Nothing) id <$> getRecipientReportedQueue @(StoreQueue s) (queueStore st) queueId
      Left _ -> pure Nothing

adminRoute :: forall s. MsgStoreClass s => ReportsWeb -> Env s -> Request -> IO Response
adminRoute w env req = case adminPassword w of
  Nothing -> pure $ page w N.notFound404 "Administration" $ par "Administration is not configured on this server."
  Just _ -> case requestMethod req of
    "GET" ->
      hasSession w req >>= \case
        False -> pure $ page w N.ok200 "Log in" $ loginForm Nothing
        True -> case queryParam "report" req of
          Just s -> either (const $ pure noReportsPage) queuePage $ strDecode s
          Nothing -> listPage $ fromMaybe RLNew $ listParam =<< queryParam "list" req
    "POST" -> withForm req $ \form -> case adminCommand form of
      Left err -> pure $ page w N.badRequest400 "Reports" $ errorText err
      Right cmd -> do
        r <- processAdminCommand w env (cookieToken req) cmd
        pure $ case r of
          ARLoggedIn token -> redirect "/admin" [("Set-Cookie", sessionCookie <> "=" <> token <> "; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=" <> B.pack (show sessionTTL))]
          ARLoggedOut -> redirect "/admin" [("Set-Cookie", sessionCookie <> "=; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=0")]
          ARReportStatus _ -> redirect (returnPath form) []
          ARReportsDeleted -> redirect (listPath RLNew) []
          ARError AELogin -> page w N.forbidden403 "Log in" $ loginForm (Just "Wrong password.")
          ARError AESession -> redirect "/admin" []
          ARError e -> page w N.conflict409 "Reports" $ errorText (adminErrorText e) <> el "p" "reports-text" (anchor (safeDecodeUtf8 $ returnPath form) "Back")
    _ -> pure methodNotAllowed
  where
    st = msgStore env
    qs = queueStore st
    listPage list = withStoreError $ do
      counts <- ExceptT $ getReportCounts @(StoreQueue s) qs
      rqs <- ExceptT $ getReportedQueues @(StoreQueue s) qs list maxShownQueues
      entries <- liftIO $ mapM (\rq -> (rq,) <$> getQueueState st rq) rqs
      pure $ page w N.ok200 "Reports" $ adminPage list counts entries
    queuePage rqId = withStoreError $ do
      ExceptT (getReportedQueue @(StoreQueue s) qs rqId) >>= \case
        Nothing -> pure noReportsPage
        Just rq -> do
          reports <- ExceptT $ getQueueReports @(StoreQueue s) qs rqId
          state_ <- liftIO $ getQueueState st rq
          pure $ page w N.ok200 "Reports" $ queueReportsPage rq state_ reports
    noReportsPage = page w N.notFound404 "Reports" $ par "This queue has no reports." <> el "p" "reports-text" (anchor (safeDecodeUtf8 $ listPath RLNew) "Back")
    withStoreError = fmap (either (page w N.internalServerError500 "Reports" . errorText . adminErrorText . AEStore) id) . runExceptT

processAdminCommand :: forall s. MsgStoreClass s => ReportsWeb -> Env s -> Maybe ByteString -> AdminCommand -> IO AdminResponse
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
      True -> either ARError id <$> runExceptT (queueCommand cmd)
  where
    st = msgStore env
    qs = queueStore st
    samePassword p p' = BA.constEq (C.sha256Hash p) (C.sha256Hash p')
    queueCommand = \case
      ACReview rqId -> do
        rq <- reportedQueue rqId
        when (isNothing $ queueRecipientId rq) $ throwE AENotFound
        transition rq [RLNew] RSReview
      ACDismiss rqId -> reportedQueue rqId >>= \rq -> transition rq [RLNew, RLReview, RLReported] RSDismissed
      ACBlock rId reason -> do
        rq_ <- recipientReportedQueue rId
        when ((reportList <$> rq_) == Just RLBlocked) $ throwE $ AEList RLBlocked
        qr <- liftIO (getQueueRec st SRecipient rId) >>= either (throwE . queueError) pure
        liftIO (runReaderT (blockStoreQueue BlockingInfo {reason, notice = Nothing} qr) env) >>= \case
          Left (BQEQuota n) -> throwE $ AEQuota n
          Left (BQEStore e) -> throwE $ queueError e
          Right _ -> pure $ ARReportStatus $ RSBlocked reason
      ACUnblock rId -> do
        rq_ <- recipientReportedQueue rId
        forM_ (reportList <$> rq_) $ \l -> unless (l == RLBlocked) $ throwE $ AEList l
        qr <- liftIO (getQueueRec st SRecipient rId) >>= either (throwE . queueError) pure
        unblocked <- liftIO (unblockStoreQueue st qr) >>= either (throwE . queueError) (pure . isRight)
        case rq_ of
          Just rq | not unblocked -> setStatus rq RSUnblocked
          _ -> pure $ ARReportStatus RSUnblocked
      ACDelete rqId -> do
        rq@ReportedQueue {queueRecipientId} <- reportedQueue rqId
        when (reportList rq == RLBlocked && isJust queueRecipientId) $ throwE $ AEList RLBlocked
        liftIO (deleteQueueReports @(StoreQueue s) qs rqId) >>= either (throwE . AEStore) (const $ pure ARReportsDeleted)
      ACLogin _ -> throwE AESession
      ACLogout -> throwE AESession
    reportedQueue rqId = liftIO (getReportedQueue @(StoreQueue s) qs rqId) >>= either (throwE . AEStore) (maybe (throwE AENotFound) pure)
    recipientReportedQueue rId = liftIO (getRecipientReportedQueue @(StoreQueue s) qs rId) >>= either (throwE . AEStore) pure
    transition rq from status
      | l `elem` from = setStatus rq status
      | otherwise = throwE $ AEList l
      where
        l = reportList rq
    setStatus ReportedQueue {reportedQueueId} status = do
      ts <- liftIO getSystemSeconds
      liftIO (setReportStatus @(StoreQueue s) qs reportedQueueId status ts) >>= either (throwE . AEStore) (const $ pure $ ARReportStatus status)
    queueError = \case
      AUTH -> AENotFound
      e -> AEStore e

processReport :: MsgStoreClass s => s -> ReportRequest -> IO ReportResponse
processReport st ReportRequest {link, reason, comment} =
  getQueueRec st SSenderLink (shortLinkId link) >>= \case
    Right (q, QueueRec {status = EntityActive}) -> do
      reportedAt <- getSystemSeconds
      either (const RRBusy) (const RRAccepted) <$> addQueueReport (queueStore st) q link QueueReport {reason, comment, reportedAt}
    Right (_, QueueRec {status = EntityBlocked BlockingInfo {reason = r}}) -> pure $ RRBlocked r
    _ -> pure RRNotHosted

getLinkState :: MsgStoreClass s => s -> AConnShortLink -> IO (Either ErrorType LinkState)
getLinkState st l = getQueueRec st SSenderLink (shortLinkId l) >>= mapM (linkState st l)

getQueueState :: MsgStoreClass s => s -> ReportedQueue -> IO (Either ErrorType LinkState)
getQueueState st ReportedQueue {queueRecipientId, link} = case queueRecipientId of
  Just rId -> getQueueRec st SRecipient rId >>= mapM (linkState st link)
  Nothing -> pure $ Left AUTH

linkState :: MsgStoreClass s => s -> AConnShortLink -> (StoreQueue s, QueueRec) -> IO LinkState
linkState st l (q, QueueRec {status}) = do
  d <- getQueueLinkData (queueStore st) q $ shortLinkId l
  pure LinkState {queueId = recipientId q, queueStatus = status, content = linkContent l =<< first show d}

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

listParam :: ByteString -> Maybe ReportList
listParam s = find ((== s) . listName) [minBound .. maxBound]

listName :: ReportList -> ByteString
listName = \case
  RLNew -> "new"
  RLReview -> "review"
  RLReported -> "reported"
  RLBlocked -> "blocked"
  RLProcessed -> "processed"

listPath :: ReportList -> ByteString
listPath l = "/admin?list=" <> listName l

reportsPath :: ReportedQueueId -> ByteString
reportsPath rqId = "/admin?report=" <> strEncode rqId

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
  Just "review" -> ACReview <$> report
  Just "block" -> ACBlock <$> queue <*> (first (const "Choose a reason.") . strDecode =<< field "reason")
  Just "unblock" -> ACUnblock <$> queue
  Just "dismiss" -> ACDismiss <$> report
  Just "delete" -> ACDelete <$> report
  _ -> Left "Unknown command."
  where
    field name = maybe (Left $ "Missing " <> safeDecodeUtf8 name <> ".") Right $ lookup name form
    queue = first (const "Invalid queue.") . strDecode =<< field "queue"
    report = first (const "Invalid report.") . strDecode =<< field "report"

returnPath :: [(ByteString, ByteString)] -> ByteString
returnPath form = case lookup "return" form of
  Just "link" -> "/report?link=" <> N.urlEncode True (fromMaybe "" $ lookup "link" form)
  Just "report" -> "/admin?report=" <> N.urlEncode True (fromMaybe "" $ lookup "report" form)
  r -> listPath $ fromMaybe RLNew $ listParam =<< r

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

operatorView :: AConnShortLink -> Either ErrorType LinkState -> Maybe ReportedQueue -> Text
operatorView l state_ rq_ = case state_ of
  Right _ ->
    el "section" "reports-operator" $
      el "h2" "reports-heading" "Operator"
        <> queueEntry AVLink l state_ rq_ Nothing
  Left _ -> ""

adminPage :: ReportList -> M.Map ReportList Int -> [(ReportedQueue, Either ErrorType LinkState)] -> Text
adminPage list counts entries =
  el "nav" "reports-tabs" (T.concat $ map tab [minBound .. maxBound])
    <> postForm "/admin" (button "reports-button" "logout" "Log out")
    <> if null entries then par "No queues in this list." else T.concat (map entry entries)
  where
    tab l
      | l == list = el "span" "reports-tab reports-tab-current" (tabText l)
      | otherwise = "<a class=\"reports-tab\" href=\"" <> safeDecodeUtf8 (listPath l) <> "\">" <> tabText l <> "</a>"
    tabText l = listTitle l <> " (" <> tshow (M.findWithDefault 0 l counts) <> ")"
    entry (rq@ReportedQueue {link}, state_) = queueEntry (AVList list) link state_ (Just rq) Nothing

queueReportsPage :: ReportedQueue -> Either ErrorType LinkState -> [QueueReport] -> Text
queueReportsPage rq@ReportedQueue {link} state_ reports =
  el "p" "reports-text" (anchor (safeDecodeUtf8 $ listPath $ reportList rq) "Back to the list")
    <> queueEntry AVQueue link state_ (Just rq) (Just reports)

listTitle :: ReportList -> Text
listTitle = \case
  RLNew -> "New"
  RLReview -> "In review"
  RLReported -> "Reported again"
  RLBlocked -> "Blocked"
  RLProcessed -> "Processed"

adminErrorText :: AdminError -> Text
adminErrorText = \case
  AELogin -> "Wrong password."
  AESession -> "Log in again."
  AENotFound -> "This queue is not on this server."
  AEList l -> "This action is not available for a queue in the list " <> listTitle l <> "."
  AEQuota n -> "The daily limit of " <> tshow n <> " blocked queues is reached."
  AEStore e -> "Server error: " <> tshow e <> "."

statusText :: ReportStatus -> Text
statusText = \case
  RSNew -> "new"
  RSReview -> "in review"
  RSBlocked r -> "blocked (" <> reasonText (Just r) <> ")"
  RSDismissed -> "dismissed"
  RSUnblocked -> "unblocked"

queueEntry :: AdminView -> AConnShortLink -> Either ErrorType LinkState -> Maybe ReportedQueue -> Maybe [QueueReport] -> Text
queueEntry view l state_ rq_ reports_ =
  el "article" "reports-entry" $
    contentView
      <> el "p" "reports-link" (escapeHtml $ linkText l)
      <> el "p" "reports-meta" (escapeHtml $ queueText <> maybe "" (\ReportedQueue {reportStatus, statusAt} -> " · " <> statusText reportStatus <> " " <> timeText statusAt) rq_)
      <> maybe "" countsView rq_
      <> maybe "" reportsView reports_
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
    countsView rq@ReportedQueue {reportedQueueId, reportCount, newReportCount} =
      el "p" "reports-meta" $
        reportsText reportCount
          <> (if reportList rq == RLReported then ", " <> tshow newReportCount <> " since the review" else "")
          <> (if isJust reports_ then "" else " · " <> anchor (safeDecodeUtf8 $ reportsPath reportedQueueId) "Open reports")
    reportsText n = tshow n <> (if n == 1 then " report" else " reports")
    reportsView reports = el "ul" "reports-list" (T.concat $ map reportItem reports)
    reportItem QueueReport {reason, comment, reportedAt} =
      el "li" "" $ el "span" "reports-meta" (escapeHtml $ reasonText reason <> " · " <> timeText reportedAt) <> (if T.null comment then "" else el "span" "reports-comment" (escapeHtml comment))
    actions = postForm "/admin" (reportField <> queueField <> hidden "link" (linkText l) <> hidden "return" returnValue <> T.concat buttons)
    reportField = maybe "" (\ReportedQueue {reportedQueueId} -> hidden "report" (tshow reportedQueueId)) rq_
    queueField = either (const "") (\LinkState {queueId} -> hidden "queue" (safeDecodeUtf8 $ strEncode queueId)) state_
    returnValue = case view of
      AVLink -> "link"
      AVQueue -> "report"
      AVList list -> safeDecodeUtf8 $ listName list
    blockButtons = [reasonSelect, button "reports-button reports-danger" "block" "Block"]
    unblockButton = button "reports-button" "unblock" "Unblock"
    deleteButton = button "reports-button" "delete" "Delete"
    dismissDelete = [button "reports-button" "dismiss" "Dismiss", deleteButton]
    queueButtons = case state_ of
      Right LinkState {queueStatus = EntityBlocked _} -> [unblockButton]
      Right _ -> blockButtons
      Left _ -> []
    reviewButton = either (const []) (const [button "reports-button" "review" "Review"]) state_
    buttons = case reportList <$> rq_ of
      Nothing -> queueButtons
      Just RLNew -> reviewButton <> queueButtons <> dismissDelete
      Just RLReview -> queueButtons <> dismissDelete
      Just RLReported -> queueButtons <> dismissDelete
      Just RLBlocked -> either (const [deleteButton]) (const [unblockButton]) state_
      Just RLProcessed -> queueButtons <> [deleteButton]
    reasonSelect = "<select class=\"reports-select\" name=\"reason\" aria-label=\"Reason\">" <> T.concat (map reasonOption [BRSpam, BRContent]) <> "</select>"
    reasonOption r = "<option value=\"" <> reasonValue (Just r) <> "\">" <> escapeHtml (reasonText $ Just r) <> "</option>"

timeText :: SystemSeconds -> Text
timeText = T.pack . formatTime defaultTimeLocale "%Y-%m-%d %H:%M UTC" . roundedToUTCTime
