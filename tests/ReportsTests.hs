{-# LANGUAGE CPP #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE ExplicitNamespaces #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TupleSections #-}
{-# LANGUAGE TypeApplications #-}
{-# OPTIONS_GHC -fno-warn-ambiguous-fields #-}

module ReportsTests (reportsTests, webhookReceiver, withReceiverSocket, withReceiver, nextCall, webhookCall, reportJson, linkJson) where

import AgentTests.ConnectionRequestTests (connReqData, queueAddr)
import AgentTests.EqInstances ()
import AgentTests.FunctionalAPITests (runRight, withAgent)
import qualified Codec.Compression.Zstd as Z1
import Control.Concurrent (threadDelay)
import Control.Concurrent.STM
import Control.Monad
import Control.Monad.Reader (runReaderT)
import CoreTests.MsgStoreTests (testNewQueueRecData, testSMTStoreConfig, withMsgStore)
import Crypto.Random (ChaChaDRG)
import Data.Aeson ((.=))
import qualified Data.Aeson as J
import Data.Bifunctor (first)
import qualified Data.ByteString.Base64 as B64
import Data.ByteString.Char8 (ByteString)
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy.Char8 as LB
import Data.Either (isLeft, isRight)
import Data.IORef (readIORef, writeIORef)
import Data.Int (Int64)
import Data.List.NonEmpty (NonEmpty (..))
import qualified Data.List.NonEmpty as L
import qualified Data.Map.Strict as M
import Data.Maybe (isJust)
import qualified Data.Set as S
import Data.String (fromString)
import Data.Text (Text)
import qualified Data.Text as T
import Data.Text.Encoding (encodeUtf8)
import Data.Time.Clock (UTCTime (..), getCurrentTime)
import Data.Time.Clock.System (getSystemTime)
import Data.Word (Word16, Word32, Word8)
import qualified Network.HTTP.Client as H1
import qualified Network.HTTP.Types as N
import Network.Socket (Family (..), PortNumber, SockAddr (..), Socket, SocketOption (ReuseAddr), SocketType (..), bind, close, defaultProtocol, listen, maxListenQueue, setSocketOption, socket, socketPort, tupleToHostAddress, tupleToHostAddress6)
import Network.Wai (Application, rawPathInfo, requestHeaders, requestMethod, responseLBS, strictRequestBody)
import Network.Wai.Handler.Warp (defaultSettings, runSettingsSocket, testWithApplication)
import SMPAgentClient (agentCfg, initAgentServers, testDB, testSMPServer)
import SMPClient (AServerConfig (..), cfgMS, serverBracket, testKeyHash, testPort, testPrometheusMetricsFile)
import ServerTests (controlPortCommands)
import Simplex.Messaging.Agent (AgentClient, createConnection)
import Simplex.Messaging.Agent.Protocol (ConnReqUriData (..), ConnShortLink (..), ConnectionLink (..), ConnectionMode (..), ConnectionRequestUri (..), ContactConnType (..), CreatedConnLink (..), LinkKey (..), SConnectionMode (..), SMPQueueAddress (..), SMPQueueUri (..), ShortLinkScheme (..), UserConnLinkData (..), UserContactData (..), UserLinkData (..), supportedSMPAgentVRange)
import Simplex.Messaging.Agent.RetryInterval (RetryInterval (..))
import Simplex.Messaging.Client (data NRMInteractive)
import Simplex.Messaging.Compression (compressionLevel)
import qualified Simplex.Messaging.Crypto as C
import qualified Simplex.Messaging.Crypto.Ratchet as CR
import Simplex.Messaging.Crypto.ShortLink (contactShortLinkKdf, decryptLinkData, encodeSignLinkData, encryptLinkData, newOwnerAuth)
import Simplex.Messaging.Encoding
import qualified Simplex.Messaging.Encoding.Builder as BB
import Simplex.Messaging.Encoding.String
import Simplex.Messaging.Protocol (BlockingInfo (..), BlockingReason (..), BrokerMsg (..), EncDataBytes (..), EntityId (..), ErrorType (..), QueueMode (..), RecipientId, SMPServer, SParty (..), SenderId, SubscriptionMode (..), supportedSMPClientVRange, data NoCorrId, data NoEntity, data SMPServer)
import Simplex.Messaging.Protocol.Types (ClientNotice (..))
import Simplex.Messaging.Server (BlockQueueError (..), blockSenderQueue, runSMPServerEnv, unblockSenderQueue)
import Simplex.Messaging.Server.Env.STM (AStoreType (..), Client (Client, clientTHParams, sndQ), Env (server, serverActive, serverStats), Server (Server, subscribers), ServerConfig (..), StartOptions (..), ServerSubscribers (ServerSubscribers, queueSubscribers), lookupSubscribedClient, msgStore, newClient, newEnv, readWriteQueueStore, upsertSubscribedClient)
import Simplex.Messaging.Server.Information (PGPKey (..), ServerContactAddress (..))
import Simplex.Messaging.Server.MsgStore.STM (STMMsgStore)
import Simplex.Messaging.Server.MsgStore.Types
import Simplex.Messaging.Server.Names (RpcAuth (..))
import Simplex.Messaging.Server.QueueStore
import Simplex.Messaging.Server.QueueStore.STM (STMQueueStore (..), setStoreLog)
import Simplex.Messaging.Server.QueueStore.Types
import Simplex.Messaging.Server.Reports
import Simplex.Messaging.Server.Stats (ServerStats (fromTime, qBlockedDay), ServerStatsData (_fromTime, _qBlockedDay), getServerStatsData, setServerStats)
import Simplex.Messaging.Server.StoreLog (StoreLogRecord (..), closeStoreLog, openWriteStoreLog, storeLogFilePath)
import Simplex.Messaging.Server.Web (EmbeddedContent (..))
import Simplex.Messaging.Server.Web.Reports
import Simplex.Messaging.SystemTime
import Simplex.Messaging.Transport (TLS, transport)
import Simplex.Messaging.Util (bshow, safeDecodeUtf8, tshow)
import System.Exit (ExitCode (..))
import System.Timeout (timeout)
import Test.Hspec hiding (fit, it)
import UnliftIO.Async (concurrently, forConcurrently_, withAsync)
import UnliftIO.Exception (bracket, finally, throwIO)
import Util
import Web.Embedded (embeddedContent)
#if defined(dbServerPostgres)
import CoreTests.MsgStoreTests (testPostgresStoreCfg, testPostgresStoreConfig)
import Database.PostgreSQL.Simple (Only (..))
import qualified Database.PostgreSQL.Simple as DB
import Database.PostgreSQL.Simple.Types (Query (..))
import SMPClient (postgresStoreType, testServerDBConnstr, testStoreDBOpts)
import Simplex.Messaging.Agent.Store.Postgres.Common (withTransaction)
import qualified Simplex.Messaging.Agent.Store.Postgres.Migrations as Migrations
import Simplex.Messaging.Agent.Store.Postgres.Options (DBOpts (..))
import Simplex.Messaging.Agent.Store.Shared (Migration (..), MigrationsToRun (..), toDownMigration)
import Simplex.Messaging.Server.MsgStore.Postgres (PostgresMsgStore, PostgresMsgStoreCfg (..), PostgresQueue)
import Simplex.Messaging.Server.QueueStore.Postgres (PostgresQueueStore (dbStore), getAllQueueReports)
import Simplex.Messaging.Server.QueueStore.Postgres.Config (PostgresStoreCfg (..))
import Simplex.Messaging.Server.QueueStore.Postgres.Migrations (serverMigrations)
#endif

reportsTests :: Spec
reportsTests = do
  it "should encode and parse store log records" testRecordEncoding
  it "should encode and parse admin commands and responses" testAdminJSON
  it "should refuse one-time invitation links" testInvitationLinks
  it "should limit the length of encoded links" testLinkLength
  it "should read link content without checking signatures" testUnverifiedLinkData
  it "should restore reports from store log after restart" testStoreLogRestart
  it "should restore concurrent reports from store log" testConcurrentReports
  it "should not accept reports when store log fails" testStoreLogFailure
  it "should keep unsent reports in store log after restart" $ testUnsentReportsRestart withStoreLog
  it "should retry webhook calls until they are accepted" $ withMsgStore testSMTStoreConfig testWebhookRetries
  it "should retry webhook calls while the receiver is down" $ withMsgStore testSMTStoreConfig testWebhookReceiverDown
  it "should retry webhook calls that time out" $ withMsgStore testSMTStoreConfig testWebhookTimeout
  it "should send the profiles of the first links within the size of a webhook call" testWebhookBodySize
  it "should save the unsent mark of a report again before its webhook call" testUnsentMarkRetryLog
  it "should continue webhook calls after restart with store log" $ testWebhookRestart withStoreLog
  describe "memory store" $ do
    storeTests testSMTStoreConfig
    serverTests $ ASType SQSMemory SMSMemory
#if defined(dbServerPostgres)
  describe "postgres store" $ do
    storeTests testPostgresStoreConfig
    it "should export reports of deleted queues and keep them when queues are removed" testRemovedQueueReports
    it "should keep new reports and counts after the down migration" testDownMigration
    it "should mark reports saved before the migration as sent" testSentMarkMigration
    it "should add a report of the operator to reported queues without reports at the migration" testOldSchemaMigration
    it "should keep unsent reports in database after restart" $ testUnsentReportsRestart withPostgresStore
    it "should save the unsent mark of a report again in database before its webhook call" testUnsentMarkRetryDB
    it "should return the error of the saved link after the link is reviewed" testSavedLinkError
    it "should list a dropped report without links while it is locked" testKeptDroppedReport
    it "should export the number of the deleted newest reported queue" testLastReportedQueueExport
    it "should continue webhook calls after restart with database" $ testWebhookRestart withPostgresStore
    serverTests postgresStoreType
#endif
  where
    storeTests :: MsgStoreClass s => (HasTestEnv => MsgStoreConfig s) -> Spec
    storeTests c = do
      it "should move queues between report lists" $ withMsgStore c testReportLists
      it "should delete reports and remove queues from reports" $ withMsgStore c testDeleteReports
      it "should link one report to several queues" $ withMsgStore c testSharedReports
      it "should list reports without links newest first" $ withMsgStore c testUnlinkedReports
      it "should count a report made before the status change as not new" $ withMsgStore c testLinkAfterStatus
      it "should delete a report while it is linked to other queues" $ withMsgStore c testDeleteWhileLinked
      it "should return the oldest unsent report until it is sent or deleted" $ withMsgStore c testUnsentReports
      it "should send one webhook call per report with all its queues" $ withMsgStore c testWebhookCalls
      it "should accept reports while the queue is removed from reports" $ withMsgStore c testAddAndDeleteReports
      it "should drop the oldest report above the limit" $ withMsgStore c testReportLimit
      it "should drop old reports without comments first" $ withMsgStore c testDropWithoutComment
      it "should add queues to review and find them by link" $ withMsgStore c testAddedLinks
    serverTests msType = do
      it "should read link content" $ testLinkContent msType
      it "should find queues of short and full links" $ testReportedLinks msType
      it "should accept reports and process admin commands" $ testAdminCommands msType
      it "should link one report form to all its queues" $ testReportForms msType
      it "should return lists of links in pages" $ testListPages msType
      it "should unblock switched off queues and blocked queues with new reports" $ testUnblock msType
      it "should start a new block quota on the next day and keep it after a restart" $ testBlockQuota msType
      it "should keep the block quota of the day when statistics are logged" $ testBlockQuotaLogStats msType
      it "should return the blocks left today without a limit and when blocking is prohibited" $ testBlockQuotaSettings msType
      it "should block a queue when the sending queue of its subscriber is full" $ testBlockFullSendingQueue msType
      it "should add links to review" $ testAddLinks msType
      it "should limit wrong passwords per network" $ testLoginLimit msType
      it "should limit reports per address and network" $ testReportsPerMinute msType
      it "should serve report page" $ testReportPage msType
      it "should show the confirmation text of the settings after a report" $ testReportConfirmation msType
      it "should accept reports as set and as changed via control port" $ testAcceptReports msType
      it "should serve admin page and commands" $ testAdminPage msType
      it "should apply control port blocks to reports and keep reports of deleted queues" $ testControlPort msType
      it "should save the number of reported queues in each list as a metric" $ testReportMetric msType
      it "should send reports of the form and of the operator to the webhook" $ testReportWebhook msType
      it "should stop extra server threads before the server saves its stores" $ testExtraThreadsStop msType
      it "should stop the server when an extra server thread fails" $ testExtraThreadError msType
      it "should not start extra server threads in maintenance mode" $ testMaintenanceThreads msType

testAdminPassword :: Text
testAdminPassword = "test admin password"

testPageToken :: ByteString
testPageToken = "test-page_token-1"

testAddr :: SockAddr
testAddr = ipv4 (127, 0, 0, 1)

ipv4 :: (Word8, Word8, Word8, Word8) -> SockAddr
ipv4 = SockAddrInet 50000 . tupleToHostAddress

ipv6 :: (Word16, Word16, Word16, Word16, Word16, Word16, Word16, Word16) -> SockAddr
ipv6 a = SockAddrInet6 50000 0 (tupleToHostAddress6 a) 0

shortLink :: HasTestEnv => Int -> ConnShortLink 'CMContact
shortLink n = CSLContact SLSServer CCTContact testSMPServer $ LinkKey $ C.sha256Hash $ B.pack $ show n

testLink :: HasTestEnv => Int -> ContactLink
testLink = CLShort . shortLink

fullLink :: HasTestEnv => [SenderId] -> ContactLink
fullLink = serverFullLink testSMPServer

serverFullLink :: SMPServer -> [SenderId] -> ContactLink
serverFullLink smpServer sIds = CLFull $ CRContactUri (serverLinkData smpServer sIds) Nothing

linkWithData :: HasTestEnv => Text -> ContactLink
linkWithData clientData = CLFull $ CRContactUri (serverLinkData testSMPServer [EntityId "sender id"]) {crClientData = Just clientData} Nothing

serverLinkData :: SMPServer -> [SenderId] -> ConnReqUriData
serverLinkData smpServer sIds = connReqData {crSmpQueues = L.fromList $ map queueUri sIds}
  where
    queueUri sId = SMPQueueUri supportedSMPClientVRange (queueAddr {smpServer, senderId = sId, queueMode = Nothing} :: SMPQueueAddress)

otherServer :: SMPServer
otherServer = SMPServer ("example.org" :| []) "" $ C.KeyHash "other server"

queueReport :: Maybe BlockingReason -> Text -> Int64 -> QueueReport
queueReport reason comment t = QueueReport {reason, comment, reportedAt = RoundedSystemTime t, fromAdmin = False}

adminReport :: Maybe BlockingReason -> Int64 -> QueueReport
adminReport reason t = QueueReport {reason, comment = "", reportedAt = RoundedSystemTime t, fromAdmin = True}

withoutNotice :: BlockingReason -> BlockingInfo
withoutNotice reason = BlockingInfo {reason, notice = Nothing}

withWeekNotice :: BlockingReason -> BlockingInfo
withWeekNotice reason = BlockingInfo {reason, notice = Just ClientNotice {ttl = Just 604800}}

seconds :: Int64 -> SystemSeconds
seconds = RoundedSystemTime

reportComments :: [(QueueReportId, QueueReport)] -> [Text]
reportComments = map (\(_, QueueReport {comment}) -> comment)

storeResult :: Show e => IO (Either e a) -> IO a
storeResult = (>>= either (error . show) pure)

reportedQueue :: forall s. MsgStoreClass s => s -> ReportedQueueId -> IO (Maybe ReportedQueue)
reportedQueue st = storeResult . getReportedQueue @(StoreQueue s) (queueStore st)

recipientReportedQueue :: forall s. MsgStoreClass s => s -> RecipientId -> IO (Maybe ReportedQueue)
recipientReportedQueue st = storeResult . getRecipientReportedQueue @(StoreQueue s) (queueStore st)

linkReportedQueueId :: forall s. MsgStoreClass s => s -> ContactLink -> IO (Maybe ReportedQueueId)
linkReportedQueueId st l = fmap (\ReportedQueue {reportedQueueId} -> reportedQueueId) <$> storeResult (getLinkReportedQueue @(StoreQueue s) (queueStore st) l)

reportedQueueIdOf :: MsgStoreClass s => s -> RecipientId -> IO ReportedQueueId
reportedQueueIdOf st rId =
  recipientReportedQueue st rId >>= \case
    Just ReportedQueue {reportedQueueId} -> pure reportedQueueId
    Nothing -> error $ "no reported queue for " <> show rId

queueReports :: forall s. MsgStoreClass s => s -> ReportedQueueId -> IO [(QueueReportId, QueueReport)]
queueReports st = storeResult . getQueueReports @(StoreQueue s) (queueStore st)

unlinkedReports :: forall s. MsgStoreClass s => s -> Maybe QueueReportId -> IO [(QueueReportId, QueueReport)]
unlinkedReports st before_ = storeResult $ getUnlinkedReports @(StoreQueue s) (queueStore st) before_ 100

reportReasonOf :: forall s. MsgStoreClass s => s -> ReportedQueueId -> IO (Maybe BlockingReason)
reportReasonOf st = storeResult . getReportReason @(StoreQueue s) (queueStore st)

reportQueues :: forall s. MsgStoreClass s => s -> QueueReportId -> IO (Maybe (QueueReport, [ReportedQueueId]))
reportQueues st reportId = fmap (fmap (map (\ReportedQueue {reportedQueueId} -> reportedQueueId))) <$> storeResult (getReport @(StoreQueue s) (queueStore st) reportId)

addReport :: MsgStoreClass s => s -> StoreQueue s -> ContactLink -> QueueReport -> IO QueueReportId
addReport st q l = storeResult . addQueueReport (queueStore st) q l . Left

addUnsentReport :: MsgStoreClass s => s -> StoreQueue s -> ContactLink -> QueueReport -> IO QueueReportId
addUnsentReport st q l r = addReport st q l r >>= \rId -> rId <$ markSent st rId False

unsentReport :: forall s. MsgStoreClass s => s -> IO (Maybe QueueReportId)
unsentReport st = storeResult $ getUnsentReport @(StoreQueue s) (queueStore st)

markSent :: forall s. MsgStoreClass s => s -> QueueReportId -> Bool -> IO ()
markSent st rId = storeResult . setReportSent @(StoreQueue s) (queueStore st) rId

addReport_ :: MsgStoreClass s => s -> StoreQueue s -> ContactLink -> QueueReport -> IO ()
addReport_ st q l = void . addReport st q l

linkReport :: MsgStoreClass s => s -> StoreQueue s -> ContactLink -> QueueReportId -> IO ()
linkReport st q l reportId = storeResult (addQueueReport (queueStore st) q l $ Right reportId) `shouldReturn` reportId

addOperatorReport :: MsgStoreClass s => s -> StoreQueue s -> ContactLink -> Maybe BlockingReason -> ReportStatus -> Int64 -> IO QueueReportId
addOperatorReport st q l reason status t = storeResult $ addAdminReport (queueStore st) q l (Left $ adminReport reason t) status (seconds t)

addLink :: ContactLink -> Maybe BlockingReason -> Text -> SessionCommand
addLink l = ACAddLinks (l :| [])

blockLink :: ContactLink -> BlockingInfo -> Text -> SessionCommand
blockLink l = ACBlock (l :| [])

linkError :: ContactLink -> AdminError -> AdminResponse
linkError l e = ARLinkErrors [(l, e)]

linksAdded :: AdminResponse
linksAdded = ARLinkErrors []

newestReportId :: MsgStoreClass s => s -> ConnShortLink 'CMContact -> IO QueueReportId
newestReportId st l = do
  rqId <- reportedQueueIdOf st =<< queueIdOf st l
  queueReports st rqId >>= \case
    (rId, _) : _ -> pure rId
    [] -> error "no reports"

reportCounts :: MsgStoreClass s => s -> ReportedQueueId -> IO (Maybe (ReportList, Int, Int))
reportCounts st rqId = fmap (\rq@ReportedQueue {reportCount, newReportCount} -> (reportList rq, reportCount, newReportCount)) <$> reportedQueue st rqId

reportLists :: forall s. MsgStoreClass s => s -> IO [(ReportList, [ReportedQueueId])]
reportLists st = do
  lists <- forM [minBound .. maxBound] $ \l -> (l,) . map (\ReportedQueue {reportedQueueId} -> reportedQueueId) <$> storeResult (getReportedQueues @(StoreQueue s) (queueStore st) l Nothing 100)
  counts <- storeResult $ getReportCounts @(StoreQueue s) (queueStore st)
  unlinked <- unlinkedReports st Nothing
  let listLength l = maybe 0 length $ lookup l lists
  counts `shouldBe` ReportCounts {countNew = listLength RLNew, countReview = listLength RLReview, countReported = listLength RLReported, countBlocked = listLength RLBlocked, countProcessed = listLength RLProcessed, countUnlinked = length unlinked}
  pure $ filter (not . null . snd) lists

setStatus :: forall s. MsgStoreClass s => s -> ReportedQueueId -> ReportStatus -> Int64 -> IO ()
setStatus st rqId status t = storeResult $ setReportStatus @(StoreQueue s) (queueStore st) rqId status (seconds t)

newQueue :: (HasTestEnv, MsgStoreClass s) => s -> TVar ChaChaDRG -> Int -> IO (StoreQueue s, QueueRec)
newQueue st g n = do
  (rId, qr) <- testNewQueueRecData g QMContact $ Just (shortLinkId $ shortLink n, (EncDataBytes "fixed data", EncDataBytes "user data"))
  (,qr) <$> storeResult (addQueue st rId qr)

testRecordEncoding :: HasTestEnv => IO ()
testRecordEncoding = do
  g <- C.newRandom
  (rId, qr@QueueRec {senderId}) <- testNewQueueRecData g QMContact Nothing
  let l = testLink 1
      rq = newReportedQueue 5 rId qr l RSNew $ seconds 1000
      records =
        [ SetReportedQueue rq,
          SetReportedQueue rq {queueRecipientId = Nothing, queueLinkId = Just $ shortLinkId $ shortLink 1, reportStatus = RSBlocked BRSpam, reportCount = 250, newReportCount = 7},
          SetReportedQueue rq {link = fullLink [senderId, rId]},
          AddReport 5 1 $ queueReport (Just BRSpam) "spam" 1000,
          AddReport 5 2 $ queueReport (Just BRContent) "" 1001,
          AddReport 5 3 $ queueReport Nothing "quote \" newline \n unicode \1076 spaces  " 1002,
          CreateReport 4 True $ queueReport Nothing "quote \" newline \n unicode \1076 spaces  " 1003,
          CreateReport 5 True $ adminReport (Just BRContent) 1003,
          CreateReport 6 True $ adminReport Nothing 1003,
          CreateReport 7 False $ queueReport (Just BRSpam) "unsent" 1003,
          CreateReport 8 False $ adminReport Nothing 1003,
          LinkReport 5 4,
          SetReportStatus 5 RSNew (seconds 1003) 0 1 1,
          SetReportStatus 5 RSReview (seconds 1004) 1 2 0,
          SetReportStatus 5 (RSBlocked BRSpam) (seconds 1005) 2 3 0,
          SetReportStatus 5 (RSBlocked BRContent) (seconds 1006) 3 4 0,
          SetReportStatus 5 RSDismissed (seconds 1007) 300 250 0,
          SetReportStatus 5 RSUnblocked (seconds 1008) 300 250 7,
          DeleteReport 5 3,
          DeleteReports 5,
          RemoveReport 4,
          RemoveFromReports 5,
          LastReportId 7,
          LastReportedQueueId 5,
          ReportSent 7,
          ReportUnsent 8
        ]
  forM_ records $ \r -> do
    let s = buildBytes $ strEncode r
    buildBytes . strEncode <$> (strDecode s :: Either String StoreLogRecord) `shouldBe` Right s
    s `shouldSatisfy` B.notElem '\n'
  strEncode (SetReportedQueue rq) `shouldBe` "RQUEUE 5 " <> strEncode rId <> " " <> strEncode senderId <> "  " <> strEncode l <> " new 1000 0 0 0"
  strEncode (SetReportStatus 5 (RSBlocked BRContent) (seconds 1006) 3 4 2) `shouldBe` "RSTATUS 5 blocked=content 1006 3 4 2"
  strEncode (AddReport 5 7 $ queueReport Nothing "a \"b\"" 1002) `shouldBe` "REPORT 5 7 other 1002 \"a \\\"b\\\"\""
  strEncode (CreateReport 7 True $ queueReport Nothing "a \"b\"" 1002) `shouldBe` "RNEW 7 other 1002 \"a \\\"b\\\"\""
  strEncode (CreateReport 8 True $ adminReport (Just BRSpam) 1003) `shouldBe` "RNEW 8 spam 1003 admin \"\""
  strEncode (CreateReport 9 False $ queueReport Nothing "" 1004) `shouldBe` "RNEW 9 unsent other 1004 \"\""
  strEncode (CreateReport 10 False $ adminReport (Just BRContent) 1005) `shouldBe` "RNEW 10 unsent content 1005 admin \"\""
  forM_
    [ ("RNEW 7 spam 1002 \"admin \"", 7, True, queueReport (Just BRSpam) "admin " 1002),
      ("RNEW 8 other 1003 admin \"\"", 8, True, adminReport Nothing 1003),
      ("RNEW 9 unsent other 1004 \"unsent \"", 9, False, queueReport Nothing "unsent " 1004),
      ("RNEW 10 unsent spam 1005 admin \"\"", 10, False, adminReport (Just BRSpam) 1005)
    ]
    $ \(s, reportId, sent, report) ->
      case strDecode s of
        Right (CreateReport reportId' sent' r) -> (reportId', sent', r) `shouldBe` (reportId, sent, report)
        r -> expectationFailure $ "unexpected record " <> either id (B.unpack . buildBytes . strEncode) r
  strEncode (ReportSent 9) `shouldBe` "RSENT 9"
  strEncode (ReportUnsent 9) `shouldBe` "RUNSENT 9"
  strEncode (LinkReport 5 7) `shouldBe` "RLINK 5 7"
  strEncode (RemoveReport 7) `shouldBe` "RDROP 7"
  strEncode (RemoveFromReports 5) `shouldBe` "RUNLINK 5"
  strEncode (LastReportId 7) `shouldBe` "RLAST 7"
  strEncode (LastReportedQueueId 5) `shouldBe` "RQLAST 5"
  strEncode (DeleteReport 5 7) `shouldBe` "RREMOVE 5 7"
  strEncode (DeleteReports 5) `shouldBe` "RDELETE 5"

testAdminJSON :: HasTestEnv => IO ()
testAdminJSON = do
  g <- C.newRandom
  (rId, qr) <- testNewQueueRecData g QMContact Nothing
  let l = testLink 1
      l' = fullLink [rId]
      linkStr = safeDecodeUtf8 . buildBytes $ strEncode l
      linkStr' = safeDecodeUtf8 . buildBytes $ strEncode l'
      rIdStr = safeDecodeUtf8 . buildBytes $ strEncode rId
      tagged t = J.object ["type" .= (t :: Text)]
      command :: J.ToJSON a => Text -> a -> J.Value
      command t d = J.object ["type" .= t, "data" .= d]
      rq = (newReportedQueue 5 rId qr l (RSBlocked BRSpam) $ seconds 1000) {reportCount = 2, newReportCount = 1}
      content = LinkContent {displayName = "alice", fullName = "", shortDescr = Just "short", description = Nothing, image = Just $ LIPicture "data:", message = Nothing}
      state = LinkState {queueId = rId, queueMode = Just QMContact, queueStatus = EntityBlocked (withoutNotice BRContent), content = Just $ Right content}
      adminLink = AdminLink {link = l, linkState = Just state, reported = Just rq, reportReason = Just BRContent}
      sessionCommands =
        [ (ACGetList RLReported Nothing, command "getList" [J.toJSON ("reported" :: Text), J.Null]),
          (ACGetList RLReported $ Just (seconds 1000, 5), command "getList" [J.toJSON ("reported" :: Text), J.toJSON [1000 :: Int, 5]]),
          (ACGetReports 5, command "getReports" (5 :: Int)),
          (ACGetReport 7, command "getReport" (7 :: Int)),
          (ACGetUnlinkedReports Nothing, command "getUnlinkedReports" J.Null),
          (ACGetUnlinkedReports $ Just 7, command "getUnlinkedReports" (7 :: Int)),
          (ACGetLinks [l], command "getLinks" [linkStr]),
          (ACAddLinks (l :| []) (Just BRSpam) "comment", command "addLinks" [J.toJSON [linkStr], J.toJSON ("spam" :: Text), J.toJSON ("comment" :: Text)]),
          (ACAddLinks (l :| [l']) Nothing "", command "addLinks" [J.toJSON [linkStr, linkStr'], J.Null, J.toJSON ("" :: Text)]),
          (ACReview 5, command "review" (5 :: Int)),
          (ACBlock (l :| []) (withoutNotice BRSpam) "", command "block" [J.toJSON [linkStr], J.object ["reason" .= ("spam" :: Text)], J.toJSON ("" :: Text)]),
          (ACBlock (l :| [l']) (withWeekNotice BRContent) "comment", command "block" [J.toJSON [linkStr, linkStr'], J.object ["reason" .= ("content" :: Text), "notice" .= J.object ["ttl" .= (604800 :: Int)]], J.toJSON ("comment" :: Text)]),
          (ACUnblock rId, command "unblock" rIdStr),
          (ACDismiss 5, command "dismiss" (5 :: Int)),
          (ACDeleteReport 7, command "deleteReport" (7 :: Int)),
          (ACRemoveFromReports 5, command "removeFromReports" (5 :: Int))
        ]
      adminCommands =
        [ (ACLogin "password", command "login" ("password" :: Text)),
          (ACLogout, tagged "logout")
        ]
  forM_ (adminCommands <> map (\(cmd, json) -> (ACSession cmd, command "session" json)) sessionCommands) $ \(cmd, json) -> do
    J.toJSON cmd `shouldBe` json
    J.eitherDecode (J.encode cmd) `shouldBe` Right cmd
  forM_ sessionCommands $ \(_, json) -> (J.eitherDecode (J.encode json) :: Either String AdminCommand) `shouldSatisfy` isLeft
  J.toJSON adminLink
    `shouldBe` J.object
      [ "link" .= linkStr,
        "linkState"
          .= J.object
            [ "queueId" .= rIdStr,
              "queueMode" .= ("contact" :: Text),
              "queueStatus" .= command "blocked" (J.object ["reason" .= ("content" :: Text)]),
              "content" .= J.object ["Right" .= J.object ["displayName" .= ("alice" :: Text), "fullName" .= ("" :: Text), "shortDescr" .= ("short" :: Text), "image" .= command "picture" ("data:" :: Text)]]
            ],
        "reported"
          .= J.object
            [ "reportedQueueId" .= (5 :: Int),
              "queueRecipientId" .= rIdStr,
              "queueSenderId" .= (\QueueRec {senderId} -> safeDecodeUtf8 . buildBytes $ strEncode senderId) qr,
              "link" .= linkStr,
              "reportStatus" .= command "blocked" ("spam" :: Text),
              "statusAt" .= (1000 :: Int),
              "statusReportId" .= (0 :: Int),
              "reportCount" .= (2 :: Int),
              "newReportCount" .= (1 :: Int)
            ],
        "reportReason" .= ("content" :: Text)
      ]
  J.toJSON (adminReport (Just BRSpam) 1000) `shouldBe` J.object ["reason" .= ("spam" :: Text), "comment" .= ("" :: Text), "reportedAt" .= (1000 :: Int), "fromAdmin" .= True]
  J.toJSON (queueReport Nothing "comment" 999) `shouldBe` J.object ["comment" .= ("comment" :: Text), "reportedAt" .= (999 :: Int), "fromAdmin" .= False]
  J.toJSON (ARLinks noReportCounts {countNew = 1, countReview = 2} [] (Just 3)) `shouldBe` command "links" (J.toJSON [J.object ["new" .= (1 :: Int), "review" .= (2 :: Int), "reported" .= (0 :: Int), "blocked" .= (0 :: Int), "processed" .= (0 :: Int), "unlinked" .= (0 :: Int)], J.toJSON ([] :: [Int]), J.toJSON (3 :: Int)])
  J.toJSON (ARLinks noReportCounts [] Nothing) `shouldBe` command "links" (J.toJSON [J.object ["new" .= (0 :: Int), "review" .= (0 :: Int), "reported" .= (0 :: Int), "blocked" .= (0 :: Int), "processed" .= (0 :: Int), "unlinked" .= (0 :: Int)], J.toJSON ([] :: [Int]), J.Null])
  J.toJSON (ARReport (8, adminReport (Just BRSpam) 1000) [] Nothing) `shouldBe` command "report" (J.toJSON [J.toJSON [J.toJSON (8 :: Int), J.toJSON (adminReport (Just BRSpam) 1000)], J.toJSON ([] :: [Int]), J.Null])
  J.toJSON (ARUnlinkedReports noReportCounts {countUnlinked = 1} [(8, adminReport (Just BRSpam) 1000)] (Just 3))
    `shouldBe` command "unlinkedReports" (J.toJSON [J.object ["new" .= (0 :: Int), "review" .= (0 :: Int), "reported" .= (0 :: Int), "blocked" .= (0 :: Int), "processed" .= (0 :: Int), "unlinked" .= (1 :: Int)], J.toJSON [J.toJSON [J.toJSON (8 :: Int), J.toJSON (adminReport (Just BRSpam) 1000)]], J.toJSON (3 :: Int)])
  J.toJSON (ARLinkErrors [(l, AEList RLBlocked), (l', AEQuota 3)]) `shouldBe` command "linkErrors" [J.toJSON [J.toJSON linkStr, command "list" ("blocked" :: Text)], J.toJSON [J.toJSON linkStr', command "quota" (3 :: Int)]]
  J.toJSON (ARLinkErrors []) `shouldBe` command "linkErrors" ([] :: [Int])
  J.toJSON (ARError $ AEComment 1000) `shouldBe` command "error" (command "comment" (1000 :: Int))
  forM_
    [ ARLoggedIn $ SessionToken "token",
      ARLinks noReportCounts {countNew = 1, countProcessed = 2} [adminLink, AdminLink {link = l', linkState = Just state {queueMode = Nothing, queueStatus = EntityActive, content = Nothing}, reported = Nothing, reportReason = Nothing}, AdminLink {link = l', linkState = Nothing, reported = Nothing, reportReason = Nothing}] (Just 0),
      ARLinks noReportCounts [] Nothing,
      ARReports adminLink [(8, adminReport (Just BRContent) 1001), (7, queueReport (Just BRSpam) "comment" 1000), (6, queueReport Nothing "" 999)] (Just 20),
      ARReports adminLink [] Nothing,
      ARReport (7, queueReport (Just BRSpam) "comment" 1000) [adminLink] (Just 3),
      ARReport (8, adminReport Nothing 1001) [] Nothing,
      ARUnlinkedReports noReportCounts {countUnlinked = 2} [(8, adminReport Nothing 1001), (7, queueReport (Just BRSpam) "comment" 1000)] (Just 3),
      ARUnlinkedReports noReportCounts [] Nothing,
      ARLinkErrors [(l, AENotFound), (l', AEStore AUTH)],
      ARLinkErrors [],
      AROk,
      ARError AELogin,
      ARError AELoginLimit,
      ARError AESession,
      ARError AENotFound,
      ARError $ AEList RLBlocked,
      ARError $ AEQuota 3,
      ARError $ AEComment 1000,
      ARError $ AEStore AUTH
    ]
    $ \r -> J.eitherDecode (J.encode r) `shouldBe` Right r

testInvitationLinks :: HasTestEnv => IO ()
testInvitationLinks = do
  let invitation = CSLInvitation SLSServer testSMPServer (EntityId "link id") (LinkKey $ C.sha256Hash "link key")
  strDecode (buildBytes $ strEncode invitation) `shouldBe` Right invitation
  (strDecode (buildBytes $ strEncode invitation) :: Either String ContactLink) `shouldSatisfy` isLeft
  forM_ [testLink 1, fullLink [EntityId "sender id"]] $ \l -> strDecode (buildBytes $ strEncode l) `shouldBe` Right l

testLinkLength :: HasTestEnv => IO ()
testLinkLength =
  forM_ [("{\"groupLinkId\":\"1\"}", True), (T.replicate (maxLinkLength `div` 2) "{", False)] $ \(clientData, accepted) ->
    isServerLink testKeyHash (linkWithData clientData) `shouldBe` accepted

testReportLists :: forall s. (HasTestEnv, MsgStoreClass s) => s -> IO ()
testReportLists st = do
  g <- C.newRandom
  (q1, qr1) <- newQueue st g 1
  (q2, qr2) <- newQueue st g 2
  let qs = queueStore st
      rId1 = recipientId q1
      rId2 = recipientId q2
      l1 = testLink 1
      l2 = testLink 2
  reportLists st `shouldReturn` []
  addReport_ st q1 l1 $ queueReport (Just BRSpam) "first" 1000
  addReport_ st q1 l1 $ queueReport Nothing "second" 1001
  addReport_ st q2 l2 $ queueReport (Just BRContent) "" 1002
  rq1 <- reportedQueueIdOf st rId1
  rq2 <- reportedQueueIdOf st rId2
  rq2 `shouldSatisfy` (> rq1)
  reportLists st `shouldReturn` [(RLNew, [rq2, rq1])]
  let newList after_ n = map (\ReportedQueue {reportedQueueId} -> reportedQueueId) <$> storeResult (getReportedQueues @(StoreQueue s) qs RLNew after_ n)
  newList Nothing 1 `shouldReturn` [rq2]
  newList (Just (seconds 1002, rq2)) 1 `shouldReturn` [rq1]
  newList (Just (seconds 1000, rq1)) 1 `shouldReturn` []
  newList (Just (seconds 1000, rq2)) 2 `shouldReturn` [rq1]
  let reported1 = (newReportedQueue rq1 rId1 qr1 l1 RSNew $ seconds 1000) {reportCount = 2, newReportCount = 2}
  reportedQueue st rq1 `shouldReturn` Just reported1
  recipientReportedQueue st rId1 `shouldReturn` Just reported1
  reportComments <$> queueReports st rq1 `shouldReturn` ["second", "first"]
  [(secondId, _), _] <- queueReports st rq1
  [(q2ReportId, _)] <- queueReports st rq2
  reportReasonOf st rq1 `shouldReturn` Just BRSpam
  reportReasonOf st rq2 `shouldReturn` Just BRContent
  setStatus st rq1 RSReview 1010
  setStatus st rq2 (RSBlocked BRContent) 1011
  reportLists st `shouldReturn` [(RLReview, [rq1]), (RLBlocked, [rq2])]
  setStatus st rq1 RSDismissed 1020
  setStatus st rq2 RSUnblocked 1021
  reportLists st `shouldReturn` [(RLProcessed, [rq2, rq1])]
  addReport_ st q1 l1 $ queueReport (Just BRSpam) "again" 1030
  reportedQueue st rq1 `shouldReturn` Just reported1 {reportStatus = RSDismissed, statusAt = seconds 1020, statusReportId = q2ReportId, reportCount = 3, newReportCount = 1}
  reportLists st `shouldReturn` [(RLReported, [rq1]), (RLProcessed, [rq2])]
  setStatus st rq1 RSDismissed 1040
  (againId, _) : _ <- queueReports st rq1
  reportedQueue st rq1 `shouldReturn` Just reported1 {reportStatus = RSDismissed, statusAt = seconds 1040, statusReportId = againId, reportCount = 3, newReportCount = 0}
  reportLists st `shouldReturn` [(RLProcessed, [rq1, rq2])]
  void $ storeResult $ deleteQueue st q2
  let reported2 = (newReportedQueue rq2 rId2 qr2 l2 RSUnblocked $ seconds 1021) {queueRecipientId = Nothing, statusReportId = q2ReportId, reportCount = 1}
  fmap (\rq -> rq {queueRecipientId = Nothing}) <$> reportedQueue st rq2 `shouldReturn` Just reported2
  reportComments <$> queueReports st rq2 `shouldReturn` [""]
  storeResult $ removeFromReports @(StoreQueue s) qs rq1
  reportedQueue st rq1 `shouldReturn` Nothing
  recipientReportedQueue st rId1 `shouldReturn` Nothing
  queueReports st rq1 `shouldReturn` []
  reportQueues st secondId `shouldReturn` Just (queueReport Nothing "second" 1001, [])
  setReportStatus @(StoreQueue s) qs rq1 RSReview (seconds 1050) `shouldReturn` Left AUTH
  reportLists st `shouldReturn` [(RLProcessed, [rq2])]
  addReport_ st q1 l1 $ queueReport Nothing "after deletion" 1060
  rq1' <- reportedQueueIdOf st rId1
  rq1' `shouldSatisfy` (> rq2)
  reportLists st `shouldReturn` [(RLNew, [rq1']), (RLProcessed, [rq2])]
  reportReasonOf st rq1' `shouldReturn` Nothing
  reportReasonOf st rq1 `shouldReturn` Nothing
  (q3, _) <- newQueue st g 3
  (sameQueue, _) <- storeResult $ getQueueRec st SRecipient $ recipientId q3
  void $ storeResult $ deleteQueue st sameQueue
  addQueueReport qs q3 (testLink 3) (Left $ queueReport Nothing "deleted queue" 1070) `shouldReturn` Left AUTH
  addAdminReport qs q3 (testLink 3) (Left $ adminReport Nothing 1070) RSReview (seconds 1070) `shouldReturn` Left AUTH
  addAdminReport qs q3 (testLink 3) (Left $ adminReport (Just BRSpam) 1070) (RSBlocked BRSpam) (seconds 1070) `shouldReturn` Left AUTH
  recipientReportedQueue st (recipientId q3) `shouldReturn` Nothing
  (q4, qr4) <- newQueue st g 4
  let info = withoutNotice BRSpam
      rId4 = recipientId q4
  storeResult $ blockQueue qs q4 info
  addQueueReport qs q4 (testLink 4) (Left $ queueReport Nothing "blocked queue" 1080) `shouldReturn` Left (BLOCKED info)
  addAdminReport qs q4 (testLink 4) (Left $ adminReport Nothing 1080) RSReview (seconds 1080) `shouldReturn` Left (BLOCKED info)
  recipientReportedQueue st rId4 `shouldReturn` Nothing
  void $ addOperatorReport st q4 (testLink 4) (Just BRSpam) (RSBlocked BRSpam) 1090
  rq4 <- reportedQueueIdOf st rId4
  [(rq4ReportId, rq4Report)] <- queueReports st rq4
  rq4Report `shouldBe` adminReport (Just BRSpam) 1090
  reportedQueue st rq4 `shouldReturn` Just (newReportedQueue rq4 rId4 qr4 (testLink 4) (RSBlocked BRSpam) $ seconds 1090) {statusReportId = rq4ReportId, reportCount = 1}
  reportReasonOf st rq4 `shouldReturn` Just BRSpam
  reportLists st `shouldReturn` [(RLNew, [rq1']), (RLBlocked, [rq4]), (RLProcessed, [rq2])]

testDeleteReports :: forall s. (HasTestEnv, MsgStoreClass s) => s -> IO ()
testDeleteReports st = do
  g <- C.newRandom
  (q, _) <- newQueue st g 1
  let qs = queueStore st
      rId = recipientId q
      report comment t = addReport_ st q (testLink 1) $ queueReport Nothing comment t
      deleteReport = deleteQueueReport @(StoreQueue s) qs
      removeFrom = removeFromReports @(StoreQueue s) qs
      reportIdOf rqId comment = do
        rs <- queueReports st rqId
        case [reportId | (reportId, r) <- rs, reportComments [(reportId, r)] == [comment]] of
          [reportId] -> pure reportId
          _ -> error $ "no report " <> show comment
  report "first" 1000
  report "second" 1001
  rq <- reportedQueueIdOf st rId
  first' <- reportIdOf rq "first"
  second' <- reportIdOf rq "second"
  deleteReport (second' + 1) `shouldReturn` Left AUTH
  deleteReport first' `shouldReturn` Right ()
  deleteReport first' `shouldReturn` Left AUTH
  reportQueues st first' `shouldReturn` Nothing
  reportCounts st rq `shouldReturn` Just (RLNew, 1, 1)
  reportComments <$> queueReports st rq `shouldReturn` ["second"]
  deleteReport second' `shouldReturn` Right ()
  reportedQueue st rq `shouldReturn` Nothing
  recipientReportedQueue st rId `shouldReturn` Nothing
  deleteReport second' `shouldReturn` Left AUTH
  removeFrom rq `shouldReturn` Left AUTH

  forM_ [RSReview, RSDismissed, RSBlocked BRSpam] $ \status -> do
    report "only" 1002
    rqId <- reportedQueueIdOf st rId
    setStatus st rqId status 1003
    reportIdOf rqId "only" >>= deleteReport >>= (`shouldBe` Right ())
    reportedQueue st rqId `shouldReturn` Nothing
    recipientReportedQueue st rId `shouldReturn` Nothing
    report "after deletion" 1004
    rqId' <- reportedQueueIdOf st rId
    rqId' `shouldSatisfy` (> rqId)
    reportCounts st rqId' `shouldReturn` Just (RLNew, 1, 1)
    kept <- reportIdOf rqId' "after deletion"
    setStatus st rqId' status 1005
    removeFrom rqId' `shouldReturn` Right ()
    reportedQueue st rqId' `shouldReturn` Nothing
    recipientReportedQueue st rId `shouldReturn` Nothing
    reportQueues st kept `shouldReturn` Just (queueReport Nothing "after deletion" 1004, [])
    deleteReport kept `shouldReturn` Right ()

  report "before review" 1010
  rq' <- reportedQueueIdOf st rId
  setStatus st rq' RSDismissed 1020
  report "after review" 1030
  reportCounts st rq' `shouldReturn` Just (RLReported, 2, 1)
  reportIdOf rq' "before review" >>= deleteReport >>= (`shouldBe` Right ())
  reportCounts st rq' `shouldReturn` Just (RLReported, 1, 1)
  reportIdOf rq' "after review" >>= deleteReport >>= (`shouldBe` Right ())
  reportedQueue st rq' `shouldReturn` Nothing

  report "before status in the same second" 1035
  rq'' <- reportedQueueIdOf st rId
  setStatus st rq'' RSDismissed 1035
  report "after status in the same second" 1035
  reportCounts st rq'' `shouldReturn` Just (RLReported, 2, 1)
  reportIdOf rq'' "after status in the same second" >>= deleteReport >>= (`shouldBe` Right ())
  reportCounts st rq'' `shouldReturn` Just (RLProcessed, 1, 0)
  report "new in the same second" 1035
  reportIdOf rq'' "before status in the same second" >>= deleteReport >>= (`shouldBe` Right ())
  reportCounts st rq'' `shouldReturn` Just (RLReported, 1, 1)

  report "before block" 1040
  setStatus st rq'' (RSBlocked BRSpam) 1050
  void $ storeResult $ deleteQueue st q
  reportCounts st rq'' `shouldReturn` Just (RLBlocked, 2, 0)
  reportIdOf rq'' "before block" >>= deleteReport >>= (`shouldBe` Right ())
  reportCounts st rq'' `shouldReturn` Just (RLBlocked, 1, 0)
  reportIdOf rq'' "new in the same second" >>= deleteReport >>= (`shouldBe` Right ())
  reportedQueue st rq'' `shouldReturn` Nothing
  removeFrom rq'' `shouldReturn` Left AUTH

testSharedReports :: forall s. (HasTestEnv, MsgStoreClass s) => s -> IO ()
testSharedReports st = do
  g <- C.newRandom
  (q1, _) <- newQueue st g 1
  (q2, _) <- newQueue st g 2
  (q3, _) <- newQueue st g 3
  let qs = queueStore st
      shared = queueReport (Just BRSpam) "shared" 1000
      operatorReport = adminReport (Just BRContent) 1020
  reportId <- addReport st q1 (testLink 1) shared
  linkReport st q2 (testLink 2) reportId
  linkReport st q3 (testLink 3) reportId
  linkReport st q3 (testLink 3) reportId
  rq1 <- reportedQueueIdOf st $ recipientId q1
  rq2 <- reportedQueueIdOf st $ recipientId q2
  rq3 <- reportedQueueIdOf st $ recipientId q3
  reportQueues st reportId `shouldReturn` Just (shared, [rq1, rq2, rq3])
  forM_ [rq1, rq2, rq3] $ \rqId -> do
    queueReports st rqId `shouldReturn` [(reportId, shared)]
    reportCounts st rqId `shouldReturn` Just (RLNew, 1, 1)
  addQueueReport qs q1 (testLink 1) (Right $ reportId + 100) `shouldReturn` Left AUTH
  addAdminReport qs q1 (testLink 1) (Right $ reportId + 100) RSReview (seconds 1005) `shouldReturn` Left AUTH
  reportCounts st rq1 `shouldReturn` Just (RLNew, 1, 1)
  setStatus st rq1 RSDismissed 1010
  operatorId <- addOperatorReport st q2 (testLink 2) (Just BRContent) RSReview 1020
  storeResult (addAdminReport qs q1 (testLink 1) (Right operatorId) RSReview $ seconds 1021) `shouldReturn` operatorId
  map fst <$> queueReports st rq1 `shouldReturn` [operatorId, reportId]
  forM_ [rq1, rq2] $ \rqId -> do
    reportCounts st rqId `shouldReturn` Just (RLReview, 2, 0)
    fmap (\ReportedQueue {statusReportId} -> statusReportId) <$> reportedQueue st rqId `shouldReturn` Just operatorId
    reportReasonOf st rqId `shouldReturn` Just BRContent
  reportQueues st operatorId `shouldReturn` Just (operatorReport, [rq1, rq2])
  storeResult $ deleteQueueReport @(StoreQueue s) qs reportId
  reportQueues st reportId `shouldReturn` Nothing
  reportedQueue st rq3 `shouldReturn` Nothing
  recipientReportedQueue st (recipientId q3) `shouldReturn` Nothing
  forM_ [rq1, rq2] $ \rqId -> do
    queueReports st rqId `shouldReturn` [(operatorId, operatorReport)]
    reportCounts st rqId `shouldReturn` Just (RLReview, 1, 0)
  storeResult $ removeFromReports @(StoreQueue s) qs rq2
  reportedQueue st rq2 `shouldReturn` Nothing
  reportQueues st operatorId `shouldReturn` Just (operatorReport, [rq1])
  unlinkedReports st Nothing `shouldReturn` []
  storeResult $ removeFromReports @(StoreQueue s) qs rq1
  reportQueues st operatorId `shouldReturn` Just (operatorReport, [])
  unlinkedReports st Nothing `shouldReturn` [(operatorId, operatorReport)]
  unlinkedReports st (Just operatorId) `shouldReturn` []
  countUnlinked <$> storeResult (getReportCounts @(StoreQueue s) qs) `shouldReturn` 1
  storeResult $ deleteQueueReport @(StoreQueue s) qs operatorId
  reportQueues st operatorId `shouldReturn` Nothing
  unlinkedReports st Nothing `shouldReturn` []
  countUnlinked <$> storeResult (getReportCounts @(StoreQueue s) qs) `shouldReturn` 0
  reportLists st `shouldReturn` []

testUnlinkedReports :: forall s. (HasTestEnv, MsgStoreClass s) => s -> IO ()
testUnlinkedReports st = do
  g <- C.newRandom
  qrs <- forM [1 .. 4] $ newQueue st g
  let qs = queueStore st
      report n = queueReport (Just BRSpam) (tshow n) (1000 + fromIntegral n)
  reportIds <- forM (zip [1 ..] qrs) $ \(n, (q, _)) -> addReport st q (testLink n) $ report n
  forM_ (take 3 qrs) $ \(q, _) -> storeResult . removeFromReports @(StoreQueue s) qs =<< reportedQueueIdOf st (recipientId q)
  let unlinked = reverse $ zip (take 3 reportIds) $ map report [1 .. 3 :: Int]
  unlinkedReports st Nothing `shouldReturn` unlinked
  unlinkedReports st (Just $ reportIds !! 1) `shouldReturn` take 1 (drop 2 unlinked)
  storeResult (getUnlinkedReports @(StoreQueue s) qs Nothing 2) `shouldReturn` take 2 unlinked
  map fst <$> reportLists st `shouldReturn` [RLNew]
  forM_ (take 3 reportIds) $ storeResult . deleteQueueReport @(StoreQueue s) qs
  unlinkedReports st Nothing `shouldReturn` []
  countUnlinked <$> storeResult (getReportCounts @(StoreQueue s) qs) `shouldReturn` 0

testDeleteWhileLinked :: forall s. (HasTestEnv, MsgStoreClass s) => s -> IO ()
testDeleteWhileLinked st = do
  g <- C.newRandom
  (q1, _) <- newQueue st g 1
  (q2, _) <- newQueue st g 2
  (q3, _) <- newQueue st g 3
  let qs = queueStore st
  keptId <- addReport st q2 (testLink 2) $ queueReport Nothing "kept" 1000
  rq2 <- reportedQueueIdOf st $ recipientId q2
  forM_ [1 .. 50 :: Int] $ \i -> do
    reportId <- addReport st q1 (testLink 1) $ queueReport Nothing (tshow i) (1000 + fromIntegral i)
    (linked2, (linked3, deleted)) <-
      concurrently (addQueueReport qs q2 (testLink 2) $ Right reportId) $
        concurrently (addQueueReport qs q3 (testLink 3) $ Right reportId) (deleteQueueReport @(StoreQueue s) qs reportId)
    deleted `shouldBe` Right ()
    forM_ [linked2, linked3] (`shouldSatisfy` either (== AUTH) (== reportId))
    reportQueues st reportId `shouldReturn` Nothing
    recipientReportedQueue st (recipientId q1) `shouldReturn` Nothing
    recipientReportedQueue st (recipientId q3) `shouldReturn` Nothing
    map fst <$> queueReports st rq2 `shouldReturn` [keptId]
    reportCounts st rq2 `shouldReturn` Just (RLNew, 1, 1)

testLinkAfterStatus :: forall s. (HasTestEnv, MsgStoreClass s) => s -> IO ()
testLinkAfterStatus st = do
  g <- C.newRandom
  (q1, _) <- newQueue st g 1
  (q2, _) <- newQueue st g 2
  addReport_ st q2 (testLink 2) $ queueReport Nothing "before the form" 1000
  formId <- addReport st q1 (testLink 1) $ queueReport (Just BRSpam) "form" 1001
  rq2 <- reportedQueueIdOf st $ recipientId q2
  setStatus st rq2 RSDismissed 1002
  linkReport st q2 (testLink 2) formId
  reportCounts st rq2 `shouldReturn` Just (RLProcessed, 2, 0)
  fmap (\ReportedQueue {statusReportId} -> statusReportId) <$> reportedQueue st rq2 `shouldReturn` Just formId
  laterId <- addReport st q1 (testLink 1) $ queueReport Nothing "after the status" 1003
  linkReport st q2 (testLink 2) laterId
  reportCounts st rq2 `shouldReturn` Just (RLReported, 3, 1)
  storeResult $ deleteQueueReport @(StoreQueue s) (queueStore st) formId
  reportCounts st rq2 `shouldReturn` Just (RLReported, 2, 1)
  storeResult $ deleteQueueReport @(StoreQueue s) (queueStore st) laterId
  reportCounts st rq2 `shouldReturn` Just (RLProcessed, 1, 0)

testUnsentReports :: forall s. (HasTestEnv, MsgStoreClass s) => s -> IO ()
testUnsentReports st = do
  g <- C.newRandom
  (q1, _) <- newQueue st g 1
  (q2, _) <- newQueue st g 2
  (q3, _) <- newQueue st g 3
  let qs = queueStore st
  unsentReport st `shouldReturn` Nothing
  sentId <- addReport st q1 (testLink 1) $ queueReport Nothing "sent" 1000
  unsentReport st `shouldReturn` Nothing
  formId <- addReport st q1 (testLink 1) $ queueReport (Just BRSpam) "form" 1001
  unsentReport st `shouldReturn` Nothing
  linkReport st q2 (testLink 2) formId
  markSent st formId False
  operatorId <- addOperatorReport st q3 (testLink 3) Nothing RSReview 1002
  markSent st operatorId False
  deletedId <- addUnsentReport st q2 (testLink 2) $ queueReport Nothing "deleted" 1003
  laterId <- addUnsentReport st q1 (testLink 1) $ queueReport Nothing "later" 1004
  sentId `shouldSatisfy` (< formId)
  unsentReport st `shouldReturn` Just formId
  markSent st formId True
  unsentReport st `shouldReturn` Just operatorId
  markSent st operatorId True
  storeResult $ deleteQueueReport @(StoreQueue s) qs deletedId
  unsentReport st `shouldReturn` Just laterId
  markSent st laterId True
  unsentReport st `shouldReturn` Nothing
  rq1 <- reportedQueueIdOf st $ recipientId q1
  rq2 <- reportedQueueIdOf st $ recipientId q2
  reportQueues st formId `shouldReturn` Just (queueReport (Just BRSpam) "form" 1001, [rq1, rq2])
  map fst <$> queueReports st rq1 `shouldReturn` [laterId, formId, sentId]

data WebhookCall = WebhookCall
  { callMethod :: N.Method,
    callPath :: ByteString,
    callAuth :: Maybe ByteString,
    callContentType :: Maybe ByteString,
    callBody :: Maybe J.Value
  }
  deriving (Eq, Show)

withWebhookReceiver :: [N.Status] -> (ReportWebhookConfig -> TQueue WebhookCall -> IO a) -> IO a
withWebhookReceiver statuses test = do
  (app, calls) <- webhookReceiver statuses
  testWithApplication (pure app) $ \port -> test (testWebhookConfig port) calls

webhookReceiver :: [N.Status] -> IO (Application, TQueue WebhookCall)
webhookReceiver statuses = do
  calls <- newTQueueIO
  next <- newTVarIO statuses
  let app req respond = do
        callBody <- J.decode <$> strictRequestBody req
        let header name = lookup name $ requestHeaders req
        atomically $ writeTQueue calls WebhookCall {callMethod = requestMethod req, callPath = rawPathInfo req, callAuth = header "Authorization", callContentType = header "Content-Type", callBody}
        status <- atomically $ stateTVar next $ \case
          s : ss -> (s, ss)
          [] -> (N.ok200, [])
        respond $ responseLBS status [("Location", "/redirected")] ""
  pure (app, calls)

testWebhookConfig :: Int -> ReportWebhookConfig
testWebhookConfig port =
  ReportWebhookConfig
    { webhookUrl = "http://127.0.0.1:" <> show port <> "/hook",
      webhookAuth = Just $ AuthBasic "user" "password",
      retryInterval = RetryInterval {initialInterval = 100000, increaseAfter = 0, maxInterval = 200000},
      webhookTimeout = reportWebhookTimeout
    }

withReceiverSocket :: PortNumber -> (Socket -> IO a) -> IO a
withReceiverSocket port = bracket (socket AF_INET Stream defaultProtocol) close . bindLocal
  where
    bindLocal test s = do
      setSocketOption s ReuseAddr 1
      bind s $ SockAddrInet port $ tupleToHostAddress (127, 0, 0, 1)
      test s

withReceiver :: Socket -> Application -> IO a -> IO a
withReceiver s app test = do
  listen s maxListenQueue
  withAsync (runSettingsSocket defaultSettings s app) $ const test

withWebhookWorker :: MsgStoreClass s => s -> [N.Status] -> (TQueue WebhookCall -> IO a) -> IO a
withWebhookWorker st statuses test = withWebhookReceiver statuses $ \cfg calls -> do
  wh <- newReportWebhook cfg
  withAsync (runReportWebhook wh st) $ \_ -> test calls

nextCall :: TQueue WebhookCall -> IO WebhookCall
nextCall calls = timeout 5000000 (atomically $ readTQueue calls) >>= maybe (error "no webhook call") pure

noMoreCalls :: TQueue WebhookCall -> IO ()
noMoreCalls calls = do
  threadDelay 300000
  atomically (tryReadTQueue calls) `shouldReturn` Nothing

webhookCall :: J.Value -> WebhookCall
webhookCall body = WebhookCall {callMethod = "POST", callPath = "/hook", callAuth = Just "Basic dXNlcjpwYXNzd29yZA==", callContentType = Just "application/json", callBody = Just body}

reportJson :: QueueReportId -> Text -> Text -> Bool -> J.Value -> [J.Value] -> J.Value
reportJson rId reason comment fromAdmin reportedAt queues =
  J.object ["report" .= J.object ["id" .= rId, "queues" .= queues, "reason" .= reason, "comment" .= comment, "fromAdmin" .= fromAdmin, "reportedAt" .= reportedAt]]

linkJson :: ContactLink -> J.Value
linkJson l = J.object ["link" .= safeDecodeUtf8 (buildBytes $ strEncode l)]

linkContentJson :: ContactLink -> J.Value -> J.Value
linkContentJson l content = J.object ["link" .= safeDecodeUtf8 (buildBytes $ strEncode l), "content" .= content]

testWebhookCalls :: forall s. (HasTestEnv, MsgStoreClass s) => s -> IO ()
testWebhookCalls st = do
  g <- C.newRandom
  (q1, _) <- newQueue st g 1
  (q2, _) <- newQueue st g 2
  (q3, _) <- newQueue st g 3
  (q4, _) <- newQueue st g 4
  let qs = queueStore st
  addReport_ st q1 (testLink 1) $ queueReport Nothing "sent" 999
  formId <- addReport st q1 (testLink 1) $ queueReport (Just BRSpam) "form" 1000
  linkReport st q2 (testLink 2) formId
  markSent st formId False
  void $ storeResult $ deleteQueue st q2
  deletedId <- addUnsentReport st q3 (testLink 3) $ queueReport Nothing "deleted" 1001
  storeResult $ deleteQueueReport @(StoreQueue s) qs deletedId
  removedId <- addUnsentReport st q4 (testLink 4) $ queueReport (Just BRContent) "removed" 1002
  storeResult . removeFromReports @(StoreQueue s) qs =<< reportedQueueIdOf st (recipientId q4)
  operatorId <- addOperatorReport st q3 (testLink 3) Nothing RSReview 1003
  markSent st operatorId False
  withWebhookWorker st [] $ \calls -> do
    nextCall calls `shouldReturn` webhookCall (reportJson formId "spam" "form" False "1970-01-01T00:16:40Z" [linkJson $ testLink 1, linkJson $ testLink 2])
    nextCall calls `shouldReturn` webhookCall (reportJson removedId "content" "removed" False "1970-01-01T00:16:42Z" [])
    nextCall calls `shouldReturn` webhookCall (reportJson operatorId "other" "" True "1970-01-01T00:16:43Z" [linkJson $ testLink 3])
    noMoreCalls calls
  unsentReport st `shouldReturn` Nothing

testWebhookRetries :: HasTestEnv => STMMsgStore -> IO ()
testWebhookRetries st = do
  g <- C.newRandom
  (q, _) <- newQueue st g 1
  firstId <- addUnsentReport st q (testLink 1) $ queueReport Nothing "first" 1000
  secondId <- addUnsentReport st q (testLink 1) $ queueReport Nothing "second" 1001
  withWebhookWorker st [N.internalServerError500, N.notFound404, N.found302] $ \calls -> do
    replicateM_ 4 $ nextCall calls `shouldReturn` webhookCall (reportJson firstId "other" "first" False "1970-01-01T00:16:40Z" [linkJson $ testLink 1])
    nextCall calls `shouldReturn` webhookCall (reportJson secondId "other" "second" False "1970-01-01T00:16:41Z" [linkJson $ testLink 1])
    noMoreCalls calls
  unsentReport st `shouldReturn` Nothing

testWebhookReceiverDown :: HasTestEnv => STMMsgStore -> IO ()
testWebhookReceiverDown st = do
  g <- C.newRandom
  (q, _) <- newQueue st g 1
  reportId <- addUnsentReport st q (testLink 1) $ queueReport Nothing "receiver down" 1000
  (app, calls) <- webhookReceiver []
  withReceiverSocket 0 $ \s -> do
    port <- socketPort s
    wh <- newReportWebhook (testWebhookConfig $ fromIntegral port) {webhookAuth = Nothing}
    withAsync (runReportWebhook wh st) $ \_ -> do
      threadDelay 300000
      unsentReport st `shouldReturn` Just reportId
      withReceiver s app $ do
        nextCall calls `shouldReturn` (webhookCall $ reportJson reportId "other" "receiver down" False "1970-01-01T00:16:40Z" [linkJson $ testLink 1]) {callAuth = Nothing}
        noMoreCalls calls
  unsentReport st `shouldReturn` Nothing

testWebhookTimeout :: HasTestEnv => STMMsgStore -> IO ()
testWebhookTimeout st = do
  g <- C.newRandom
  (q, _) <- newQueue st g 1
  reportId <- addUnsentReport st q (testLink 1) $ queueReport Nothing "slow receiver" 1000
  (app, calls) <- webhookReceiver []
  slow <- newTVarIO True
  let slowApp req respond = app req $ \response -> do
        delayed <- atomically $ swapTVar slow False
        when delayed $ threadDelay 3000000
        respond response
      call = webhookCall $ reportJson reportId "other" "slow receiver" False "1970-01-01T00:16:40Z" [linkJson $ testLink 1]
  testWithApplication (pure slowApp) $ \port -> do
    let ReportWebhookConfig {webhookUrl, webhookAuth, retryInterval} = testWebhookConfig port
    wh <- newReportWebhook ReportWebhookConfig {webhookUrl, webhookAuth, retryInterval, webhookTimeout = 1000000}
    withAsync (runReportWebhook wh st) $ \_ -> do
      nextCall calls `shouldReturn` call
      nextCall calls `shouldReturn` call
      noMoreCalls calls
  unsentReport st `shouldReturn` Nothing

testWebhookBodySize :: HasTestEnv => IO ()
testWebhookBodySize = do
  let longText = T.replicate 13000 "a"
      profile n = LinkContent {displayName = tshow n, fullName = "", shortDescr = Nothing, description = Just longText, image = Just LINotShown, message = Nothing}
      bodyOf ns = webhookBody 1 (queueReport Nothing "" 1000) $ map (\n -> (testLink n, Just $ profile n)) ns
      reportOf = reportJson 1 "other" "" False "1970-01-01T00:16:40Z"
      withProfile n = linkContentJson (testLink n) $ J.object ["displayName" .= tshow n, "fullName" .= ("" :: Text), "description" .= longText]
  LB.length (bodyOf [1 .. 10]) `shouldSatisfy` (<= maxWebhookBodySize)
  J.decode (bodyOf [1 .. 10]) `shouldBe` Just (reportOf $ map withProfile [1 .. 4] <> map (linkJson . testLink) [5 .. 10])
  J.decode (bodyOf [1, 2]) `shouldBe` Just (reportOf $ map withProfile [1, 2])

testUnsentMarkRetryLog :: HasTestEnv => IO ()
testUnsentMarkRetryLog = withStoreLog $ \st -> do
  Just sl <- readTVarIO $ storeLog $ queueStore st
  reportId <- testUnsentMarkRetry st (closeStoreLog sl) (openWriteStoreLog True (storeLogFilePath sl) >>= setStoreLog (queueStore st))
  readTVarIO (storeLog $ queueStore st) >>= mapM_ closeStoreLog
  logLines <- B.lines <$> B.readFile (storeLogFilePath sl)
  drop (length logLines - 2) logLines `shouldBe` map buildBytes ["RUNSENT " <> strEncode reportId, "RSENT " <> strEncode reportId]

testUnsentMarkRetry :: (HasTestEnv, MsgStoreClass s) => s -> IO () -> IO () -> IO QueueReportId
testUnsentMarkRetry st failWrites restoreWrites = do
  g <- C.newRandom
  (q, _) <- newQueue st g 1
  reportId <- addReport st q (testLink 1) $ queueReport Nothing "mark saved again" 1000
  withWebhookReceiver [] $ \cfg calls -> do
    wh@ReportWebhook {unmarkedReports} <- newReportWebhook cfg
    withAsync (runReportWebhook wh st) $ \_ -> do
      noMoreCalls calls
      failWrites
      completeReport st (Just wh) reportId
      unsentReport st `shouldReturn` Nothing
      noMoreCalls calls
      readTVarIO unmarkedReports `shouldReturn` S.singleton reportId
      restoreWrites
      nextCall calls `shouldReturn` webhookCall (reportJson reportId "other" "mark saved again" False "1970-01-01T00:16:40Z" [linkJson $ testLink 1])
      noMoreCalls calls
    readTVarIO unmarkedReports `shouldReturn` S.empty
  unsentReport st `shouldReturn` Nothing
  pure reportId

testWebhookRestart :: forall s. (HasTestEnv, MsgStoreClass s) => (forall a. (s -> IO a) -> IO a) -> IO ()
testWebhookRestart withStore = do
  g <- C.newRandom
  let call rId comment reportedAt = webhookCall $ reportJson rId "other" comment False reportedAt [linkJson $ testLink 1]
  (firstId, secondId) <- withStore $ \st -> do
    (q, _) <- newQueue st g 1
    firstId <- addUnsentReport st q (testLink 1) $ queueReport Nothing "first" 1000
    secondId <- addUnsentReport st q (testLink 1) $ queueReport Nothing "second" 1001
    withWebhookWorker st (N.ok200 : repeat N.serviceUnavailable503) $ \calls -> do
      nextCall calls `shouldReturn` call firstId "first" "1970-01-01T00:16:40Z"
      nextCall calls `shouldReturn` call secondId "second" "1970-01-01T00:16:41Z"
    pure (firstId, secondId)
  withStore $ \st -> do
    unsentReport st `shouldReturn` Just secondId
    withWebhookWorker st [] $ \calls -> do
      nextCall calls `shouldReturn` call secondId "second" "1970-01-01T00:16:41Z"
      noMoreCalls calls
    unsentReport st `shouldReturn` Nothing
  firstId `shouldSatisfy` (< secondId)

testReportWebhook :: HasTestEnv => AStoreType -> IO ()
testReportWebhook msType = withReportsServer msType $ \env w -> withLinkAgent $ \a -> do
  (full, contact) <- createContactLinks a contactData
  group <- createContactLink a groupData
  notSentContact <- createContactLink a contactData
  notSentGroup <- createContactLink a groupData
  unreadable <- createContactLink a "not json"
  let st = msgStore env
      contactJson = linkContentJson (CLShort contact) $ J.object [("displayName", "alice"), ("fullName", "Alice <A>"), ("shortDescr", "Short description"), ("message", "Welcome message")]
      groupJson = linkContentJson (CLShort group) $ J.object [("displayName", "team"), ("fullName", ""), ("shortDescr", "Short"), ("description", "Group description")]
      reportTime rId = reportQueues st rId >>= maybe (error "no report") (\(QueueReport {reportedAt}, _) -> pure $ J.toJSON $ roundedToUTCTime reportedAt)
  cmd <- adminLogin w env
  sendReports st (Just BRSpam) [CLShort notSentContact] `shouldReturn` [RRAccepted]
  cmd (addLink (CLShort notSentGroup) (Just BRSpam) "") `shouldReturn` linksAdded
  unsentReport st `shouldReturn` Nothing
  withWebhookReceiver [] $ \cfg calls -> do
    wh <- newReportWebhook cfg
    let w' = w {reportWebhook = Just wh}
    cmd' <- adminLogin w' env
    withAsync (runReportWebhook wh st) $ \_ -> withReportsApp env w' $ \_ request -> do
      let post links = request "/report" [] $ H1.urlEncodedBody [("links", B.intercalate "\n" $ map (buildBytes . strEncode) links), ("reason", "spam"), ("comment", "Sends ads")]
      formSent <- post [CLShort contact, full, CLShort group, testLink 1, CLShort unreadable]
      H1.responseStatus formSent `shouldBe` N.ok200
      contactRq <- reportedQueueIdOf st =<< queueIdOf st contact
      groupRq <- reportedQueueIdOf st =<< queueIdOf st group
      [(formId, _)] <- queueReports st contactRq
      map fst <$> queueReports st groupRq `shouldReturn` [formId]
      formTime <- reportTime formId
      nextCall calls `shouldReturn` webhookCall (reportJson formId "spam" "Sends ads" False formTime [contactJson, groupJson, linkJson $ CLShort unreadable])
      fullSent <- post [full]
      H1.responseStatus fullSent `shouldBe` N.ok200
      (fullId, _) : _ <- queueReports st contactRq
      fullTime <- reportTime fullId
      nextCall calls `shouldReturn` webhookCall (reportJson fullId "spam" "Sends ads" False fullTime [contactJson])
      reorderedSent <- post [CLShort group, CLShort contact]
      H1.responseStatus reorderedSent `shouldBe` N.ok200
      reorderedId <- newestReportId st group
      newestReportId st contact `shouldReturn` reorderedId
      reorderedTime <- reportTime reorderedId
      nextCall calls `shouldReturn` webhookCall (reportJson reorderedId "spam" "Sends ads" False reorderedTime [contactJson, groupJson])
      notSent <- post [testLink 1]
      H1.responseStatus notSent `shouldBe` N.notFound404
      cmd' (ACAddLinks (CLShort contact :| [CLShort group]) (Just BRContent) "checked") `shouldReturn` linksAdded
      operatorId <- newestReportId st contact
      newestReportId st group `shouldReturn` operatorId
      operatorTime <- reportTime operatorId
      nextCall calls `shouldReturn` webhookCall (reportJson operatorId "content" "checked" True operatorTime [contactJson, groupJson])
      cmd' (ACBlock (CLShort contact :| [CLShort group]) (withoutNotice BRSpam) "blocked") `shouldReturn` linksAdded
      blockId <- newestReportId st contact
      newestReportId st group `shouldReturn` blockId
      blockTime <- reportTime blockId
      nextCall calls `shouldReturn` webhookCall (reportJson blockId "spam" "blocked" True blockTime [contactJson, groupJson])
      contactId <- queueIdOf st contact
      cmd' (ACUnblock contactId) `shouldReturn` AROk
      notSentRq <- reportedQueueIdOf st =<< queueIdOf st notSentContact
      cmd' (ACReview notSentRq) `shouldReturn` AROk
      cmd' (ACDismiss notSentRq) `shouldReturn` AROk
      cmd' (ACDeleteReport fullId) `shouldReturn` AROk
      cmd' (ACRemoveFromReports groupRq) `shouldReturn` AROk
      noMoreCalls calls
  unsentReport st `shouldReturn` Nothing

withServerEnv :: HasTestEnv => AStoreType -> (forall s. ServerConfig s -> ServerConfig s) -> (forall s. MsgStoreClass s => Env s -> IO a) -> IO a
withServerEnv msType changeCfg test = case cfgMS msType of
  ASrvCfg _ _ cfg -> newEnv (changeCfg cfg {transports = [(testPort, transport @TLS, False)]}) >>= test

testExtraThreadsStop :: HasTestEnv => AStoreType -> IO ()
testExtraThreadsStop msType = withServerEnv msType id $ \env -> do
  running <- newEmptyTMVarIO
  activeAtStop <- newEmptyTMVarIO
  started <- newEmptyTMVarIO
  let untilStopped = (atomically (putTMVar running ()) >> forever (threadDelay 100000)) `finally` (readTVarIO (serverActive env) >>= atomically . putTMVar activeAtStop)
  timeout 5000000 (runSMPServerEnv started env Nothing [atomically $ readTMVar running, untilStopped]) `shouldReturn` Just ()
  atomically (takeTMVar activeAtStop) `shouldReturn` True
  readTVarIO (serverActive env) `shouldReturn` False

testExtraThreadError :: HasTestEnv => AStoreType -> IO ()
testExtraThreadError msType = withServerEnv msType id $ \env -> do
  started <- newEmptyTMVarIO
  timeout 5000000 (runSMPServerEnv started env Nothing [throwIO threadError]) `shouldThrow` (== threadError)
  readTVarIO (serverActive env) `shouldReturn` False
  where
    threadError = userError "extra server thread error"

testMaintenanceThreads :: HasTestEnv => AStoreType -> IO ()
testMaintenanceThreads msType = withServerEnv msType (\cfg -> cfg {startOptions = (startOptions cfg) {maintenance = True}}) $ \env -> do
  threadRan <- newTVarIO False
  started <- newEmptyTMVarIO
  runSMPServerEnv started env Nothing [atomically $ writeTVar threadRan True] `shouldThrow` (== ExitSuccess)
  readTVarIO threadRan `shouldReturn` False

testReportLimit :: (HasTestEnv, MsgStoreClass s) => s -> IO ()
testReportLimit st = do
  g <- C.newRandom
  (q, _) <- newQueue st g 1
  (q2, _) <- newQueue st g 2
  reportIds <- forM [1 .. maxQueueReports + 5] $ \i -> do
    reportId <- addReport st q (testLink 1) $ queueReport Nothing (if i == 100 then "" else tshow i) (1000 + fromIntegral i)
    when (i `elem` sharedReports) $ linkReport st q2 (testLink 2) reportId
    pure reportId
  rqId <- reportedQueueIdOf st $ recipientId q
  rqId2 <- reportedQueueIdOf st $ recipientId q2
  reportCounts st rqId `shouldReturn` Just (RLNew, maxQueueReports + 5, maxQueueReports + 5)
  reportComments <$> queueReports st rqId `shouldReturn` map (\i -> if i == 100 then "" else tshow i) [maxQueueReports + 5, maxQueueReports + 4 .. 6]
  forM_ (zip [1 .. 5] reportIds) $ \(i, reportId) ->
    reportQueues st reportId `shouldReturn` (if i `elem` sharedReports then Just (queueReport Nothing (tshow i) (1000 + fromIntegral i), [rqId2]) else Nothing)
  map fst <$> queueReports st rqId2 `shouldReturn` [reportIds !! 3, reportIds !! 1]
  reportCounts st rqId2 `shouldReturn` Just (RLNew, 2, 2)
  where
    sharedReports = [2, 4] :: [Int]

testDropWithoutComment :: (HasTestEnv, MsgStoreClass s) => s -> IO ()
testDropWithoutComment st = do
  g <- C.newRandom
  (q, _) <- newQueue st g 1
  let report comment t = addReport_ st q (testLink 1) $ queueReport Nothing comment t
      times = map (\(_, QueueReport {reportedAt}) -> roundedSeconds reportedAt)
      oldReports = [1001 .. 1000 + fromIntegral maxQueueReports] :: [Int64]
      added = 1055 + oldReportAge
  forM_ oldReports $ \t -> report (if t `elem` [1050, 1060] then "" else tshow t) t
  rqId <- reportedQueueIdOf st $ recipientId q
  times <$> queueReports st rqId `shouldReturn` reverse oldReports
  report "drops 1050" added
  times <$> queueReports st rqId `shouldReturn` added : reverse (filter (/= 1050) oldReports)
  report "drops 1001" added
  times <$> queueReports st rqId `shouldReturn` added : added : reverse (filter (`notElem` [1001, 1050]) oldReports)
  reportCounts st rqId `shouldReturn` Just (RLNew, maxQueueReports + 2, maxQueueReports + 2)

testAddAndDeleteReports :: forall s. (HasTestEnv, MsgStoreClass s) => s -> IO ()
testAddAndDeleteReports st = do
  g <- C.newRandom
  (q, _) <- newQueue st g 1
  forConcurrently_ [1 .. 200 :: Int] $ \i -> do
    addReport_ st q (testLink 1) $ queueReport Nothing (tshow i) 1000
    recipientReportedQueue st (recipientId q)
      >>= mapM_ (\ReportedQueue {reportedQueueId} -> removeFromReports @(StoreQueue s) (queueStore st) reportedQueueId)
  recipientReportedQueue st (recipientId q) `shouldReturn` Nothing

testAddedLinks :: forall s. (HasTestEnv, MsgStoreClass s) => s -> IO ()
testAddedLinks st = do
  g <- C.newRandom
  (q1, qr1@QueueRec {senderId = sId1}) <- newQueue st g 1
  (q2, qr2@QueueRec {senderId = sId2}) <- newQueue st g 2
  let qs = queueStore st
      rId1 = recipientId q1
      rId2 = recipientId q2
  linkReportedQueueId st (testLink 1) `shouldReturn` Nothing
  void $ addOperatorReport st q1 (testLink 1) (Just BRContent) RSReview 1000
  rq1 <- reportedQueueIdOf st rId1
  [(reportId1, report1)] <- queueReports st rq1
  report1 `shouldBe` adminReport (Just BRContent) 1000
  reportedQueue st rq1 `shouldReturn` Just (newReportedQueue rq1 rId1 qr1 (testLink 1) RSReview $ seconds 1000) {statusReportId = reportId1, reportCount = 1}
  addReport_ st q2 (fullLink [sId2]) $ queueReport Nothing "full link" 1001
  rq2 <- reportedQueueIdOf st rId2
  setStatus st rq2 RSDismissed 1002
  void $ addOperatorReport st q2 (testLink 2) Nothing RSReview 1003
  [(reportId, report2), (fullLinkReportId, _)] <- queueReports st rq2
  report2 `shouldBe` adminReport Nothing 1003
  reportId `shouldSatisfy` (> fullLinkReportId)
  let reported2 = (newReportedQueue rq2 rId2 qr2 (fullLink [sId2]) RSReview $ seconds 1003) {statusReportId = reportId, reportCount = 2}
  reportedQueue st rq2 `shouldReturn` Just reported2
  storeResult $ setReportedLink @(StoreQueue s) qs rq2 $ shortLink 2
  reportedQueue st rq2 `shouldReturn` Just (reported2 {link = testLink 2} :: ReportedQueue)
  reportComments <$> queueReports st rq2 `shouldReturn` ["", "full link"]
  setReportedLink @(StoreQueue s) qs (rq2 + 100) (shortLink 2) `shouldReturn` Left AUTH
  forM_ [q1, q2] $ storeResult . deleteQueue st
  linkReportedQueueId st (testLink 1) `shouldReturn` Just rq1
  linkReportedQueueId st (fullLink [sId1, EntityId "unknown"]) `shouldReturn` Just rq1
  linkReportedQueueId st (fullLink [EntityId "unknown", sId1]) `shouldReturn` Nothing
  linkReportedQueueId st (testLink 2) `shouldReturn` Just rq2
  linkReportedQueueId st (testLink 3) `shouldReturn` Nothing
  linkReportedQueueId st (fullLink [EntityId "unknown"]) `shouldReturn` Nothing

testStoreLogRestart :: HasTestEnv => IO ()
testStoreLogRestart = do
  g <- C.newRandom
  (expected, storedBefore, rq3, q3, rq9, rId9, rq10, deletedId) <- withStoreLog $ \st -> do
    let qs = queueStore st
        report = addReport_ st
        deleteReport rqId i = do
          rs <- queueReports st rqId
          storeResult $ deleteQueueReport @(StoreQueue STMMsgStore) qs $ fst $ rs !! i
    (q1, _) <- newQueue st g 1
    (q2, _) <- newQueue st g 2
    (q3, _) <- newQueue st g 3
    (q4, _) <- newQueue st g 4
    (q5, QueueRec {senderId = sId5}) <- newQueue st g 5
    (q6, _) <- newQueue st g 6
    (q7, _) <- newQueue st g 7
    forM_ [1 .. maxQueueReports + 5] $ \i -> report q1 (testLink 1) $ queueReport (Just BRSpam) (if even i then "" else tshow i) (1000 + fromIntegral i)
    rq1 <- reportedQueueIdOf st $ recipientId q1
    setStatus st rq1 RSDismissed 2000
    report q1 (testLink 1) $ queueReport Nothing "after review" (2001 + oldReportAge)
    deleteReport rq1 5
    report q2 (testLink 2) $ queueReport (Just BRContent) "blocked queue" 2002
    rq2 <- reportedQueueIdOf st $ recipientId q2
    setStatus st rq2 (RSBlocked BRContent) 2003
    void $ storeResult $ deleteQueue st q2
    report q3 (testLink 3) $ queueReport Nothing "removed from reports" 2004
    rq3 <- reportedQueueIdOf st $ recipientId q3
    storeResult $ removeFromReports @(StoreQueue STMMsgStore) qs rq3
    void $ addOperatorReport st q4 (testLink 4) (Just BRSpam) RSReview 2005
    rq4 <- reportedQueueIdOf st $ recipientId q4
    report q5 (fullLink [sId5]) $ queueReport Nothing "full link" 2006
    rq5 <- reportedQueueIdOf st $ recipientId q5
    storeResult $ setReportedLink @(StoreQueue STMMsgStore) qs rq5 $ shortLink 5
    setStatus st rq5 (RSBlocked BRSpam) 2007
    storeResult $ removeFromReports @(StoreQueue STMMsgStore) qs rq5
    sharedId <- addReport st q6 (testLink 6) $ queueReport (Just BRContent) "shared" 2008
    linkReport st q7 (testLink 7) sharedId
    rq6 <- reportedQueueIdOf st $ recipientId q6
    rq7 <- reportedQueueIdOf st $ recipientId q7
    setStatus st rq7 RSReview 2009
    (q9, _) <- newQueue st g 9
    report q9 (testLink 9) $ queueReport Nothing "kept" 2010
    report q9 (testLink 9) $ queueReport Nothing "deleted after review" 2011
    rq9 <- reportedQueueIdOf st $ recipientId q9
    setStatus st rq9 RSDismissed 2012
    deleteReport rq9 0
    reportCounts st rq9 `shouldReturn` Just (RLProcessed, 1, 0)
    (q10, _) <- newQueue st g 10
    deletedId <- addReport st q10 (testLink 10) $ queueReport Nothing "deleted" 2013
    rq10 <- reportedQueueIdOf st $ recipientId q10
    storeResult $ deleteQueueReport @(StoreQueue STMMsgStore) qs deletedId
    reportedQueue st rq10 `shouldReturn` Nothing
    reportCounts st rq1 `shouldReturn` Just (RLReported, maxQueueReports + 5, 1)
    length <$> queueReports st rq1 `shouldReturn` maxQueueReports - 1
    reportCounts st rq4 `shouldReturn` Just (RLReview, 1, 0)
    map snd <$> queueReports st rq4 `shouldReturn` [adminReport (Just BRSpam) 2005]
    reportedQueue st rq5 `shouldReturn` Nothing
    reportQueues st sharedId `shouldReturn` Just (queueReport (Just BRContent) "shared" 2008, [rq6, rq7])
    expected <- forM [rq1, rq2, rq4, rq5, rq6, rq7, rq9] $ \rqId -> (rqId,,) <$> reportedQueue st rqId <*> queueReports st rqId
    storedBefore <- readTVarIO $ storedReports qs
    M.size (M.filter (S.null . snd) storedBefore) `shouldBe` 2
    pure (expected, storedBefore, rq3, recipientId q3, rq9, recipientId q9, rq10, deletedId)
  replicateM_ 3 $ withStoreLog $ \st -> do
    forM_ expected $ \(rqId, rq, rs) -> do
      reportedQueue st rqId `shouldReturn` rq
      queueReports st rqId `shouldReturn` rs
    readTVarIO (storedReports $ queueStore st) `shouldReturn` storedBefore
    reportedQueue st rq3 `shouldReturn` Nothing
    recipientReportedQueue st q3 `shouldReturn` Nothing
  withStoreLog $ \st -> do
    (q9, _) <- storeResult $ getQueueRec st SRecipient rId9
    addReport_ st q9 (testLink 9) $ queueReport Nothing "after restart" 3000
    reportCounts st rq9 `shouldReturn` Just (RLReported, 2, 1)
    (q, _) <- newQueue st g 8
    addReport_ st q (testLink 8) $ queueReport Nothing "after restart" 3000
    rqId <- reportedQueueIdOf st (recipientId q)
    rqId `shouldSatisfy` (> maximum (rq10 : [rqId' | (rqId', _, _) <- expected]))
    map fst <$> queueReports st rqId >>= (`shouldSatisfy` all (> maximum (deletedId : M.keys storedBefore)))

#if defined(dbServerPostgres)
testRemovedQueueReports :: HasTestEnv => IO ()
testRemovedQueueReports = withMsgStore testPostgresStoreConfig {queueStoreCfg = testPostgresStoreCfg {deletedTTL = 0}} $ \st -> do
  g <- C.newRandom
  (q, qr) <- newQueue st g 1
  addReport_ st q (testLink 1) $ queueReport Nothing "removed queue" 1000
  rqId <- reportedQueueIdOf st $ recipientId q
  void $ storeResult $ deleteQueue st q
  map (\(ReportedQueue {queueRecipientId}, _) -> queueRecipientId) . (\(_, _, _, _, rqs) -> rqs) <$> getAllQueueReports (queueStore st) `shouldReturn` [Nothing]
  compactQueues @PostgresQueue (queueStore st) `shouldReturn` 1
  let removedQueue = (newReportedQueue rqId (recipientId q) qr (testLink 1) RSNew $ seconds 1000) {queueRecipientId = Nothing, reportCount = 1, newReportCount = 1}
  reportedQueue st rqId `shouldReturn` Just removedQueue
  reportComments <$> queueReports st rqId `shouldReturn` ["removed queue"]

testDownMigration :: HasTestEnv => IO ()
testDownMigration = withMsgStore testPostgresStoreConfig $ \st -> do
  g <- C.newRandom
  (q1, _) <- newQueue st g 1
  (q2, _) <- newQueue st g 2
  (q3, _) <- newQueue st g 3
  sharedId <- addReport st q1 (testLink 1) $ queueReport Nothing "shared" 1000
  linkReport st q2 (testLink 2) sharedId
  rq1 <- reportedQueueIdOf st $ recipientId q1
  rq2 <- reportedQueueIdOf st $ recipientId q2
  setStatus st rq1 RSDismissed 1001
  addReport_ st q1 (testLink 1) $ queueReport Nothing "after dismiss" 1002
  setStatus st rq2 RSReview 1003
  laterId <- addReport st q2 (testLink 2) $ queueReport Nothing "after review" 1004
  linkReport st q3 (testLink 3) laterId
  rq3 <- reportedQueueIdOf st $ recipientId q3
  let db = dbStore $ queueStore st
  [m] <- pure $ filter (\Migration {name} -> name == "20261225_operator_reports") serverMigrations
  Just downMigration <- pure $ toDownMigration m
  Migrations.run db Nothing $ MTRDown [downMigration]
  rows <-
    withTransaction db $ \c ->
      DB.query_
        c
        "SELECT r.reported_queue_id, q.queue_report_id > r.status_report_id, q.comment, r.report_count, r.new_report_count FROM queue_reports q JOIN reported_queues r ON r.reported_queue_id = q.reported_queue_id ORDER BY r.reported_queue_id, q.queue_report_id"
  rows
    `shouldBe` [ (rq1, False, "shared" :: Text, 2 :: Int, 1 :: Int),
                 (rq1, True, "after dismiss", 2, 1),
                 (rq2, False, "shared", 2, 1),
                 (rq2, True, "after review", 2, 1),
                 (rq3, True, "after review", 1, 1)
               ]
  withTransaction db (\c -> DB.query_ c "SELECT nextval(pg_get_serial_sequence('queue_reports', 'queue_report_id')) > MAX(queue_report_id) FROM queue_reports") `shouldReturn` [Only True]
  Migrations.run db Nothing $ MTRUp [m]
  reportCounts st rq1 `shouldReturn` Just (RLReported, 2, 1)

testSentMarkMigration :: HasTestEnv => IO ()
testSentMarkMigration = withMsgStore testPostgresStoreConfig $ \st -> do
  g <- C.newRandom
  (q, _) <- newQueue st g 1
  reportId <- addUnsentReport st q (testLink 1) $ queueReport Nothing "before the upgrade" 1000
  unsentReport st `shouldReturn` Just reportId
  let db = dbStore $ queueStore st
  [m] <- pure $ filter (\Migration {name} -> name == "20261225_operator_reports") serverMigrations
  Just downMigration <- pure $ toDownMigration m
  Migrations.run db Nothing $ MTRDown [downMigration]
  Migrations.run db Nothing $ MTRUp [m]
  unsentReport st `shouldReturn` Nothing

testOldSchemaMigration :: HasTestEnv => IO ()
testOldSchemaMigration = withMsgStore testPostgresStoreConfig $ \st -> do
  g <- C.newRandom
  qs <- mapM (fmap fst . newQueue st g) [1 .. 4]
  forM_ (zip [1 ..] qs) $ \(n, q) -> addReport_ st q (testLink n) $ queueReport Nothing (tshow n) (1000 + fromIntegral n)
  [q1, _, _, q4] <- pure qs
  addReport_ st q1 (testLink 1) $ queueReport (Just BRSpam) "second" 1005
  [rq1, rq2, rq3, rq4] <- mapM (reportedQueueIdOf st . recipientId) qs
  setStatus st rq2 (RSBlocked BRSpam) 1010
  setStatus st rq3 RSReview 1011
  setStatus st rq4 RSDismissed 1012
  addReport_ st q4 (testLink 4) $ queueReport Nothing "after dismiss" 1013
  let db = dbStore $ queueStore st
  [m] <- pure $ filter (\Migration {name} -> name == "20261225_operator_reports") serverMigrations
  Just downMigration <- pure $ toDownMigration m
  Migrations.run db Nothing $ MTRDown [downMigration]
  withTransaction db $ \c -> do
    void $ DB.execute c "DELETE FROM queue_reports WHERE reported_queue_id IN (?, ?)" (rq2, rq3)
    void $ DB.execute c "UPDATE reported_queues SET report_count = 0, new_report_count = 0 WHERE reported_queue_id = ?" (Only rq2)
    void $ DB.execute c "UPDATE reported_queues SET status_report_id = 0, report_count = 0, new_report_count = 0 WHERE reported_queue_id = ?" (Only rq3)
  Migrations.run db Nothing $ MTRUp [m]
  map snd <$> queueReports st rq1 `shouldReturn` [queueReport (Just BRSpam) "second" 1005, queueReport Nothing "1" 1001]
  reportCounts st rq1 `shouldReturn` Just (RLNew, 2, 2)
  forM_ [(rq2, RLBlocked, 1010), (rq3, RLReview, 1011)] $ \(rqId, list, t) -> do
    [(reportId, r)] <- queueReports st rqId
    r `shouldBe` adminReport Nothing t
    reportCounts st rqId `shouldReturn` Just (list, 1, 0)
    fmap (\ReportedQueue {statusReportId} -> statusReportId) <$> reportedQueue st rqId `shouldReturn` Just reportId
    reportQueues st reportId `shouldReturn` Just (adminReport Nothing t, [rqId])
  reportComments <$> queueReports st rq4 `shouldReturn` ["after dismiss", "4"]
  reportCounts st rq4 `shouldReturn` Just (RLReported, 2, 1)
  withTransaction db (\c -> DB.query_ c "SELECT reported_queue_id FROM reported_queues r WHERE last_report_id <> (SELECT MAX(queue_report_id) FROM queue_report_queues l WHERE l.reported_queue_id = r.reported_queue_id)")
    `shouldReturn` ([] :: [Only ReportedQueueId])
  unsentReport st `shouldReturn` Nothing

testUnsentMarkRetryDB :: HasTestEnv => IO ()
testUnsentMarkRetryDB = withMsgStore testPostgresStoreConfig $ \st -> do
  let execute q = withTransaction (dbStore $ queueStore st) $ void . (`DB.execute_` q)
  void $ testUnsentMarkRetry st (execute failSentMark) (execute "DROP TRIGGER fail_sent_mark ON queue_reports; DROP FUNCTION fail_sent_mark()")
  where
    failSentMark = "CREATE FUNCTION fail_sent_mark() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'sent mark not saved'; END $$; CREATE TRIGGER fail_sent_mark BEFORE UPDATE ON queue_reports FOR EACH ROW EXECUTE FUNCTION fail_sent_mark()"

testSavedLinkError :: HasTestEnv => IO ()
testSavedLinkError = withReportsServer postgresStoreType $ \env w -> withLinkAgent $ \a -> do
  cmd <- adminLogin w env
  let st = msgStore env
  (full, contact) <- createContactLinks a contactData
  group <- createContactLink a groupData
  cmd (addLink full Nothing "") `shouldReturn` linksAdded
  contactRq <- reportedQueueIdOf st =<< queueIdOf st contact
  cmd (ACDismiss contactRq) `shouldReturn` AROk
  withServerDB (`DB.execute_` failLinkUpdate)
  cmd (ACAddLinks (CLShort contact :| [CLShort group]) (Just BRSpam) "") >>= (`shouldSatisfy` \case ARLinkErrors [(l, AEStore (STORE _))] -> l == CLShort contact; _ -> False)
  withServerDB (`DB.execute_` "DROP TRIGGER fail_link_update ON reported_queues; DROP FUNCTION fail_link_update()")
  reviewId <- newestReportId st contact
  newestReportId st group `shouldReturn` reviewId
  fmap (\(QueueReport {reason, fromAdmin}, rqIds) -> (reason, fromAdmin, length rqIds)) <$> reportQueues st reviewId `shouldReturn` Just (Just BRSpam, True, 2)
  fmap (\rq@ReportedQueue {link} -> (link, reportList rq)) <$> reportedQueue st contactRq `shouldReturn` Just (full, RLReview)
  where
    failLinkUpdate = "CREATE FUNCTION fail_link_update() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'link not saved'; END $$; CREATE TRIGGER fail_link_update BEFORE UPDATE OF link ON reported_queues FOR EACH ROW EXECUTE FUNCTION fail_link_update()"

testKeptDroppedReport :: HasTestEnv => IO ()
testKeptDroppedReport = withMsgStore testPostgresStoreConfig $ \st -> do
  g <- C.newRandom
  (q, _) <- newQueue st g 1
  let qs = queueStore st
      oldest = queueReport Nothing "1" 1001
  oldestId : _ <- forM [1 .. maxQueueReports] $ \i -> addReport st q (testLink 1) $ queueReport Nothing (tshow i) (1000 + fromIntegral i)
  withTransaction (dbStore qs) $ \db -> do
    DB.query db "SELECT queue_report_id FROM queue_reports WHERE queue_report_id = ? FOR UPDATE" (Only oldestId) `shouldReturn` [Only oldestId]
    addReport_ st q (testLink 1) $ queueReport Nothing "added" 2000
  reportQueues st oldestId `shouldReturn` Just (oldest, [])
  unlinkedReports st Nothing `shouldReturn` [(oldestId, oldest)]
  countUnlinked <$> storeResult (getReportCounts @PostgresQueue qs) `shouldReturn` 1
  storeResult $ deleteQueueReport @PostgresQueue qs oldestId
  unlinkedReports st Nothing `shouldReturn` []
  countUnlinked <$> storeResult (getReportCounts @PostgresQueue qs) `shouldReturn` 0

withServerDB :: HasTestEnv => (DB.Connection -> IO a) -> IO ()
withServerDB action = bracket connect DB.close $ void . action
  where
    connect = do
      db <- DB.connectPostgreSQL testServerDBConnstr
      void $ DB.execute_ db $ Query $ "SET search_path TO " <> schema testStoreDBOpts
      pure db

testLastReportedQueueExport :: HasTestEnv => IO ()
testLastReportedQueueExport = withMsgStore testPostgresStoreConfig $ \st -> do
  g <- C.newRandom
  (q1, _) <- newQueue st g 1
  (q2, _) <- newQueue st g 2
  addReport_ st q1 (testLink 1) $ queueReport Nothing "kept" 1000
  deletedId <- addReport st q2 (testLink 2) $ queueReport Nothing "deleted" 1001
  rq1 <- reportedQueueIdOf st $ recipientId q1
  rq2 <- reportedQueueIdOf st $ recipientId q2
  rq2 `shouldSatisfy` (> rq1)
  storeResult $ deleteQueueReport @PostgresQueue (queueStore st) deletedId
  reportedQueue st rq2 `shouldReturn` Nothing
  (lastQueueId, _, _, _, rqs) <- getAllQueueReports $ queueStore st
  lastQueueId `shouldBe` rq2
  map (\(ReportedQueue {reportedQueueId}, _) -> reportedQueueId) rqs `shouldBe` [rq1]

withPostgresStore :: HasTestEnv => (PostgresMsgStore -> IO a) -> IO a
withPostgresStore = bracket (newMsgStore testPostgresStoreConfig) closeMsgStore
#endif

withStoreLog :: HasTestEnv => (STMMsgStore -> IO a) -> IO a
withStoreLog action = bracket (newMsgStore testSMTStoreConfig) closeMsgStore $ \st -> do
  sl <- readWriteQueueStore False (mkQueue st) (testPath "smp-server-store.log") (queueStore st)
  setStoreLog (queueStore st) sl
  action st

testUnsentReportsRestart :: forall s. (HasTestEnv, MsgStoreClass s) => (forall a. (s -> IO a) -> IO a) -> IO ()
testUnsentReportsRestart withStore = do
  g <- C.newRandom
  (firstId, secondId) <- withStore $ \st -> do
    (q, _) <- newQueue st g 1
    cutOffId <- addReport st q (testLink 1) $ queueReport Nothing "cut off" 1000
    firstId <- addUnsentReport st q (testLink 1) $ queueReport Nothing "first" 1001
    secondId <- addUnsentReport st q (testLink 1) $ queueReport (Just BRContent) "second" 1002
    cutOffId `shouldSatisfy` (< firstId)
    pure (firstId, secondId)
  withStore $ \st -> do
    unsentReport st `shouldReturn` Just firstId
    markSent st firstId True
  withStore $ \st -> do
    unsentReport st `shouldReturn` Just secondId
    reportQueues st secondId `shouldReturn` Just (queueReport (Just BRContent) "second" 1002, [1])

testConcurrentReports :: HasTestEnv => IO ()
testConcurrentReports = do
  g <- C.newRandom
  let reportsPerQueue = 8 :: Int
  rIds <- withStoreLog $ \st -> do
    qs <- forM [1 .. 50] $ \n -> (n,) . fst <$> newQueue st g n
    (q0, _) <- newQueue st g 51
    sharedId <- addReport st q0 (testLink 51) $ queueReport Nothing "shared" 1000
    forConcurrently_ [(n, q, i) | (n, q) <- qs, i <- [0 .. reportsPerQueue]] $ \(n, q, i) ->
      if i == 0
        then linkReport st q (testLink n) sharedId
        else addReport_ st q (testLink n) $ queueReport Nothing (tshow i) 1000
    pure $ map (recipientId . snd) qs
  withStoreLog $ \st -> forM_ rIds $ \rId -> do
    rqId <- reportedQueueIdOf st rId
    reportCounts st rqId `shouldReturn` Just (RLNew, reportsPerQueue + 1, reportsPerQueue + 1)
    S.fromList . reportComments <$> queueReports st rqId `shouldReturn` S.fromList ("shared" : map tshow [1 .. reportsPerQueue])

testStoreLogFailure :: HasTestEnv => IO ()
testStoreLogFailure = withStoreLog $ \st -> do
  g <- C.newRandom
  (_, QueueRec {senderId}) <- newQueue st g 1
  readTVarIO (storeLog $ queueStore st) >>= mapM_ closeStoreLog
  sendReports st Nothing [testLink 1, fullLink [senderId]] `shouldReturn` [RRBusy, RRBusy]

withReportsServer :: HasTestEnv => AStoreType -> (forall s. MsgStoreClass s => Env s -> ReportsWeb -> IO a) -> IO a
withReportsServer msType test = withReportsServerCfg msType id test

withReportsServerCfg :: HasTestEnv => AStoreType -> (forall s. ServerConfig s -> ServerConfig s) -> (forall s. MsgStoreClass s => Env s -> ReportsWeb -> IO a) -> IO a
withReportsServerCfg msType changeCfg test = case cfgMS msType of
  ASrvCfg _ _ cfg' -> do
    env <- newEnv $ changeCfg cfg' {transports = [(testPort, transport @TLS, False)], dailyBlockQueueQuota = 3, prometheusInterval = Just 1}
    serverStarted <- newTMVarIO True
    w <- newReportsWeb serverStarted (reportsHtml embeddedContent) (Just testContacts) defaultReportConfirmation (Just $ encodeUtf8 testAdminPassword) (Just testPageToken) Nothing
    serverBracket (\started -> runSMPServerEnv started env Nothing []) (threadDelay 10000) $ \_ -> test env w

testContacts :: ServerContactAddress
testContacts =
  ServerContactAddress
    { simplex = Just "https://simplex.chat/contact#/?v=1&smp=address",
      email = Just "abuse@example.org",
      pgp = Just PGPKey {pkURI = "https://example.org/key.asc", pkFingerprint = "0000 1111"}
    }

withLinkAgent :: HasTestEnv => (AgentClient -> IO a) -> IO a
withLinkAgent = withAgent 1 agentCfg initAgentServers testDB

createContactLinks :: AgentClient -> ByteString -> IO (ContactLink, ConnShortLink 'CMContact)
createContactLinks a d = do
  let linkData = UserContactLinkData UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData d, ratchetKeys = Nothing}
  (_, CCLink connReq (Just sl)) <- runRight $ createConnection a NRMInteractive 1 True True SCMContact (Just linkData) Nothing CR.IKUsePQ True SMSubscribe
  pure (CLFull connReq, sl)

createContactLink :: AgentClient -> ByteString -> IO (ConnShortLink 'CMContact)
createContactLink a d = snd <$> createContactLinks a d

contactData :: ByteString
contactData = "{\"profile\":{\"displayName\":\"alice\",\"fullName\":\"Alice <A>\",\"shortDescr\":\"Short description\",\"image\":\"" <> encodeUtf8 (imageUri "png" $ png 1 1) <> "\"},\"message\":{\"type\":\"text\",\"text\":\"Welcome message\"},\"business\":false}"

contactContent :: LinkContent
contactContent =
  LinkContent
    { displayName = "alice",
      fullName = "Alice <A>",
      shortDescr = Just "Short description",
      description = Nothing,
      image = Just $ LIPicture $ imageUri "png" $ png 1 1,
      message = Just "Welcome message"
    }

groupData :: ByteString
groupData = "{\"groupProfile\":{\"displayName\":\"team\",\"fullName\":\"\",\"shortDescr\":\"Short\",\"description\":\"Group description\",\"image\":\"https://example.com/image.png\"},\"publicGroupData\":null}"

groupContent :: LinkContent
groupContent = LinkContent {displayName = "team", fullName = "", shortDescr = Just "Short", description = Just "Group description", image = Just LINotShown, message = Nothing}

imageUri :: Text -> ByteString -> Text
imageUri format image = "data:image/" <> format <> ";base64," <> safeDecodeUtf8 (B64.encode image)

png :: Word32 -> Word32 -> ByteString
png width height = buildBytes $ "\137PNG\r\n\26\n" <> smpEncode (13 :: Word32) <> "IHDR" <> smpEncode (width, height)

jpeg :: Word16 -> Word16 -> ByteString
jpeg = jpegWithFrame '\192'

progressiveJpeg :: ByteString
progressiveJpeg = jpegWithFrame '\194' 1 1

jpegWithFrame :: Char -> Word16 -> Word16 -> ByteString
jpegWithFrame marker width height = "\255\216" <> jpegSegment '\224' "JFIF" <> jpegSegment '\219' "table" <> jpegSegment marker (buildBytes $ "\8" <> smpEncode (height, width))

jpegSegment :: Char -> ByteString -> ByteString
jpegSegment marker s = buildBytes $ fromString ['\255', marker] <> smpEncode (fromIntegral (B.length s + 2) :: Word16) <> BB.bytes s

longDescription :: Text
longDescription = tshow [1 :: Int .. 200]

compressedData :: ByteString
compressedData = compressed $ "{\"relayProfile\":{\"displayName\":\"relay\",\"description\":\"" <> encodeUtf8 longDescription <> "\",\"image\":\"data:image/svg+xml;base64,PHN2Zz4=\"}}"

compressed :: ByteString -> ByteString
compressed = B.cons 'X' . Z1.compress compressionLevel

adminLogin :: MsgStoreClass s => ReportsWeb -> Env s -> IO (SessionCommand -> IO AdminResponse)
adminLogin w env =
  processAdminCommand w env testAddr Nothing (ACLogin testAdminPassword) >>= \case
    ARLoggedIn token -> pure $ processAdminCommand w env testAddr (Just token) . ACSession
    r -> error $ "login failed: " <> show r

adminLinks :: (SessionCommand -> IO AdminResponse) -> [ContactLink] -> IO [AdminLink]
adminLinks cmd ls =
  cmd (ACGetLinks ls) >>= \case
    ARLinks _ links' _ -> pure links'
    r -> error $ "unexpected response: " <> show r

testLinkContent :: HasTestEnv => AStoreType -> IO ()
testLinkContent msType = withReportsServer msType $ \env w -> withLinkAgent $ \a -> do
  cmd <- adminLogin w env
  let contentOf sl = map (\AdminLink {linkState} -> (\LinkState {content} -> content) <$> linkState) <$> adminLinks cmd [CLShort sl]
  (contentOf =<< createContactLink a contactData) `shouldReturn` [Just $ Just $ Right contactContent]
  (contentOf =<< createContactLink a groupData) `shouldReturn` [Just $ Just $ Right groupContent]
  (contentOf =<< createContactLink a compressedData) `shouldReturn` [Just $ Just $ Right LinkContent {displayName = "relay", fullName = "", shortDescr = Nothing, description = Just longDescription, image = Just LINotShown, message = Nothing}]
  let side :: Integral a => a
      side = fromIntegral maxImageSide
      shownImage uri = fmap (map (fmap (fmap (fmap (\LinkContent {image} -> image))))) . contentOf =<< createContactLink a ("{\"profile\":{\"displayName\":\"alice\",\"image\":\"" <> encodeUtf8 uri <> "\"}}")
  forM_ [imageUri "png" $ png side side, imageUri "jpg" $ jpeg side side, imageUri "png" $ jpeg side side] $ \uri ->
    shownImage uri `shouldReturn` [Just $ Just $ Right $ Just $ LIPicture uri]
  forM_
    [ imageUri "png" $ png (side + 1) 1,
      imageUri "png" $ png 1 (side + 1),
      imageUri "jpg" $ jpeg (side + 1) 1,
      imageUri "jpg" $ jpeg 1 (side + 1),
      imageUri "png" $ jpeg 1 (side + 1),
      imageUri "jpg" progressiveJpeg,
      imageUri "jpg" $ B.take 2 (jpeg 1 1) <> "\255" <> B.drop 2 (jpeg 1 1),
      imageUri "jpg" "",
      imageUri "svg+xml" $ png 1 1,
      "data:image/png;base64,not base64"
    ]
    $ \uri -> shownImage uri `shouldReturn` [Just $ Just $ Right $ Just LINotShown]
  let twoProfiles = "{\"profile\":{\"displayName\":\"alice\"},\"groupProfile\":{\"displayName\":\"team\"}}"
  forM_ ["not json", "{}", twoProfiles, compressed $ contactData <> B.replicate 65536 ' '] $ \d ->
    (contentOf =<< createContactLink a d) >>= (`shouldSatisfy` \case [Just (Just (Left _))] -> True; _ -> False)
  contentOf (shortLink 1) `shouldReturn` [Nothing]

testUnverifiedLinkData :: HasTestEnv => IO ()
testUnverifiedLinkData = do
  g <- C.newRandom
  keys <- atomically $ C.generateKeyPair @'C.Ed25519 g
  (_, otherKey) <- atomically $ C.generateKeyPair @'C.Ed25519 g
  forM_ [1, 100] $ \n -> do
    owners <- forM [1 .. n] $ \i -> snd <$> newOwnerAuth g (buildBytes $ bshow (i :: Int)) otherKey
    let userData = UserContactLinkData UserContactData {direct = True, owners, relays = [], userData = UserLinkData contactData, ratchetKeys = Nothing}
        (linkKey, linkData) = encodeSignLinkData keys supportedSMPAgentVRange (CRContactUri connReqData Nothing) Nothing userData
        sbKey = snd $ contactShortLinkKdf linkKey
    encData <- runRight $ encryptLinkData g sbKey linkData
    decryptLinkData @'CMContact linkKey sbKey encData `shouldSatisfy` isLeft
    linkContent (CSLContact SLSServer CCTContact testSMPServer linkKey) encData `shouldBe` Right contactContent

linkQueue :: MsgStoreClass s => s -> ConnShortLink 'CMContact -> IO (StoreQueue s, QueueRec)
linkQueue st = storeResult . getQueueRec st SSenderLink . shortLinkId

queueStatusOf :: MsgStoreClass s => s -> ConnShortLink 'CMContact -> IO ServerEntityStatus
queueStatusOf st l = (\(_, QueueRec {status}) -> status) <$> linkQueue st l

queueIdOf :: MsgStoreClass s => s -> ConnShortLink 'CMContact -> IO RecipientId
queueIdOf st l = recipientId . fst <$> linkQueue st l

sendReports :: MsgStoreClass s => s -> Maybe BlockingReason -> [ContactLink] -> IO [ReportResponse]
sendReports st reason ls = do
  rs <- processReport testKeyHash st Nothing ReportRequest {links = L.fromList ls, reason, comment = "comment"}
  map fst (L.toList rs) `shouldBe` ls
  pure $ map snd $ L.toList rs

testReportedLinks :: HasTestEnv => AStoreType -> IO ()
testReportedLinks msType = withReportsServer msType $ \env w -> withLinkAgent $ \a -> do
  g <- C.newRandom
  cmd <- adminLogin w env
  let st = msgStore env
      reportedLinkOf rId = fmap (\ReportedQueue {link, reportCount} -> (link, reportCount)) <$> recipientReportedQueue st rId
      addStoreQueue changeQueue = do
        (rId, qr) <- testNewQueueRecData g QMContact Nothing
        let qr'@QueueRec {senderId} = changeQueue qr
        void $ storeResult $ addQueue st rId qr'
        pure (rId, senderId)
  (full, contact@(CSLContact _ ct srv k)) <- createContactLinks a contactData
  contactId <- queueIdOf st contact
  (_, QueueRec {senderId}) <- linkQueue st contact
  let otherDomain = CLShort $ CSLContact SLSServer ct otherServer k
      simplexLink = CLShort $ CSLContact SLSSimplex ct srv k
      otherServerLink = serverFullLink otherServer [senderId]
      changedByEncoding = map (`serverFullLink` [senderId]) [SMPServer "[1:2:3:4:5:6:7:8]" "5223" testKeyHash, SMPServer "[::1]" "5223" testKeyHash, SMPServer "localhost" "-1" testKeyHash]
  forM_ changedByEncoding $ \l -> strDecode (buildBytes $ strEncode l) `shouldNotBe` Right l
  sendReports st Nothing changedByEncoding `shouldReturn` replicate 3 RRNotHosted
  recipientReportedQueue st contactId `shouldReturn` Nothing
  sendReports st Nothing [full] `shouldReturn` [RRAccepted]
  reportedLinkOf contactId `shouldReturn` Just (full, 1)
  adminLinks cmd changedByEncoding `shouldReturn` map (\link -> AdminLink {link, linkState = Nothing, reported = Nothing, reportReason = Nothing}) changedByEncoding
  sendReports st Nothing [fullLink [EntityId "unknown", senderId], otherServerLink, full] `shouldReturn` [RRNotHosted, RRNotHosted, RRAccepted]
  reportedLinkOf contactId `shouldReturn` Just (full, 2)
  adminLinks cmd [otherServerLink] `shouldReturn` [AdminLink {link = otherServerLink, linkState = Nothing, reported = Nothing, reportReason = Nothing}]
  cmd (addLink otherServerLink (Just BRSpam) "") `shouldReturn` linkError otherServerLink AENotFound
  cmd (blockLink otherServerLink (withoutNotice BRSpam) "") `shouldReturn` linkError otherServerLink AENotFound
  sendReports st Nothing [CLShort contact, otherDomain, simplexLink, full] `shouldReturn` replicate 4 RRAccepted
  reportedLinkOf contactId `shouldReturn` Just (CLShort contact, 3)
  sendReports st Nothing [otherDomain] `shouldReturn` [RRAccepted]
  sendReports st Nothing [simplexLink] `shouldReturn` [RRAccepted]
  reportedLinkOf contactId `shouldReturn` Just (CLShort contact, 5)

  (groupFull, group) <- createContactLinks a groupData
  (groupQ, _) <- linkQueue st group
  sendReports st Nothing [groupFull, CLShort group] `shouldReturn` [RRAccepted, RRAccepted]
  reportedLinkOf (recipientId groupQ) `shouldReturn` Just (CLShort group, 1)
  relay <- createContactLink a compressedData
  (relayQ, _) <- linkQueue st relay
  let newLinkId = shortLinkId relay
  newLinkData <- storeResult $ getQueueLinkData (queueStore st) relayQ newLinkId
  forM_ [relayQ, groupQ] $ storeResult . deleteQueueLinkData (queueStore st)
  storeResult $ addQueueLinkData (queueStore st) groupQ newLinkId newLinkData
  sendReports st Nothing [CLShort group, CLShort relay] `shouldReturn` [RRNotHosted, RRAccepted]
  reportedLinkOf (recipientId groupQ) `shouldReturn` Just (CLShort relay, 2)

  (messagingId, messagingSndId) <- addStoreQueue $ \qr -> qr {queueMode = Just QMMessaging}
  (legacyId, legacySndId) <- addStoreQueue $ \qr -> qr {queueMode = Nothing}
  (sndKey, _) <- atomically $ C.generateAuthKeyPair C.SEd25519 g
  (securedId, securedSndId) <- addStoreQueue $ \qr -> qr {queueMode = Nothing, senderKey = Just sndKey}
  sendReports st Nothing [fullLink [messagingSndId], fullLink [legacySndId], fullLink [securedSndId], testLink 1] `shouldReturn` [RRNotHosted, RRAccepted, RRNotHosted, RRNotHosted]
  reportedLinkOf messagingId `shouldReturn` Nothing
  reportedLinkOf legacyId `shouldReturn` Just (fullLink [legacySndId], 1)
  reportedLinkOf securedId `shouldReturn` Nothing
  links' <- adminLinks cmd [full, fullLink [legacySndId], fullLink [securedSndId]]
  map (\AdminLink {linkState} -> (\LinkState {queueId, queueMode, content} -> (queueId, queueMode, content)) <$> linkState) links'
    `shouldBe` [Just (contactId, Just QMContact, Nothing), Just (legacyId, Nothing, Nothing), Nothing]

testAdminCommands :: HasTestEnv => AStoreType -> IO ()
testAdminCommands msType = withReportsServer msType $ \env w -> withLinkAgent $ \a -> do
  let st = msgStore env
      sendReport l reason = sendReports st reason [CLShort l]
      admin = processAdminCommand w env testAddr
      listOf rqId = fmap reportList <$> reportedQueue st rqId
  contact <- createContactLink a contactData
  relay <- createContactLink a compressedData
  group <- createContactLink a groupData
  contactId <- queueIdOf st contact
  relayId <- queueIdOf st relay
  groupId <- queueIdOf st group
  sendReport contact (Just BRSpam) `shouldReturn` [RRAccepted]
  sendReport contact Nothing `shouldReturn` [RRAccepted]
  contactRq <- reportedQueueIdOf st contactId
  reportedQueue st contactRq >>= (`shouldSatisfy` \case Just ReportedQueue {link, reportStatus = RSNew, reportCount = 2, newReportCount = 2} -> link == CLShort contact; _ -> False)
  admin Nothing (ACSession $ ACReview contactRq) `shouldReturn` ARError AESession
  admin (Just $ SessionToken "unknown token") (ACSession $ ACReview contactRq) `shouldReturn` ARError AESession
  admin Nothing (ACLogin "wrong password") `shouldReturn` ARError AELogin
  ARLoggedIn token <- admin Nothing (ACLogin testAdminPassword)
  let cmd = admin (Just token) . ACSession
  ARLinks counts [contactLink] (Just 3) <- cmd (ACGetList RLNew Nothing)
  counts `shouldBe` noReportCounts {countNew = 1}
  Just contactRec@ReportedQueue {statusAt} <- reportedQueue st contactRq
  cmd (ACGetList RLNew $ Just (statusAt, contactRq)) `shouldReturn` ARLinks counts [] (Just 3)
  contactLink `shouldBe` AdminLink {link = CLShort contact, linkState = Just LinkState {queueId = contactId, queueMode = Just QMContact, queueStatus = EntityActive, content = Just $ Right contactContent}, reported = Just contactRec, reportReason = Just BRSpam}
  cmd (ACGetList RLReview Nothing) `shouldReturn` ARLinks counts [] (Just 3)
  cmd (ACGetLinks []) `shouldReturn` ARLinks counts [] (Just 3)
  ARReports contactLink' reports@((reportId, _) : _) (Just 3) <- cmd (ACGetReports contactRq)
  contactLink' `shouldBe` contactLink
  map (\(_, QueueReport {reason}) -> reason) reports `shouldBe` [Nothing, Just BRSpam]
  cmd (ACUnblock contactId) `shouldReturn` ARError (AEList RLNew)
  cmd (ACReview contactRq) `shouldReturn` AROk
  cmd (ACReview contactRq) `shouldReturn` ARError (AEList RLReview)
  cmd (blockLink (CLShort contact) (withWeekNotice BRContent) (T.replicate (maxCommentLength + 1) "a")) `shouldReturn` ARError (AEComment maxCommentLength)
  queueStatusOf st contact `shouldReturn` EntityActive
  cmd (blockLink (CLShort contact) (withWeekNotice BRContent) "  operator\r\ncom\0ment \n") `shouldReturn` linksAdded
  blockId <- newestReportId st contact
  queueStatusOf st contact `shouldReturn` EntityBlocked (withWeekNotice BRContent)
  map (\(rId, QueueReport {reason, comment, fromAdmin}) -> (rId == blockId, reason, comment, fromAdmin)) <$> queueReports st contactRq
    `shouldReturn` [(True, Just BRContent, "operator\ncomment", True), (False, Nothing, "comment", False), (False, Just BRSpam, "comment", False)]
  reportCounts st contactRq `shouldReturn` Just (RLBlocked, 3, 0)
  sendReport contact (Just BRSpam) `shouldReturn` [RRBlocked BRContent]
  cmd (blockLink (CLShort contact) (withoutNotice BRSpam) "") `shouldReturn` linkError (CLShort contact) (AEList RLBlocked)
  reportCounts st contactRq `shouldReturn` Just (RLBlocked, 3, 0)
  cmd (ACDismiss contactRq) `shouldReturn` ARError (AEList RLBlocked)
  cmd (ACDeleteReport reportId) `shouldReturn` AROk
  reportCounts st contactRq `shouldReturn` Just (RLBlocked, 2, 0)
  cmd (ACRemoveFromReports contactRq) `shouldReturn` AROk
  reportedQueue st contactRq `shouldReturn` Nothing
  recipientReportedQueue st contactId `shouldReturn` Nothing
  queueStatusOf st contact `shouldReturn` EntityBlocked (withWeekNotice BRContent)
  ARReport (blockId', QueueReport {comment = blockComment}) [] (Just 2) <- cmd (ACGetReport blockId)
  (blockId', blockComment) `shouldBe` (blockId, "operator\ncomment")
  cmd (ACUnblock contactId) `shouldReturn` AROk
  queueStatusOf st contact `shouldReturn` EntityActive
  recipientReportedQueue st contactId `shouldReturn` Nothing
  sendReport contact (Just BRContent) `shouldReturn` [RRAccepted]
  contactRq' <- reportedQueueIdOf st contactId
  contactRq' `shouldSatisfy` (> contactRq)
  reportCounts st contactRq' `shouldReturn` Just (RLNew, 1, 1)
  cmd (ACDismiss contactRq') `shouldReturn` AROk
  listOf contactRq' `shouldReturn` Just RLProcessed
  cmd (ACDismiss contactRq') `shouldReturn` ARError (AEList RLProcessed)
  sendReport contact Nothing `shouldReturn` [RRAccepted]
  reportCounts st contactRq' `shouldReturn` Just (RLReported, 2, 1)
  cmd (ACDismiss contactRq') `shouldReturn` AROk
  listOf contactRq' `shouldReturn` Just RLProcessed
  cmd (ACRemoveFromReports contactRq') `shouldReturn` AROk
  reportedQueue st contactRq' `shouldReturn` Nothing
  recipientReportedQueue st contactId `shouldReturn` Nothing
  forM_ [ACRemoveFromReports contactRq', ACDeleteReport reportId, ACGetReport reportId, ACReview contactRq', ACDismiss contactRq', ACGetReports contactRq'] $ \c ->
    cmd c `shouldReturn` ARError AENotFound
  cmd (blockLink (CLShort relay) (withoutNotice BRSpam) "") `shouldReturn` linksAdded
  queueStatusOf st relay `shouldReturn` EntityBlocked (withoutNotice BRSpam)
  fmap reportList <$> recipientReportedQueue st relayId `shouldReturn` Just RLBlocked
  cmd (ACUnblock relayId) `shouldReturn` AROk
  queueStatusOf st relay `shouldReturn` EntityActive
  fmap reportList <$> recipientReportedQueue st relayId `shouldReturn` Just RLProcessed
  sendReport (shortLink 1) Nothing `shouldReturn` [RRNotHosted]
  cmd (ACBlock (testLink 1 :| [CLShort contact, CLShort group, CLShort relay]) (withoutNotice BRSpam) "")
    `shouldReturn` ARLinkErrors [(testLink 1, AENotFound), (CLShort group, AEQuota 3)]
  queueStatusOf st contact `shouldReturn` EntityBlocked (withoutNotice BRSpam)
  queueStatusOf st group `shouldReturn` EntityActive
  queueStatusOf st relay `shouldReturn` EntityActive
  recipientReportedQueue st groupId `shouldReturn` Nothing
  sendReport group (Just BRSpam) `shouldReturn` [RRAccepted]
  groupRq <- reportedQueueIdOf st groupId
  void $ storeResult . deleteQueue st . fst =<< linkQueue st group
  reportedQueue st groupRq >>= (`shouldSatisfy` \case Just ReportedQueue {reportStatus = RSNew, reportCount = 1} -> True; _ -> False)
  cmd (ACReview groupRq) `shouldReturn` ARError AENotFound
  cmd (blockLink (CLShort group) (withoutNotice BRSpam) "") `shouldReturn` linkError (CLShort group) AENotFound
  cmd (ACUnblock groupId) `shouldReturn` ARError AENotFound
  cmd (ACDismiss groupRq) `shouldReturn` AROk
  cmd (ACRemoveFromReports groupRq) `shouldReturn` AROk
  reportedQueue st groupRq `shouldReturn` Nothing
  admin (Just token) ACLogout `shouldReturn` AROk
  cmd (ACGetList RLNew Nothing) `shouldReturn` ARError AESession

testReportForms :: HasTestEnv => AStoreType -> IO ()
testReportForms msType = withReportsServer msType $ \env w -> withLinkAgent $ \a -> do
  cmd <- adminLogin w env
  let st = msgStore env
      linkedQueues = map (\AdminLink {link, reported} -> (link, (\ReportedQueue {reportedQueueId} -> reportedQueueId) <$> reported))
  contact <- createContactLink a contactData
  group <- createContactLink a groupData
  relay <- createContactLink a compressedData
  contactId <- queueIdOf st contact
  groupId <- queueIdOf st group
  relayId <- queueIdOf st relay
  runReaderT (blockSenderQueue (shortLinkId relay) $ withoutNotice BRSpam) env >>= (`shouldSatisfy` isRight) . first (const ())
  sendReports st (Just BRSpam) [CLShort relay, testLink 1, CLShort contact, CLShort group, CLShort contact] `shouldReturn` [RRBlocked BRSpam, RRNotHosted, RRAccepted, RRAccepted, RRAccepted]
  recipientReportedQueue st relayId `shouldReturn` Nothing
  contactRq <- reportedQueueIdOf st contactId
  groupRq <- reportedQueueIdOf st groupId
  [(reportId, r)] <- queueReports st contactRq
  queueReports st groupRq `shouldReturn` [(reportId, r)]
  forM_ [contactRq, groupRq] $ \rqId -> reportCounts st rqId `shouldReturn` Just (RLNew, 1, 1)
  ARReport (reportId', r') links' (Just 2) <- cmd (ACGetReport reportId)
  (reportId', r') `shouldBe` (reportId, r)
  linkedQueues links' `shouldBe` [(CLShort contact, Just contactRq), (CLShort group, Just groupRq)]
  sendReports st Nothing [CLShort group] `shouldReturn` [RRAccepted]
  (groupReportId, _) : _ <- queueReports st groupRq
  groupReportId `shouldSatisfy` (> reportId)
  queueReports st contactRq `shouldReturn` [(reportId, r)]
  cmd (ACGetReport $ groupReportId + 1) `shouldReturn` ARError AENotFound
  cmd (ACDeleteReport reportId) `shouldReturn` AROk
  cmd (ACGetReport reportId) `shouldReturn` ARError AENotFound
  cmd (ACDeleteReport reportId) `shouldReturn` ARError AENotFound
  recipientReportedQueue st contactId `shouldReturn` Nothing
  reportCounts st groupRq `shouldReturn` Just (RLNew, 1, 1)
  cmd (ACRemoveFromReports groupRq) `shouldReturn` AROk
  ARReport _ [] _ <- cmd (ACGetReport groupReportId)
  recipientReportedQueue st groupId `shouldReturn` Nothing

testListPages :: HasTestEnv => AStoreType -> IO ()
testListPages msType = withReportsServer msType $ \env w -> do
  g <- C.newRandom
  let st = msgStore env
      reportedIds = map (\AdminLink {reported} -> (\ReportedQueue {reportedQueueId} -> reportedQueueId) <$> reported)
  forM_ [1 .. maxShownQueues + 1] $ \n -> do
    (q, _) <- newQueue st g n
    void $ addOperatorReport st q (testLink n) Nothing RSReview 1000
  cmd <- adminLogin w env
  ARLinks counts page1 _ <- cmd $ ACGetList RLReview Nothing
  countReview counts `shouldBe` maxShownQueues + 1
  length page1 `shouldBe` maxShownQueues
  AdminLink {reported = Just ReportedQueue {statusAt, reportedQueueId}} <- pure $ last page1
  ARLinks _ page2 _ <- cmd $ ACGetList RLReview $ Just (statusAt, reportedQueueId)
  length page2 `shouldBe` 1
  S.size (S.fromList $ reportedIds $ page1 <> page2) `shouldBe` maxShownQueues + 1

testUnblock :: HasTestEnv => AStoreType -> IO ()
testUnblock msType = withReportsServer msType $ \env w -> withLinkAgent $ \a -> do
  cmd <- adminLogin w env
  let st = msgStore env
      listOf rqId = fmap reportList <$> reportedQueue st rqId
  contact <- createContactLink a contactData
  (contactQ, _) <- linkQueue st contact
  sendReports st Nothing [CLShort contact] `shouldReturn` [RRAccepted]
  contactRq <- reportedQueueIdOf st $ recipientId contactQ
  cmd (blockLink (CLShort contact) (withoutNotice BRSpam) "") `shouldReturn` linksAdded
  storeResult $ suspendQueue (queueStore st) contactQ
  queueStatusOf st contact `shouldReturn` EntityOff
  cmd (blockLink (CLShort contact) (withoutNotice BRSpam) "") `shouldReturn` linkError (CLShort contact) (AEList RLBlocked)
  cmd (ACUnblock $ recipientId contactQ) `shouldReturn` AROk
  queueStatusOf st contact `shouldReturn` EntityOff
  listOf contactRq `shouldReturn` Just RLProcessed

  group <- createContactLink a groupData
  (groupQ, _) <- linkQueue st group
  addReport_ st groupQ (CLShort group) $ queueReport Nothing "" 1000
  storeResult $ blockQueue (queueStore st) groupQ $ withoutNotice BRSpam
  groupRq <- reportedQueueIdOf st $ recipientId groupQ
  listOf groupRq `shouldReturn` Just RLNew
  cmd (ACUnblock $ recipientId groupQ) `shouldReturn` AROk
  queueStatusOf st group `shouldReturn` EntityActive
  listOf groupRq `shouldReturn` Just RLProcessed

testBlockQuota :: HasTestEnv => AStoreType -> IO ()
testBlockQuota msType = withReportsServer msType $ \env w -> withLinkAgent $ \a -> do
  cmd <- adminLogin w env
  contact <- createContactLink a contactData
  contactId <- queueIdOf (msgStore env) contact
  RoundedSystemTime today <- getSystemDate
  let stats = serverStats env
      yesterday = RoundedSystemTime $ today - 86400
      restart changeStats = getServerStatsData stats >>= either error (setServerStats stats) . strDecode . buildBytes . strEncode . changeStats
      block = cmd $ blockLink (CLShort contact) (withoutNotice BRSpam) ""
      quotaUsed = linkError (CLShort contact) (AEQuota 3)
      useQuota = do
        forM_ [3, 2, 1] $ \n -> do
          blocksLeft cmd `shouldReturn` Just n
          block `shouldReturn` linksAdded
          cmd (ACUnblock contactId) `shouldReturn` AROk
        blocksLeft cmd `shouldReturn` Just 0
        block `shouldReturn` quotaUsed
  useQuota
  writeIORef (qBlockedDay stats) yesterday
  useQuota
  restart $ \d -> d {_fromTime = roundedToUTCTime yesterday}
  block `shouldReturn` quotaUsed
  restart $ \d -> d {_qBlockedDay = yesterday}
  useQuota

testBlockQuotaSettings :: HasTestEnv => AStoreType -> IO ()
testBlockQuotaSettings msType =
  forM_ [(0, Nothing, []), (-1, Just 0, [AEQuota (-1)])] $ \(quota, left, errors) ->
    withReportsServerCfg msType (\cfg' -> cfg' {dailyBlockQueueQuota = quota}) $ \env w -> withLinkAgent $ \a -> do
      cmd <- adminLogin w env
      contact <- createContactLink a contactData
      blocksLeft cmd `shouldReturn` left
      cmd (blockLink (CLShort contact) (withoutNotice BRSpam) "") `shouldReturn` ARLinkErrors (map (CLShort contact,) errors)
      blocksLeft cmd `shouldReturn` left

blocksLeft :: (SessionCommand -> IO AdminResponse) -> IO (Maybe Int)
blocksLeft cmd =
  cmd (ACGetList RLNew Nothing) >>= \case
    ARLinks _ _ left -> pure left
    r -> error $ "unexpected response: " <> show r

testBlockQuotaLogStats :: HasTestEnv => AStoreType -> IO ()
testBlockQuotaLogStats msType = do
  now <- utctDayTime <$> getCurrentTime
  withReportsServerCfg msType (\cfg' -> cfg' {logStatsInterval = Just 1, logStatsStartTime = floor now + 5}) $ \env w -> withLinkAgent $ \a -> do
    cmd <- adminLogin w env
    contact <- createContactLink a contactData
    contactId <- queueIdOf (msgStore env) contact
    let block = cmd $ blockLink (CLShort contact) (withoutNotice BRSpam) ""
        logTime = readIORef $ fromTime $ serverStats env
        waitForLog t = logTime >>= \t' -> when (t' == t) $ threadDelay 100000 >> waitForLog t
    replicateM_ 3 $ do
      block `shouldReturn` linksAdded
      cmd (ACUnblock contactId) `shouldReturn` AROk
    timeout 20000000 (replicateM_ 2 $ logTime >>= waitForLog) `shouldReturn` Just ()
    block `shouldReturn` linkError (CLShort contact) (AEQuota 3)

testBlockFullSendingQueue :: HasTestEnv => AStoreType -> IO ()
testBlockFullSendingQueue msType = withReportsServer msType $ \env w -> withLinkAgent $ \a -> do
  cmd <- adminLogin w env
  contact <- createContactLink a contactData
  let st = msgStore env
      Server {subscribers = ServerSubscribers {queueSubscribers}} = server env
      info = withoutNotice BRSpam
      queued = ((NoCorrId, NoEntity, PONG) :| [], [])
  contactId <- queueIdOf st contact
  sendReports st Nothing [CLShort contact] `shouldReturn` [RRAccepted]
  Just Client {clientTHParams} <- atomically $ lookupSubscribedClient contactId queueSubscribers
  subscriber@Client {sndQ} <- newClient (-1) 1 clientTHParams =<< getSystemTime
  void $ atomically $ upsertSubscribedClient contactId subscriber queueSubscribers
  atomically $ writeTBQueue sndQ queued
  timeout 5000000 (cmd $ blockLink (CLShort contact) info "") `shouldReturn` Just linksAdded
  fmap reportList <$> recipientReportedQueue st contactId `shouldReturn` Just RLBlocked
  timeout 5000000 (replicateM 2 $ atomically $ readTBQueue sndQ) `shouldReturn` Just [queued, ((NoCorrId, contactId, ERR $ BLOCKED info) :| [], [])]

testAddLinks :: HasTestEnv => AStoreType -> IO ()
testAddLinks msType = withReportsServer msType $ \env w -> withLinkAgent $ \a -> do
  cmd <- adminLogin w env
  let st = msgStore env
  (full, contact) <- createContactLinks a contactData
  group <- createContactLink a groupData
  relay <- createContactLink a compressedData
  channel <- createContactLink a contactData
  contactId <- queueIdOf st contact
  groupId <- queueIdOf st group
  let reportedOf rId = fmap (\rq@ReportedQueue {link, reportCount, newReportCount} -> (link, reportList rq, reportCount, newReportCount)) <$> recipientReportedQueue st rId
      reportsOf rId = reportedQueueIdOf st rId >>= fmap (map (\(_, QueueReport {reason, comment, fromAdmin}) -> (reason, comment, fromAdmin))) . queueReports st
  cmd (addLink (testLink 1) (Just BRSpam) "") `shouldReturn` linkError (testLink 1) AENotFound
  cmd (addLink full (Just BRSpam) (T.replicate (maxCommentLength + 1) "a")) `shouldReturn` ARError (AEComment maxCommentLength)
  recipientReportedQueue st contactId `shouldReturn` Nothing
  cmd (addLink full (Just BRSpam) " add\0ed\r\nlink\r\n") `shouldReturn` linksAdded
  reportedOf contactId `shouldReturn` Just (full, RLReview, 1, 0)
  reportsOf contactId `shouldReturn` [(Just BRSpam, "added\nlink", True)]
  cmd (addLink (CLShort contact) Nothing "") `shouldReturn` linkError (CLShort contact) (AEList RLReview)
  contactRq <- reportedQueueIdOf st contactId
  cmd (ACDismiss contactRq) `shouldReturn` AROk
  cmd (addLink (CLShort contact) Nothing "") `shouldReturn` linksAdded
  newestId <- newestReportId st contact
  reportedOf contactId `shouldReturn` Just (CLShort contact, RLReview, 2, 0)
  reportsOf contactId `shouldReturn` [(Nothing, "", True), (Just BRSpam, "added\nlink", True)]
  fmap (\ReportedQueue {statusReportId} -> statusReportId) <$> reportedQueue st contactRq `shouldReturn` Just newestId
  map (\AdminLink {reportReason} -> reportReason) <$> adminLinks cmd [CLShort contact] `shouldReturn` [Just BRSpam]

  runReaderT (blockSenderQueue (shortLinkId group) $ withoutNotice BRSpam) env >>= (`shouldSatisfy` isRight) . first (const ())
  recipientReportedQueue st groupId `shouldReturn` Nothing
  cmd (addLink (CLShort group) (Just BRSpam) "") `shouldReturn` linkError (CLShort group) (AEList RLBlocked)
  recipientReportedQueue st groupId `shouldReturn` Nothing
  cmd (ACUnblock groupId) `shouldReturn` AROk
  cmd (ACBlock (CLShort group :| [testLink 1, CLShort contact]) (withWeekNotice BRContent) "blocked") `shouldReturn` linkError (testLink 1) AENotFound
  blockId <- newestReportId st group
  queueStatusOf st group `shouldReturn` EntityBlocked (withWeekNotice BRContent)
  reportedOf groupId `shouldReturn` Just (CLShort group, RLBlocked, 1, 0)
  reportsOf groupId `shouldReturn` [(Just BRContent, "blocked", True)]
  cmd (blockLink (CLShort group) (withoutNotice BRSpam) "") `shouldReturn` linkError (CLShort group) (AEList RLBlocked)
  reportedOf groupId `shouldReturn` Just (CLShort group, RLBlocked, 1, 0)

  newestReportId st contact `shouldReturn` blockId
  queueStatusOf st contact `shouldReturn` EntityBlocked (withWeekNotice BRContent)
  reportedOf contactId `shouldReturn` Just (CLShort contact, RLBlocked, 3, 0)
  reportsOf contactId `shouldReturn` [(Just BRContent, "blocked", True), (Nothing, "", True), (Just BRSpam, "added\nlink", True)]
  groupRq <- reportedQueueIdOf st groupId
  ARReport (blockId', _) blockedLinks _ <- cmd (ACGetReport blockId)
  blockId' `shouldBe` blockId
  map (\AdminLink {link, reported} -> (link, (\ReportedQueue {reportedQueueId} -> reportedQueueId) <$> reported)) blockedLinks `shouldBe` [(CLShort contact, Just contactRq), (CLShort group, Just groupRq)]
  cmd (addLink (CLShort contact) (Just BRSpam) "") `shouldReturn` linkError (CLShort contact) (AEList RLBlocked)
  void $ storeResult . deleteQueue st . fst =<< linkQueue st contact
  Just contactRec <- reportedQueue st contactRq
  Just groupRec <- recipientReportedQueue st groupId
  links' <- adminLinks cmd [CLShort contact, full, CLShort group, testLink 1]
  map (\AdminLink {link, linkState, reported, reportReason} -> (link, isJust linkState, reported, reportReason)) links'
    `shouldBe` [(CLShort contact, False, Just contactRec, Just BRContent), (full, False, Just contactRec, Just BRContent), (CLShort group, True, Just groupRec, Just BRContent), (testLink 1, False, Nothing, Nothing)]
  sendReports st Nothing [CLShort contact, testLink 1] `shouldReturn` [RRNotHosted, RRNotHosted]
  cmd (addLink (CLShort contact) (Just BRSpam) "") `shouldReturn` linkError (CLShort contact) AENotFound
  cmd (blockLink (CLShort contact) (withoutNotice BRSpam) "") `shouldReturn` linkError (CLShort contact) AENotFound

  (relayQ, _) <- linkQueue st relay
  channelId <- queueIdOf st channel
  sendReports st Nothing [CLShort relay] `shouldReturn` [RRAccepted]
  storeResult $ deleteQueueLinkData (queueStore st) relayQ
  map (\AdminLink {linkState} -> isJust linkState) <$> adminLinks cmd [CLShort relay] `shouldReturn` [True]
  cmd (ACAddLinks (CLShort relay :| [CLShort relay, CLShort channel]) (Just BRSpam) "") `shouldReturn` linkError (CLShort relay) (AEList RLReview)
  reportedOf (recipientId relayQ) `shouldReturn` Just (CLShort relay, RLReview, 2, 0)
  reportsOf (recipientId relayQ) `shouldReturn` [(Just BRSpam, "", True), (Nothing, "comment", False)]
  reportedOf channelId `shouldReturn` Just (CLShort channel, RLReview, 1, 0)
  reportsOf channelId `shouldReturn` [(Just BRSpam, "", True)]
  (reviewId, _) : _ <- queueReports st =<< reportedQueueIdOf st (recipientId relayQ)
  newestReportId st channel `shouldReturn` reviewId

testLoginLimit :: HasTestEnv => AStoreType -> IO ()
testLoginLimit msType = withReportsServer msType $ \env w -> do
  let login addr password = processAdminCommand w env addr Nothing (ACLogin password)
      loggedIn = \case ARLoggedIn _ -> True; _ -> False
      wrongPasswords addr = replicateM_ maxFailedLogins $ login addr "wrong password" `shouldReturn` ARError AELogin
      limited addr = forM_ ["wrong password", testAdminPassword] $ \p -> login addr p `shouldReturn` ARError AELoginLimit
      allowed addr = login addr testAdminPassword >>= (`shouldSatisfy` loggedIn)
  replicateM_ (maxFailedLogins + 2) $ allowed $ ipv4 (10, 0, 0, 1)
  wrongPasswords $ ipv4 (10, 0, 0, 1)
  limited $ ipv4 (10, 0, 0, 1)
  limited $ ipv4 (10, 0, 0, 200)
  limited $ ipv6 (0, 0, 0, 0, 0, 0xffff, 0x0a00, 0x0005)
  allowed $ ipv4 (10, 0, 1, 1)
  wrongPasswords $ ipv6 (0x2001, 0xdb8, 1, 1, 0, 0, 0, 1)
  limited $ ipv6 (0x2001, 0xdb8, 1, 2, 0, 0, 0, 1)
  allowed $ ipv6 (0x2001, 0xdb8, 2, 1, 0, 0, 0, 1)
  M.keys . snd <$> readTVarIO (failedLogins w) >>= (`shouldSatisfy` all ((== 32) . B.length))
  atomically $ modifyTVar' (failedLogins w) $ first $ secondsAgo 3600
  allowed $ ipv4 (10, 0, 0, 1)
  cmd <- adminLogin w env
  cmd (ACGetList RLNew Nothing) `shouldReturn` ARLinks noReportCounts [] (Just 3)
  atomically $ modifyTVar' (sessions w) $ M.map $ secondsAgo 43200
  cmd (ACGetList RLNew Nothing) `shouldReturn` ARError AESession

secondsAgo :: Int64 -> RoundedSystemTime t -> RoundedSystemTime t
secondsAgo n (RoundedSystemTime t) = RoundedSystemTime $ t - n

testReportsPerMinute :: HasTestEnv => AStoreType -> IO ()
testReportsPerMinute msType = withReportsServer msType $ \env w -> withLinkAgent $ \a -> do
  let sends n addr = replicateM_ n $ allowRequest w (recentReports w) addr `shouldReturn` True
      limited addr = allowRequest w (recentReports w) addr `shouldReturn` False
      fullAddresses = maxNetworkReports `div` maxAddressReports
  sends maxAddressReports $ ipv4 (10, 0, 0, 1)
  limited $ ipv4 (10, 0, 0, 1)
  limited $ ipv6 (0, 0, 0, 0, 0, 0xffff, 0x0a00, 0x0001)
  forM_ [2 .. fullAddresses] $ \n -> sends maxAddressReports $ ipv4 (10, 0, 0, fromIntegral n)
  limited $ ipv4 (10, 0, 0, 200)
  sends 1 $ ipv4 (10, 0, 1, 200)
  sends maxAddressReports $ ipv6 (0x2001, 0xdb8, 1, 1, 0, 0, 0, 1)
  limited $ ipv6 (0x2001, 0xdb8, 1, 1, 0, 0, 0, 2)
  forM_ [2 .. fullAddresses] $ \n -> sends maxAddressReports $ ipv6 (0x2001, 0xdb8, 1, fromIntegral n, 0, 0, 0, 1)
  limited $ ipv6 (0x2001, 0xdb8, 1, 200, 0, 0, 0, 1)
  sends 1 $ ipv6 (0x2001, 0xdb8, 2, 1, 0, 0, 0, 1)
  contact <- createContactLink a contactData
  contactId <- queueIdOf (msgStore env) contact
  withReportsApp env w $ \_ request -> do
    let post reason = request "/report" [] $ H1.urlEncodedBody [("links", buildBytes $ strEncode contact), ("reason", reason), ("comment", "kept comment")]
    sends maxAddressReports testAddr
    tooMany <- post "spam"
    H1.responseStatus tooMany `shouldBe` N.tooManyRequests429
    lookup "Retry-After" (H1.responseHeaders tooMany) `shouldBe` Just "60"
    tooMany `bodyContains` "Too many reports were sent from your network, please try again in a minute."
    tooMany `bodyContains` "kept comment</textarea>"
    recipientReportedQueue (msgStore env) contactId `shouldReturn` Nothing
    post "" >>= (`shouldBe` N.badRequest400) . H1.responseStatus
    request "/report" [] id >>= (`shouldBe` N.ok200) . H1.responseStatus
    let checkMissing = request ("/report?link=" <> N.urlEncode True (buildBytes . strEncode $ testLink 1)) [] id
    checkMissing >>= (`shouldBe` N.notFound404) . H1.responseStatus
    replicateM_ (maxAddressReports - 1) $ allowRequest w (recentLinkChecks w) testAddr `shouldReturn` True
    unchecked <- checkMissing
    H1.responseStatus unchecked `shouldBe` N.ok200
    unchecked `bodyLacks` "This link does not exist on this server."
    unchecked `bodyContains` (encodeUtf8 (escapeHtml $ safeDecodeUtf8 . buildBytes $ strEncode $ testLink 1) <> "</textarea>")
  limited testAddr
  atomically $ modifyTVar' (recentReports w) $ first $ secondsAgo 60
  sends 1 testAddr
  window <- getRoundedSystemTime
  atomically $ writeTVar (recentReports w) (window, M.fromList [(buildBytes $ bshow n, 1) | n <- [1 .. maxCountedClients]])
  sends 1 testAddr
  M.size . snd <$> readTVarIO (recentReports w) >>= (`shouldSatisfy` (<= maxCountedClients))

testControlPort :: HasTestEnv => AStoreType -> IO ()
testControlPort msType = withReportsServer msType $ \env w -> withLinkAgent $ \a -> do
  let st = msgStore env
      sendReport l = sendReports st (Just BRSpam) [CLShort l]
      info = withoutNotice BRSpam
      block l = blockResult <$> runReaderT (blockSenderQueue (shortLinkId l) info) env
      unblock l = runReaderT (unblockSenderQueue $ shortLinkId l) env
      statusOf rqId = reportedQueue st rqId >>= mapM (\rq@ReportedQueue {queueRecipientId, reportStatus} -> (,reportStatus,reportList rq) <$> queueExists queueRecipientId)
      queueExists = maybe (pure False) (fmap isRight . getQueueRec st SRecipient)
      deleteQueueOf rId = storeResult (getQueueRec st SRecipient rId) >>= void . storeResult . deleteQueue st . fst
  contact <- createContactLink a contactData
  group <- createContactLink a groupData
  relay <- createContactLink a compressedData
  contactId <- queueIdOf st contact
  groupId <- queueIdOf st group
  relayId <- queueIdOf st relay
  sendReport contact `shouldReturn` [RRAccepted]
  contactRq <- reportedQueueIdOf st contactId
  block contact `shouldReturn` Right EntityActive
  statusOf contactRq `shouldReturn` Just (True, RSBlocked BRSpam, RLBlocked)
  sendReport contact `shouldReturn` [RRBlocked BRSpam]
  unblock contact `shouldReturn` Right (Right info)
  statusOf contactRq `shouldReturn` Just (True, RSUnblocked, RLProcessed)
  unblock contact `shouldReturn` Right (Left True)
  block group `shouldReturn` Right EntityActive
  queueStatusOf st group `shouldReturn` EntityBlocked info
  recipientReportedQueue st groupId `shouldReturn` Nothing
  deleteQueueOf contactId
  sendReport contact `shouldReturn` [RRNotHosted]
  statusOf contactRq `shouldReturn` Just (False, RSUnblocked, RLProcessed)
  reportCounts st contactRq `shouldReturn` Just (RLProcessed, 1, 0)
  reportComments <$> queueReports st contactRq `shouldReturn` ["comment"]
  sendReport relay `shouldReturn` [RRAccepted]
  relayRq <- reportedQueueIdOf st relayId
  block relay `shouldReturn` Right EntityActive
  deleteQueueOf relayId
  statusOf relayRq `shouldReturn` Just (False, RSBlocked BRSpam, RLBlocked)
  cmd <- adminLogin w env
  cmd (ACRemoveFromReports relayRq) `shouldReturn` AROk
  reportedQueue st relayRq `shouldReturn` Nothing
  where
    blockResult = first $ \case
      BQEQuota n -> "quota " <> show n
      BQEStore e -> show e

testReportMetric :: HasTestEnv => AStoreType -> IO ()
testReportMetric msType = withReportsServer msType $ \env w -> withLinkAgent $ \a -> do
  cmd <- adminLogin w env
  contact <- createContactLink a contactData
  let st = msgStore env
      sendReport = sendReports st (Just BRSpam) [CLShort contact] `shouldReturn` [RRAccepted]
      metricValues = do
        ms <- map B.words . B.lines <$> B.readFile testPrometheusMetricsFile
        pure [(list, value) | [metric, value, _] <- ms, Just list <- [B.stripPrefix "simplex_smp_reported_queues" metric]]
      savedCounts :: [Int] -> IO ()
      savedCounts counts = do
        threadDelay 2500000
        metricValues `shouldReturn` zip (map (\l -> "{list=\"" <> l <> "\"}") ["new", "review", "reported", "blocked", "processed"]) (map (B.pack . show) counts)
  savedCounts [0, 0, 0, 0, 0]
  sendReport
  contactId <- queueIdOf st contact
  rqId <- reportedQueueIdOf st contactId
  savedCounts [1, 0, 0, 0, 0]
  cmd (ACReview rqId) `shouldReturn` AROk
  savedCounts [0, 1, 0, 0, 0]
  cmd (ACDismiss rqId) `shouldReturn` AROk
  savedCounts [0, 0, 0, 0, 1]
  sendReport
  savedCounts [0, 0, 1, 0, 0]
  cmd (blockLink (CLShort contact) (withoutNotice BRSpam) "") `shouldReturn` linksAdded
  savedCounts [0, 0, 0, 1, 0]

type HTTPRequest = ByteString -> [N.Header] -> (H1.Request -> H1.Request) -> IO (H1.Response LB.ByteString)

withReportsApp :: MsgStoreClass s => Env s -> ReportsWeb -> (Int -> HTTPRequest -> IO a) -> IO a
withReportsApp env w test = testWithApplication (pure app) $ \port -> do
  manager <- H1.newManager H1.defaultManagerSettings
  test port $ \path headers changeRequest -> do
    req <- H1.parseRequest $ "http://127.0.0.1:" <> show port <> B.unpack path
    H1.httpLbs (changeRequest req {H1.requestHeaders = headers, H1.redirectCount = 0}) manager
  where
    app = reportsMiddleware w env $ \_ respond -> respond $ responseLBS N.notFound404 [] "static file"

responseText :: H1.Response LB.ByteString -> ByteString
responseText = LB.toStrict . H1.responseBody

bodyContains :: HasCallStack => H1.Response LB.ByteString -> ByteString -> IO ()
bodyContains r s = unless (s `B.isInfixOf` responseText r) $ expectationFailure $ "expected " <> show s <> " in:\n" <> B.unpack (responseText r)

bodyLacks :: HasCallStack => H1.Response LB.ByteString -> ByteString -> IO ()
bodyLacks r s = when (s `B.isInfixOf` responseText r) $ expectationFailure $ "unexpected " <> show s <> " in:\n" <> B.unpack (responseText r)

testReportPage :: HasTestEnv => AStoreType -> IO ()
testReportPage msType = withReportsServer msType $ \env w -> withLinkAgent $ \a -> do
  (full, contact) <- createContactLinks a contactData
  group <- createContactLink a groupData
  let st = msgStore env
      linkStr = buildBytes $ strEncode contact
      groupStr = buildBytes $ strEncode group
      fullStr = buildBytes $ strEncode full
      longStr = buildBytes . strEncode . linkWithData $ T.replicate maxLinkLength "a"
      missingStr = buildBytes . strEncode $ testLink 1
      html = encodeUtf8 . escapeHtml . safeDecodeUtf8
      linkQuery l = "/report?link=" <> N.urlEncode True l
      reportParams ls = [("links", B.intercalate "\r\n" ls), ("reason", "spam"), ("comment", "<script>alert(1)</script>")]
  contactId <- queueIdOf st contact
  groupId <- queueIdOf st group
  withReportsApp env w $ \port request -> do
    let get path = request path [] id
        origin = "http://127.0.0.1:" <> B.pack (show port)
        post params = request "/report" [("Origin", origin)] $ H1.urlEncodedBody params

    other <- get "/index.html"
    H1.responseStatus other `shouldBe` N.notFound404
    responseText other `shouldBe` "static file"

    form <- get "/report"
    H1.responseStatus form `shouldBe` N.ok200
    form `bodyContains` ">Report a link</h1>"
    form `bodyContains` "One link per line"
    form `bodyContains` "data-max-links=\"20\""
    form `bodyContains` "<h2 class=\"reports-heading\">Contact the operator</h2>"
    form `bodyContains` "SimpleX: <a href=\"https://simplex.chat/contact#/?v=1&amp;smp=address\" target=\"_blank\">open address</a>"
    form `bodyContains` "Email: <a href=\"mailto:abuse@example.org\">abuse@example.org</a>"
    form `bodyContains` "GPG key: <a href=\"https://example.org/key.asc\" target=\"_blank\">0000 1111</a>"
    sameHostForm <- request "/report" [("Host", "Example.org")] id
    sameHostForm `bodyContains` "SimpleX: <a href=\"https://simplex.chat/contact#/?v=1&amp;smp=address\" target=\"_blank\">open address</a>"
    sameHostForm `bodyContains` "GPG key: <a href=\"https://example.org/key.asc\">0000 1111</a>"
    lookup "Content-Security-Policy" (H1.responseHeaders form) `shouldSatisfy` isJust
    lookup "Referrer-Policy" (H1.responseHeaders form) `shouldBe` Just "same-origin"

    forM_ [linkStr, fullStr] $ \l -> do
      linkForm <- get $ linkQuery l
      H1.responseStatus linkForm `shouldBe` N.ok200
      linkForm `bodyContains` (">\n" <> html l <> "</textarea>")
      linkForm `bodyLacks` "alice"

    missing <- get $ linkQuery missingStr
    H1.responseStatus missing `shouldBe` N.notFound404
    missing `bodyContains` "This link does not exist on this server."
    invalid <- get "/report?link=https%3A%2F%2Fexample.com%2F%3Cb%3E"
    H1.responseStatus invalid `shouldBe` N.badRequest400
    invalid `bodyContains` "Only links of SimpleX addresses, groups and channels are accepted."
    invalid `bodyContains` "https://example.com/&lt;b&gt;</textarea>"

    forbidden <- request "/report" [("Origin", "https://example.com")] $ H1.urlEncodedBody $ reportParams [linkStr]
    H1.responseStatus forbidden `shouldBe` N.forbidden403
    plain <- request "/report" [("Content-Type", "text/plain")] $ \req -> req {H1.method = "POST", H1.requestBody = H1.RequestBodyBS "links=x"}
    H1.responseStatus plain `shouldBe` N.unsupportedMediaType415
    large <- post [("links", B.replicate 70000 'a')]
    H1.responseStatus large `shouldBe` N.requestEntityTooLarge413
    noLink <- post $ reportParams [" ", ""]
    noLink `bodyContains` "Enter a link."
    noReason <- post [("links", linkStr), ("comment", "kept <comment>")]
    H1.responseStatus noReason `shouldBe` N.badRequest400
    noReason `bodyContains` "Choose a reason."
    noReason `bodyContains` (html linkStr <> "</textarea>")
    noReason `bodyContains` "kept &lt;comment&gt;</textarea>"
    invalidLinks <- post $ reportParams [linkStr, "https://example.com", "<b>"]
    H1.responseStatus invalidLinks `shouldBe` N.badRequest400
    invalidLinks `bodyContains` "Only links of SimpleX addresses, groups and channels are accepted: https://example.com, &lt;b&gt;"
    tooMany <- post $ reportParams $ map (buildBytes . strEncode . testLink) [1 .. maxReportLinks + 1]
    H1.responseStatus tooMany `shouldBe` N.badRequest400
    tooMany `bodyContains` "Up to 20 links can be sent at once, there are 21."
    let shortLines = take 16000 $ B.pack <$> replicateM 3 ['a' .. 'z']
        largeForm links = timeout 500000 $ request "/report" [("Content-Type", "application/x-www-form-urlencoded")] $ \req ->
          req {H1.method = "POST", H1.requestBody = H1.RequestBodyBS $ "links=" <> links}
    manyLines <- largeForm $ B.unlines shortLines
    (H1.responseStatus <$> manyLines) `shouldBe` Just N.badRequest400
    forM_ manyLines (`bodyContains` "Up to 20 links can be sent at once, there are 16000.")
    notText <- largeForm $ B.replicate 65000 '\255'
    (H1.responseStatus <$> notText) `shouldBe` Just N.badRequest400
    forM_ notText (`bodyContains` "The report is not valid UTF-8 text.")
    commentNotText <- post [("links", linkStr), ("reason", "spam"), ("comment", "\255")]
    H1.responseStatus commentNotText `shouldBe` N.badRequest400
    commentNotText `bodyContains` (html linkStr <> "</textarea>")
    longLinkForm <- get $ linkQuery longStr
    H1.responseStatus longLinkForm `shouldBe` N.badRequest400
    longLink <- post $ reportParams [longStr]
    H1.responseStatus longLink `shouldBe` N.badRequest400
    longLink `bodyContains` "Only links of SimpleX addresses, groups and channels are accepted"
    longComment <- post [("links", linkStr), ("reason", "spam"), ("comment", B.replicate (maxCommentLength + 1) 'a')]
    H1.responseStatus longComment `shouldBe` N.badRequest400
    recipientReportedQueue st contactId `shouldReturn` Nothing

    sent <- post $ reportParams [linkStr, linkStr]
    H1.responseStatus sent `shouldBe` N.ok200
    sent `bodyContains` "<p class=\"reports-text\">Thank you for your report.</p>"
    sent `bodyLacks` html linkStr
    rqId <- reportedQueueIdOf st contactId
    reportCounts st rqId `shouldReturn` Just (RLNew, 1, 1)
    reportComments <$> queueReports st rqId `shouldReturn` ["<script>alert(1)</script>"]
    withoutNul <- post [("links", linkStr), ("reason", "other"), ("comment", "a\0b\r\nc")]
    withoutNul `bodyContains` ">Report sent</h1>"
    take 1 . reportComments <$> queueReports st rqId `shouldReturn` ["ab\nc"]
    notSent <- post $ reportParams [missingStr]
    H1.responseStatus notSent `shouldBe` N.notFound404
    notSent `bodyContains` "This link does not exist on this server."

    runReaderT (blockSenderQueue (shortLinkId group) $ withoutNotice BRContent) env >>= (`shouldSatisfy` isRight) . first (const ())
    blocked <- get $ linkQuery groupStr
    H1.responseStatus blocked `shouldBe` N.ok200
    blocked `bodyContains` ">Connection blocked</h1>"
    blocked `bodyContains` "Connection is already blocked by server operator: Content violates conditions of use."
    blocked `bodyContains` "#preventing-server-abuse-without-compromising-e2e-encryption\" target=\"_blank\">How it works</a>"
    blocked `bodyLacks` "value=\"spam\""

    results <- post $ reportParams $ [linkStr, fullStr, groupStr, missingStr] <> map (buildBytes . strEncode . testLink) [2 .. 7]
    H1.responseStatus results `shouldBe` N.ok200
    results `bodyContains` ">Report sent</h1>"
    results `bodyContains` "<p class=\"reports-text\">Thank you for your report.</p>"
    results `bodyContains` (html fullStr <> "</span><span class=\"reports-meta\">Report sent</span>")
    results `bodyContains` (html groupStr <> "</span><span class=\"reports-meta\">Connection is already blocked by server operator: Content violates conditions of use.</span>")
    results `bodyContains` (html missingStr <> "</span><span class=\"reports-meta\">This link does not exist on this server.</span>")
    reportCounts st rqId `shouldReturn` Just (RLNew, 3, 3)
    recipientReportedQueue st groupId `shouldReturn` Nothing
    noneSent <- post $ reportParams [groupStr, missingStr]
    noneSent `bodyContains` ">Report not sent</h1>"
    noneSent `bodyLacks` "Thank you"
  withReportsApp env w {contacts = Nothing} $ \_ request ->
    request "/report" [] id >>= (`bodyLacks` "Contact the operator")

testReportConfirmation :: HasTestEnv => AStoreType -> IO ()
testReportConfirmation msType = withReportsServer msType $ \env w -> withLinkAgent $ \a -> do
  contact <- createContactLink a contactData
  let confirmation = "<p class=\"reports-text\">Received &amp; queued: &lt;b&gt;1&lt;/b&gt;</p>"
      reportParams ls = [("links", B.intercalate "\r\n" ls), ("reason", "spam")]
  withReportsApp env w {reportConfirmation = "Received & queued: <b>1</b>"} $ \port request -> do
    let post params = request "/report" [("Origin", "http://127.0.0.1:" <> B.pack (show port))] $ H1.urlEncodedBody params
    one <- post $ reportParams [buildBytes $ strEncode contact]
    one `bodyContains` confirmation
    several <- post $ reportParams [buildBytes $ strEncode contact, buildBytes . strEncode $ testLink 1]
    several `bodyContains` (confirmation <> "<ul class=\"reports-list\">")
    forM_ [one, several] (`bodyLacks` "Thank you")

testAcceptReports :: HasTestEnv => AStoreType -> IO ()
testAcceptReports msType =
  withReportsServerCfg msType (\cfg' -> cfg' {acceptReports = False, controlPort = Just cpPort, controlPortUserAuth = Just "user"}) $ \env w -> withReportsApp env w $ \port request -> do
    let status path changeRequest = H1.responseStatus <$> request path [("Origin", "http://127.0.0.1:" <> B.pack (show port))] changeRequest
        reportStatuses = mapM (status "/report") [id, \req -> req {H1.method = "HEAD"}, H1.urlEncodedBody [("reason", "spam")]]
        adminStatus = status ("/admin?token=" <> testPageToken) id
        setReports cmd = controlPortCommands cpPort ["auth user", cmd]
    reportStatuses `shouldReturn` replicate 3 N.notFound404
    responseText <$> request "/report" [] id `shouldReturn` "static file"
    adminStatus `shouldReturn` N.ok200
    setReports "reports on" `shouldReturn` ["Current role is CPRUser", "ok, reports about links are accepted until restart"]
    reportStatuses `shouldReturn` [N.ok200, N.ok200, N.badRequest400]
    setReports "reports off" `shouldReturn` ["Current role is CPRUser", "ok, reports about links are not accepted until restart"]
    reportStatuses `shouldReturn` replicate 3 N.notFound404
    adminStatus `shouldReturn` N.ok200
  where
    cpPort = testServerPort 8

testAdminPage :: HasTestEnv => AStoreType -> IO ()
testAdminPage msType = withReportsServer msType $ \env w -> withLinkAgent $ \a -> do
  contact <- createContactLink a contactData
  let st = msgStore env
      adminPath = "/admin?token=" <> testPageToken
      jsonBody cmd req = req {H1.method = "POST", H1.requestBody = H1.RequestBodyLBS $ J.encode (cmd :: AdminCommand)}
      jsonHeader = ("Content-Type", "application/json")
      isStatic r = do
        H1.responseStatus r `shouldBe` N.notFound404
        responseText r `shouldBe` "static file"
  sendReports st (Just BRSpam) [CLShort contact] `shouldReturn` [RRAccepted]
  withReportsApp env w $ \_ request -> do
    let post headers cmd = do
          r <- request adminPath (jsonHeader : headers) $ jsonBody cmd
          H1.responseStatus r `shouldBe` N.ok200
          either error pure $ J.eitherDecode $ H1.responseBody r
    forM_ ["/admin", "/admin?token=", "/admin?token=wrong-page-token-1"] $ \path -> do
      request path [] id >>= isStatic
      request path [jsonHeader] (jsonBody $ ACLogin testAdminPassword) >>= isStatic
    adminPage <- request adminPath [] id
    H1.responseStatus adminPage `shouldBe` N.ok200
    adminPage `bodyContains` "<script src=\"/media/admin.js\"></script>"
    adminPage `bodyContains` "data-max-comment=\"1000\""
    adminPage `bodyLacks` "alice"
    forM_ [(adminPath, N.ok200), ("/report", N.ok200), ("/report?link=x", N.badRequest400)] $ \(path, status) -> do
      headers <- request path [] $ \req -> req {H1.method = "HEAD"}
      (H1.responseStatus headers, responseText headers) `shouldBe` (status, "")
      withBody <- request path [] id
      H1.responseStatus withBody `shouldBe` status
      responseText withBody `shouldNotBe` ""
    badCommand <- request adminPath [jsonHeader] $ \req -> req {H1.method = "POST", H1.requestBody = H1.RequestBodyBS "{\"type\":\"unknown\"}"}
    H1.responseStatus badCommand `shouldBe` N.badRequest400
    longLinkCommand <- request adminPath [jsonHeader] $ jsonBody $ ACSession $ ACGetLinks [linkWithData $ T.replicate maxLinkLength "a"]
    H1.responseStatus longLinkCommand `shouldBe` N.badRequest400
    formCommand <- request adminPath [] $ H1.urlEncodedBody [("command", "login")]
    H1.responseStatus formCommand `shouldBe` N.unsupportedMediaType415
    forbidden <- request adminPath [jsonHeader, ("Origin", "https://example.com")] $ jsonBody $ ACLogin testAdminPassword
    H1.responseStatus forbidden `shouldBe` N.forbidden403
    post [] (ACSession $ ACGetList RLNew Nothing) `shouldReturn` ARError AESession
    post [] (ACLogin "wrong password") `shouldReturn` ARError AELogin
    ARLoggedIn token <- post [] $ ACLogin testAdminPassword
    let authorization = [("Authorization", "Bearer " <> buildBytes (strEncode token))]
        cmd = post authorization . ACSession
    ARLinks counts [AdminLink {link}] (Just 3) <- cmd $ ACGetList RLNew Nothing
    (counts, link) `shouldBe` (noReportCounts {countNew = 1}, CLShort contact)
    post [] (ACSession $ blockLink (CLShort contact) (withWeekNotice BRSpam) "") `shouldReturn` ARError AESession
    queueStatusOf st contact `shouldReturn` EntityActive
    cmd (blockLink (CLShort contact) (withWeekNotice BRSpam) "") `shouldReturn` linksAdded
    blockId <- newestReportId st contact
    queueStatusOf st contact `shouldReturn` EntityBlocked (withWeekNotice BRSpam)
    ARReport (blockId', _) [AdminLink {link = blockedLink}] (Just 2) <- cmd (ACGetReport blockId)
    (blockId', blockedLink) `shouldBe` (blockId, CLShort contact)
    post authorization ACLogout `shouldReturn` AROk
    cmd (ACGetList RLNew Nothing) `shouldReturn` ARError AESession
  withReportsApp env w {adminPageToken = Nothing} $ \_ request -> do
    r <- request "/admin" [] id
    H1.responseStatus r `shouldBe` N.ok200
  withReportsApp env w {adminPassword = Nothing} $ \_ request ->
    request adminPath [] id >>= isStatic
  serverStarted <- newEmptyTMVarIO
  withReportsApp env w {serverStarted} $ \_ request -> do
    forM_ [id, jsonBody $ ACLogin testAdminPassword] $ \changeRequest ->
      request adminPath [jsonHeader] changeRequest >>= (`shouldBe` N.serviceUnavailable503) . H1.responseStatus
    request "/admin" [] id >>= isStatic
    request "/report" [] id >>= (`shouldBe` N.ok200) . H1.responseStatus
