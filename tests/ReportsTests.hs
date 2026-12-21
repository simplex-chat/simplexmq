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

module ReportsTests (reportsTests) where

import AgentTests.FunctionalAPITests (runRight, withAgent)
import qualified Codec.Compression.Zstd as Z1
import Control.Concurrent (threadDelay)
import Control.Concurrent.STM
import Control.Monad
import Control.Monad.Reader (runReaderT)
import CoreTests.MsgStoreTests (testNewQueueRec, testSMTStoreConfig, withMsgStore)
import Crypto.Random (ChaChaDRG)
import Data.Bifunctor (first)
import Data.ByteString.Char8 (ByteString)
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy.Char8 as LB
import qualified Data.ByteString.Short as SB
import Data.Either (isLeft)
import Data.Int (Int64)
import qualified Data.Map.Strict as M
import Data.Maybe (isJust, maybeToList)
import Data.Text (Text)
import Data.Text.Encoding (encodeUtf8)
import qualified Network.HTTP.Client as H1
import qualified Network.HTTP.Types as N
import Network.Wai (responseLBS)
import Network.Wai.Handler.Warp (testWithApplication)
import SMPAgentClient (agentCfg, initAgentServers, testDB, testSMPServer)
import SMPClient (AServerConfig (..), cfgMS, serverBracket, testPort)
import Simplex.Messaging.Agent (AgentClient, createConnection)
import Simplex.Messaging.Agent.Protocol (AConnShortLink (..), ConnShortLink (..), CreatedConnLink (..), LinkKey (..), SConnectionMode (..), ShortLinkScheme (..), UserConnLinkData (..), UserContactData (..), UserLinkData (..))
import Simplex.Messaging.Client (data NRMInteractive)
import Simplex.Messaging.Compression (compressionLevel)
import qualified Simplex.Messaging.Crypto as C
import qualified Simplex.Messaging.Crypto.Ratchet as CR
import Simplex.Messaging.Encoding.String
import Simplex.Messaging.Protocol (BlockingInfo (..), BlockingReason (..), EntityId (..), ErrorType (..), QueueMode (..), RecipientId, SParty (..), SubscriptionMode (..))
import Simplex.Messaging.Server (BlockQueueError (..), blockSenderQueue, runSMPServerEnv, unblockSenderQueue)
import Simplex.Messaging.Server.Env.STM (AStoreType (..), Env, ServerConfig (..), msgStore, newEnv, readWriteQueueStore)
import Simplex.Messaging.Server.MsgStore.STM (STMMsgStore)
import Simplex.Messaging.Server.MsgStore.Types
import Simplex.Messaging.Server.QueueStore
import Simplex.Messaging.Server.QueueStore.STM (setStoreLog)
import Simplex.Messaging.Server.QueueStore.Types
import Simplex.Messaging.Server.Reports
import Simplex.Messaging.Server.StoreLog (StoreLogRecord (..))
import Simplex.Messaging.Server.Web (EmbeddedContent (..))
import Simplex.Messaging.Server.Web.Reports
import Simplex.Messaging.SystemTime
import Simplex.Messaging.Transport (TLS, transport)
import Simplex.Messaging.Util (safeDecodeUtf8, tshow)
import Test.Hspec hiding (fit, it)
import UnliftIO.Exception (bracket)
import Util
import Web.Embedded (embeddedContent)
#if defined(dbServerPostgres)
import CoreTests.MsgStoreTests (testPostgresStoreConfig)
import SMPClient (postgresStoreType)
#endif

reportsTests :: Spec
reportsTests = do
  it "should encode and parse store log records" testRecordEncoding
  it "should restore reports from store log after restart" testStoreLogRestart
  describe "memory store" $ do
    storeTests testSMTStoreConfig
    serverTests $ ASType SQSMemory SMSMemory
#if defined(dbServerPostgres)
  describe "postgres store" $ do
    storeTests testPostgresStoreConfig
    serverTests postgresStoreType
#endif
  where
    storeTests :: MsgStoreClass s => (HasTestEnv => MsgStoreConfig s) -> Spec
    storeTests c = do
      it "should move queues between report lists" $ withMsgStore c testReportLists
      it "should keep the latest reports of a queue" $ withMsgStore c testReportLimit
      it "should refuse new queues above the limit of pending queues" $ withMsgStore c testPendingLimit
    serverTests msType = do
      it "should read link content" $ testLinkContent msType
      it "should accept reports and process admin commands" $ testAdminCommands msType
      it "should serve report and admin pages" $ testPages msType
      it "should apply control port blocks to reports and keep reports of deleted queues" $ testControlPort msType

testAdminPassword :: ByteString
testAdminPassword = "test admin password"

testLink :: HasTestEnv => Int -> AConnShortLink
testLink n = ACSL SCMInvitation $ CSLInvitation SLSServer testSMPServer (EntityId $ SB.toShort $ "link " <> B.pack (show n)) (LinkKey "link key")

queueReport :: Maybe BlockingReason -> Text -> Int64 -> QueueReport
queueReport reason comment t = QueueReport {reason, comment, reportedAt = RoundedSystemTime t}

seconds :: Int64 -> SystemSeconds
seconds = RoundedSystemTime

