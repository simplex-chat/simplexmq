{-# LANGUAGE CPP #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE StandaloneDeriving #-}
{-# LANGUAGE TypeApplications #-}
{-# OPTIONS_GHC -Wno-orphans #-}

module CoreTests.StoreLogTests where

import Control.Concurrent.STM
import Control.Monad
import CoreTests.MsgStoreTests
import Crypto.Random (ChaChaDRG)
import qualified Data.ByteString.Char8 as B
import Data.Either (partitionEithers)
import Data.List (sortOn)
import qualified Data.List.NonEmpty as L
import qualified Data.Map.Strict as M
import Data.Time.Clock (addUTCTime, getCurrentTime, nominalDay)
import Data.Time.Format (defaultTimeLocale, formatTime)
import qualified Data.X509 as X
import qualified Data.X509.Validation as XV
import SMPClient
import Simplex.FileTransfer.Protocol (FileInfo (..))
import Simplex.FileTransfer.Server.Store (FileRec (..), FileRecipient (..), FileStoreClass (..), RoundedFileTime, STMFileStore (..))
import Simplex.FileTransfer.Server.StoreLog (FileStoreLogRecord (..), readWriteFileStore, serverFileName)
import qualified Simplex.Messaging.Crypto as C
import Simplex.Messaging.Encoding.String
import Simplex.Messaging.Protocol
import Simplex.Messaging.Protocol.Types (ClientNotice (..))
import Simplex.Messaging.Server.Env.STM (readWriteQueueStore)
import Simplex.Messaging.Server.MsgStore.STM (STMMsgStore (..))
import Simplex.Messaging.Server.MsgStore.Types
import Simplex.Messaging.Server.QueueStore
import Simplex.Messaging.Server.QueueStore.STM (STMQueueStore (..))
import Simplex.Messaging.Server.QueueStore.Types
import Simplex.Messaging.Server.StoreLog
import Simplex.Messaging.SystemTime
import Simplex.Messaging.Transport (SMPServiceRole (..))
import Simplex.Messaging.Transport.Credentials (genCredentials)
import System.Directory (doesFileExist)
import System.FilePath ((</>))
import Test.Hspec hiding (fit, it)
import Util

#if defined(dbServerPostgres)
import Simplex.Messaging.Server.Main
#endif

testPublicAuthKey :: C.APublicAuthKey
testPublicAuthKey = C.APublicAuthKey C.SEd25519 (C.publicKey "MC4CAQAwBQYDK2VwBCIEIDfEfevydXXfKajz3sRkcQ7RPvfWUPoq6pu1TYHV1DEe")

data StoreLogTestCase r s = SLTC {name :: String, saved :: [r], state :: s, compacted :: [r]}

type SMPStoreLogTestCase = StoreLogTestCase StoreLogRecord (M.Map RecipientId QueueRec)

deriving instance Eq QueueRec

deriving instance Eq ServiceRec

deriving instance Eq StoreLogRecord

deriving instance Eq NtfCreds

storeLogTests :: Spec
storeLogTests =
  forM_ [QMMessaging, QMContact] $ \qm -> do
    g <- runIO C.newRandom
    ((rId, qr), ntfCreds, date, sr@ServiceRec {serviceId}) <- runIO $
      (,,,) <$> testNewQueueRec g qm <*> testNtfCreds g <*> getSystemDate <*> newTestServiceRec g
    ((rId', qr'), lnkId, qd) <- runIO $ do
      lnkId <- atomically $ EntityId <$> C.randomShortBytes 24 g
      let qd = (EncDataBytes "fixed data", EncDataBytes "user data")
      q <- testNewQueueRecData g qm (Just (lnkId, qd))
      pure (q, lnkId, qd)
    let pubKey = fst <$> atomically (C.generateAuthKeyPair C.SEd25519 g)
        rcvSr = sr {serviceRole = SRMessaging}
        blockedWithNotice = BlockingInfo {reason = BRContent, notice = Just ClientNotice {ttl = Just 86400}}
        report reason comment t = QueueReport {reason, comment, reportedAt = RoundedSystemTime t, fromAdmin = False}
        adminReport reason t = QueueReport {reason, comment = "", reportedAt = RoundedSystemTime t, fromAdmin = True}
        r1 = report (Just BRSpam) "first" 1000
        r2 = report Nothing "" 1001
        r3 = report (Just BRContent) "after review" 1003
        rq = newReportedQueue 1 rId qr testContactLink RSNew $ RoundedSystemTime 1000
        rqBlocked = rq {reportStatus = RSBlocked BRSpam, statusAt = RoundedSystemTime 1002, statusReportId = 1}
        rqReview = rq {reportStatus = RSReview, statusAt = RoundedSystemTime 1002}
        rq' = newReportedQueue 2 rId' qr' testContactLink RSNew $ RoundedSystemTime 1000
        createQueues = map (uncurry CreateQueue) $ sortOn fst [(rId, qr), (rId', qr')]
    newKeys <- runIO $ L.fromList <$> sequence [pubKey, pubKey]
    testSMPStoreLog
      ("SMP server store log, queueMode = " <> show qm)
      [ SLTC
          { name = "create new queue",
            saved = [CreateQueue rId qr],
            compacted = [CreateQueue rId qr],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "create new queue with link data",
            saved = [CreateQueue rId' qr'],
            compacted = [CreateQueue rId' qr'],
            state = M.fromList [(rId', qr')]
          },
        SLTC
          { name = "create new queue, add link data",
            saved = [CreateQueue rId' qr' {queueData = Nothing}, CreateLink rId' lnkId qd],
            compacted = [CreateQueue rId' qr'],
            state = M.fromList [(rId', qr')]
          },
        SLTC
          { name = "create new queue with link data, delete data",
            saved = [CreateQueue rId' qr', DeleteLink rId'],
            compacted = [CreateQueue rId' qr' {queueData = Nothing}],
            state = M.fromList [(rId', qr' {queueData = Nothing})]
          },
        SLTC
          { name = "secure queue",
            saved = [CreateQueue rId qr, SecureQueue rId testPublicAuthKey],
            compacted = [CreateQueue rId qr {senderKey = Just testPublicAuthKey}],
            state = M.fromList [(rId, qr {senderKey = Just testPublicAuthKey})]
          },
        SLTC
          { name = "create and delete queue",
            saved = [CreateQueue rId qr, DeleteQueue rId],
            compacted = [],
            state = M.fromList []
          },
        SLTC
          { name = "create queue and add notifier",
            saved = [CreateQueue rId qr, AddNotifier rId ntfCreds],
            compacted = [CreateQueue rId qr {notifier = Just ntfCreds}],
            state = M.fromList [(rId, qr {notifier = Just ntfCreds})]
          },
        SLTC
          { name = "create queue, add notifier, register and associate notification service",
            saved = [CreateQueue rId qr, AddNotifier rId ntfCreds, NewService sr, QueueService rId (ASP SNotifierService) (Just serviceId)],
            compacted = [NewService sr, CreateQueue rId qr {notifier = Just ntfCreds {ntfServiceId = Just serviceId}}],
            state = M.fromList [(rId, qr {notifier = Just ntfCreds {ntfServiceId = Just serviceId}})]
          },
        SLTC
          { name = "create queue, register and associate messaging service, block queue with notice",
            saved = [CreateQueue rId qr, NewService rcvSr, QueueService rId (ASP SRecipientService) (Just serviceId), BlockQueue rId blockedWithNotice],
            compacted = [NewService rcvSr, CreateQueue rId qr {rcvServiceId = Just serviceId, status = EntityBlocked blockedWithNotice}],
            state = M.fromList [(rId, qr {rcvServiceId = Just serviceId, status = EntityBlocked blockedWithNotice})]
          },
        SLTC
          { name = "add reports, dismiss and report again",
            saved = [CreateQueue rId qr, SetReportedQueue rq, AddReport 1 1 r1, AddReport 1 2 r2, SetReportStatus 1 RSDismissed (RoundedSystemTime 1002) 2 2 0, AddReport 1 3 r3],
            compacted = [CreateQueue rId qr, CreateReport 1 True r1, CreateReport 2 True r2, CreateReport 3 True r3, SetReportedQueue rq {reportStatus = RSDismissed, statusAt = RoundedSystemTime 1002, statusReportId = 2}, LinkReport 1 1, LinkReport 1 2, LinkReport 1 3, SetReportStatus 1 RSDismissed (RoundedSystemTime 1002) 2 3 1],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "count old report after the status change as new when its ID is below the status report ID",
            saved = [CreateQueue rId qr, SetReportedQueue rq, AddReport 1 1 r1, SetReportStatus 1 RSDismissed (RoundedSystemTime 1002) 5 1 0, AddReport 1 3 r3],
            compacted = [CreateQueue rId qr, CreateReport 1 True r1, CreateReport 3 True r3, SetReportedQueue rq {reportStatus = RSDismissed, statusAt = RoundedSystemTime 1002, statusReportId = 5}, LinkReport 1 1, LinkReport 1 3, SetReportStatus 1 RSDismissed (RoundedSystemTime 1002) 5 2 1],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "keep reports of deleted queue without its ID",
            saved = [CreateQueue rId qr, SetReportedQueue rq, AddReport 1 1 r1, DeleteQueue rId],
            compacted = [CreateReport 1 True r1, SetReportedQueue rq {queueRecipientId = Nothing}, LinkReport 1 1, SetReportStatus 1 RSNew (RoundedSystemTime 1000) 0 1 1],
            state = M.fromList []
          },
        SLTC
          { name = "keep reports without queue ID when queue is deleted before the first link of its reported queue",
            saved = [CreateQueue rId qr, CreateReport 1 True r1, SetReportedQueue rq, DeleteQueue rId, LinkReport 1 1],
            compacted = [CreateReport 1 True r1, SetReportedQueue rq {queueRecipientId = Nothing}, LinkReport 1 1, SetReportStatus 1 RSNew (RoundedSystemTime 1000) 0 1 1],
            state = M.fromList []
          },
        SLTC
          { name = "keep reports without queue ID when queue is deleted before the first old report of its reported queue",
            saved = [CreateQueue rId qr, SetReportedQueue rq, DeleteQueue rId, AddReport 1 1 r1],
            compacted = [CreateReport 1 True r1, SetReportedQueue rq {queueRecipientId = Nothing}, LinkReport 1 1, SetReportStatus 1 RSNew (RoundedSystemTime 1000) 0 1 1],
            state = M.fromList []
          },
        SLTC
          { name = "delete one report",
            saved = [CreateQueue rId qr, SetReportedQueue rq, AddReport 1 1 r1, AddReport 1 2 r2, DeleteReport 1 2],
            compacted = [CreateQueue rId qr, LastReportId 2, CreateReport 1 True r1, SetReportedQueue rq, LinkReport 1 1, SetReportStatus 1 RSNew (RoundedSystemTime 1000) 0 1 1],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "delete reports",
            saved = [CreateQueue rId qr, SetReportedQueue rq, AddReport 1 1 r1, DeleteReports 1],
            compacted = [CreateQueue rId qr, LastReportId 1, LastReportedQueueId 1],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "add report of operator to blocked queue after its reports are deleted",
            saved = [CreateQueue rId qr, SetReportedQueue rq, AddReport 1 1 r1, SetReportStatus 1 (RSBlocked BRSpam) (RoundedSystemTime 1002) 1 1 0, DeleteReports 1],
            compacted = [CreateQueue rId qr, CreateReport 2 True $ adminReport Nothing 1002, SetReportedQueue rqBlocked {statusReportId = 2}, LinkReport 1 2, SetReportStatus 1 (RSBlocked BRSpam) (RoundedSystemTime 1002) 2 1 0],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "add report of operator to queue in review after its last report is deleted",
            saved = [CreateQueue rId qr, SetReportedQueue rq, AddReport 1 1 r1, SetReportStatus 1 RSReview (RoundedSystemTime 1002) 1 1 0, DeleteReport 1 1],
            compacted = [CreateQueue rId qr, CreateReport 2 True $ adminReport Nothing 1002, SetReportedQueue rqReview {statusReportId = 2}, LinkReport 1 2, SetReportStatus 1 RSReview (RoundedSystemTime 1002) 2 1 0],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "drop the oldest report above the limit from old records",
            saved = [CreateQueue rId qr, SetReportedQueue rq] <> [AddReport 1 (fromIntegral i) $ report Nothing "" (1000 + fromIntegral i) | i <- [1 .. maxQueueReports + 1]],
            compacted = [CreateQueue rId qr] <> [CreateReport (fromIntegral i) True $ report Nothing "" (1000 + fromIntegral i) | i <- [2 .. maxQueueReports + 1]] <> [SetReportedQueue rq] <> [LinkReport 1 (fromIntegral i) | i <- [2 .. maxQueueReports + 1]] <> [SetReportStatus 1 RSNew (RoundedSystemTime 1000) 0 (maxQueueReports + 1) (maxQueueReports + 1)],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "delete the report of the oldest link above the limit",
            saved = [CreateQueue rId qr, SetReportedQueue rq] <> concat [[CreateReport (fromIntegral i) True $ report Nothing "" (1000 + fromIntegral i), LinkReport 1 (fromIntegral i)] | i <- [1 .. maxQueueReports + 1]],
            compacted = [CreateQueue rId qr] <> [CreateReport (fromIntegral i) True $ report Nothing "" (1000 + fromIntegral i) | i <- [2 .. maxQueueReports + 1]] <> [SetReportedQueue rq] <> [LinkReport 1 (fromIntegral i) | i <- [2 .. maxQueueReports + 1]] <> [SetReportStatus 1 RSNew (RoundedSystemTime 1000) 0 (maxQueueReports + 1) (maxQueueReports + 1)],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "keep the report of the oldest link above the limit linked to another queue",
            saved = createQueues <> [CreateReport 1 True r1, SetReportedQueue rq, LinkReport 1 1, SetReportedQueue rq', LinkReport 2 1] <> concat [[CreateReport (fromIntegral i) True $ report Nothing "" (1000 + fromIntegral i), LinkReport 1 (fromIntegral i)] | i <- [2 .. maxQueueReports + 1]],
            compacted =
              createQueues
                <> [CreateReport 1 True r1]
                <> [CreateReport (fromIntegral i) True $ report Nothing "" (1000 + fromIntegral i) | i <- [2 .. maxQueueReports + 1]]
                <> [SetReportedQueue rq]
                <> [LinkReport 1 (fromIntegral i) | i <- [2 .. maxQueueReports + 1]]
                <> [SetReportStatus 1 RSNew (RoundedSystemTime 1000) 0 (maxQueueReports + 1) (maxQueueReports + 1), SetReportedQueue rq', LinkReport 2 1, SetReportStatus 2 RSNew (RoundedSystemTime 1000) 0 1 1],
            state = M.fromList [(rId, qr), (rId', qr')]
          },
        SLTC
          { name = "add report of operator",
            saved = [CreateQueue rId qr, CreateReport 1 True $ adminReport (Just BRContent) 1000, SetReportedQueue rq, LinkReport 1 1, SetReportStatus 1 RSReview (RoundedSystemTime 1000) 1 1 0],
            compacted = [CreateQueue rId qr, CreateReport 1 True $ adminReport (Just BRContent) 1000, SetReportedQueue rq {reportStatus = RSReview, statusReportId = 1}, LinkReport 1 1, SetReportStatus 1 RSReview (RoundedSystemTime 1000) 1 1 0],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "add report of operator to reported queue without reports",
            saved = [CreateQueue rId qr, SetReportedQueue rqReview],
            compacted = [CreateQueue rId qr, CreateReport 1 True $ adminReport Nothing 1002, SetReportedQueue rqReview {statusReportId = 1}, LinkReport 1 1, SetReportStatus 1 RSReview (RoundedSystemTime 1002) 1 1 0],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "add report of operator to blocked queue without reports",
            saved = [CreateQueue rId qr, SetReportedQueue rqBlocked, SetReportStatus 1 (RSBlocked BRSpam) (RoundedSystemTime 1002) 1 0 0],
            compacted = [CreateQueue rId qr, CreateReport 2 True $ adminReport Nothing 1002, SetReportedQueue rqBlocked {statusReportId = 2}, LinkReport 1 2, SetReportStatus 1 (RSBlocked BRSpam) (RoundedSystemTime 1002) 2 1 0],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "add report of operator to reported queue without reports of deleted queue",
            saved = [CreateQueue rId qr, SetReportedQueue rqReview, DeleteQueue rId],
            compacted = [CreateReport 1 True $ adminReport Nothing 1002, SetReportedQueue rqReview {queueRecipientId = Nothing, statusReportId = 1}, LinkReport 1 1, SetReportStatus 1 RSReview (RoundedSystemTime 1002) 1 1 0],
            state = M.fromList []
          },
        SLTC
          { name = "restore the first report of reported queue",
            saved = [CreateQueue rId qr, SetReportedQueue rqReview, SetReportedQueue rqReview {statusAt = RoundedSystemTime 1003}, AddReport 1 1 r1],
            compacted = [CreateQueue rId qr, CreateReport 1 True r1, SetReportedQueue rqReview {statusAt = RoundedSystemTime 1003}, LinkReport 1 1, SetReportStatus 1 RSReview (RoundedSystemTime 1003) 0 1 1],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "delete reported queue without reports",
            saved = [CreateQueue rId qr, SetReportedQueue rqReview, DeleteReports 1],
            compacted = [CreateQueue rId qr, LastReportedQueueId 1],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "link one report to two queues and delete it",
            saved = [CreateQueue rId qr, CreateQueue rId' qr', CreateReport 1 True r1, SetReportedQueue rq, LinkReport 1 1, SetReportedQueue rq', LinkReport 2 1, CreateReport 2 True r2, LinkReport 1 2, RemoveReport 1],
            compacted = createQueues <> [LastReportedQueueId 2, CreateReport 2 True r2, SetReportedQueue rq, LinkReport 1 2, SetReportStatus 1 RSNew (RoundedSystemTime 1000) 0 1 1],
            state = M.fromList [(rId, qr), (rId', qr')]
          },
        SLTC
          { name = "remove queue from reports and keep its reports",
            saved = [CreateQueue rId qr, CreateQueue rId' qr', CreateReport 1 True r1, SetReportedQueue rq, LinkReport 1 1, SetReportedQueue rq', LinkReport 2 1, RemoveFromReports 2],
            compacted = createQueues <> [LastReportedQueueId 2, CreateReport 1 True r1, SetReportedQueue rq, LinkReport 1 1, SetReportStatus 1 RSNew (RoundedSystemTime 1000) 0 1 1],
            state = M.fromList [(rId, qr), (rId', qr')]
          },
        SLTC
          { name = "keep the number of a reported queue after a removed lower number",
            saved = [CreateQueue rId qr, CreateQueue rId' qr', CreateReport 1 True r1, SetReportedQueue rq, LinkReport 1 1, SetReportedQueue rq', LinkReport 2 1, RemoveFromReports 1],
            compacted = createQueues <> [CreateReport 1 True r1, SetReportedQueue rq', LinkReport 2 1, SetReportStatus 2 RSNew (RoundedSystemTime 1000) 0 1 1],
            state = M.fromList [(rId, qr), (rId', qr')]
          },
        SLTC
          { name = "keep status after the newest reviewed report is deleted",
            saved = [CreateQueue rId qr, CreateReport 1 True r1, SetReportedQueue rq, LinkReport 1 1, CreateReport 2 True r2, LinkReport 1 2, SetReportStatus 1 RSDismissed (RoundedSystemTime 1002) 2 2 0, RemoveReport 2],
            compacted = [CreateQueue rId qr, CreateReport 1 True r1, SetReportedQueue rq {reportStatus = RSDismissed, statusAt = RoundedSystemTime 1002, statusReportId = 2}, LinkReport 1 1, SetReportStatus 1 RSDismissed (RoundedSystemTime 1002) 2 1 0],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "link a report made before the status change as not new",
            saved = createQueues <> [CreateReport 1 True r1, SetReportedQueue rq', LinkReport 2 1, CreateReport 2 True r2, SetReportedQueue rq, LinkReport 1 2, SetReportStatus 2 RSDismissed (RoundedSystemTime 1002) 2 1 0, LinkReport 2 2],
            compacted =
              createQueues
                <> [CreateReport 1 True r1, CreateReport 2 True r2, SetReportedQueue rq, LinkReport 1 2, SetReportStatus 1 RSNew (RoundedSystemTime 1000) 0 1 1]
                <> [SetReportedQueue rq' {reportStatus = RSDismissed, statusAt = RoundedSystemTime 1002, statusReportId = 2}, LinkReport 2 1, LinkReport 2 2, SetReportStatus 2 RSDismissed (RoundedSystemTime 1002) 2 2 0],
            state = M.fromList [(rId, qr), (rId', qr')]
          },
        SLTC
          { name = "keep report without queues",
            saved = [CreateQueue rId qr, CreateReport 1 True r1, SetReportedQueue rq, LinkReport 1 1, RemoveFromReports 1],
            compacted = [CreateQueue rId qr, LastReportedQueueId 1, CreateReport 1 True r1],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "keep unsent reports until they are sent",
            saved = [CreateQueue rId qr, CreateReport 1 True r1, SetReportedQueue rq, LinkReport 1 1, ReportUnsent 1, CreateReport 2 True r2, LinkReport 1 2, ReportUnsent 2, ReportSent 1],
            compacted = [CreateQueue rId qr, CreateReport 1 True r1, CreateReport 2 False r2, SetReportedQueue rq, LinkReport 1 1, LinkReport 1 2, SetReportStatus 1 RSNew (RoundedSystemTime 1000) 0 2 2],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "keep report without unsent mark as sent",
            saved = [CreateQueue rId qr, CreateQueue rId' qr', CreateReport 1 True r1, SetReportedQueue rq, LinkReport 1 1, SetReportedQueue rq', LinkReport 2 1],
            compacted = createQueues <> [CreateReport 1 True r1, SetReportedQueue rq, LinkReport 1 1, SetReportStatus 1 RSNew (RoundedSystemTime 1000) 0 1 1, SetReportedQueue rq', LinkReport 2 1, SetReportStatus 2 RSNew (RoundedSystemTime 1000) 0 1 1],
            state = M.fromList [(rId, qr), (rId', qr')]
          },
        SLTC
          { name = "delete report before its unsent mark",
            saved = [CreateQueue rId qr, CreateReport 1 True r1, SetReportedQueue rq, LinkReport 1 1, ReportUnsent 1, CreateReport 2 True r2, LinkReport 1 2, RemoveReport 2, ReportUnsent 2],
            compacted = [CreateQueue rId qr, LastReportId 2, CreateReport 1 False r1, SetReportedQueue rq, LinkReport 1 1, SetReportStatus 1 RSNew (RoundedSystemTime 1000) 0 1 1],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "delete notifier",
            saved = [CreateQueue rId qr, AddNotifier rId ntfCreds, DeleteNotifier rId],
            compacted = [CreateQueue rId qr],
            state = M.fromList [(rId, qr)]
          },
        SLTC
          { name = "update time",
            saved = [CreateQueue rId qr, UpdateTime rId date],
            compacted = [CreateQueue rId qr {updatedAt = Just date}],
            state = M.fromList [(rId, qr {updatedAt = Just date})]
          },
        SLTC
          { name = "update recipient keys",
            saved = [CreateQueue rId qr, UpdateKeys rId newKeys],
            compacted = [CreateQueue rId qr {recipientKeys = newKeys}],
            state = M.fromList [(rId, qr {recipientKeys = newKeys})]
          }
      ]

storeLogBackupTests :: Spec
storeLogBackupTests =
  it "should remove old backups by their file names, with and without Z" $ do
    closeStoreLog =<< openWriteStoreLog False testStoreLogFile
    ts <- getCurrentTime
    let backup days z = testStoreLogFile <> "." <> formatTime defaultTimeLocale ("%Y-%m-%dT%H:%M:%S%Q" <> z) (addUTCTime (- days * nominalDay) ts)
        kept = [backup 30 "", backup 31 "Z", backup 32 ""]
        removed = [backup 33 "", backup 34 "Z", backup 40 "", backup 41 "Z"]
    forM_ (kept <> removed) $ \p -> writeFile p ""
    st <- newMsgStore testSMTStoreConfig
    closeStoreLog =<< readWriteQueueStore True (mkQueue st) testStoreLogFile (queueStore st)
    forM_ kept $ \p -> doesFileExist p `shouldReturn` True
    forM_ removed $ \p -> doesFileExist p `shouldReturn` False

newTestServiceRec :: TVar ChaChaDRG -> IO ServiceRec
newTestServiceRec g = do
  serviceId <- atomically $ EntityId <$> C.randomShortBytes 24 g
  (_, cert) <- genCredentials g Nothing (0, 2400) "ntf.example.com"
  serviceCreatedAt <- getSystemDate
  pure
    ServiceRec
      { serviceId,
        serviceRole = SRNotifier,
        serviceCert  = X.CertificateChain [cert],
        serviceCertHash = XV.getFingerprint cert X.HashSHA256,
        serviceCreatedAt
      }

testContactLink :: ContactLink
testContactLink = either error id $ strDecode "https://localhost/a#zWiqx2UsTDuBWagYHRvy-70xoKKkUUcOD3jxvZANGj8?p=10001&c=LcJUMfVhwD8yxjAiSaDzzGF3-kLG4Uh0Fl_ZIjrRwjI"

testSMPStoreLog :: String -> [SMPStoreLogTestCase] -> Spec
testSMPStoreLog testSuite tests =
  describe testSuite $ forM_ tests $ \t@SLTC {name, saved} -> it name $ do
    l <- openWriteStoreLog False testStoreLogFile
    mapM_ (writeStoreLogRecord l) saved
    closeStoreLog l
    replicateM_ 3 $ testReadWrite t
#if defined(dbServerPostgres)
    (sCnt, qCnt) <- importStoreLogToDatabase testStoreLogFile testStoreDBOpts
    fromIntegral (sCnt + qCnt) `shouldBe` length (filter isEntity $ compacted t)
    imported <- B.readFile $ testStoreLogFile <> ".bak"
    (sCnt', qCnt') <- exportDatabaseToStoreLog testStoreDBOpts testStoreLogFile
    sCnt' `shouldBe` fromIntegral sCnt
    qCnt' `shouldBe` fromIntegral qCnt
    exported <- B.readFile testStoreLogFile
    imported `shouldBe` exported
#endif
  where
#if defined(dbServerPostgres)
    isEntity = \case
      NewService _ -> True
      CreateQueue {} -> True
      _ -> False
#endif
    testReadWrite SLTC {compacted, state} = do
      st <- newMsgStore testSMTStoreConfig
      l <- readWriteQueueStore True (mkQueue st) testStoreLogFile $ queueStore st
      storeState st `shouldReturn` state
      closeStoreLog l
      ([], compacted') <- partitionEithers . map strDecode . B.lines <$> B.readFile testStoreLogFile
      compacted' `shouldBe` compacted
    storeState :: STMMsgStore -> IO (M.Map RecipientId QueueRec)
    storeState st = M.mapMaybe id <$> (readTVarIO (queues $ queueStore st) >>= mapM (readTVarIO . queueRec))

type FileRecState = (FileInfo, RoundedFileTime, Maybe RoundedFileTime, ServerEntityStatus)

type XFTPStoreLogTestCase = StoreLogTestCase FileStoreLogRecord (M.Map SenderId FileRecState)

deriving instance Eq FileInfo

deriving instance Eq FileRecipient

deriving instance Eq FileStoreLogRecord

testFileStoreLogFile :: HasTestEnv => FilePath
testFileStoreLogFile = testPath "xftp-server-store.log"

fileExpirationTests :: Spec
fileExpirationTests =
  describe "XFTP file expiration" $ do
    it "bounds mixed batches and resumes after a deleted sender ID" testExpiryBatches
    it "expires by stored expiration and by creation time" testExpiredFiles

testExpiryBatches :: Expectation
testExpiryBatches = do
  st <- newFileStore () :: IO STMFileStore
  g <- C.newRandom
  (sndKey, _) <- atomically $ C.generateAuthKeyPair C.SEd25519 g
  let file = FileInfo {sndKey, size = 16384, digest = "12345678"}
      add sid expiry = addFile st sid file (RoundedSystemTime 100000) expiry EntityActive
      now = RoundedSystemTime 500000
      first = EntityId "a_legacy________"
      live = EntityId "b_live__________"
      second = EntityId "c_expired_______"
      batch = expiredFilesAfter st now 300000 1
  add first Nothing `shouldReturn` Right ()
  add live (Just (RoundedSystemTime 500000)) `shouldReturn` Right ()
  add second (Just (RoundedSystemTime 400000)) `shouldReturn` Right ()
  expiredFiles st now 300000 0 `shouldReturn` []
  expiredFiles st now 300000 1 `shouldReturn` [(first, Nothing, 16384)]
  batch (Just first) `shouldReturn` [(second, Nothing, 16384)]
  deleteFiles st [first]
  batch (Just first) `shouldReturn` [(second, Nothing, 16384)]
  deleteFiles st [second]
  batch (Just second) `shouldReturn` []
  expiredFiles st now 300000 1 `shouldReturn` []
  getFileCount st `shouldReturn` 1
  closeFileStore st

testExpiredFiles :: Expectation
testExpiredFiles = do
  st <- newFileStore () :: IO STMFileStore
  g <- C.newRandom
  (sndKey, _) <- atomically $ C.generateAuthKeyPair C.SEd25519 g
  let file = FileInfo {sndKey, size = 16384, digest = "12345678"}
      created = RoundedSystemTime 100000
  addFile st (EntityId "expired_stored__") file created (Just (RoundedSystemTime 400000)) EntityActive `shouldReturn` Right ()
  addFile st (EntityId "stored_ahead____") file created (Just (RoundedSystemTime 900000)) EntityActive `shouldReturn` Right ()
  addFile st (EntityId "legacy_expired__") file created Nothing EntityActive `shouldReturn` Right ()
  addFile st (EntityId "legacy_in_grace_") file (RoundedSystemTime 297000) Nothing EntityActive `shouldReturn` Right ()
  expired <- expiredFiles st (RoundedSystemTime 500000) 300000 100
  map (\(sId, _, _) -> sId) expired `shouldMatchList` [EntityId "expired_stored__", EntityId "legacy_expired__"]

fileStoreLogTests :: Spec
fileStoreLogTests = do
  g <- runIO C.newRandom
  (sndKey, _) <- runIO $ atomically $ C.generateAuthKeyPair C.SEd25519 g
  sId <- runIO $ atomically $ EntityId <$> C.randomShortBytes 24 g
  let file = FileInfo {sndKey, size = 16384, digest = "12345678"}
      createdAt = RoundedSystemTime 1600000000
      expiresAt = RoundedSystemTime 1600172800
      blocked = BlockingInfo {reason = BRSpam, notice = Nothing}
      blockedWithNotice = BlockingInfo {reason = BRContent, notice = Just ClientNotice {ttl = Just 86400}}
  testXFTPStoreLog
    "XFTP server store log"
    [ SLTC
        { name = "create file",
          saved = [AddFile sId file createdAt (Just expiresAt) EntityActive],
          compacted = [AddFile sId file createdAt (Just expiresAt) EntityActive],
          state = M.fromList [(sId, (file, createdAt, Just expiresAt, EntityActive))]
        },
      SLTC
        { name = "create file without expiration",
          saved = [AddFile sId file createdAt Nothing EntityActive],
          compacted = [AddFile sId file createdAt Nothing EntityActive],
          state = M.fromList [(sId, (file, createdAt, Nothing, EntityActive))]
        },
      SLTC
        { name = "create and block file",
          saved = [AddFile sId file createdAt (Just expiresAt) EntityActive, BlockFile sId blocked],
          compacted = [AddFile sId file createdAt (Just expiresAt) (EntityBlocked blocked)],
          state = M.fromList [(sId, (file, createdAt, Just expiresAt, EntityBlocked blocked))]
        },
      SLTC
        { name = "create and block file with notice",
          saved = [AddFile sId file createdAt (Just expiresAt) EntityActive, BlockFile sId blockedWithNotice],
          compacted = [AddFile sId file createdAt (Just expiresAt) (EntityBlocked blockedWithNotice)],
          state = M.fromList [(sId, (file, createdAt, Just expiresAt, EntityBlocked blockedWithNotice))]
        },
      SLTC
        { name = "block file without expiration",
          saved = [AddFile sId file createdAt Nothing EntityActive, BlockFile sId blockedWithNotice],
          compacted = [AddFile sId file createdAt Nothing (EntityBlocked blockedWithNotice)],
          state = M.fromList [(sId, (file, createdAt, Nothing, EntityBlocked blockedWithNotice))]
        },
      SLTC
        { name = "put file with wrong file name",
          saved = [AddFile sId file createdAt (Just expiresAt) EntityActive, PutFile sId "/etc/passwd"],
          compacted = [AddFile sId file createdAt (Just expiresAt) EntityActive],
          state = M.fromList [(sId, (file, createdAt, Just expiresAt, EntityActive))]
        },
      SLTC
        { name = "put file in another directory",
          saved = [AddFile sId file createdAt (Just expiresAt) EntityActive, PutFile sId ("/srv/xftp" </> serverFileName sId)],
          compacted = [AddFile sId file createdAt (Just expiresAt) EntityActive, PutFile sId ("/srv/xftp" </> serverFileName sId)],
          state = M.fromList [(sId, (file, createdAt, Just expiresAt, EntityActive))]
        }
    ]

testXFTPStoreLog :: String -> [XFTPStoreLogTestCase] -> Spec
testXFTPStoreLog testSuite tests =
  describe testSuite $ forM_ tests $ \t@SLTC {name, saved} -> it name $ do
    l <- openWriteStoreLog False testFileStoreLogFile
    mapM_ (writeStoreLogRecord l) saved
    closeStoreLog l
    replicateM_ 3 $ testReadWrite t
  where
    testReadWrite SLTC {compacted, state} = do
      st <- newFileStore () :: IO STMFileStore
      l <- readWriteFileStore testFileStoreLogFile st
      storeState st `shouldReturn` state
      closeStoreLog l
      ([], compacted') <- partitionEithers . map strDecode . B.lines <$> B.readFile testFileStoreLogFile
      compacted' `shouldBe` compacted
    storeState :: STMFileStore -> IO (M.Map SenderId FileRecState)
    storeState st = readTVarIO (files st) >>= mapM fileState
    fileState FileRec {fileInfo, createdAt, expiresAt, fileStatus} = do
      status <- readTVarIO fileStatus
      pure (fileInfo, createdAt, expiresAt, status)
