{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE InstanceSigs #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TupleSections #-}
{-# LANGUAGE TypeApplications #-}
{-# LANGUAGE TypeFamilies #-}
{-# LANGUAGE UndecidableInstances #-}

module Simplex.Messaging.Server.QueueStore.STM
  ( STMQueueStore (..),
    STMService (..),
    foldRcvServiceQueues,
    withLoadedQueues,
    setStoreLog,
    withLog',
    readQueueRecIO,
    setStatus,
    restoreReportedQueue,
    restoreReport,
    restoreReportStatus,
    removeReport,
    removeReports,
  )
where

import qualified Control.Exception as E
import Control.Logger.Simple
import Control.Monad
import Data.Bifunctor (first)
import Data.Bitraversable (bimapM)
import Data.Functor (($>))
import Data.Int (Int64)
import Data.List (find, partition, sortOn)
import Data.List.NonEmpty (NonEmpty)
import qualified Data.Map.Strict as M
import Data.Ord (Down (..))
import Data.Set (Set)
import qualified Data.Set as S
import Data.Text (Text)
import qualified Data.X509.Validation as XV
import Simplex.Messaging.Agent.Lock (Lock, createLockIO, withLock')
import Simplex.Messaging.Agent.Protocol (ConnShortLink, ConnectionLink (..), ConnectionMode (..))
import Simplex.Messaging.Protocol
import Simplex.Messaging.Server.QueueStore
import Simplex.Messaging.Server.QueueStore.Types
import Simplex.Messaging.Server.StoreLog
import Simplex.Messaging.SystemTime
import Simplex.Messaging.TMap (TMap)
import qualified Simplex.Messaging.TMap as TM
import Simplex.Messaging.Transport (SMPServiceRole (..))
import Simplex.Messaging.Util (anyM, ifM, stateTVar', tshow, ($>>), ($>>=), (<$$), (<$$>))
import System.IO
import UnliftIO.STM

data STMQueueStore q = STMQueueStore
  { queues :: TMap RecipientId q,
    senders :: TMap SenderId RecipientId,
    notifiers :: TMap NotifierId RecipientId,
    services :: TMap ServiceId STMService,
    serviceCerts :: TMap CertFingerprint ServiceId,
    links :: TMap LinkId RecipientId,
    reports :: TMap ReportedQueueId (ReportedQueue, [(QueueReportId, QueueReport)]),
    reportedQueues :: TMap RecipientId ReportedQueueId,
    lastReportedQueueId :: TVar ReportedQueueId,
    lastQueueReportId :: TVar QueueReportId,
    reportsLock :: Lock,
    storeLog :: TVar (Maybe (StoreLog 'WriteMode))
  }

data STMService = STMService
  { serviceRec :: ServiceRec,
    serviceRcvQueues :: TVar (Set RecipientId, IdsHash),
    serviceNtfQueues :: TVar (Set NotifierId, IdsHash)
  }

setStoreLog :: STMQueueStore q -> StoreLog 'WriteMode -> IO ()
setStoreLog st sl = atomically $ writeTVar (storeLog st) (Just sl)

instance StoreQueueClass q => QueueStoreClass q (STMQueueStore q) where
  type QueueStoreCfg (STMQueueStore q) = ()

  newQueueStore :: () -> IO (STMQueueStore q)
  newQueueStore _ = do
    queues <- TM.emptyIO
    senders <- TM.emptyIO
    notifiers <- TM.emptyIO
    services <- TM.emptyIO
    serviceCerts <- TM.emptyIO
    links <- TM.emptyIO
    reports <- TM.emptyIO
    reportedQueues <- TM.emptyIO
    lastReportedQueueId <- newTVarIO 0
    lastQueueReportId <- newTVarIO 0
    reportsLock <- createLockIO
    storeLog <- newTVarIO Nothing
    pure STMQueueStore {queues, senders, notifiers, links, services, serviceCerts, reports, reportedQueues, lastReportedQueueId, lastQueueReportId, reportsLock, storeLog}

  closeQueueStore :: STMQueueStore q -> IO ()
  closeQueueStore STMQueueStore {queues, senders, notifiers, storeLog} = do
    readTVarIO storeLog >>= mapM_ closeStoreLog
    atomically $ TM.clear queues
    atomically $ TM.clear senders
    atomically $ TM.clear notifiers

  compactQueues _ = pure 0
  {-# INLINE compactQueues #-}

  getEntityCounts :: STMQueueStore q -> IO EntityCounts
  getEntityCounts st = do
    queueCount <- M.size <$> readTVarIO (queues st)
    notifierCount <- M.size <$> readTVarIO (notifiers st)
    ss <- readTVarIO (services st)
    rcvServiceQueuesCount <- serviceQueuesCount serviceRcvQueues ss
    ntfServiceQueuesCount <- serviceQueuesCount serviceNtfQueues ss
    pure
      EntityCounts
        { queueCount,
          notifierCount,
          rcvServiceCount = serviceCount SRMessaging ss,
          ntfServiceCount = serviceCount SRNotifier ss,
          rcvServiceQueuesCount,
          ntfServiceQueuesCount
        }
    where
      serviceCount role = M.foldl' (\ !n s -> if serviceRole (serviceRec s) == role then n + 1 else n) 0
      serviceQueuesCount serviceSel = foldM (\n s -> (n +) . S.size . fst <$> readTVarIO (serviceSel s)) 0

  addQueue_ :: STMQueueStore q -> (RecipientId -> QueueRec -> IO q) -> RecipientId -> QueueRec -> IO (Either ErrorType q)
  addQueue_ st mkQ rId qr@QueueRec {senderId = sId, notifier, queueData, rcvServiceId} = do
    sq <- mkQ rId qr
    add sq $>> withLog "addStoreQueue" st (\s -> logCreateQueue s rId qr) $> Right sq
    where
      STMQueueStore {queues, senders, notifiers, links} = st
      add q = atomically $ ifM hasId (pure $ Left DUPLICATE_) $ Right () <$ do
        TM.insert rId q queues
        TM.insert sId rId senders
        forM_ notifier $ \NtfCreds {notifierId = nId, ntfServiceId} -> do
          TM.insert nId rId notifiers
          mapM_ (addServiceQueue st serviceNtfQueues nId) ntfServiceId
        forM_ queueData $ \(lnkId, _) -> TM.insert lnkId rId links
        mapM_ (addServiceQueue st serviceRcvQueues rId) rcvServiceId
      hasId = anyM [TM.member rId queues, TM.member sId senders, hasNotifier, hasLink]
      hasNotifier = maybe (pure False) (\NtfCreds {notifierId} -> TM.member notifierId notifiers) notifier
      hasLink = maybe (pure False) (\(lnkId, _) -> TM.member lnkId links) queueData

  getQueue_ :: QueueParty p => STMQueueStore q -> (RecipientId -> QueueRec -> IO q) -> SParty p -> QueueId -> IO (Either ErrorType q)
  getQueue_ st _ party qId =
    maybe (Left AUTH) Right <$> case party of
      SRecipient -> TM.lookupIO qId queues
      SSender -> TM.lookupIO qId senders $>>= (`TM.lookupIO` queues)
      SNotifier -> TM.lookupIO qId notifiers $>>= (`TM.lookupIO` queues)
      SSenderLink -> TM.lookupIO qId links $>>= (`TM.lookupIO` queues)
    where
      STMQueueStore {queues, senders, notifiers, links} = st

  getQueues_ :: BatchParty p => STMQueueStore q -> (RecipientId -> QueueRec -> IO q) -> SParty p -> [QueueId] -> IO [Either ErrorType q]
  getQueues_ st _ party qIds = case party of
    SRecipient -> do
      qs <- readTVarIO queues
      pure $ map (get qs) qIds
    SNotifier -> do
      ns <- readTVarIO notifiers
      qs <- readTVarIO queues
      pure $ map (get qs <=< get ns) qIds
    where
      STMQueueStore {queues, notifiers} = st
      get :: M.Map QueueId a -> QueueId -> Either ErrorType a
      get m = maybe (Left AUTH) Right . (`M.lookup` m)

  getQueueLinkData :: STMQueueStore q -> q -> LinkId -> IO (Either ErrorType QueueLinkData)
  getQueueLinkData _ q lnkId = atomically $ readQueueRec (queueRec q) $>>= pure . getData
    where
      getData qr = case queueData qr of
        Just (lnkId', d) | lnkId' == lnkId -> Right d
        _ -> Left AUTH

  addQueueLinkData :: STMQueueStore q -> q -> LinkId -> QueueLinkData -> IO (Either ErrorType ())
  addQueueLinkData st sq lnkId d =
    atomically (readQueueRec qr $>>= add)
      $>> withLog "addQueueLinkData" st (\s -> logCreateLink s rId lnkId d)
    where
      rId = recipientId sq
      qr = queueRec sq
      add q = case queueData q of
        _ | isSecuredMsgQueue q -> pure $ Left AUTH
        Nothing -> addLink
        Just (lnkId', d') | lnkId' == lnkId && fst d' == fst d -> addLink
        _ -> pure $ Left AUTH
        where
          addLink = do
            TM.lookup lnkId (links st) >>= \case
              Just rId' | rId' /= rId -> pure $ Left AUTH
              _ -> do
                let !q' = q {queueData = Just (lnkId, d)}
                writeTVar qr $ Just q'
                TM.insert lnkId rId $ links st
                pure $ Right ()

  deleteQueueLinkData :: STMQueueStore q -> q -> IO (Either ErrorType ())
  deleteQueueLinkData st sq =
    withQueueRec qr delete
      $>> withLog "deleteQueueLinkData" st (`logDeleteLink` recipientId sq)
    where
      qr = queueRec sq
      delete q = forM (queueData q) $ \(lnkId, _) -> do
        TM.delete lnkId $ links st
        writeTVar qr $ Just q {queueData = Nothing}

  updateKeys :: STMQueueStore q -> q -> NonEmpty RcvPublicAuthKey -> IO (Either ErrorType ())
  updateKeys st sq rKeys =
    withQueueRec qr update
      $>> withLog "updateKeys" st (\s -> logUpdateKeys s (recipientId sq) rKeys)
    where
      qr = queueRec sq
      update q = writeTVar qr $ Just q {recipientKeys = rKeys}

  secureQueue :: STMQueueStore q -> q -> SndPublicAuthKey -> IO (Either ErrorType ())
  secureQueue st sq sKey =
    atomically (readQueueRec qr $>>= secure)
      $>> withLog "secureQueue" st (\s -> logSecureQueue s (recipientId sq) sKey)
    where
      qr = queueRec sq
      secure q = case senderKey q of
        Just k -> pure $ if sKey == k then Right () else Left AUTH
        Nothing -> do
          writeTVar qr $ Just q {senderKey = Just sKey}
          pure $ Right ()

  addQueueNotifier :: STMQueueStore q -> q -> NtfCreds -> IO (Either ErrorType (Maybe NtfCreds))
  addQueueNotifier st sq ntfCreds@NtfCreds {notifierId = nId} =
    atomically (readQueueRec qr $>>= add)
      $>>= \nc_ -> nc_ <$$ withLog "addQueueNotifier" st (\s -> logAddNotifier s rId ntfCreds)
    where
      rId = recipientId sq
      qr = queueRec sq
      STMQueueStore {notifiers} = st
      add q = ifM (TM.member nId notifiers) (pure $ Left DUPLICATE_) $ do
        nc_ <- forM (notifier q) $ \nc -> nc <$ removeNotifier st nc
        let !q' = q {notifier = Just ntfCreds}
        writeTVar qr $ Just q'
        TM.insert nId rId notifiers
        pure $ Right nc_

  deleteQueueNotifier :: STMQueueStore q -> q -> IO (Either ErrorType (Maybe NtfCreds))
  deleteQueueNotifier st sq =
    withQueueRec qr delete
      $>>= (<$$ withLog "deleteQueueNotifier" st (`logDeleteNotifier` recipientId sq))
    where
      qr = queueRec sq
      delete q = forM (notifier q) $ \nc -> do
        removeNotifier st nc
        writeTVar qr $ Just q {notifier = Nothing}
        pure nc

  suspendQueue :: STMQueueStore q -> q -> IO (Either ErrorType ())
  suspendQueue st sq =
    setStatus (queueRec sq) EntityOff
      $>> withLog "suspendQueue" st (`logSuspendQueue` recipientId sq)

  blockQueue :: STMQueueStore q -> q -> BlockingInfo -> IO (Either ErrorType ())
  blockQueue st sq info =
    setStatus (queueRec sq) (EntityBlocked info)
      $>> withLog "blockQueue" st (\sl -> logBlockQueue sl (recipientId sq) info)

  unblockQueue :: STMQueueStore q -> q -> IO (Either ErrorType ())
  unblockQueue st sq =
    setStatus (queueRec sq) EntityActive
      $>> withLog "unblockQueue" st (`logUnblockQueue` recipientId sq)

  updateQueueTime :: STMQueueStore q -> q -> SystemDate -> IO (Either ErrorType QueueRec)
  updateQueueTime st sq t = withQueueRec qr update $>>= log'
    where
      qr = queueRec sq
      update q@QueueRec {updatedAt}
        | updatedAt == Just t = pure (q, False)
        | otherwise =
            let !q' = q {updatedAt = Just t}
             in writeTVar qr (Just q') $> (q', True)
      log' (q, changed)
        | changed = q <$$ withLog "updateQueueTime" st (\sl -> logUpdateQueueTime sl (recipientId sq) t)
        | otherwise = pure $ Right q

  updateQueuesTime :: STMQueueStore q -> SystemDate -> NonEmpty q -> IO (Either ErrorType ())
  updateQueuesTime st t = fmap Right . mapM_ (\sq -> updateQueueTime st sq t)

  deleteStoreQueue :: STMQueueStore q -> q -> IO (Either ErrorType QueueRec)
  deleteStoreQueue st sq =
    withQueueRec qr delete
      $>>= (<$$ withLog "deleteStoreQueue" st (`logDeleteQueue` rId))
    where
      rId = recipientId sq
      qr = queueRec sq
      delete q@QueueRec {senderId, queueData, rcvServiceId} = do
        writeTVar qr Nothing
        TM.delete rId $ queues st
        TM.delete senderId $ senders st
        forM_ queueData $ \(lnkId, _) -> TM.delete lnkId $ links st
        mapM_ (removeServiceQueue st serviceRcvQueues rId) rcvServiceId
        mapM_ (removeNotifier st) $ notifier q
        TM.lookupDelete rId (reportedQueues st) >>= mapM_ (\rqId -> TM.adjust (first $ \rq -> rq {queueRecipientId = Nothing}) rqId $ reports st)
        pure q

  getCreateService :: STMQueueStore q -> ServiceRec -> IO (Either ErrorType ServiceId)
  getCreateService st sr@ServiceRec {serviceId = newSrvId, serviceRole, serviceCertHash = XV.Fingerprint fp} =
    TM.lookupIO fp serviceCerts
      >>= maybe
        (atomically $ TM.lookup fp serviceCerts >>= maybe newService checkService)
        (atomically . checkService)
      $>>= \(serviceId, new) ->
        if new
          then serviceId <$$ withLog "getCreateService" st (`logNewService` sr)
          else pure $ Right serviceId
    where
      STMQueueStore {services, serviceCerts} = st
      checkService sId =
        TM.lookup sId services >>= \case
          Just STMService {serviceRec = ServiceRec {serviceId, serviceRole = role}}
            | role == serviceRole -> pure $ Right (serviceId, False)
            | otherwise -> pure $ Left $ SERVICE
          Nothing -> newService_
      newService = ifM (TM.member newSrvId services) (pure $ Left DUPLICATE_) newService_
      newService_ = do
        TM.insertM newSrvId newSTMService services
        TM.insert fp newSrvId serviceCerts
        pure $ Right (newSrvId, True)
      newSTMService = do
        serviceRcvQueues <- newTVar (S.empty, mempty)
        serviceNtfQueues <- newTVar (S.empty, mempty)
        pure STMService {serviceRec = sr, serviceRcvQueues, serviceNtfQueues}

  setQueueService :: (PartyI p, ServiceParty p) => STMQueueStore q -> q -> SParty p -> Maybe ServiceId -> IO (Either ErrorType ())
  setQueueService st sq party serviceId =
    atomically (readQueueRec qr $>>= setService)
      $>> withLog "setQueueService" st (\sl -> logQueueService sl rId party serviceId)
    where
      qr = queueRec sq
      rId = recipientId sq
      setService :: QueueRec -> STM (Either ErrorType ())
      setService q@QueueRec {rcvServiceId = prevSrvId} = case party of
        SRecipientService
          | prevSrvId == serviceId -> pure $ Right ()
          | otherwise -> do
              updateServiceQueues serviceRcvQueues rId prevSrvId
              let !q' = Just q {rcvServiceId = serviceId}
              writeTVar qr q' $> Right ()
        SNotifierService -> case notifier q of
          Nothing -> pure $ Left AUTH
          Just nc@NtfCreds {notifierId = nId, ntfServiceId = prevNtfSrvId}
            | prevNtfSrvId == serviceId -> pure $ Right ()
            | otherwise -> do
                let !q' = Just q {notifier = Just nc {ntfServiceId = serviceId}}
                updateServiceQueues serviceNtfQueues nId prevNtfSrvId
                writeTVar qr q' $> Right ()
      updateServiceQueues :: (STMService -> TVar (Set QueueId, IdsHash)) -> QueueId -> Maybe ServiceId -> STM ()
      updateServiceQueues serviceSel qId prevSrvId = do
        mapM_ (removeServiceQueue st serviceSel qId) prevSrvId
        mapM_ (addServiceQueue st serviceSel qId) serviceId

  setQueueServices st party serviceId qs = Right . M.fromList <$> mapM setQueue qs
    where
      setQueue sq = (recipientId sq,) <$> setQueueService st sq party serviceId

  getQueueNtfServices :: STMQueueStore q -> [(NotifierId, a)] -> IO (Either ErrorType ([(Maybe ServiceId, [(NotifierId, a)])], [(NotifierId, a)]))
  getQueueNtfServices st ntfs = do
    ss <- readTVarIO (services st)
    (ssNtfs, noServiceNtfs) <- if M.null ss then pure ([], ntfs) else foldM addService ([], ntfs) (M.assocs ss)
    ns <- readTVarIO (notifiers st)
    let (ntfs', deleteNtfs) = partition (\(nId, _) -> M.member nId ns) noServiceNtfs
        ssNtfs' = (Nothing, ntfs') : ssNtfs
    pure $ Right (ssNtfs', deleteNtfs)
    where
      addService (ssNtfs, ntfs') (serviceId, s) = do
        (snIds, _) <- readTVarIO $ serviceNtfQueues s
        let (sNtfs, restNtfs) = partition (\(nId, _) -> S.member nId snIds) ntfs'
        pure ((Just serviceId, sNtfs) : ssNtfs, restNtfs)

  getServiceQueueCountHash :: (PartyI p, ServiceParty p) => STMQueueStore q -> SParty p -> ServiceId -> IO (Either ErrorType (Int64, IdsHash))
  getServiceQueueCountHash st party serviceId =
    TM.lookupIO serviceId (services st) >>=
      maybe (pure $ Left AUTH) (fmap (Right . first (fromIntegral . S.size)) . readTVarIO . serviceSel)
    where
      serviceSel :: STMService -> TVar (Set QueueId, IdsHash)
      serviceSel = case party of
        SRecipientService -> serviceRcvQueues
        SNotifierService -> serviceNtfQueues

  addQueueReport :: STMQueueStore q -> q -> ContactLink -> QueueReport -> IO (Either ErrorType ())
  addQueueReport st sq link r@QueueReport {reportedAt} =
    withLock' (reportsLock st) "addQueueReport" $
      withNotBlockedQueue (queueRec sq) add
        $>>= \(rqId, rq_, rId) -> withLog "addQueueReport" st $ \s -> mapM_ (logReportedQueue s) rq_ >> logAddReport s rqId rId r
    where
      add qr = do
        (rqId, rq_) <- createReportedQueue st sq qr link RSNew reportedAt
        rId <- (+ 1) <$> readTVar (lastQueueReportId st)
        restoreReport st rqId rId r
        pure (rqId, rq_, rId)

  addReviewedQueue :: STMQueueStore q -> q -> ContactLink -> SystemSeconds -> IO (Either ErrorType ())
  addReviewedQueue st sq link ts =
    withLock' (reportsLock st) "addReviewedQueue" create $>>= \case
      (rqId, Nothing) -> setReportStatus @q st rqId RSReview ts
      (_, Just _) -> pure $ Right ()
    where
      create =
        withNotBlockedQueue (queueRec sq) (\qr -> createReportedQueue st sq qr link RSReview ts)
          $>>= \r@(_, rq_) -> withLog "addReviewedQueue" st (\s -> mapM_ (logReportedQueue s) rq_) $>> pure (Right r)

  setReportedLink :: STMQueueStore q -> ReportedQueueId -> ConnShortLink 'CMContact -> IO (Either ErrorType ())
  setReportedLink st rqId l =
    withLock' (reportsLock st) "setReportedLink" $
      atomically (TM.lookup rqId (reports st) >>= mapM (update . fst)) >>= \case
        Nothing -> pure $ Left AUTH
        Just rq -> withLog "setReportedLink" st (`logReportedQueue` rq)
    where
      update :: ReportedQueue -> STM ReportedQueue
      update rq = do
        let rq' = rq {link = CLShort l, queueLinkId = Just $ shortLinkId l}
        rq' <$ restoreReportedQueue st rq'

  setReportStatus :: STMQueueStore q -> ReportedQueueId -> ReportStatus -> SystemSeconds -> IO (Either ErrorType ())
  setReportStatus st rqId status ts =
    withLock' (reportsLock st) "setReportStatus" $
      atomically (TM.lookup rqId (reports st) >>= mapM update) >>= \case
        Nothing -> pure $ Left AUTH
        Just (rId, n) -> withLog "setReportStatus" st $ \s -> logReportStatus s rqId status ts rId n 0
    where
      update (rq@ReportedQueue {reportCount}, rs) = do
        let rId = maximum $ 0 : map fst rs
        TM.insert rqId (rq {reportStatus = status, statusAt = ts, statusReportId = rId, newReportCount = 0}, rs) $ reports st
        pure (rId, reportCount)

  getReportedQueues :: STMQueueStore q -> ReportList -> Maybe (SystemSeconds, ReportedQueueId) -> Int -> IO (Either ErrorType [ReportedQueue])
  getReportedQueues st list after_ n = Right . select <$> readTVarIO (reports st)
    where
      select = take n . sortOn (Down . position) . filter shown . map fst . M.elems
      shown rq = reportList rq == list && maybe True (position rq <) after_
      position ReportedQueue {statusAt, reportedQueueId} = (statusAt, reportedQueueId)

  getReportedQueue :: STMQueueStore q -> ReportedQueueId -> IO (Either ErrorType (Maybe ReportedQueue))
  getReportedQueue st rqId = Right . fmap fst <$> TM.lookupIO rqId (reports st)

  getRecipientReportedQueue :: STMQueueStore q -> RecipientId -> IO (Either ErrorType (Maybe ReportedQueue))
  getRecipientReportedQueue st rId = Right . fmap fst <$> (TM.lookupIO rId (reportedQueues st) $>>= (`TM.lookupIO` reports st))

  getLinkReportedQueue :: STMQueueStore q -> ContactLink -> IO (Either ErrorType (Maybe ReportedQueue))
  getLinkReportedQueue st link = Right . find sameQueue . map (fst . snd) . M.toDescList <$> readTVarIO (reports st)
    where
      sameQueue = case contactLinkQueueId link of
        Left lnkId -> \ReportedQueue {queueLinkId} -> queueLinkId == Just lnkId
        Right sId -> \ReportedQueue {queueSenderId} -> queueSenderId == sId

  getQueueReports :: STMQueueStore q -> ReportedQueueId -> IO (Either ErrorType [(QueueReportId, QueueReport)])
  getQueueReports st rqId = Right . maybe [] snd <$> TM.lookupIO rqId (reports st)

  getReportCounts :: STMQueueStore q -> IO (Either ErrorType ReportCounts)
  getReportCounts st = Right . foldl' addReportCount noReportCounts . map (reportList . fst) . M.elems <$> readTVarIO (reports st)
    where
      addReportCount c = \case
        RLNew -> c {countNew = countNew c + 1}
        RLReview -> c {countReview = countReview c + 1}
        RLReported -> c {countReported = countReported c + 1}
        RLBlocked -> c {countBlocked = countBlocked c + 1}
        RLProcessed -> c {countProcessed = countProcessed c + 1}

  deleteQueueReport :: STMQueueStore q -> ReportedQueueId -> QueueReportId -> IO (Either ErrorType ())
  deleteQueueReport st rqId rId =
    withLock' (reportsLock st) "deleteQueueReport" $
      atomically (removeReport st rqId rId)
        $>> withLog "deleteQueueReport" st (\s -> logDeleteReport s rqId rId)

  deleteQueueReports :: STMQueueStore q -> ReportedQueueId -> IO (Either ErrorType ())
  deleteQueueReports st rqId =
    withLock' (reportsLock st) "deleteQueueReports" $
      atomically (removeReports st rqId)
        $>> withLog "deleteQueueReports" st (`logDeleteReports` rqId)

createReportedQueue :: StoreQueueClass q => STMQueueStore q -> q -> QueueRec -> ContactLink -> ReportStatus -> SystemSeconds -> STM (ReportedQueueId, Maybe ReportedQueue)
createReportedQueue st sq qr link status ts =
  TM.lookup (recipientId sq) (reportedQueues st) >>= \case
    Just rqId -> pure (rqId, Nothing)
    Nothing -> do
      rqId <- (+ 1) <$> readTVar (lastReportedQueueId st)
      let rq = newReportedQueue rqId (recipientId sq) qr link status ts
      (rqId, Just rq) <$ restoreReportedQueue st rq

restoreReportedQueue :: STMQueueStore q -> ReportedQueue -> STM ()
restoreReportedQueue st rq@ReportedQueue {reportedQueueId = rqId, queueRecipientId} = do
  TM.alter (Just . (rq,) . maybe [] snd) rqId $ reports st
  forM_ queueRecipientId $ \rId -> TM.insert rId rqId $ reportedQueues st
  modifyTVar' (lastReportedQueueId st) (max rqId)

restoreReport :: STMQueueStore q -> ReportedQueueId -> QueueReportId -> QueueReport -> STM ()
restoreReport st rqId rId r = do
  TM.adjust add rqId $ reports st
  modifyTVar' (lastQueueReportId st) (max rId)
  where
    add (rq@ReportedQueue {reportCount, newReportCount}, rs) =
      let !rs' = addStoredReport (rId, r) rs
       in (rq {reportCount = reportCount + 1, newReportCount = newReportCount + 1}, rs')

restoreReportStatus :: STMQueueStore q -> ReportedQueueId -> ReportStatus -> SystemSeconds -> QueueReportId -> Int -> Int -> STM ()
restoreReportStatus st rqId status ts rId n n' = TM.adjust (first $ \rq -> rq {reportStatus = status, statusAt = ts, statusReportId = rId, reportCount = n, newReportCount = n'}) rqId $ reports st

removeReport :: STMQueueStore q -> ReportedQueueId -> QueueReportId -> STM (Either ErrorType ())
removeReport st rqId rId =
  TM.lookup rqId (reports st) >>= \case
    Just (rq, rs)
      | any ((rId ==) . fst) rs ->
          Right <$> case filter ((/= rId) . fst) rs of
            [] | reportList rq == RLNew -> removeReportedQueue st rq
            rs' -> TM.insert rqId (subtractReport rId rq, rs') $ reports st
    _ -> pure $ Left AUTH

removeReports :: STMQueueStore q -> ReportedQueueId -> STM (Either ErrorType ())
removeReports st rqId =
  TM.lookup rqId (reports st) >>= \case
    Just (rq@ReportedQueue {queueRecipientId}, _) -> do
      queueExists <- maybe (pure False) (`TM.member` queues st) queueRecipientId
      Right
        <$> if isBlockedQueue queueExists rq
          then TM.insert rqId (rq {reportCount = 0, newReportCount = 0}, []) (reports st)
          else removeReportedQueue st rq
    Nothing -> pure $ Left AUTH

removeReportedQueue :: STMQueueStore q -> ReportedQueue -> STM ()
removeReportedQueue st ReportedQueue {reportedQueueId, queueRecipientId} = do
  TM.delete reportedQueueId $ reports st
  forM_ queueRecipientId $ \rId -> TM.delete rId $ reportedQueues st

foldRcvServiceQueues :: StoreQueueClass q => STMQueueStore q -> ServiceId -> (a -> (q, QueueRec)  -> IO a) -> a -> IO a
foldRcvServiceQueues st serviceId f acc =
  TM.lookupIO serviceId (services st) >>= \case
    Nothing -> pure acc
    Just s ->
      readTVarIO (serviceRcvQueues s)
        >>= foldM (\a -> get >=> maybe (pure a) (f a)) acc . fst
  where
    get rId = TM.lookupIO rId (queues st) $>>= \q -> (q,) <$$> readTVarIO (queueRec q)

withLoadedQueues :: Monoid a => STMQueueStore q -> (q -> IO a) -> IO a
withLoadedQueues st f = readTVarIO (queues st) >>= foldM run mempty
  where
    run !acc = fmap (acc <>) . f

withQueueRec :: TVar (Maybe QueueRec) -> (QueueRec -> STM a) -> IO (Either ErrorType a)
withQueueRec qr a = atomically $ readQueueRec qr >>= mapM a

withNotBlockedQueue :: TVar (Maybe QueueRec) -> (QueueRec -> STM a) -> IO (Either ErrorType a)
withNotBlockedQueue qr a = atomically $ readQueueRec qr $>>= \q@QueueRec {status} -> mapM (\_ -> a q) $ checkNotBlocked status

setStatus :: TVar (Maybe QueueRec) -> ServerEntityStatus -> IO (Either ErrorType ())
setStatus qr status =
  atomically $ stateTVar' qr $ \case
    Just q -> (Right (), Just q {status})
    Nothing -> (Left AUTH, Nothing)

addServiceQueue :: STMQueueStore q -> (STMService -> TVar (Set QueueId, IdsHash)) -> QueueId -> ServiceId -> STM ()
addServiceQueue = setServiceQueues_ S.insert
{-# INLINE addServiceQueue #-}

removeServiceQueue :: STMQueueStore q -> (STMService -> TVar (Set QueueId, IdsHash)) -> QueueId -> ServiceId -> STM ()
removeServiceQueue = setServiceQueues_ S.delete
{-# INLINE removeServiceQueue #-}

setServiceQueues_ :: (QueueId -> Set QueueId -> Set QueueId) -> STMQueueStore q -> (STMService -> TVar (Set QueueId, IdsHash)) -> QueueId -> ServiceId -> STM ()
setServiceQueues_ updateSet st serviceSel qId serviceId =
  TM.lookup serviceId (services st) >>= mapM_ (\v -> modifyTVar' (serviceSel v) update)
  where
    update (s, idsHash) =
      let !s' = updateSet qId s
          !idsHash' = queueIdHash qId <> idsHash
       in (s', idsHash')

removeNotifier :: STMQueueStore q -> NtfCreds -> STM ()
removeNotifier st NtfCreds {notifierId = nId, ntfServiceId} = do
  TM.delete nId $ notifiers st
  mapM_ (removeServiceQueue st serviceNtfQueues nId) ntfServiceId

readQueueRec :: TVar (Maybe QueueRec) -> STM (Either ErrorType QueueRec)
readQueueRec qr = maybe (Left AUTH) Right <$> readTVar qr
{-# INLINE readQueueRec #-}

readQueueRecIO :: TVar (Maybe QueueRec) -> IO (Either ErrorType QueueRec)
readQueueRecIO qr = maybe (Left AUTH) Right <$> readTVarIO qr
{-# INLINE readQueueRecIO #-}

withLog' :: Text -> TVar (Maybe (StoreLog 'WriteMode)) -> (StoreLog 'WriteMode -> IO ()) -> IO (Either ErrorType ())
withLog' name sl action =
  readTVarIO sl
    >>= maybe (pure $ Right ()) (E.uninterruptibleMask_ . E.try . action >=> bimapM logErr pure)
  where
    logErr :: E.SomeException -> IO ErrorType
    logErr e = logError ("STORE: " <> err) $> STORE err
      where
        err = name <> ", withLog, " <> tshow e

withLog :: Text -> STMQueueStore q -> (StoreLog 'WriteMode -> IO ()) -> IO (Either ErrorType ())
withLog name = withLog' name . storeLog
{-# INLINE withLog #-}
