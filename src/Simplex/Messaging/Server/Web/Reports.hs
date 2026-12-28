{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE TupleSections #-}
{-# LANGUAGE TypeApplications #-}

module Simplex.Messaging.Server.Web.Reports
  ( ReportsWeb (..),
    AdminCommand (..),
    SessionCommand (..),
    AdminResponse (..),
    AdminError (..),
    AdminLink (..),
    SessionToken (..),
    ReportRequest (..),
    ReportResponse (..),
    LinkState (..),
    ReportWebhook (..),
    ReportWebhookConfig (..),
    defaultReportConfirmation,
    newReportsWeb,
    newReportWebhook,
    runReportWebhook,
    reportsWebThreads,
    reportWebhookRetryInterval,
    reportWebhookTimeout,
    reportsMiddleware,
    processAdminCommand,
    processReport,
    completeReport,
    webhookBody,
    allowRequest,
    maxShownQueues,
    maxReportLinks,
    maxCommentLength,
    maxFailedLogins,
    maxAddressReports,
    maxNetworkReports,
    maxCountedClients,
    maxWebhookBodySize,
    escapeHtml,
  ) where

import Control.Applicative ((<|>))
import Control.Concurrent.STM
import qualified Control.Exception as E
import Control.Logger.Simple (logError, logWarn)
import Control.Monad
import Control.Monad.Except
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Reader (runReaderT)
import Control.Monad.State.Strict (gets, lift, modify', runStateT)
import Control.Monad.Trans.Except
import Data.Aeson (FromJSON (..), ToJSON (..), (.=))
import qualified Data.Aeson as J
import qualified Data.Aeson.TH as JQ
import qualified Data.Aeson.Types as JT
import Data.Bifunctor (first, second)
import qualified Data.ByteArray as BA
import Data.ByteString.Char8 (ByteString)
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy.Char8 as LB
import Data.Containers.ListUtils (nubOrd)
import Data.Either (fromRight, isRight, partitionEithers)
import Data.Functor (($>))
import Data.Int (Int64)
import Data.List (find)
import Data.List.NonEmpty (NonEmpty (..))
import qualified Data.List.NonEmpty as L
import qualified Data.Map.Strict as M
import Data.Maybe (catMaybes, fromMaybe, isJust)
import Data.Set (Set)
import qualified Data.Set as S
import Data.Text (Text)
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8', encodeUtf8)
import Data.Word (Word16, Word8)
import GHC.TypeLits (KnownNat)
import qualified Network.HTTP.Client as HC
import Network.HTTP.Client.TLS (tlsManagerSettings)
import qualified Network.HTTP.Types as N
import Network.Socket (SockAddr (..), hostAddress6ToTuple, hostAddressToTuple)
import Network.Wai (Middleware, Request (..), Response, getRequestBodyChunk, mapResponseHeaders, responseLBS)
import Simplex.Messaging.Agent.Protocol (ConnectionLink (..))
import Simplex.Messaging.Agent.RetryInterval (RetryInterval (..), withRetryInterval)
import qualified Simplex.Messaging.Crypto as C
import Simplex.Messaging.Encoding.String
import Simplex.Messaging.Parsers (defaultJSON, dropPrefix, taggedObjectJSON)
import Simplex.Messaging.Protocol (BlockingInfo (..), BlockingReason (..), ErrorType (..), RecipientId, SParty (..))
import Simplex.Messaging.Server (BlockQueueError (..), blockStoreQueue, blocksLeftToday, isContactQueue, unblockStoreQueue)
import Simplex.Messaging.Server.Env.STM (Env (..), msgStore)
import Simplex.Messaging.Server.Information (PGPKey (..), ServerContactAddress (..))
import Simplex.Messaging.Server.MsgStore.Types (MsgStoreClass (..), getQueueRec)
import Simplex.Messaging.Server.Names.HttpResolver (RpcAuth, authHeader)
import Simplex.Messaging.Server.QueueStore
import Simplex.Messaging.Server.QueueStore.QueueInfo (QueueMode)
import Simplex.Messaging.Server.QueueStore.Types (QueueStoreClass (..), StoreQueueClass (..))
import Simplex.Messaging.Server.Reports
import Simplex.Messaging.Server.Web (render)
import Simplex.Messaging.SystemTime
import Simplex.Messaging.TMap (TMap)
import qualified Simplex.Messaging.TMap as TM
import Simplex.Messaging.Util (bshow, catchOwn', eitherToMaybe, ifM, safeDecodeUtf8, tshow, ($>>=))
import System.Timeout (timeout)

data ReportsWeb = ReportsWeb
  { serverStarted :: TMVar Bool,
    pageHtml :: ByteString,
    contacts :: Maybe ServerContactAddress,
    reportConfirmation :: Text,
    adminPassword :: Maybe ByteString,
    adminPageToken :: Maybe ByteString,
    sessions :: TMap SessionToken SystemSeconds,
    failedLogins :: RequestCounts 3600 ByteString,
    recentReports :: RequestCounts 60 ByteString,
    recentLinkChecks :: RequestCounts 60 ByteString,
    reportsSalt :: ByteString,
    reportWebhook :: Maybe ReportWebhook
  }

data ReportWebhookConfig = ReportWebhookConfig
  { webhookUrl :: String,
    webhookAuth :: Maybe RpcAuth,
    retryInterval :: RetryInterval,
    webhookTimeout :: Int
  }

data ReportWebhook = ReportWebhook
  { webhookRequest :: HC.Request,
    webhookManager :: HC.Manager,
    retryInterval :: RetryInterval,
    webhookTimeout :: Int,
    reportSaved :: TMVar (),
    unmarkedReports :: TVar (Set QueueReportId)
  }

newtype SessionToken = SessionToken ByteString
  deriving newtype (Eq, Ord, Show, StrEncoding)

instance ToJSON SessionToken where
  toJSON = strToJSON
  toEncoding = strToJEncoding

instance FromJSON SessionToken where
  parseJSON = strParseJSON "SessionToken"

type RequestCounts seconds k = TVar (RoundedSystemTime seconds, M.Map k Int)

data ClientNetwork
  = CNIPv4 Word8 Word8 Word8
  | CNIPv6 Word16 Word16 Word16
  | CNLocal
  deriving (Eq, Ord, Show)

data AdminCommand
  = ACLogin Text
  | ACLogout
  | ACSession SessionCommand
  deriving (Eq, Show)

data SessionCommand
  = ACGetList ReportList (Maybe (SystemSeconds, ReportedQueueId))
  | ACGetReports ReportedQueueId
  | ACGetReport QueueReportId
  | ACGetUnlinkedReports (Maybe QueueReportId)
  | ACGetLinks [ContactLink]
  | ACAddLinks (NonEmpty ContactLink) (Maybe BlockingReason) Text
  | ACReview ReportedQueueId
  | ACBlock (NonEmpty ContactLink) BlockingInfo Text
  | ACUnblock RecipientId
  | ACDismiss ReportedQueueId
  | ACDeleteReport QueueReportId
  | ACRemoveFromReports ReportedQueueId
  deriving (Eq, Show)

data LinkAction
  = LAReview (Maybe BlockingReason)
  | LABlock BlockingInfo

data AdminResponse
  = ARLoggedIn SessionToken
  | ARLinks ReportCounts [AdminLink] (Maybe Int)
  | ARReports AdminLink [(QueueReportId, QueueReport)] (Maybe Int)
  | ARReport (QueueReportId, QueueReport) [AdminLink] (Maybe Int)
  | ARUnlinkedReports ReportCounts [(QueueReportId, QueueReport)] (Maybe Int)
  | ARLinkErrors [(ContactLink, AdminError)]
  | AROk
  | ARError AdminError
  deriving (Eq, Show)

data AdminLink = AdminLink
  { link :: ContactLink,
    linkState :: Maybe LinkState,
    reported :: Maybe ReportedQueue,
    reportReason :: Maybe BlockingReason
  }
  deriving (Eq, Show)

data LinkState = LinkState
  { queueId :: RecipientId,
    queueMode :: Maybe QueueMode,
    queueStatus :: ServerEntityStatus,
    content :: Maybe (Either String LinkContent)
  }
  deriving (Eq, Show)

data AdminError
  = AELogin
  | AELoginLimit
  | AESession
  | AENotFound
  | AEList ReportList
  | AEQuota Int
  | AEComment Int
  | AEStore ErrorType
  deriving (Eq, Show)

data ReportRequest = ReportRequest
  { links :: NonEmpty ContactLink,
    reason :: Maybe BlockingReason,
    comment :: Text
  }
  deriving (Eq, Show)

data ReportResponse
  = RRAccepted
  | RRBlocked BlockingReason
  | RRNotHosted
  | RRBusy
  deriving (Eq, Show)

$(JQ.deriveJSON (taggedObjectJSON $ dropPrefix "AC") ''SessionCommand)

$(JQ.deriveJSON (taggedObjectJSON $ dropPrefix "AC") ''AdminCommand)

$(JQ.deriveJSON defaultJSON ''LinkState)

$(JQ.deriveJSON defaultJSON ''AdminLink)

$(JQ.deriveJSON (taggedObjectJSON $ dropPrefix "AE") ''AdminError)

$(JQ.deriveJSON (taggedObjectJSON $ dropPrefix "AR") ''AdminResponse)

defaultReportConfirmation :: Text
defaultReportConfirmation = "Thank you for your report."

newReportsWeb :: TMVar Bool -> ByteString -> Maybe ServerContactAddress -> Text -> Maybe ByteString -> Maybe ByteString -> Maybe ReportWebhook -> IO ReportsWeb
newReportsWeb serverStarted pageHtml contacts reportConfirmation adminPassword adminPageToken reportWebhook = do
  sessions <- TM.emptyIO
  failedLogins <- newTVarIO (RoundedSystemTime 0, M.empty)
  recentReports <- newTVarIO (RoundedSystemTime 0, M.empty)
  recentLinkChecks <- newTVarIO (RoundedSystemTime 0, M.empty)
  reportsSalt <- atomically . C.randomBytes 32 =<< C.newRandom
  pure ReportsWeb {serverStarted, pageHtml, contacts, reportConfirmation, adminPassword, adminPageToken, sessions, failedLogins, recentReports, recentLinkChecks, reportsSalt, reportWebhook}

newReportWebhook :: ReportWebhookConfig -> IO ReportWebhook
newReportWebhook ReportWebhookConfig {webhookUrl, webhookAuth, retryInterval, webhookTimeout} = do
  request <- HC.parseRequest webhookUrl
  let webhookRequest =
        request
          { HC.method = N.methodPost,
            HC.redirectCount = 0,
            HC.requestHeaders = ("Content-Type", jsonContentType) : maybe [] (pure . authHeader) webhookAuth
          }
  webhookManager <- HC.newManager tlsManagerSettings
  reportSaved <- newEmptyTMVarIO
  unmarkedReports <- newTVarIO S.empty
  pure ReportWebhook {webhookRequest, webhookManager, retryInterval, webhookTimeout, reportSaved, unmarkedReports}

sessionTTL :: Int64
sessionTTL = 43200

maxShownQueues :: Int
maxShownQueues = 100

maxReportLinks :: Int
maxReportLinks = 20

maxCommentLength :: Int
maxCommentLength = 1000

maxBodySize :: Int
maxBodySize = 65536

maxFailedLogins :: Int
maxFailedLogins = 3

maxAddressReports :: Int
maxAddressReports = 5

maxNetworkReports :: Int
maxNetworkReports = 30

maxCountedClients :: Int
maxCountedClients = 32768

reportWebhookRetryInterval :: RetryInterval
reportWebhookRetryInterval = RetryInterval {initialInterval = 5000000, increaseAfter = 0, maxInterval = 600000000}

reportWebhookTimeout :: Int
reportWebhookTimeout = 10000000

maxWebhookBodySize :: Int64
maxWebhookBodySize = 61440

blockedPostLink :: Text
blockedPostLink = "https://simplex.chat/blog/20250114-simplex-network-large-groups-privacy-preserving-content-moderation.html#preventing-server-abuse-without-compromising-e2e-encryption"

reportsMiddleware :: MsgStoreClass s => ReportsWeb -> Env s -> Middleware
reportsMiddleware w env app req respond = case pathInfo req of
  ["report"] -> ifM (readTVarIO $ reportsAccepted env) (respond =<< reportRoute w env req) (app req respond)
  ["admin"] | adminAllowed w req -> do
    started <- atomically $ tryReadTMVar $ serverStarted w
    respond =<< if started == Just True then adminRoute w env req else pure serverStarting
  _ -> app req respond
  where
    serverStarting = responseLBS N.serviceUnavailable503 textHeaders "The server is starting, please try again later."

reportRoute :: MsgStoreClass s => ReportsWeb -> Env s -> Request -> IO Response
reportRoute w env req = case routeMethod req of
  "GET" -> case queryParam "link" req of
    Nothing -> pure $ formPage N.ok200 Nothing []
    Just s ->
      let form = [("links", s)]
       in case decodeContactLink s of
            Left _ -> pure $ formPage N.badRequest400 (Just $ contactLinksOnlyText <> ".") form
            Right l ->
              allowRequest w (recentLinkChecks w) (remoteHost req) >>= \case
                False -> pure $ formPage N.ok200 Nothing form
                True -> either (responsePage form) (const $ formPage N.ok200 Nothing form) . activeQueue <$> getContactQueue (serverIdentity env) st l
  "POST" -> withBody formContentType req $ \body -> do
    let form = N.parseSimpleQuery body
    case reportRequest form of
      Left err -> pure $ formPage N.badRequest400 (Just err) form
      Right r ->
        allowRequest w (recentReports w) (remoteHost req) >>= \case
          False -> pure $ mapResponseHeaders (("Retry-After", "60") :) $ formPage N.tooManyRequests429 (Just tooManyReportsText) form
          True ->
            processReport (serverIdentity env) st (reportWebhook w) r >>= \case
              (_, response) :| [] -> pure $ responsePage form response
              responses -> pure $ responsesPage responses
  _ -> pure methodNotAllowed
  where
    st = msgStore env
    pageHost = T.toLower . safeDecodeUtf8 <$> requestHeaderHost req
    formPage status err_ form = page w status "Report a link" $ maybe "" errorText err_ <> reportForm form <> contactsView pageHost (contacts w)
    responsePage form = \case
      RRAccepted -> page w N.ok200 reportSent $ par (reportConfirmation w)
      RRBlocked reason -> page w N.ok200 "Connection blocked" $ par (blockedText reason) <> el "p" "reports-text" (anchor pageHost blockedPostLink "How it works")
      RRNotHosted -> page w N.notFound404 "Report a link" $ par notHostedText
      RRBusy -> formPage N.serviceUnavailable503 (Just busyText) form
    responsesPage responses
      | RRAccepted `elem` L.map snd responses = page w N.ok200 reportSent $ par (reportConfirmation w) <> results
      | otherwise = page w N.ok200 "Report not sent" results
      where
        results = el "ul" "reports-list" $ T.concat $ map result $ L.toList responses
        result (l, r) = el "li" "" $ el "span" "reports-link" (escapeHtml . safeDecodeUtf8 . buildBytes $ strEncode l) <> el "span" "reports-meta" (escapeHtml $ resultText r)
    resultText = \case
      RRAccepted -> reportSent
      RRBlocked reason -> blockedText reason
      RRNotHosted -> notHostedText
      RRBusy -> busyText
    reportSent = "Report sent"
    notHostedText = "This link does not exist on this server."
    busyText = "Reports are not accepted now, please try again later."
    tooManyReportsText = "Too many reports were sent from your network, please try again in a minute."
    blockedText = \case
      BRSpam -> "Connection is already blocked by server operator: Spam."
      BRContent -> "Connection is already blocked by server operator: Content violates conditions of use."

adminAllowed :: ReportsWeb -> Request -> Bool
adminAllowed ReportsWeb {adminPassword, adminPageToken} req =
  isJust adminPassword && maybe True (\t -> maybe False (sameSecret t) $ queryParam "token" req) adminPageToken

adminRoute :: MsgStoreClass s => ReportsWeb -> Env s -> Request -> IO Response
adminRoute w env req = case routeMethod req of
  "GET" -> pure $ page w N.ok200 "Reports" $ "<div id=\"admin\" class=\"reports\" data-max-links=\"" <> tshow maxReportLinks <> "\" data-max-comment=\"" <> tshow maxCommentLength <> "\"><noscript>This page requires JavaScript.</noscript></div><script src=\"/media/report.js\"></script><script src=\"/media/admin.js\"></script>"
  "POST" -> withBody jsonContentType req $ \body -> case decodeAdminCommand body of
    Left _ -> pure $ responseLBS N.badRequest400 textHeaders "Bad command"
    Right cmd -> responseLBS N.ok200 (("Content-Type", jsonContentType) : securityHeaders) . J.encode <$> processAdminCommand w env (remoteHost req) sessionToken cmd
  _ -> pure methodNotAllowed
  where
    sessionToken = lookup "Authorization" (requestHeaders req) >>= B.stripPrefix "Bearer " >>= eitherToMaybe . strDecode

sameSecret :: ByteString -> ByteString -> Bool
sameSecret s s' = BA.constEq (C.sha3_256 s) (C.sha3_256 s')

processAdminCommand :: forall s. MsgStoreClass s => ReportsWeb -> Env s -> SockAddr -> Maybe SessionToken -> AdminCommand -> IO AdminResponse
processAdminCommand w env addr token_ = \case
  ACLogin password ->
    startLogin w network >>= \case
      False -> pure $ ARError AELoginLimit
      True
        | maybe False (sameSecret $ encodeUtf8 password) (adminPassword w) -> do
            atomically $ modifyTVar' (failedLogins w) $ second $ M.adjust (subtract 1) network
            ARLoggedIn <$> newSession
        | otherwise -> pure $ ARError AELogin
  ACLogout -> do
    mapM_ (atomically . (`TM.delete` sessions w)) token_
    pure AROk
  ACSession cmd ->
    validSession w token_ >>= \case
      False -> pure $ ARError AESession
      True -> either ARError id <$> runExceptT (sessionCommand cmd)
  where
    st = msgStore env
    qs = queueStore st
    srvIdentity = serverIdentity env
    network = snd $ clientKeys w addr
    newSession = do
      token <- SessionToken <$> atomically (C.randomBytes 32 $ random env)
      now@(RoundedSystemTime t) <- getSystemSeconds
      atomically $ modifyTVar' (sessions w) $ M.insert token (RoundedSystemTime $ t + sessionTTL) . M.filter (> now)
      pure token
    sessionCommand :: SessionCommand -> ExceptT AdminError IO AdminResponse
    sessionCommand = \case
      ACGetList list after_ -> do
        rqs <- storeResult $ getReportedQueues @(StoreQueue s) qs list after_ maxShownQueues
        linksResponse =<< mapM (storeResult . reportedLink st) rqs
      ACGetReports rqId -> do
        rq <- reportedQueue rqId
        l <- storeResult $ reportedLink st rq
        ARReports l <$> storeResult (getQueueReports @(StoreQueue s) qs rqId) <*> blocksLeft
      ACGetReport reportId ->
        storeResult (getReport @(StoreQueue s) qs reportId) >>= \case
          Just (r, rqs) -> ARReport (reportId, r) <$> mapM (storeResult . reportedLink st) rqs <*> blocksLeft
          Nothing -> throwE AENotFound
      ACGetUnlinkedReports before_ -> ARUnlinkedReports <$> storeResult (getReportCounts @(StoreQueue s) qs) <*> storeResult (getUnlinkedReports @(StoreQueue s) qs before_ maxShownQueues) <*> blocksLeft
      ACGetLinks ls -> linksResponse =<< mapM adminLink ls
      ACAddLinks links reason comment -> addLinksReport links comment $ LAReview reason
      ACReview rqId -> do
        rq <- reportedQueue rqId
        checkQueueExists rq
        transition rq [RLNew] RSReview
      ACDismiss rqId -> reportedQueue rqId >>= \rq -> transition rq [RLNew, RLReview, RLReported] RSDismissed
      ACBlock links info comment -> addLinksReport links comment $ LABlock info
      ACUnblock rId -> do
        qr@(_, QueueRec {status}) <- storeResult $ getQueueRec st SRecipient rId
        rq_ <- recipientReportedQueue rId
        forM_ (reportList <$> rq_) $ \l -> unless (l == RLBlocked || isBlocked status) $ throwE $ AEList l
        case (status, rq_) of
          (EntityBlocked _, _) -> storeResult (unblockStoreQueue st qr) $> AROk
          (_, Just rq) -> setStatus rq RSUnblocked
          (_, Nothing) -> pure AROk
      ACDeleteReport reportId -> storeResult (deleteQueueReport @(StoreQueue s) qs reportId) $> AROk
      ACRemoveFromReports rqId -> storeResult (removeFromReports @(StoreQueue s) qs rqId) $> AROk
    linksResponse ls = ARLinks <$> storeResult (getReportCounts @(StoreQueue s) qs) <*> pure ls <*> blocksLeft
    blocksLeft = liftIO $ runReaderT blocksLeftToday env
    adminLink link =
      liftIO (getContactQueue srvIdentity st link) >>= \case
        Right (q, qr) -> do
          state <- liftIO $ getLinkState st link (q, qr)
          reported <- recipientReportedQueue (recipientId q)
          reportReason <- maybe (pure Nothing) (\ReportedQueue {reportedQueueId} -> storeResult $ getReportReason @(StoreQueue s) qs reportedQueueId) reported
          pure AdminLink {link, linkState = Just state, reported, reportReason}
        Left AUTH ->
          linkReportedQueue link >>= \case
            Just rq -> do
              AdminLink {linkState, reported, reportReason} <- storeResult $ reportedLink st rq
              pure AdminLink {link, linkState, reported, reportReason}
            Nothing -> pure AdminLink {link, linkState = Nothing, reported = Nothing, reportReason = Nothing}
        Left e -> throwE $ AEStore e
    addLinksReport links comment action = do
      let comment' = cleanComment comment
          addLinks reportId_ = \case
            [] -> pure (reportId_, [])
            link : ls ->
              runExceptT (addLinkReport link comment' reportId_ action) >>= \case
                Right (reportId, e_) -> maybe id linkError e_ <$> addLinks (Just reportId) ls
                Left e@(AEQuota _) -> pure (reportId_, [(link, e)])
                Left e -> linkError e <$> addLinks reportId_ ls
              where
                linkError e = second ((link, e) :)
      when (T.length comment' > maxCommentLength) $ throwE $ AEComment maxCommentLength
      (reportId_, errors) <- liftIO $ addLinks Nothing $ L.toList links
      liftIO $ mapM_ (completeReport st $ reportWebhook w) reportId_
      pure $ ARLinkErrors errors
    addLinkReport link comment reportId_ action =
      liftIO (getContactQueue srvIdentity st link) >>= \case
        Right qr@(q, _) -> do
          checkQueue qr
          reportId <- addOperatorReport q link reason comment reportId_ status
          (reportId,) . either (Just . storeError) (const Nothing) <$> liftIO (updateReportedLink st q link)
        Left AUTH ->
          linkReportedQueue link >>= \case
            Just ReportedQueue {queueRecipientId = Just rId, link = rqLink} -> do
              qr@(q, _) <- storeResult $ getQueueRec st SRecipient rId
              checkQueue qr
              (,Nothing) <$> addOperatorReport q rqLink reason comment reportId_ status
            _ -> throwE AENotFound
        Left e -> throwE $ AEStore e
      where
        (reason, status, checkQueue) = case action of
          LAReview reviewReason -> (reviewReason, RSReview, checkReviewed)
          LABlock info@BlockingInfo {reason = blockReason} -> (Just blockReason, RSBlocked blockReason, blockQueueRec info)
    addOperatorReport q link reason comment reportId_ status = do
      ts <- liftIO getSystemSeconds
      storeResult $ addAdminReport qs q link (maybe (Left QueueReport {reason, comment, reportedAt = ts, fromAdmin = True}) Right reportId_) status ts
    checkReviewed (q, _) = do
      list_ <- fmap reportList <$> recipientReportedQueue (recipientId q)
      forM_ list_ $ \l -> when (l `elem` [RLBlocked, RLReview]) $ throwE $ AEList l
    blockQueueRec info qr@(q, _) = do
      rq_ <- recipientReportedQueue (recipientId q)
      when ((reportList <$> rq_) == Just RLBlocked) $ throwE $ AEList RLBlocked
      liftIO (runReaderT (blockStoreQueue info qr) env) >>= \case
        Left (BQEQuota n) -> throwE $ AEQuota n
        Left (BQEStore e) -> throwE $ storeError e
        Right _ -> pure ()
    isBlocked = \case
      EntityBlocked _ -> True
      _ -> False
    reportedQueue rqId = storeResult (getReportedQueue @(StoreQueue s) qs rqId) >>= maybe (throwE AENotFound) pure
    checkQueueExists ReportedQueue {queueRecipientId} = maybe (throwE AENotFound) (void . storeResult . getQueueRec st SRecipient) queueRecipientId
    recipientReportedQueue = storeResult . getRecipientReportedQueue @(StoreQueue s) qs
    linkReportedQueue link
      | isServerLink srvIdentity link = storeResult $ getLinkReportedQueue @(StoreQueue s) qs link
      | otherwise = pure Nothing
    transition rq from status
      | l `elem` from = setStatus rq status
      | otherwise = throwE $ AEList l
      where
        l = reportList rq
    setStatus ReportedQueue {reportedQueueId} status = do
      ts <- liftIO getSystemSeconds
      storeResult (setReportStatus @(StoreQueue s) qs reportedQueueId status ts) $> AROk
    storeResult :: IO (Either ErrorType a) -> ExceptT AdminError IO a
    storeResult = withExceptT storeError . ExceptT
    storeError = \case
      AUTH -> AENotFound
      BLOCKED _ -> AEList RLBlocked
      e -> AEStore e

clientAddress :: SockAddr -> (ClientNetwork, Word16)
clientAddress = \case
  SockAddrInet _ a -> let (b1, b2, b3, b4) = hostAddressToTuple a in (CNIPv4 b1 b2 b3, fromIntegral b4)
  SockAddrInet6 _ _ a _ -> case hostAddress6ToTuple a of
    (0, 0, 0, 0, 0, 0xffff, w7, w8) -> (CNIPv4 (highByte w7) (fromIntegral w7) (highByte w8), w8 `mod` 256)
    (w1, w2, w3, w4, _, _, _, _) -> (CNIPv6 w1 w2 w3, w4)
  SockAddrUnix _ -> (CNLocal, 0)
  where
    highByte w = fromIntegral $ w `div` 256

clientKeys :: ReportsWeb -> SockAddr -> (ByteString, ByteString)
clientKeys ReportsWeb {reportsSalt} addr = (key address, key network)
  where
    address@(network, _) = clientAddress addr
    key :: Show a => a -> ByteString
    key = C.sha3_256 . (reportsSalt <>) . buildBytes . bshow

startLogin :: ReportsWeb -> ByteString -> IO Bool
startLogin w network = countRequest (failedLogins w) [(network, maxFailedLogins)]

allowRequest :: ReportsWeb -> RequestCounts 60 ByteString -> SockAddr -> IO Bool
allowRequest w counts addr = countRequest counts [(address, maxAddressReports), (network, maxNetworkReports)]
  where
    (address, network) = clientKeys w addr

countRequest :: (KnownNat seconds, Ord k) => RequestCounts seconds k -> [(k, Int)] -> IO Bool
countRequest counts limits = do
  window <- getRoundedSystemTime
  atomically $ do
    (window', ns) <- readTVar counts
    let current = if window == window' then ns else M.empty
    if any (\(k, limit) -> M.findWithDefault 0 k current >= limit) limits
      then pure False
      else writeTVar counts (window, foldr (addOne . fst) current limits) $> True
  where
    addOne k ns = M.insertWith (+) k 1 $ if M.size ns >= maxCountedClients && M.notMember k ns then M.deleteMin ns else ns

validSession :: ReportsWeb -> Maybe SessionToken -> IO Bool
validSession w = \case
  Nothing -> pure False
  Just token -> do
    now <- getSystemSeconds
    maybe False (> now) <$> TM.lookupIO token (sessions w)

processReport :: MsgStoreClass s => C.KeyHash -> s -> Maybe ReportWebhook -> ReportRequest -> IO (NonEmpty (ContactLink, ReportResponse))
processReport srvIdentity st webhook_ ReportRequest {links, reason, comment} = do
  reportedAt <- getSystemSeconds
  let report = QueueReport {reason, comment, reportedAt, fromAdmin = False}
  (responses, (_, reportId_)) <- runStateT (forM links $ \l -> (l,) <$> reportLink report l) (M.empty, Nothing)
  mapM_ (completeReport st webhook_) reportId_
  pure responses
  where
    reportLink report l =
      lift (activeQueue <$> getContactQueue srvIdentity st l) >>= \case
        Left response -> pure response
        Right q -> do
          let rId = recipientId q
          response <- gets (M.lookup rId . fst) >>= maybe (addReport report q l) pure
          modify' $ first $ M.insert rId response
          lift $ updateReportedLink st q l $> response
    addReport report q l =
      gets snd >>= lift . addQueueReport (queueStore st) q l . maybe (Left report) Right >>= \case
        Right reportId -> modify' (second $ const $ Just reportId) $> RRAccepted
        Left AUTH -> pure RRNotHosted
        Left (BLOCKED BlockingInfo {reason = blockingReason}) -> pure $ RRBlocked blockingReason
        Left _ -> pure RRBusy

completeReport :: forall s. MsgStoreClass s => s -> Maybe ReportWebhook -> QueueReportId -> IO ()
completeReport st webhook_ rId = forM_ webhook_ $ \ReportWebhook {reportSaved, unmarkedReports} -> do
  setReportSent @(StoreQueue s) (queueStore st) rId False >>= \case
    Right () -> pure ()
    Left e -> do
      logUnmarkedReport rId e
      atomically $ modifyTVar' unmarkedReports $ S.insert rId
  atomically $ void $ tryPutTMVar reportSaved ()

logUnmarkedReport :: QueueReportId -> ErrorType -> IO ()
logUnmarkedReport rId e = logError $ "report webhook: report " <> safeDecodeUtf8 (buildBytes $ strEncode rId) <> " not marked unsent, " <> tshow e

reportsWebThreads :: MsgStoreClass s => ReportsWeb -> s -> [IO ()]
reportsWebThreads w st = maybe [] (\wh -> [runReportWebhook wh st]) $ reportWebhook w

runReportWebhook :: forall s. MsgStoreClass s => ReportWebhook -> s -> IO ()
runReportWebhook wh@ReportWebhook {retryInterval, reportSaved, unmarkedReports} st = forever $ do
  readTVarIO unmarkedReports >>= mapM_ markUnsent
  unsentReport >>= maybe (atomically $ takeTMVar reportSaved) sendReport
  where
    qs = queueStore st
    markUnsent rId =
      withRetryInterval retryInterval $ \_ loop ->
        setReportSent @(StoreQueue s) qs rId False >>= \case
          Right () -> atomically $ modifyTVar' unmarkedReports $ S.delete rId
          Left e -> logUnmarkedReport rId e >> loop
    unsentReport =
      withRetryInterval retryInterval $ \_ loop ->
        getUnsentReport @(StoreQueue s) qs >>= \case
          Right r_ -> pure r_
          Left e -> logError ("report webhook: " <> tshow e) >> loop
    sendReport rId =
      withRetryInterval retryInterval $ \_ loop ->
        (runExceptT (callWebhook rId) `catchOwn'` (pure . Left . tshow)) >>= \case
          Right () -> pure ()
          Left e -> logWarn ("report webhook: report " <> safeDecodeUtf8 (buildBytes $ strEncode rId) <> " not sent, " <> e) >> loop
    callWebhook rId = storeResult (getReport @(StoreQueue s) qs rId) >>= mapM_ (sendCall rId)
    sendCall rId (r, rqs) = do
      queues <- mapM (storeResult . webhookQueue st) rqs
      ExceptT $ postWebhook wh $ webhookBody rId r queues
      storeResult $ setReportSent @(StoreQueue s) qs rId True
    storeResult :: IO (Either ErrorType a) -> ExceptT Text IO a
    storeResult = withExceptT tshow . ExceptT

webhookQueue :: MsgStoreClass s => s -> ReportedQueue -> IO (Either ErrorType (ContactLink, Maybe LinkContent))
webhookQueue st rq@ReportedQueue {link} = fmap ((link,) . (linkProfile =<<)) <$> reportedLinkState st rq
  where
    linkProfile LinkState {content} = eitherToMaybe =<< content

webhookBody :: QueueReportId -> QueueReport -> [(ContactLink, Maybe LinkContent)] -> LB.ByteString
webhookBody rId QueueReport {reason, comment, reportedAt, fromAdmin} queues =
  fromMaybe (body 0) $ find ((<= maxWebhookBodySize) . LB.length) $ map body [length queues, length queues - 1 .. 1]
  where
    body profiles =
      J.encode $
        J.object
          [ "report"
              .= J.object
                [ "id" .= rId,
                  "queues" .= (map queueJSON (take profiles queues) <> map (queueJSON . second (const Nothing)) (drop profiles queues)),
                  "reason" .= maybe (J.String "other") toJSON reason,
                  "comment" .= comment,
                  "fromAdmin" .= fromAdmin,
                  "reportedAt" .= roundedToUTCTime reportedAt
                ]
          ]
    queueJSON (link, content_) = J.object $ ("link" .= link) : maybe [] (\c -> ["content" .= c {image = Nothing}]) content_

postWebhook :: ReportWebhook -> LB.ByteString -> IO (Either Text ())
postWebhook ReportWebhook {webhookRequest, webhookManager, webhookTimeout} body =
  result <$> timeout webhookTimeout (E.try $ HC.httpNoBody webhookRequest {HC.requestBody = HC.RequestBodyLBS body} webhookManager)
  where
    result = \case
      Nothing -> Left "timeout"
      Just (Left (HC.HttpExceptionRequest _ e)) -> Left $ tshow e
      Just (Left (HC.InvalidUrlException _ e)) -> Left $ T.pack e
      Just (Right response)
        | N.statusIsSuccessful (HC.responseStatus response) -> Right ()
        | otherwise -> Left $ "status " <> tshow (N.statusCode $ HC.responseStatus response)

activeQueue :: Either ErrorType (q, QueueRec) -> Either ReportResponse q
activeQueue = \case
  Right (q, QueueRec {status}) -> case status of
    EntityActive -> Right q
    EntityBlocked BlockingInfo {reason} -> Left $ RRBlocked reason
    EntityOff -> Left RRNotHosted
  Left AUTH -> Left RRNotHosted
  Left _ -> Left RRBusy

getContactQueue :: MsgStoreClass s => C.KeyHash -> s -> ContactLink -> IO (Either ErrorType (StoreQueue s, QueueRec))
getContactQueue srvIdentity st link
  | isServerLink srvIdentity link =
      contactQueue <$> either (getQueueRec st SSenderLink) (getQueueRec st SSender) (contactLinkQueueId link)
  | otherwise = pure $ Left AUTH
  where
    contactQueue r = r >>= \(q, qr) -> if isContactQueue qr then Right (q, qr) else Left AUTH

updateReportedLink :: forall s. MsgStoreClass s => s -> StoreQueue s -> ContactLink -> IO (Either ErrorType ())
updateReportedLink st q = \case
  CLFull _ -> pure $ Right ()
  CLShort l ->
    getRecipientReportedQueue @(StoreQueue s) qs (recipientId q) $>>= \case
      Just ReportedQueue {reportedQueueId, link}
        | contactLinkQueueId link /= Left (shortLinkId l) ->
            getQueueLinkData qs q (shortLinkId l) $>>= \d ->
              if isRight $ linkContent l d
                then setReportedLink @(StoreQueue s) qs reportedQueueId l
                else pure $ Right ()
      _ -> pure $ Right ()
  where
    qs = queueStore st

reportedLink :: forall s. MsgStoreClass s => s -> ReportedQueue -> IO (Either ErrorType AdminLink)
reportedLink st rq@ReportedQueue {reportedQueueId, link} =
  getReportReason @(StoreQueue s) (queueStore st) reportedQueueId $>>= \reportReason ->
    fmap (\linkState -> AdminLink {link, linkState, reported = Just rq, reportReason}) <$> reportedLinkState st rq

reportedLinkState :: MsgStoreClass s => s -> ReportedQueue -> IO (Either ErrorType (Maybe LinkState))
reportedLinkState st ReportedQueue {queueRecipientId, link} = case queueRecipientId of
  Nothing -> pure $ Right Nothing
  Just rId ->
    getQueueRec st SRecipient rId >>= \case
      Right q -> Right . Just <$> getLinkState st link q
      Left AUTH -> pure $ Right Nothing
      Left e -> pure $ Left e

getLinkState :: MsgStoreClass s => s -> ContactLink -> (StoreQueue s, QueueRec) -> IO LinkState
getLinkState st link (q, QueueRec {queueMode, status}) = do
  content <- case link of
    CLFull _ -> pure Nothing
    CLShort l -> do
      d <- getQueueLinkData (queueStore st) q $ shortLinkId l
      pure $ Just $ linkContent l =<< first show d
  pure LinkState {queueId = recipientId q, queueMode, queueStatus = status, content}

routeMethod :: Request -> N.Method
routeMethod req = if requestMethod req == N.methodHead then N.methodGet else requestMethod req

queryParam :: ByteString -> Request -> Maybe ByteString
queryParam name req = join $ lookup name $ queryString req

formContentType :: ByteString
formContentType = "application/x-www-form-urlencoded"

jsonContentType :: ByteString
jsonContentType = "application/json"

withBody :: ByteString -> Request -> (ByteString -> IO Response) -> IO Response
withBody contentType req action
  | not sameOrigin = pure $ responseLBS N.forbidden403 textHeaders "Forbidden"
  | (B.takeWhile (/= ';') <$> lookup "Content-Type" (requestHeaders req)) /= Just contentType = pure $ responseLBS N.unsupportedMediaType415 textHeaders "Unsupported media type"
  | otherwise = readBody 0 [] >>= maybe (pure $ responseLBS N.requestEntityTooLarge413 textHeaders "Request too large") action
  where
    sameOrigin = case lookup "Origin" (requestHeaders req) of
      Nothing -> True
      Just origin -> (B.stripPrefix "https://" origin <|> B.stripPrefix "http://" origin) == requestHeaderHost req
    readBody size chunks
      | size > maxBodySize = pure Nothing
      | otherwise =
          getRequestBodyChunk req >>= \case
            "" -> pure $ Just $ B.concat $ reverse chunks
            chunk -> readBody (size + B.length chunk) (chunk : chunks)

reportRequest :: [(ByteString, ByteString)] -> Either Text ReportRequest
reportRequest form = do
  unless (all (isRight . decodeUtf8' . snd) form) $ Left "The report is not valid UTF-8 text."
  links <- maybe (Left "Enter a link.") parseLinks $ L.nonEmpty linkLines
  reason <- maybe (Left "Choose a reason.") reasonP $ lookup "reason" form
  if T.length comment > maxCommentLength
    then Left $ "The comment is longer than " <> tshow maxCommentLength <> " characters."
    else Right ReportRequest {links, reason, comment}
  where
    linkLines = nubOrd $ filter (not . T.null) $ map T.strip $ T.lines $ formField "links" form
    parseLinks ls
      | L.length ls > maxReportLinks = Left $ "Up to " <> tshow maxReportLinks <> " links can be sent at once, there are " <> tshow (L.length ls) <> "."
      | otherwise = case partitionEithers $ map (\l -> first (const l) $ decodeContactLink $ encodeUtf8 l) $ L.toList ls of
          ([], l : ls') -> Right $ l :| ls'
          (invalid, _) -> Left $ contactLinksOnlyText <> ": " <> T.intercalate ", " invalid
    comment = cleanComment $ formField "comment" form
    reasonP = \case
      "other" -> Right Nothing
      s -> first (const "Choose a reason.") $ Just <$> strDecode s

cleanComment :: Text -> Text
cleanComment = T.copy . T.strip . T.replace "\r\n" "\n" . T.filter (/= '\0')

decodeContactLink :: ByteString -> Either String ContactLink
decodeContactLink s
  | B.length s > maxLinkLength = Left "link is too long"
  | otherwise = strDecode s

decodeAdminCommand :: ByteString -> Either String AdminCommand
decodeAdminCommand s = do
  command <- J.eitherDecodeStrict s
  unless (shortTexts command) $ Left "text is too long"
  JT.parseEither parseJSON command
  where
    shortTexts = \case
      J.String t -> T.length t <= maxLinkLength
      J.Array vs -> all shortTexts vs
      J.Object o -> all shortTexts o
      _ -> True

formField :: ByteString -> [(ByteString, ByteString)] -> Text
formField name = fromRight "" . decodeUtf8' . fromMaybe "" . lookup name

methodNotAllowed :: Response
methodNotAllowed = responseLBS N.methodNotAllowed405 textHeaders "Method not allowed"

textHeaders :: [N.Header]
textHeaders = ("Content-Type", "text/plain; charset=utf-8") : securityHeaders

securityHeaders :: [N.Header]
securityHeaders =
  [ ("Content-Security-Policy", "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self'; connect-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'"),
    ("X-Content-Type-Options", "nosniff"),
    ("Referrer-Policy", "same-origin"),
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

anchor :: Maybe Text -> Text -> Text -> Text
anchor pageHost href text = "<a href=\"" <> escapeHtml href <> "\"" <> target <> ">" <> escapeHtml text <> "</a>"
  where
    target = if isJust linkHost && linkHost /= pageHost then " target=\"_blank\"" else ""
    linkHost = T.toLower . T.takeWhile (`notElem` ['/', '?', '#']) <$> (T.stripPrefix "https://" href <|> T.stripPrefix "http://" href)

errorText :: Text -> Text
errorText = el "p" "reports-error" . escapeHtml

contactLinksOnlyText :: Text
contactLinksOnlyText = "Only links of SimpleX addresses, groups and channels are accepted"

reportForm :: [(ByteString, ByteString)] -> Text
reportForm form =
  "<form method=\"post\" action=\"/report\" class=\"reports-form\">"
    <> linksField
    <> reasons
    <> comment
    <> "<div><button type=\"submit\" class=\"reports-button\">Send report</button></div></form><script src=\"/media/report.js\"></script>"
  where
    linksField =
      ("<label class=\"reports-label\" for=\"links\">Link(s)</label><textarea class=\"reports-input reports-links\" id=\"links\" name=\"links\" rows=\"3\" required data-max-links=\"" <> tshow maxReportLinks <> "\" aria-describedby=\"links-hint links-warning\">\n")
        <> (escapeHtml (formField "links" form) <> "</textarea>")
        <> "<p class=\"reports-meta\" id=\"links-hint\">One link per line</p><p class=\"reports-error\" id=\"links-warning\" role=\"status\" hidden></p>"
    reasons = el "fieldset" "reports-reasons" $ el "legend" "reports-label" "Reason" <> T.concat (map reasonRadio [("spam", "Spam"), ("content", "Content"), ("other", "Other")])
    reasonRadio (value, label) = "<label><input type=\"radio\" name=\"reason\" value=\"" <> value <> "\" required" <> (if value == formField "reason" form then " checked" else "") <> "> " <> label <> "</label>"
    comment =
      ("<label class=\"reports-label\" for=\"comment\">Comment</label><textarea class=\"reports-input\" id=\"comment\" name=\"comment\" rows=\"4\" maxlength=\"" <> tshow maxCommentLength <> "\">\n")
        <> (escapeHtml (formField "comment" form) <> "</textarea>")

contactsView :: Maybe Text -> Maybe ServerContactAddress -> Text
contactsView pageHost contacts_ = case maybe [] contactItems contacts_ of
  [] -> ""
  items -> el "section" "reports-operator" $ el "h2" "reports-heading" "Contact the operator" <> el "ul" "reports-list" (T.concat $ map (el "li" "" . el "span" "") items)
  where
    contactItems ServerContactAddress {simplex, email, pgp} =
      catMaybes
        [ (\l -> "SimpleX: " <> anchor pageHost l "open address") <$> simplex,
          (\e -> "Email: " <> anchor pageHost ("mailto:" <> e) e) <$> email,
          (\PGPKey {pkURI, pkFingerprint} -> "GPG key: " <> anchor pageHost pkURI pkFingerprint) <$> pgp
        ]