reportComments :: [QueueReport] -> [Text]
reportComments = map (\QueueReport {comment} -> comment)

storeResult :: Show e => IO (Either e a) -> IO a
storeResult = (>>= either (error . show) pure)

reportedQueue :: forall s. MsgStoreClass s => s -> ReportedQueueId -> IO (Maybe ReportedQueue)
reportedQueue st = storeResult . getReportedQueue @(StoreQueue s) (queueStore st)

recipientReportedQueue :: forall s. MsgStoreClass s => s -> RecipientId -> IO (Maybe ReportedQueue)
recipientReportedQueue st = storeResult . getRecipientReportedQueue @(StoreQueue s) (queueStore st)

reportedQueueIdOf :: MsgStoreClass s => s -> RecipientId -> IO ReportedQueueId
reportedQueueIdOf st rId =
  recipientReportedQueue st rId >>= \case
    Just ReportedQueue {reportedQueueId} -> pure reportedQueueId
    Nothing -> error $ "no reported queue for " <> show rId

queueReports :: forall s. MsgStoreClass s => s -> ReportedQueueId -> IO [QueueReport]
queueReports st = storeResult . getQueueReports @(StoreQueue s) (queueStore st)

reportLists :: forall s. MsgStoreClass s => s -> IO (M.Map ReportList [ReportedQueueId])
reportLists st = do
  lists <- forM [minBound .. maxBound] $ \l -> (l,) . map (\ReportedQueue {reportedQueueId} -> reportedQueueId) <$> storeResult (getReportedQueues @(StoreQueue s) (queueStore st) l 100)
  counts <- storeResult $ getReportCounts @(StoreQueue s) (queueStore st)
  let lists' = M.fromList $ filter (not . null . snd) lists
  M.map length lists' `shouldBe` counts
  pure lists'

setStatus :: forall s. MsgStoreClass s => s -> ReportedQueueId -> ReportStatus -> Int64 -> IO ()
setStatus st rqId status t = storeResult $ setReportStatus @(StoreQueue s) (queueStore st) rqId status (seconds t)

newQueue :: MsgStoreClass s => s -> TVar ChaChaDRG -> IO (StoreQueue s)
newQueue st g = testNewQueueRec g QMContact >>= storeResult . uncurry (addQueue st)

testRecordEncoding :: HasTestEnv => IO ()
testRecordEncoding = do
  let l = testLink 1
      rId = EntityId "abcd"
      records =
        [ AddReport 5 (Just rId) l $ queueReport (Just BRSpam) "spam" 1000,
          AddReport 5 (Just rId) l $ queueReport (Just BRContent) "" 1001,
          AddReport 5 Nothing l $ queueReport Nothing "quote \" newline \n unicode \1076 spaces  " 1002,
          SetReportStatus 5 RSNew (seconds 1003) 1 1,
          SetReportStatus 5 RSReview (seconds 1004) 2 0,
          SetReportStatus 5 (RSBlocked BRSpam) (seconds 1005) 3 0,
          SetReportStatus 5 (RSBlocked BRContent) (seconds 1006) 4 0,
          SetReportStatus 5 RSDismissed (seconds 1007) 250 0,
          SetReportStatus 5 RSUnblocked (seconds 1008) 250 7,
          DeleteReports 5
        ]
  forM_ records $ \r -> do
    let s = strEncode r
    strEncode <$> (strDecode s :: Either String StoreLogRecord) `shouldBe` Right s
    s `shouldSatisfy` B.notElem '\n'
  strEncode (SetReportStatus 5 (RSBlocked BRContent) (seconds 1006) 4 2) `shouldBe` "RSTATUS 5 blocked=content 1006 4 2"
  strEncode (AddReport 5 (Just rId) l $ queueReport Nothing "a \"b\"" 1002) `shouldBe` "REPORT 5 YWJjZA== " <> strEncode l <> " other 1002 \"a \\\"b\\\"\""
  strEncode (AddReport 5 Nothing l $ queueReport Nothing "" 1002) `shouldBe` "REPORT 5  " <> strEncode l <> " other 1002 \"\""
  strEncode (DeleteReports 5) `shouldBe` "RDELETE 5"

