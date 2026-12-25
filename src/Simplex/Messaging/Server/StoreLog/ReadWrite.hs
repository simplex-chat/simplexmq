{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE FlexibleContexts #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}

module Simplex.Messaging.Server.StoreLog.ReadWrite
  ( writeQueueStore,
    readQueueStore,
    writeReports,
  ) where

import Control.Applicative ((<|>))
import Control.Concurrent.STM
import Control.Logger.Simple
import Control.Monad (forM_, void, when)
import Data.Bifunctor (second)
import qualified Data.ByteString.Char8 as B
import Data.List.NonEmpty (NonEmpty)
import qualified Data.List.NonEmpty as L
import qualified Data.Map.Strict as M
import qualified Data.Text as T
import Data.Text.Encoding (decodeLatin1)
import Simplex.Messaging.Encoding.String
import Simplex.Messaging.Protocol (ASubscriberParty (..), ErrorType, RecipientId, SParty (..))
import Simplex.Messaging.Server.QueueStore (QueueRec, QueueReport, QueueReportId, ReportList (..), ReportedQueue (..), ReportedQueueId, ServiceRec (..), reportList, subtractReport)
import Simplex.Messaging.Server.QueueStore.STM (STMQueueStore (..), STMService (..), removeReport, restoreAdminReport, restoreFirstLink, restoreLink, restoreReport, restoreReportStatus, restoredStatus, unlinkReportedQueue, updateReportedQueue, withLoadedQueues)
import Simplex.Messaging.Server.QueueStore.Types
import Simplex.Messaging.Server.StoreLog
import Simplex.Messaging.TMap (TMap)
import qualified Simplex.Messaging.TMap as TM
import Simplex.Messaging.Util (tshow, unlessM, whenM, ($>>=))
import System.IO

writeQueueStore :: forall q. StoreQueueClass q => StoreLog 'WriteMode -> STMQueueStore q -> IO ()
writeQueueStore s st = do
  readTVarIO (services st) >>= mapM_ (logNewService s . serviceRec)
  withLoadedQueues st $ writeQueue
  rs <- map (second fst) . M.assocs <$> readTVarIO (storedReports st)
  writeReports s rs . M.elems =<< readTVarIO (reports st)
  where
    writeQueue :: q -> IO ()
    writeQueue q = readTVarIO (queueRec q) >>= mapM_ (logCreateQueue s $ recipientId q)

writeReports :: StoreLog 'WriteMode -> [(QueueReportId, QueueReport)] -> [(ReportedQueue, NonEmpty QueueReportId)] -> IO ()
writeReports s rs rqs = do
  mapM_ (uncurry $ logCreateReport s) rs
  mapM_ writeQueueReports rqs
  where
    writeQueueReports (rq@ReportedQueue {reportedQueueId = rqId, reportStatus, statusAt, statusReportId, reportCount, newReportCount}, rIds) = do
      logReportedQueue s rq {reportCount = 0, newReportCount = 0}
      mapM_ (logLinkReport s rqId) $ L.reverse rIds
      logReportStatus s rqId reportStatus statusAt statusReportId reportCount newReportCount

readQueueStore :: forall q. StoreQueueClass q => Bool -> (RecipientId -> QueueRec -> IO q) -> FilePath -> STMQueueStore q -> IO ()
readQueueStore tty mkQ f st = do
  pending <- TM.emptyIO
  readLogLines tty f $ \_ -> processLine pending
  readTVarIO pending >>= mapM_ (atomically . restoreAdminReport st)
  where
    processLine :: TMap ReportedQueueId ReportedQueue -> B.ByteString -> IO ()
    processLine pending s = either printError procLogRecord (strDecode s)
      where
        procLogRecord :: StoreLogRecord -> IO ()
        procLogRecord = \case
          CreateQueue rId qr -> addQueue_ st mkQ rId qr >>= qError rId "CreateQueue"
          CreateLink rId lnkId d -> withQueue rId "CreateLink" $ \q -> addQueueLinkData st q lnkId d
          DeleteLink rId -> withQueue rId "DeleteLink" $ \q -> deleteQueueLinkData st q
          SecureQueue qId sKey -> withQueue qId "SecureQueue" $ \q -> secureQueue st q sKey
          UpdateKeys rId rKeys -> withQueue rId "UpdateKeys" $ \q -> updateKeys st q rKeys
          AddNotifier qId ntfCreds -> withQueue qId "AddNotifier" $ \q -> addQueueNotifier st q ntfCreds
          SuspendQueue qId -> withQueue qId "SuspendQueue" $ suspendQueue st
          BlockQueue qId info -> withQueue qId "BlockQueue" $ \q -> blockQueue st q info
          UnblockQueue qId -> withQueue qId "UnblockQueue" $ unblockQueue st
          DeleteQueue qId -> withQueue qId "DeleteQueue" $ deleteStoreQueue st
          DeleteNotifier qId -> withQueue qId "DeleteNotifier" $ deleteQueueNotifier st
          UpdateTime qId t -> withQueue qId "UpdateTime" $ \q -> updateQueueTime st q t
          NewService sr@ServiceRec {serviceId} -> getCreateService @q st sr >>= \case
            Right serviceId'
              | serviceId == serviceId' -> pure ()
              | otherwise -> logError $ errPfx <> "created with the wrong ID " <> decodeLatin1 (strEncode serviceId')
            Left e -> logError $ errPfx <> tshow e
            where
              errPfx = "STORE: getCreateService, stored service " <> decodeLatin1 (strEncode serviceId) <> ", "
          QueueService qId (ASP party) serviceId -> withQueue qId "QueueService" $ \q -> setQueueService st q party serviceId
          SetReportedQueue rq@ReportedQueue {reportedQueueId = rqId} -> atomically $ unlessM (updateReportedQueue st rq) $ TM.insert rqId rq pending
          AddReport rqId rId r -> atomically $ do
            restoreReport st rId r
            linked <- linkedIds rqId
            linkReport rqId rId
            linked' <- linkedIds rqId
            forM_ (filter (`notElem` linked') linked) $ \dId -> TM.delete dId $ storedReports st
          SetReportStatus rqId status ts rId n n' -> atomically $ do
            TM.adjust (restoredStatus status ts rId n n') rqId pending
            restoreReportStatus st rqId status ts rId n n'
          DeleteReport rqId rId -> atomically $ do
            rq_ <- fmap fst <$> TM.lookup rqId (reports st)
            void $ removeReport st rId
            forM_ rq_ $ \rq -> when (reportList rq /= RLNew) $ keepPending rqId $ subtractReport rId rq
          DeleteReports rqId -> atomically $ do
            rq_ <- (<|>) . fmap fst <$> TM.lookup rqId (reports st) <*> TM.lookup rqId pending
            TM.delete rqId pending
            TM.lookup rqId (reports st) >>= mapM_ (mapM_ (removeReport st) . snd)
            forM_ rq_ $ \rq@ReportedQueue {queueRecipientId} -> do
              queueExists <- maybe (pure False) (`TM.member` queues st) queueRecipientId
              when (queueExists && reportList rq == RLBlocked) $ keepPending rqId rq {reportCount = 0, newReportCount = 0}
          CreateReport rId r -> atomically $ restoreReport st rId r
          LinkReport rqId rId -> atomically $ linkReport rqId rId
          RemoveReport rId -> void $ atomically $ removeReport st rId
          RemoveFromReports rqId -> atomically $ TM.delete rqId pending >> void (unlinkReportedQueue st rqId)
        linkReport :: ReportedQueueId -> QueueReportId -> STM ()
        linkReport rqId rId =
          TM.lookup rqId pending >>= \case
            Just rq -> whenM (restoreFirstLink st rq rId) $ TM.delete rqId pending
            Nothing -> void $ restoreLink st rqId rId
        linkedIds :: ReportedQueueId -> STM [QueueReportId]
        linkedIds rqId = maybe [] (L.toList . snd) <$> TM.lookup rqId (reports st)
        keepPending :: ReportedQueueId -> ReportedQueue -> STM ()
        keepPending rqId rq = unlessM (TM.member rqId $ reports st) $ TM.insert rqId rq pending
        printError :: String -> IO ()
        printError e = B.putStrLn $ "Error parsing log: " <> B.pack e <> " - " <> s
        withQueue :: forall a. RecipientId -> T.Text -> (q -> IO (Either ErrorType a)) -> IO ()
        withQueue qId op a = (getQueue_ st mkQ SRecipient qId $>>= a) >>= qError qId op
        qError qId op = \case
          Left e -> logError $ logPfx qId op <> tshow e
          Right _ -> pure ()
        logPfx qId op = "STORE: " <> op <> ", stored queue " <> decodeLatin1 (strEncode qId) <> ", "
