{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE TypeFamilies #-}
{-# LANGUAGE TypeFamilyDependencies #-}

module Simplex.Messaging.Server.QueueStore.Types
  ( StoreQueueClass (..),
    QueueStoreClass (..),
    EntityCounts (..),
  ) where

import Control.Concurrent.STM
import Data.Int (Int64)
import Data.List.NonEmpty (NonEmpty)
import Data.Map.Strict (Map)
import Simplex.Messaging.Agent.Protocol (ConnShortLink, ConnectionMode (..))
import Simplex.Messaging.Protocol
import Simplex.Messaging.Server.QueueStore
import Simplex.Messaging.SystemTime

class StoreQueueClass q where
  recipientId :: q -> RecipientId
  queueRec :: q -> TVar (Maybe QueueRec)

class StoreQueueClass q => QueueStoreClass q s where
  type QueueStoreCfg s
  newQueueStore :: QueueStoreCfg s -> IO s
  closeQueueStore :: s -> IO ()
  getEntityCounts :: s -> IO EntityCounts
  compactQueues :: s -> IO Int64
  addQueue_ :: s -> (RecipientId -> QueueRec -> IO q) -> RecipientId -> QueueRec -> IO (Either ErrorType q)
  getQueue_ :: QueueParty p => s -> (RecipientId -> QueueRec -> IO q) -> SParty p -> QueueId -> IO (Either ErrorType q)
  getQueues_ :: BatchParty p => s -> (RecipientId -> QueueRec -> IO q) -> SParty p -> [QueueId] -> IO [Either ErrorType q]
  getQueueLinkData :: s -> q -> LinkId -> IO (Either ErrorType QueueLinkData)
  addQueueLinkData :: s -> q -> LinkId -> QueueLinkData -> IO (Either ErrorType ())
  deleteQueueLinkData :: s -> q -> IO (Either ErrorType ())
  secureQueue :: s -> q -> SndPublicAuthKey -> IO (Either ErrorType ())
  updateKeys :: s -> q -> NonEmpty RcvPublicAuthKey -> IO (Either ErrorType ())
  addQueueNotifier :: s -> q -> NtfCreds -> IO (Either ErrorType (Maybe NtfCreds))
  deleteQueueNotifier :: s -> q -> IO (Either ErrorType (Maybe NtfCreds))
  suspendQueue :: s -> q -> IO (Either ErrorType ())
  blockQueue :: s -> q -> BlockingInfo -> IO (Either ErrorType ())
  unblockQueue :: s -> q -> IO (Either ErrorType ())
  updateQueueTime :: s -> q -> SystemDate -> IO (Either ErrorType QueueRec)
  updateQueuesTime :: s -> SystemDate -> NonEmpty q -> IO (Either ErrorType ())
  deleteStoreQueue :: s -> q -> IO (Either ErrorType QueueRec)
  getCreateService :: s -> ServiceRec -> IO (Either ErrorType ServiceId)
  setQueueService :: (PartyI p, ServiceParty p) => s -> q -> SParty p -> Maybe ServiceId -> IO (Either ErrorType ())
  setQueueServices :: (PartyI p, ServiceParty p) => s -> SParty p -> Maybe ServiceId -> [q] -> IO (Either ErrorType (Map RecipientId (Either ErrorType ())))
  getQueueNtfServices :: s -> [(NotifierId, a)] -> IO (Either ErrorType ([(Maybe ServiceId, [(NotifierId, a)])], [(NotifierId, a)]))
  getServiceQueueCountHash :: (PartyI p, ServiceParty p) => s -> SParty p -> ServiceId -> IO (Either ErrorType (Int64, IdsHash))
  addQueueReport :: s -> q -> ContactLink -> Either QueueReport QueueReportId -> IO (Either ErrorType QueueReportId)
  addAdminReport :: s -> q -> ContactLink -> Either QueueReport QueueReportId -> ReportStatus -> SystemSeconds -> IO (Either ErrorType QueueReportId)
  setReportedLink :: s -> ReportedQueueId -> ConnShortLink 'CMContact -> IO (Either ErrorType ())
  setReportStatus :: s -> ReportedQueueId -> ReportStatus -> SystemSeconds -> IO (Either ErrorType ())
  getReportedQueues :: s -> ReportList -> Maybe (SystemSeconds, ReportedQueueId) -> Int -> IO (Either ErrorType [ReportedQueue])
  getReportedQueue :: s -> ReportedQueueId -> IO (Either ErrorType (Maybe ReportedQueue))
  getRecipientReportedQueue :: s -> RecipientId -> IO (Either ErrorType (Maybe ReportedQueue))
  getLinkReportedQueue :: s -> ContactLink -> IO (Either ErrorType (Maybe ReportedQueue))
  getQueueReports :: s -> ReportedQueueId -> IO (Either ErrorType [(QueueReportId, QueueReport)])
  getReportReason :: s -> ReportedQueueId -> IO (Either ErrorType (Maybe BlockingReason))
  getReport :: s -> QueueReportId -> IO (Either ErrorType (Maybe (QueueReport, [ReportedQueue])))
  getUnlinkedReports :: s -> Maybe QueueReportId -> Int -> IO (Either ErrorType [(QueueReportId, QueueReport)])
  getReportCounts :: s -> IO (Either ErrorType ReportCounts)
  deleteQueueReport :: s -> QueueReportId -> IO (Either ErrorType ())
  removeFromReports :: s -> ReportedQueueId -> IO (Either ErrorType ())
  getUnsentReport :: s -> IO (Either ErrorType (Maybe QueueReportId))
  setReportSent :: s -> QueueReportId -> Bool -> IO (Either ErrorType ())

data EntityCounts = EntityCounts
  { queueCount :: Int,
    notifierCount :: Int,
    rcvServiceCount :: Int,
    ntfServiceCount :: Int,
    rcvServiceQueuesCount :: Int,
    ntfServiceQueuesCount :: Int
  }