testReportLists :: forall s. (HasTestEnv, MsgStoreClass s) => s -> IO ()
testReportLists st = do
  g <- C.newRandom
  q1 <- newQueue st g
  q2 <- newQueue st g
  let qs = queueStore st
      rId1 = recipientId q1
      rId2 = recipientId q2
      l1 = testLink 1
      l2 = testLink 2
  reportLists st `shouldReturn` M.empty
  storeResult $ addQueueReport qs q1 l1 $ queueReport (Just BRSpam) "first" 1000
  storeResult $ addQueueReport qs q1 l1 $ queueReport Nothing "second" 1001
  storeResult $ addQueueReport qs q2 l2 $ queueReport (Just BRContent) "" 1002
  rq1 <- reportedQueueIdOf st rId1
  rq2 <- reportedQueueIdOf st rId2
  rq2 `shouldSatisfy` (> rq1)
  reportLists st `shouldReturn` M.fromList [(RLNew, [rq2, rq1])]
  let reported1 = ReportedQueue {reportedQueueId = rq1, queueRecipientId = Just rId1, link = l1, reportStatus = RSNew, statusAt = seconds 1000, reportCount = 2, newReportCount = 2}
  reportedQueue st rq1 `shouldReturn` Just reported1
  recipientReportedQueue st rId1 `shouldReturn` Just reported1
  reportComments <$> queueReports st rq1 `shouldReturn` ["second", "first"]
  setStatus st rq1 RSReview 1010
  setStatus st rq2 (RSBlocked BRContent) 1011
  reportLists st `shouldReturn` M.fromList [(RLReview, [rq1]), (RLBlocked, [rq2])]
  setStatus st rq1 RSDismissed 1020
  setStatus st rq2 RSUnblocked 1021
  reportLists st `shouldReturn` M.fromList [(RLProcessed, [rq2, rq1])]
  storeResult $ addQueueReport qs q1 l1 $ queueReport (Just BRSpam) "again" 1030
  reportedQueue st rq1 `shouldReturn` Just reported1 {reportStatus = RSDismissed, statusAt = seconds 1020, reportCount = 3, newReportCount = 1}
  reportLists st `shouldReturn` M.fromList [(RLReported, [rq1]), (RLProcessed, [rq2])]
  setStatus st rq1 RSDismissed 1040
  reportedQueue st rq1 `shouldReturn` Just reported1 {reportStatus = RSDismissed, statusAt = seconds 1040, reportCount = 3, newReportCount = 0}
  reportLists st `shouldReturn` M.fromList [(RLProcessed, [rq1, rq2])]
  void $ storeResult $ deleteQueue st q2
  reportedQueue st rq2 `shouldReturn` Just ReportedQueue {reportedQueueId = rq2, queueRecipientId = Nothing, link = l2, reportStatus = RSUnblocked, statusAt = seconds 1021, reportCount = 1, newReportCount = 0}
  recipientReportedQueue st rId2 `shouldReturn` Nothing
  reportComments <$> queueReports st rq2 `shouldReturn` [""]
  storeResult $ deleteQueueReports @(StoreQueue s) qs rq1
  reportedQueue st rq1 `shouldReturn` Nothing
  recipientReportedQueue st rId1 `shouldReturn` Nothing
  queueReports st rq1 `shouldReturn` []
  deleteQueueReports @(StoreQueue s) qs rq1 `shouldReturn` Left AUTH
  setReportStatus @(StoreQueue s) qs rq1 RSReview (seconds 1050) `shouldReturn` Left AUTH
  reportLists st `shouldReturn` M.fromList [(RLProcessed, [rq2])]
  storeResult $ addQueueReport qs q1 l1 $ queueReport Nothing "after deletion" 1060
  rq1' <- reportedQueueIdOf st rId1
  rq1' `shouldSatisfy` (> rq2)
  reportLists st `shouldReturn` M.fromList [(RLNew, [rq1']), (RLProcessed, [rq2])]

testReportLimit :: (HasTestEnv, MsgStoreClass s) => s -> IO ()
testReportLimit st = do
  g <- C.newRandom
  q <- newQueue st g
  let rId = recipientId q
  forM_ [1 .. maxQueueReports + 5] $ \i -> storeResult $ addQueueReport (queueStore st) q (testLink 1) $ queueReport Nothing (tshow i) (1000 + fromIntegral i)
  Just ReportedQueue {reportedQueueId, reportCount, newReportCount} <- recipientReportedQueue st rId
  (reportCount, newReportCount) `shouldBe` (maxQueueReports + 5, maxQueueReports + 5)
  reportComments <$> queueReports st reportedQueueId `shouldReturn` map tshow [maxQueueReports + 5, maxQueueReports + 4 .. 6]

testPendingLimit :: (HasTestEnv, MsgStoreClass s) => s -> IO ()
testPendingLimit st = do
  g <- C.newRandom
  let qs = queueStore st
      r = queueReport (Just BRSpam) "" 1000
  q1 : _ <- forM [1 .. maxPendingQueues] $ \i -> do
    q <- newQueue st g
    storeResult $ addQueueReport qs q (testLink i) r
    pure q
  q0 <- newQueue st g
  addQueueReport qs q0 (testLink 0) r `shouldReturn` Left QUOTA
  recipientReportedQueue st (recipientId q0) `shouldReturn` Nothing
  storeResult $ addQueueReport qs q1 (testLink 1) r
  rq1 <- reportedQueueIdOf st $ recipientId q1
  setStatus st rq1 RSReview 1001
  addQueueReport qs q0 (testLink 0) r `shouldReturn` Left QUOTA
  setStatus st rq1 RSDismissed 1002
  storeResult $ addQueueReport qs q0 (testLink 0) r
  fmap (\ReportedQueue {reportStatus} -> reportStatus) <$> recipientReportedQueue st (recipientId q0) `shouldReturn` Just RSNew
  addQueueReport qs q1 (testLink 1) r `shouldReturn` Right ()

testStoreLogRestart :: HasTestEnv => IO ()
testStoreLogRestart = do
  g <- C.newRandom
  (q1, q2, q3, rq1, rq2, rq3) <- withStoreLog $ \st -> do
    let qs = queueStore st
    q1 <- newQueue st g
    q2 <- newQueue st g
    q3 <- newQueue st g
    forM_ [1 .. maxQueueReports + 5] $ \i -> storeResult $ addQueueReport qs q1 (testLink 1) $ queueReport (Just BRSpam) (tshow i) (1000 + fromIntegral i)
    rq1 <- reportedQueueIdOf st $ recipientId q1
    setStatus st rq1 RSDismissed 2000
    storeResult $ addQueueReport qs q1 (testLink 1) $ queueReport Nothing "after review" 2001
    storeResult $ addQueueReport qs q2 (testLink 2) $ queueReport (Just BRContent) "blocked queue" 2002
    rq2 <- reportedQueueIdOf st $ recipientId q2
    setStatus st rq2 (RSBlocked BRContent) 2003
    void $ storeResult $ deleteQueue st q2
    storeResult $ addQueueReport qs q3 (testLink 3) $ queueReport Nothing "deleted reports" 2004
    rq3 <- reportedQueueIdOf st $ recipientId q3
    storeResult $ deleteQueueReports @(StoreQueue STMMsgStore) qs rq3
    pure (q1, q2, q3, rq1, rq2, rq3)
  replicateM_ 2 $ withStoreLog $ \st -> do
    reportedQueue st rq1 `shouldReturn` Just ReportedQueue {reportedQueueId = rq1, queueRecipientId = Just (recipientId q1), link = testLink 1, reportStatus = RSDismissed, statusAt = seconds 2000, reportCount = maxQueueReports + 6, newReportCount = 1}
    reportedQueueIdOf st (recipientId q1) `shouldReturn` rq1
    reportComments <$> queueReports st rq1 `shouldReturn` "after review" : map tshow [maxQueueReports + 5, maxQueueReports + 4 .. 7]
    reportedQueue st rq2 `shouldReturn` Just ReportedQueue {reportedQueueId = rq2, queueRecipientId = Nothing, link = testLink 2, reportStatus = RSBlocked BRContent, statusAt = seconds 2003, reportCount = 1, newReportCount = 0}
    reportComments <$> queueReports st rq2 `shouldReturn` ["blocked queue"]
    isLeft <$> getQueueRec st SRecipient (recipientId q2) `shouldReturn` True
    recipientReportedQueue st (recipientId q2) `shouldReturn` Nothing
    reportedQueue st rq3 `shouldReturn` Nothing
    recipientReportedQueue st (recipientId q3) `shouldReturn` Nothing
  withStoreLog $ \st -> do
    q4 <- newQueue st g
    storeResult $ addQueueReport (queueStore st) q4 (testLink 4) $ queueReport Nothing "after restart" 3000
    reportedQueueIdOf st (recipientId q4) >>= (`shouldSatisfy` (> rq2))
  where
    withStoreLog :: (STMMsgStore -> IO a) -> IO a
    withStoreLog action = withMsgStore' $ \st -> do
      sl <- readWriteQueueStore False (mkQueue st) (testPath "smp-server-store.log") (queueStore st)
      setStoreLog (queueStore st) sl
      action st
    withMsgStore' :: (STMMsgStore -> IO a) -> IO a
    withMsgStore' = bracket (newMsgStore testSMTStoreConfig) closeMsgStore

withReportsServer :: HasTestEnv => AStoreType -> (forall s. MsgStoreClass s => Env s -> ReportsWeb -> IO a) -> IO a
withReportsServer msType test = case cfgMS msType of
  ASrvCfg _ _ cfg' -> do
    env <- newEnv cfg' {transports = [(testPort, transport @TLS, False)], dailyBlockQueueQuota = 3}
    w <- newReportsWeb (reportsHtml embeddedContent) (Just testAdminPassword)
    serverBracket (\started -> runSMPServerEnv started env Nothing) (threadDelay 10000) $ \_ -> test env w

withLinkAgent :: HasTestEnv => (AgentClient -> IO a) -> IO a
withLinkAgent = withAgent 1 agentCfg initAgentServers testDB

createContactLink :: AgentClient -> ByteString -> IO AConnShortLink
createContactLink a d = do
  let linkData = UserContactLinkData UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData d, ratchetKeys = Nothing}
  (_, CCLink _ (Just sl)) <- runRight $ createConnection a NRMInteractive 1 True True SCMContact (Just linkData) Nothing CR.IKPQOn False SMSubscribe
  pure $ ACSL SCMContact sl

createInvitationLink :: AgentClient -> ByteString -> IO AConnShortLink
createInvitationLink a d = do
  (_, CCLink _ (Just sl)) <- runRight $ createConnection a NRMInteractive 1 True True SCMInvitation (Just $ UserInvLinkData $ UserLinkData d) Nothing CR.IKUsePQ False SMSubscribe
  pure $ ACSL SCMInvitation sl

contactData :: ByteString
contactData = "{\"profile\":{\"displayName\":\"alice\",\"fullName\":\"Alice <A>\",\"shortDescr\":\"Short description\",\"image\":\"data:image/png;base64,iVBORw0KGgo=\"},\"message\":{\"type\":\"text\",\"text\":\"Welcome message\"},\"business\":false}"

contactContent :: LinkContent
contactContent =
  LinkContent
    { displayName = "alice",
      fullName = "Alice <A>",
      description = Just "Short description",
      image = Just "data:image/png;base64,iVBORw0KGgo=",
      message = Just "Welcome message"
    }

groupData :: ByteString
groupData = "{\"groupProfile\":{\"displayName\":\"team\",\"fullName\":\"\",\"description\":\"Group description\",\"image\":\"https://example.com/image.png\"},\"publicGroupData\":null}"

groupContent :: LinkContent
groupContent = LinkContent {displayName = "team", fullName = "", description = Just "Group description", image = Nothing, message = Nothing}

longDescription :: Text
longDescription = tshow [1 :: Int .. 200]

compressedData :: ByteString
compressedData = B.cons 'X' $ Z1.compress compressionLevel json
  where
    json = "{\"relayProfile\":{\"displayName\":\"relay\",\"description\":\"" <> encodeUtf8 longDescription <> "\"}}"

linkStateOf :: MsgStoreClass s => s -> AConnShortLink -> IO LinkState
linkStateOf st = storeResult . getLinkState st

testLinkContent :: HasTestEnv => AStoreType -> IO ()
testLinkContent msType = withReportsServer msType $ \env _ -> withLinkAgent $ \a -> do
  let contentOf l = (\LinkState {content} -> content) <$> linkStateOf (msgStore env) l
  (contentOf =<< createContactLink a contactData) `shouldReturn` Right contactContent
  (contentOf =<< createInvitationLink a contactData) `shouldReturn` Right contactContent
  (contentOf =<< createContactLink a groupData) `shouldReturn` Right groupContent
  (contentOf =<< createContactLink a compressedData) `shouldReturn` Right LinkContent {displayName = "relay", fullName = "", description = Just longDescription, image = Nothing, message = Nothing}
  (contentOf =<< createContactLink a "not json") >>= (`shouldSatisfy` isLeft)
  getLinkState (msgStore env) (testLink 1) >>= (`shouldSatisfy` isLeft)

queueStatusOf :: MsgStoreClass s => s -> AConnShortLink -> IO ServerEntityStatus
queueStatusOf st l = (\LinkState {queueStatus} -> queueStatus) <$> linkStateOf st l

queueIdOf :: MsgStoreClass s => s -> AConnShortLink -> IO RecipientId
queueIdOf st l = (\LinkState {queueId} -> queueId) <$> linkStateOf st l

testAdminCommands :: HasTestEnv => AStoreType -> IO ()
testAdminCommands msType = withReportsServer msType $ \env w -> withLinkAgent $ \a -> do
  let st = msgStore env
      sendReport l reason = processReport st ReportRequest {link = l, reason, comment = "comment"}
      admin = processAdminCommand w env
      blocked reason = EntityBlocked BlockingInfo {reason, notice = Nothing}
      listOf rqId = fmap reportList <$> reportedQueue st rqId
  contact <- createContactLink a contactData
  inv <- createInvitationLink a contactData
  group <- createContactLink a groupData
  contactId <- queueIdOf st contact
  invId <- queueIdOf st inv
  groupId <- queueIdOf st group
  sendReport contact (Just BRSpam) `shouldReturn` RRAccepted
  sendReport contact Nothing `shouldReturn` RRAccepted
  contactRq <- reportedQueueIdOf st contactId
  reportedQueue st contactRq >>= (`shouldSatisfy` \case Just ReportedQueue {link, reportStatus = RSNew, reportCount = 2, newReportCount = 2} -> link == contact; _ -> False)
  (\rs -> [reason | QueueReport {reason} <- rs]) <$> queueReports st contactRq `shouldReturn` [Nothing, Just BRSpam]
  admin Nothing (ACReview contactRq) `shouldReturn` ARError AESession
  admin (Just "unknown token") (ACReview contactRq) `shouldReturn` ARError AESession
  admin Nothing (ACLogin "wrong password") `shouldReturn` ARError AELogin
  ARLoggedIn token <- admin Nothing (ACLogin testAdminPassword)
  let cmd = admin (Just token)
  cmd (ACUnblock contactId) `shouldReturn` ARError (AEList RLNew)
  cmd (ACReview contactRq) `shouldReturn` ARReportStatus RSReview
  cmd (ACReview contactRq) `shouldReturn` ARError (AEList RLReview)
  cmd (ACBlock contactId BRContent) `shouldReturn` ARReportStatus (RSBlocked BRContent)
  queueStatusOf st contact `shouldReturn` blocked BRContent
  sendReport contact (Just BRSpam) `shouldReturn` RRBlocked BRContent
  cmd (ACBlock contactId BRSpam) `shouldReturn` ARError (AEList RLBlocked)
  cmd (ACDismiss contactRq) `shouldReturn` ARError (AEList RLBlocked)
  cmd (ACDelete contactRq) `shouldReturn` ARError (AEList RLBlocked)
  cmd (ACUnblock contactId) `shouldReturn` ARReportStatus RSUnblocked
  queueStatusOf st contact `shouldReturn` EntityActive
  listOf contactRq `shouldReturn` Just RLProcessed
  cmd (ACDismiss contactRq) `shouldReturn` ARError (AEList RLProcessed)
  sendReport contact Nothing `shouldReturn` RRAccepted
  reportedQueue st contactRq >>= (`shouldSatisfy` \case Just ReportedQueue {reportStatus = RSUnblocked, reportCount = 3, newReportCount = 1} -> True; _ -> False)
  listOf contactRq `shouldReturn` Just RLReported
  cmd (ACDismiss contactRq) `shouldReturn` ARReportStatus RSDismissed
  listOf contactRq `shouldReturn` Just RLProcessed
  cmd (ACDelete contactRq) `shouldReturn` ARReportsDeleted
  reportedQueue st contactRq `shouldReturn` Nothing
  recipientReportedQueue st contactId `shouldReturn` Nothing
  cmd (ACDelete contactRq) `shouldReturn` ARError AENotFound
  cmd (ACReview contactRq) `shouldReturn` ARError AENotFound
  cmd (ACBlock invId BRSpam) `shouldReturn` ARReportStatus (RSBlocked BRSpam)
  queueStatusOf st inv `shouldReturn` blocked BRSpam
  recipientReportedQueue st invId `shouldReturn` Nothing
  cmd (ACUnblock invId) `shouldReturn` ARReportStatus RSUnblocked
  queueStatusOf st inv `shouldReturn` EntityActive
  sendReport (testLink 1) Nothing `shouldReturn` RRNotHosted
  cmd (ACBlock (EntityId "unknown") BRSpam) `shouldReturn` ARError AENotFound
  cmd (ACBlock contactId BRSpam) `shouldReturn` ARReportStatus (RSBlocked BRSpam)
  cmd (ACBlock groupId BRSpam) `shouldReturn` ARError (AEQuota 3)
  queueStatusOf st group `shouldReturn` EntityActive
  sendReport group (Just BRSpam) `shouldReturn` RRAccepted
  groupRq <- reportedQueueIdOf st groupId
  (groupQueue, _) <- storeResult $ getQueueRec st SRecipient groupId
  void $ storeResult $ deleteQueue st groupQueue
  reportedQueue st groupRq >>= (`shouldSatisfy` \case Just ReportedQueue {queueRecipientId = Nothing, reportStatus = RSNew, reportCount = 1} -> True; _ -> False)
  cmd (ACReview groupRq) `shouldReturn` ARError AENotFound
  cmd (ACBlock groupId BRSpam) `shouldReturn` ARError AENotFound
  cmd (ACUnblock groupId) `shouldReturn` ARError AENotFound
  cmd (ACDismiss groupRq) `shouldReturn` ARReportStatus RSDismissed
  cmd (ACDelete groupRq) `shouldReturn` ARReportsDeleted
  reportedQueue st groupRq `shouldReturn` Nothing
  admin (Just token) ACLogout `shouldReturn` ARLoggedOut
  cmd (ACReview groupRq) `shouldReturn` ARError AESession

testControlPort :: HasTestEnv => AStoreType -> IO ()
testControlPort msType = withReportsServer msType $ \env w -> withLinkAgent $ \a -> do
  let st = msgStore env
      sendReport l = processReport st ReportRequest {link = l, reason = Just BRSpam, comment = "comment"}
      info = BlockingInfo {reason = BRSpam, notice = Nothing}
      block l = blockResult <$> runReaderT (blockSenderQueue (shortLinkId l) info) env
      unblock l = runReaderT (unblockSenderQueue $ shortLinkId l) env
      statusOf rqId = fmap (\rq@ReportedQueue {queueRecipientId, reportStatus} -> (isJust queueRecipientId, reportStatus, reportList rq)) <$> reportedQueue st rqId
      deleteQueueOf rId = storeResult (getQueueRec st SRecipient rId) >>= void . storeResult . deleteQueue st . fst
  contact <- createContactLink a contactData
  group <- createContactLink a groupData
  inv <- createInvitationLink a contactData
  contactId <- queueIdOf st contact
  groupId <- queueIdOf st group
  invId <- queueIdOf st inv
  sendReport contact `shouldReturn` RRAccepted
  contactRq <- reportedQueueIdOf st contactId
  block contact `shouldReturn` Right EntityActive
  statusOf contactRq `shouldReturn` Just (True, RSBlocked BRSpam, RLBlocked)
  sendReport contact `shouldReturn` RRBlocked BRSpam
  unblock contact `shouldReturn` Right (Right info)
  statusOf contactRq `shouldReturn` Just (True, RSUnblocked, RLProcessed)
  unblock contact `shouldReturn` Right (Left True)
  block group `shouldReturn` Right EntityActive
  queueStatusOf st group `shouldReturn` EntityBlocked info
  recipientReportedQueue st groupId `shouldReturn` Nothing
  deleteQueueOf contactId
  sendReport contact `shouldReturn` RRNotHosted
  statusOf contactRq `shouldReturn` Just (False, RSUnblocked, RLProcessed)
  fmap (\ReportedQueue {reportCount} -> reportCount) <$> reportedQueue st contactRq `shouldReturn` Just 1
  reportComments <$> queueReports st contactRq `shouldReturn` ["comment"]
  sendReport inv `shouldReturn` RRAccepted
  invRq <- reportedQueueIdOf st invId
  block inv `shouldReturn` Right EntityActive
  deleteQueueOf invId
  statusOf invRq `shouldReturn` Just (False, RSBlocked BRSpam, RLBlocked)
  ARLoggedIn token <- processAdminCommand w env Nothing (ACLogin testAdminPassword)
  processAdminCommand w env (Just token) (ACDelete invRq) `shouldReturn` ARReportsDeleted
  reportedQueue st invRq `shouldReturn` Nothing
  where
    blockResult = first $ \case
      BQEQuota n -> "quota " <> show n
      BQEStore e -> show e

testPages :: HasTestEnv => AStoreType -> IO ()
testPages msType = withReportsServer msType $ \env w -> withLinkAgent $ \a -> do
  contact <- createContactLink a contactData
  let st = msgStore env
      app = reportsMiddleware w env $ \_ respond -> respond $ responseLBS N.notFound404 [] "static file"
      linkStr = strEncode contact
      linkHtml = encodeUtf8 $ escapeHtml $ safeDecodeUtf8 linkStr
      linkQuery = "/report?link=" <> N.urlEncode True linkStr
  contactId <- queueIdOf st contact
  let queueStr = strEncode contactId
  testWithApplication (pure app) $ \port -> do
    manager <- H1.newManager H1.defaultManagerSettings
    let request path headers = do
          req <- H1.parseRequest $ "http://127.0.0.1:" <> show port <> B.unpack path
          pure req {H1.requestHeaders = headers, H1.redirectCount = 0}
        get path cookie = request path [("Cookie", c) | c <- maybeToList cookie] >>= (`H1.httpLbs` manager)
        origin = "http://127.0.0.1:" <> B.pack (show port)
        post path cookie params = do
          req <- request path (("Origin", origin) : [("Cookie", c) | c <- maybeToList cookie])
          H1.httpLbs (H1.urlEncodedBody params req) manager

    r1 <- get "/index.html" Nothing
    H1.responseStatus r1 `shouldBe` N.notFound404
    H1.responseBody r1 `shouldBe` "static file"

    r2 <- get "/report" Nothing
    H1.responseStatus r2 `shouldBe` N.ok200
    r2 `bodyContains` ">Report a link</h1>"
    r2 `bodyContains` "<input class=\"reports-input\" id=\"link\" name=\"link\" required>"
    lookup "Content-Security-Policy" (H1.responseHeaders r2) `shouldSatisfy` isJust

    r3 <- get linkQuery Nothing
    H1.responseStatus r3 `shouldBe` N.ok200
    r3 `bodyContains` linkHtml
    r3 `bodyContains` "value=\"spam\""
    r3 `bodyContains` "value=\"other\""
    r3 `bodyLacks` "alice"

    r4 <- get "/report?link=https%3A%2F%2Fexample.com" Nothing
    H1.responseStatus r4 `shouldBe` N.badRequest400
    r4 `bodyContains` "This is not a SimpleX short link."

    let reportParams = [("link", linkStr), ("reason", "spam"), ("comment", "<script>alert(1)</script>")]
    forbidden <- request "/report" [("Origin", "https://example.com")] >>= (`H1.httpLbs` manager) . H1.urlEncodedBody reportParams
    H1.responseStatus forbidden `shouldBe` N.forbidden403
    plain <- request "/report" [("Content-Type", "text/plain")] >>= \req -> H1.httpLbs req {H1.method = "POST", H1.requestBody = H1.RequestBodyBS "link=x"} manager
    H1.responseStatus plain `shouldBe` N.unsupportedMediaType415
    noReason <- post "/report" Nothing [("link", linkStr)]
    H1.responseStatus noReason `shouldBe` N.badRequest400
    noReason `bodyContains` "Choose a reason."
    recipientReportedQueue st contactId `shouldReturn` Nothing
    r5 <- post "/report" Nothing reportParams
    H1.responseStatus r5 `shouldBe` N.ok200
    r5 `bodyContains` "Thank you for your report, we will review it and act as appropriate."
    fmap reportList <$> recipientReportedQueue st contactId `shouldReturn` Just RLNew
    reportStr <- strEncode <$> reportedQueueIdOf st contactId
    let reportQuery = "/admin?report=" <> reportStr
    r6 <- post "/report" Nothing [("link", strEncode $ testLink 1), ("reason", "other")]
    H1.responseStatus r6 `shouldBe` N.notFound404
    r6 `bodyContains` "This link is not hosted on this server."

    r7 <- get "/admin" Nothing
    H1.responseStatus r7 `shouldBe` N.ok200
    r7 `bodyContains` "name=\"password\""
    get reportQuery Nothing >>= (`bodyContains` "name=\"password\"")
    wrongLogin <- post "/admin" Nothing [("command", "login"), ("password", "wrong password")]
    H1.responseStatus wrongLogin `shouldBe` N.forbidden403
    wrongLogin `bodyContains` "Wrong password."
    login <- post "/admin" Nothing [("command", "login"), ("password", testAdminPassword)]
    H1.responseStatus login `shouldBe` N.seeOther303
    lookup "Location" (H1.responseHeaders login) `shouldBe` Just "/admin"
    Just setCookie <- pure $ lookup "Set-Cookie" (H1.responseHeaders login)
    setCookie `shouldSatisfy` ("smp_admin=" `B.isPrefixOf`)
    setCookie `shouldSatisfy` ("; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=43200" `B.isSuffixOf`)
    let cookie = Just $ B.takeWhile (/= ';') setCookie

    r8 <- get "/admin" cookie
    H1.responseStatus r8 `shouldBe` N.ok200
    r8 `bodyContains` "New (1)"
    r8 `bodyContains` "Reported again (0)"
    r8 `bodyContains` linkHtml
    r8 `bodyContains` "1 report"
    r8 `bodyContains` "alice (Alice &lt;A&gt;)"
    r8 `bodyContains` "src=\"data:image/png;base64,iVBORw0KGgo=\""
    r8 `bodyContains` ("href=\"" <> reportQuery <> "\">Open reports</a>")
    r8 `bodyContains` ("<input type=\"hidden\" name=\"report\" value=\"" <> reportStr <> "\">")
    r8 `bodyContains` ("<input type=\"hidden\" name=\"queue\" value=\"" <> queueStr <> "\">")
    r8 `bodyLacks` "alert(1)"

    r9 <- get reportQuery cookie
    H1.responseStatus r9 `shouldBe` N.ok200
    r9 `bodyContains` "&lt;script&gt;alert(1)&lt;/script&gt;"
    r9 `bodyLacks` "<script>alert"
    r9 `bodyContains` encodeUtf8 "Spam · "
    r9 `bodyContains` "value=\"review\""

    unknownQueue <- get "/admin?report=999999" cookie
    H1.responseStatus unknownQueue `shouldBe` N.notFound404
    unknownQueue `bodyContains` "This queue has no reports."
    unknownQueue `bodyContains` "<a href=\"/admin?list=new\">Back</a>"

    r10 <- get linkQuery cookie
    r10 `bodyContains` "alice (Alice &lt;A&gt;)"
    r10 `bodyContains` "value=\"block\""

    block <- post "/admin" cookie [("command", "block"), ("queue", queueStr), ("link", linkStr), ("reason", "content"), ("return", "link")]
    H1.responseStatus block `shouldBe` N.seeOther303
    lookup "Location" (H1.responseHeaders block) `shouldBe` Just linkQuery
    queueStatusOf st contact `shouldReturn` EntityBlocked BlockingInfo {reason = BRContent, notice = Nothing}
    blockAgain <- post "/admin" cookie [("command", "block"), ("queue", queueStr), ("report", reportStr), ("reason", "content"), ("return", "report")]
    H1.responseStatus blockAgain `shouldBe` N.conflict409
    blockAgain `bodyContains` ("<a href=\"" <> reportQuery <> "\">Back</a>")

    r11 <- get linkQuery Nothing
    H1.responseStatus r11 `shouldBe` N.ok200
    r11 `bodyContains` ">Connection blocked</h1>"
    r11 `bodyContains` "Connection is blocked by server operator: Content violates conditions of use."
    r11 `bodyContains` "#preventing-server-abuse-without-compromising-e2e-encryption\">How it works</a>"
    r11 `bodyLacks` "value=\"spam\""

    r12 <- get "/admin?list=blocked" cookie
    r12 `bodyContains` "Blocked (1)"
    r12 `bodyContains` "value=\"unblock\""

    noSession <- post "/admin" Nothing [("command", "unblock"), ("queue", queueStr)]
    H1.responseStatus noSession `shouldBe` N.seeOther303
    queueStatusOf st contact `shouldReturn` EntityBlocked BlockingInfo {reason = BRContent, notice = Nothing}

    unblock <- post "/admin" cookie [("command", "unblock"), ("queue", queueStr), ("report", reportStr), ("return", "report")]
    H1.responseStatus unblock `shouldBe` N.seeOther303
    lookup "Location" (H1.responseHeaders unblock) `shouldBe` Just reportQuery
    queueStatusOf st contact `shouldReturn` EntityActive
    void $ post "/report" Nothing reportParams
    r13 <- get "/admin?list=reported" cookie
    r13 `bodyContains` "Reported again (1)"
    r13 `bodyContains` "2 reports, 1 since the review"

    delete <- post "/admin" cookie [("command", "delete"), ("report", reportStr), ("return", "report")]
    H1.responseStatus delete `shouldBe` N.seeOther303
    lookup "Location" (H1.responseHeaders delete) `shouldBe` Just "/admin?list=new"
    recipientReportedQueue st contactId `shouldReturn` Nothing

    logout <- post "/admin" cookie [("command", "logout")]
    H1.responseStatus logout `shouldBe` N.seeOther303
    lookup "Set-Cookie" (H1.responseHeaders logout) `shouldBe` Just "smp_admin=; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=0"
    r14 <- get "/admin" cookie
    r14 `bodyContains` "name=\"password\""
  where
    bodyContains r s = unless (s `B.isInfixOf` body r) $ expectationFailure $ "expected " <> show s <> " in:\n" <> B.unpack (body r)
    bodyLacks r s = when (s `B.isInfixOf` body r) $ expectationFailure $ "unexpected " <> show s <> " in:\n" <> B.unpack (body r)
    body = LB.toStrict . H1.responseBody
