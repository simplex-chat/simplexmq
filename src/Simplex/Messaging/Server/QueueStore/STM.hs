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
    updateReportedQueue,
    restoreReport,
    restoreLink,
    restoreFirstLink,
    restoreReportStatus,
    restoredStatus,
    restoreAdminReport,
    clearDeletedRecipients,
    removeReport,
    unlinkReportedQueue,
  )
where

import qualified Control.Exception as E
import Control.Logger.Simple
import Control.Monad
import Data.Bifunctor (first, second)
import Data.Bitraversable (bimapM)
import Data.Functor (($>))
import Data.Int (Int64)
import Data.List (find, partition, sortOn)
import Data.List.NonEmpty (NonEmpty (..))
import qualified Data.List.NonEmpty as L
import qualified Data.Map.Strict as M
import Data.Maybe (catMaybes, listToMaybe)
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
import Simplex.Messaging.Util (anyM, ifM, stateTVar', tshow, unlessM, ($>>), ($>>=), (<$$), (<$$>))
import System.IO
import UnliftIO.STM

data STMQueueStore q = STMQueueStore
  { queues :: TMap RecipientId q,
    senders :: TMap SenderId RecipientId,
    notifiers :: TMap NotifierId RecipientId,
    services :: TMap ServiceId STMService,
    serviceCerts :: TMap CertFingerprint ServiceId,
    links :: TMap LinkId RecipientId,
    reports :: TMap ReportedQueueId (ReportedQueue, NonEmpty QueueReportId),
    storedReports :: TMap QueueReportId (QueueReport, Set ReportedQueueId),
    reportedQueues :: TMap RecipientId ReportedQueueId,
    lastReportedQueueId :: TVar ReportedQueueId,
    lastQueueReportId :: TVar QueueReportId,
    unsentReports :: TVar (Set QueueReportId),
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
    storedReports <- TM.emptyIO
    reportedQueues <- TM.emptyIO
    lastReportedQueueId <- newTVarIO 0
    lastQueueReportId <- newTVarIO 0
    unsentReports <- newTVarIO S.empty
    reportsLock <- createLockIO
    storeLog <- newTVarIO Nothing
    pure STMQueueStore {queues, senders, notifiers, links, services, serviceCerts, reports, storedReports, reportedQueues, lastReportedQueueId, lastQueueReportId, unsentReports, reportsLock, storeLog}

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

  addQueueReport :: STMQueueStore q -> q -> ContactLink -> Either QueueReport QueueReportId -> IO (Either ErrorType QueueReportId)
  addQueueReport st sq link r_ =
    withLock' (reportsLock st) "addQueueReport" $
      withQueueStatus checkNotBlocked (queueRec sq) (\qr -> storeReport st sq qr link r_)
        $>>= \(created_, rqId, rq_, rId) -> rId <$$ withLog "addQueueReport" st (\s -> logAddedReport s created_ rq_ rqId rId)

  addAdminReport :: STMQueueStore q -> q -> ContactLink -> Either QueueReport QueueReportId -> ReportStatus -> SystemSeconds -> IO (Either ErrorType QueueReportId)
  addAdminReport st sq link r_ status ts =
    withLock' (reportsLock st) "addAdminReport" $
      withQueueStatus (checkAdminReport status) (queueRec sq) add
        $>>= \((created_, rqId, rq_, rId), (statusId, n)) -> rId <$$ withLog "addAdminReport" st (\s -> logAddedReport s created_ rq_ rqId rId >> logReportStatus s rqId status ts statusId n 0)
    where
      add qr =
        storeReport st sq qr link r_ $>>= \added@(_, rqId, _, _) ->
          maybe (Left AUTH) (Right . (added,)) <$> updateReportStatus st rqId status ts

  setReportedLink :: STMQueueStore q -> ReportedQueueId -> ConnShortLink 'CMContact -> IO (Either ErrorType ())
  setReportedLink st rqId l =
    withLock' (reportsLock st) "setReportedLink" $
      atomically (TM.lookup rqId (reports st) >>= mapM update) >>= \case
        Nothing -> pure $ Left AUTH
        Just rq -> withLog "setReportedLink" st (`logReportedQueue` rq)
    where
      update :: (ReportedQueue, NonEmpty QueueReportId) -> STM ReportedQueue
      update (rq, rIds) = do
        let rq' = rq {link = CLShort l, queueLinkId = Just $ shortLinkId l}
        rq' <$ restoreReportedQueue st rq' rIds

  setReportStatus :: STMQueueStore q -> ReportedQueueId -> ReportStatus -> SystemSeconds -> IO (Either ErrorType ())
  setReportStatus st rqId status ts =
    withLock' (reportsLock st) "setReportStatus" $
      atomically (updateReportStatus st rqId status ts) >>= \case
        Nothing -> pure $ Left AUTH
        Just (rId, n) -> withLog "setReportStatus" st $ \s -> logReportStatus s rqId status ts rId n 0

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
  getQueueReports st rqId = Right <$> atomically (linkedReports st rqId)

  getReportReason :: STMQueueStore q -> ReportedQueueId -> IO (Either ErrorType (Maybe BlockingReason))
  getReportReason st rqId = Right . newestReason <$> atomically (linkedReports st rqId)
    where
      newestReason rs = listToMaybe [r | (_, QueueReport {reason = Just r}) <- rs]

  getReport :: STMQueueStore q -> QueueReportId -> IO (Either ErrorType (Maybe (QueueReport, [ReportedQueue])))
  getReport st rId = Right <$> atomically (TM.lookup rId (storedReports st) >>= mapM withQueues)
    where
      withQueues (r, rqIds) = (r,) . map fst . catMaybes <$> mapM (`TM.lookup` reports st) (S.toList rqIds)

  getUnlinkedReports :: STMQueueStore q -> Maybe QueueReportId -> Int -> IO (Either ErrorType [(QueueReportId, QueueReport)])
  getUnlinkedReports st before_ n = Right . take n . unlinked . maybe id (\rId -> fst . M.split rId) before_ <$> readTVarIO (storedReports st)
    where
      unlinked rs = [(rId, r) | (rId, (r, rqIds)) <- M.toDescList rs, S.null rqIds]

  getReportCounts :: STMQueueStore q -> IO (Either ErrorType ReportCounts)
  getReportCounts st = Right <$> atomically (reportCounts <$> readTVar (reports st) <*> readTVar (storedReports st))
    where
      reportCounts rqs rs = (foldl' addReportCount noReportCounts $ map (reportList . fst) $ M.elems rqs) {countUnlinked = M.size $ M.filter (S.null . snd) rs}
      addReportCount c = \case
        RLNew -> c {countNew = countNew c + 1}
        RLReview -> c {countReview = countReview c + 1}
        RLReported -> c {countReported = countReported c + 1}
        RLBlocked -> c {countBlocked = countBlocked c + 1}
        RLProcessed -> c {countProcessed = countProcessed c + 1}

  deleteQueueReport :: STMQueueStore q -> QueueReportId -> IO (Either ErrorType ())
  deleteQueueReport st rId =
    withLock' (reportsLock st) "deleteQueueReport" $
      atomically (removeReport st rId)
        $>> withLog "deleteQueueReport" st (`logRemoveReport` rId)

  removeFromReports :: STMQueueStore q -> ReportedQueueId -> IO (Either ErrorType ())
  removeFromReports st rqId =
    withLock' (reportsLock st) "removeFromReports" $
      atomically (unlinkReportedQueue st rqId)
        $>> withLog "removeFromReports" st (`logRemoveFromReports` rqId)

  getUnsentReport :: STMQueueStore q -> IO (Either ErrorType (Maybe QueueReportId))
  getUnsentReport st = Right <$> atomically oldestUnsent
    where
      oldestUnsent =
        S.minView <$> readTVar (unsentReports st) >>= \case
          Nothing -> pure Nothing
          Just (rId, rIds) ->
            TM.member rId (storedReports st) >>= \case
              True -> pure $ Just rId
              False -> writeTVar (unsentReports st) rIds >> oldestUnsent

  setReportSent :: STMQueueStore q -> QueueReportId -> Bool -> IO (Either ErrorType ())
  setReportSent st rId sent =
    withLock' (reportsLock st) "setReportSent" $
      withLog "setReportSent" st (\s -> logReportSent s rId sent)
        $>> (Right <$> atomically (modifyTVar' (unsentReports st) $ if sent then S.delete rId else S.insert rId))

storeReport :: StoreQueueClass q => STMQueueStore q -> q -> QueueRec -> ContactLink -> Either QueueReport QueueReportId -> STM (Either ErrorType (Maybe QueueReport, ReportedQueueId, Maybe ReportedQueue, QueueReportId))
storeReport st sq qr link = \case
  Left r -> do
    rId <- (+ 1) <$> readTVar (lastQueueReportId st)
    restoreReport st rId True r
    Right <$> linkQueue (Just r) rId r
  Right rId ->
    TM.lookup rId (storedReports st) >>= \case
      Just (r, _) -> Right <$> linkQueue Nothing rId r
      Nothing -> pure $ Left AUTH
  where
    linkQueue created_ rId QueueReport {reportedAt} =
      TM.lookup (recipientId sq) (reportedQueues st) >>= \case
        Just rqId -> (created_, rqId, Nothing, rId) <$ restoreLink st rqId rId
        Nothing -> do
          rqId <- (+ 1) <$> readTVar (lastReportedQueueId st)
          let rq = newReportedQueue rqId (recipientId sq) qr link RSNew reportedAt
          (created_, rqId, Just rq, rId) <$ restoreFirstLink st rq rId

updateReportStatus :: STMQueueStore q -> ReportedQueueId -> ReportStatus -> SystemSeconds -> STM (Maybe (QueueReportId, Int))
updateReportStatus st rqId status ts = TM.lookup rqId (reports st) >>= mapM update
  where
    update (rq@ReportedQueue {reportCount}, rIds) = do
      rId <- readTVar $ lastQueueReportId st
      TM.insert rqId (rq {reportStatus = status, statusAt = ts, statusReportId = rId, newReportCount = 0}, rIds) $ reports st
      pure (rId, reportCount)

restoreReportedQueue :: STMQueueStore q -> ReportedQueue -> NonEmpty QueueReportId -> STM ()
restoreReportedQueue st rq@ReportedQueue {reportedQueueId = rqId, queueRecipientId} rIds = do
  TM.insert rqId (rq, rIds) $ reports st
  forM_ queueRecipientId $ \rId -> TM.insert rId rqId $ reportedQueues st
  modifyTVar' (lastReportedQueueId st) (max rqId)

updateReportedQueue :: STMQueueStore q -> ReportedQueue -> STM Bool
updateReportedQueue st rq@ReportedQueue {reportedQueueId = rqId, statusReportId} = do
  modifyTVar' (lastReportedQueueId st) (max rqId)
  modifyTVar' (lastQueueReportId st) (max statusReportId)
  TM.lookup rqId (reports st) >>= \case
    Just (_, rIds) -> True <$ restoreReportedQueue st rq rIds
    Nothing -> pure False

restoreReport :: STMQueueStore q -> QueueReportId -> Bool -> QueueReport -> STM ()
restoreReport st rId sent r = do
  TM.insert rId (r, S.empty) $ storedReports st
  unless sent $ modifyTVar' (unsentReports st) $ S.insert rId
  modifyTVar' (lastQueueReportId st) (max rId)

restoreLink :: STMQueueStore q -> ReportedQueueId -> QueueReportId -> STM Bool
restoreLink st rqId rId = TM.lookup rqId (reports st) >>= maybe (pure False) (\(rq, rIds) -> storeLink st rq (L.toList rIds) rId)

restoreFirstLink :: STMQueueStore q -> ReportedQueue -> QueueReportId -> STM Bool
restoreFirstLink st rq = storeLink st rq []

storeLink :: STMQueueStore q -> ReportedQueue -> [QueueReportId] -> QueueReportId -> STM Bool
storeLink st rq@ReportedQueue {reportedQueueId = rqId, reportCount, newReportCount} rIds rId
  | rId `elem` rIds = pure True
  | otherwise =
      TM.lookup rId (storedReports st) >>= \case
        Nothing -> pure False
        Just (QueueReport {reportedAt}, _) -> do
          dropped_ <-
            if length rIds < maxQueueReports
              then pure Nothing
              else droppedReport reportedAt . catMaybes <$> mapM (linkedReport st) rIds
          forM_ dropped_ $ \dId -> TM.update unlinkDropped dId $ storedReports st
          TM.adjust (second $ S.insert rqId) rId $ storedReports st
          let (newer, older) = span (> rId) $ maybe rIds (\dId -> filter (/= dId) rIds) dropped_
              rq' = rq {reportCount = reportCount + 1, newReportCount = if isNewReport rq rId then newReportCount + 1 else newReportCount}
          True <$ restoreReportedQueue st rq' (foldr L.cons (rId :| older) newer)
  where
    unlinkDropped (r, rqIds)
      | S.null rqIds' = Nothing
      | otherwise = Just (r, rqIds')
      where
        rqIds' = S.delete rqId rqIds

linkedReport :: STMQueueStore q -> QueueReportId -> STM (Maybe (QueueReportId, QueueReport))
linkedReport st rId = fmap ((rId,) . fst) <$> TM.lookup rId (storedReports st)

linkedReports :: STMQueueStore q -> ReportedQueueId -> STM [(QueueReportId, QueueReport)]
linkedReports st rqId = TM.lookup rqId (reports st) >>= maybe (pure []) (fmap catMaybes . mapM (linkedReport st) . L.toList . snd)

restoreReportStatus :: STMQueueStore q -> ReportedQueueId -> ReportStatus -> SystemSeconds -> QueueReportId -> Int -> Int -> STM ()
restoreReportStatus st rqId status ts rId n n' = do
  TM.adjust (first $ restoredStatus status ts rId n n') rqId $ reports st
  modifyTVar' (lastQueueReportId st) (max rId)

restoredStatus :: ReportStatus -> SystemSeconds -> QueueReportId -> Int -> Int -> ReportedQueue -> ReportedQueue
restoredStatus status ts rId n n' rq = rq {reportStatus = status, statusAt = ts, statusReportId = rId, reportCount = n, newReportCount = n'}

restoreAdminReport :: STMQueueStore q -> ReportedQueue -> STM ()
restoreAdminReport st rq@ReportedQueue {statusAt} = do
  rId <- (+ 1) <$> readTVar (lastQueueReportId st)
  restoreReport st rId True QueueReport {reason = Nothing, comment = "", reportedAt = statusAt, fromAdmin = True}
  void $ restoreFirstLink st rq {statusReportId = rId} rId

clearDeletedRecipients :: STMQueueStore q -> STM ()
clearDeletedRecipients st = readTVar (reports st) >>= mapM_ clear
  where
    clear (rq@ReportedQueue {reportedQueueId, queueRecipientId = Just rId}, rIds) =
      unlessM (TM.member rId $ queues st) $ do
        TM.delete rId $ reportedQueues st
        TM.insert reportedQueueId (rq {queueRecipientId = Nothing}, rIds) $ reports st
    clear _ = pure ()

removeReport :: STMQueueStore q -> QueueReportId -> STM (Either ErrorType ())
removeReport st rId =
  TM.lookupDelete rId (storedReports st) >>= \case
    Just (_, rqIds) -> Right <$> mapM_ unlink rqIds
    Nothing -> pure $ Left AUTH
  where
    unlink rqId = TM.lookup rqId (reports st) >>= mapM_ unlinkQueue
    unlinkQueue (rq@ReportedQueue {reportedQueueId}, rIds) = case L.nonEmpty (L.filter (/= rId) rIds) of
      Nothing -> removeReportedQueue st rq
      Just rIds' -> TM.insert reportedQueueId (subtractReport rId rq, rIds') $ reports st

unlinkReportedQueue :: STMQueueStore q -> ReportedQueueId -> STM (Either ErrorType ())
unlinkReportedQueue st rqId =
  TM.lookup rqId (reports st) >>= \case
    Just (rq, rIds) -> do
      forM_ rIds $ \rId -> TM.adjust (second $ S.delete rqId) rId $ storedReports st
      Right <$> removeReportedQueue st rq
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

withQueueStatus :: (ServerEntityStatus -> Either ErrorType ()) -> TVar (Maybe QueueRec) -> (QueueRec -> STM (Either ErrorType a)) -> IO (Either ErrorType a)
withQueueStatus check qr a = atomically $ readQueueRec qr $>>= \q@QueueRec {status} -> either (pure . Left) (\_ -> a q) $ check status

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
