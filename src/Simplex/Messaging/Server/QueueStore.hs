{-# LANGUAGE CPP #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE KindSignatures #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE StandaloneDeriving #-}
{-# LANGUAGE TemplateHaskell #-}

module Simplex.Messaging.Server.QueueStore
  ( QueueRec (..),
    NtfCreds (..),
    ServiceRec (..),
    CertFingerprint,
    ServerEntityStatus (..),
    QueueReport (..),
    ReportStatus (..),
    ReportedQueueId (..),
    QueueReportId (..),
    ContactLink,
    ReportedQueue (..),
    ReportList (..),
    ReportCounts (..),
    noReportCounts,
    addReportCount,
    isSecuredMsgQueue,
    checkNotBlocked,
    newReportedQueue,
    reportList,
    statusReportList,
    isBlockedQueue,
    subtractReport,
    addStoredReport,
    shortLinkId,
    contactLinkQueueId,
    isServerLink,
    maxLinkLength,
    maxQueueReports,
    oldReportAge,
  ) where

import Control.Applicative (optional, (<|>))
import qualified Data.Aeson as J
import qualified Data.Aeson.Parser as J
import qualified Data.Aeson.TH as JQ
import qualified Data.Aeson.Types as JT
import qualified Data.Attoparsec.ByteString.Char8 as A
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy.Char8 as LB
import Data.Functor (($>))
import Data.Int (Int64)
import Data.List (find)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (isJust, listToMaybe)
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.X509 as X
import qualified Data.X509.Validation as XV
import Simplex.Messaging.Agent.Protocol (ConnReqUriData (..), ConnShortLink (..), ConnectionLink (..), ConnectionMode (..), ConnectionRequestUri (..), SMPQueue (..))
import qualified Simplex.Messaging.Crypto as C
import Simplex.Messaging.Crypto.ShortLink (contactShortLinkKdf)
import Simplex.Messaging.Encoding
import Simplex.Messaging.Encoding.String
import Simplex.Messaging.Parsers (defaultJSON, dropPrefix, enumJSON, taggedObjectJSON)
import Simplex.Messaging.Protocol
import Simplex.Messaging.SystemTime
import Simplex.Messaging.Transport (SMPServiceRole)
import Simplex.Messaging.Util ((<$?>))
#if defined(dbServerPostgres)
import Data.Text.Encoding (decodeLatin1, encodeUtf8)
import Database.PostgreSQL.Simple.FromField (FromField (..))
import Database.PostgreSQL.Simple.ToField (ToField (..))
import Simplex.Messaging.Agent.Store.Postgres.DB (fromTextField_)
import Simplex.Messaging.Util (eitherToMaybe)
#endif

data QueueRec = QueueRec
  { recipientKeys :: NonEmpty RcvPublicAuthKey,
    rcvDhSecret :: RcvDhSecret,
    senderId :: SenderId,
    senderKey :: Maybe SndPublicAuthKey,
    queueMode :: Maybe QueueMode,
    queueData :: Maybe (LinkId, QueueLinkData),
    notifier :: Maybe NtfCreds,
    status :: ServerEntityStatus,
    updatedAt :: Maybe SystemDate,
    rcvServiceId :: Maybe ServiceId
  }
  deriving (Show)

isSecuredMsgQueue :: QueueRec -> Bool
isSecuredMsgQueue QueueRec {queueMode, senderKey} = case queueMode of
  Just QMContact -> False
  _ -> isJust senderKey

data NtfCreds = NtfCreds
  { notifierId :: NotifierId,
    notifierKey :: NtfPublicAuthKey,
    rcvNtfDhSecret :: RcvNtfDhSecret,
    ntfServiceId :: Maybe ServiceId
  }
  deriving (Show)

instance StrEncoding NtfCreds where
  strEncode NtfCreds {notifierId, notifierKey, rcvNtfDhSecret, ntfServiceId} =
    strEncode (notifierId, notifierKey, rcvNtfDhSecret)
      <> maybe "" ((" nsrv=" <>) . strEncode) ntfServiceId
  strP = do
    (notifierId, notifierKey, rcvNtfDhSecret) <- strP
    ntfServiceId <- optional $ " nsrv=" *> strP
    pure NtfCreds {notifierId, notifierKey, rcvNtfDhSecret, ntfServiceId}

data ServiceRec = ServiceRec
  { serviceId :: ServiceId,
    serviceRole :: SMPServiceRole,
    serviceCert :: X.CertificateChain,
    serviceCertHash :: XV.Fingerprint, -- SHA512 hash of long-term service client certificate. See comment for ClientHandshake.
    serviceCreatedAt :: SystemDate
    -- entitiesHash :: IdsHash -- a xor-hash of all associated entities
  }
  deriving (Show)

type CertFingerprint = B.ByteString

instance StrEncoding ServiceRec where
  strEncode ServiceRec {serviceId, serviceRole, serviceCert, serviceCertHash, serviceCreatedAt} =
    B.unwords
      [ "service_id=" <> strEncode serviceId,
        "role=" <> smpEncode serviceRole,
        "cert=" <> strEncode serviceCert,
        "cert_hash=" <> strEncode serviceCertHash,
        "created_at=" <> strEncode serviceCreatedAt
      ]
  strP = do
    serviceId <- "service_id=" *> strP
    serviceRole <- " role=" *> smpP
    serviceCert <- " cert=" *> strP
    serviceCertHash <- " cert_hash=" *> strP
    serviceCreatedAt <- " created_at=" *> strP
    pure ServiceRec {serviceId, serviceRole, serviceCert, serviceCertHash, serviceCreatedAt}

data ServerEntityStatus
  = EntityActive
  | EntityBlocked BlockingInfo
  | EntityOff
  deriving (Eq, Show)

instance StrEncoding ServerEntityStatus where
  strEncode = \case
    EntityActive -> "active"
    EntityBlocked info -> "blocked," <> strEncode info
    EntityOff -> "off"
  strP =
    "active" $> EntityActive
      <|> "blocked," *> (EntityBlocked <$> strP)
      <|> "off" $> EntityOff

data QueueReport = QueueReport
  { reason :: Maybe BlockingReason,
    comment :: Text,
    reportedAt :: SystemSeconds
  }
  deriving (Eq, Show)

data ReportStatus
  = RSNew
  | RSReview
  | RSBlocked BlockingReason
  | RSDismissed
  | RSUnblocked
  deriving (Eq, Show)

newtype ReportedQueueId = ReportedQueueId Int64
  deriving (Eq, Ord, Show)
  deriving newtype (Num, StrEncoding, J.FromJSON, J.ToJSON)

newtype QueueReportId = QueueReportId Int64
  deriving (Eq, Ord, Show)
  deriving newtype (Num, StrEncoding, J.FromJSON, J.ToJSON)

type ContactLink = ConnectionLink 'CMContact

data ReportedQueue = ReportedQueue
  { reportedQueueId :: ReportedQueueId,
    queueRecipientId :: Maybe RecipientId,
    queueSenderId :: SenderId,
    queueLinkId :: Maybe LinkId,
    link :: ContactLink,
    reportStatus :: ReportStatus,
    statusAt :: SystemSeconds,
    reportCount :: Int,
    newReportCount :: Int
  }
  deriving (Eq, Show)

data ReportList = RLNew | RLReview | RLReported | RLBlocked | RLProcessed
  deriving (Eq, Ord, Show, Enum, Bounded)

data ReportCounts = ReportCounts
  { countNew :: Int,
    countReview :: Int,
    countReported :: Int,
    countBlocked :: Int,
    countProcessed :: Int
  }
  deriving (Eq, Show)

noReportCounts :: ReportCounts
noReportCounts = ReportCounts 0 0 0 0 0

addReportCount :: ReportCounts -> (ReportList, Int) -> ReportCounts
addReportCount c (l, n) = case l of
  RLNew -> c {countNew = countNew c + n}
  RLReview -> c {countReview = countReview c + n}
  RLReported -> c {countReported = countReported c + n}
  RLBlocked -> c {countBlocked = countBlocked c + n}
  RLProcessed -> c {countProcessed = countProcessed c + n}

reportList :: ReportedQueue -> ReportList
reportList ReportedQueue {reportStatus, newReportCount} = statusReportList reportStatus newReportCount

statusReportList :: ReportStatus -> Int -> ReportList
statusReportList status newReportCount = case status of
  RSNew -> RLNew
  RSReview -> RLReview
  RSBlocked _ -> RLBlocked
  RSDismissed -> reviewed
  RSUnblocked -> reviewed
  where
    reviewed = if newReportCount > 0 then RLReported else RLProcessed

checkNotBlocked :: ServerEntityStatus -> Either ErrorType ()
checkNotBlocked = \case
  EntityBlocked info -> Left $ BLOCKED info
  _ -> Right ()

newReportedQueue :: ReportedQueueId -> RecipientId -> QueueRec -> ContactLink -> ReportStatus -> SystemSeconds -> ReportedQueue
newReportedQueue reportedQueueId rId QueueRec {senderId, queueData} link reportStatus statusAt =
  ReportedQueue {reportedQueueId, queueRecipientId = Just rId, queueSenderId = senderId, queueLinkId = fst <$> queueData, link, reportStatus, statusAt, reportCount = 0, newReportCount = 0}

isNewReport :: ReportedQueue -> QueueReport -> Bool
isNewReport ReportedQueue {reportStatus, statusAt} QueueReport {reportedAt} = reportStatus == RSNew || reportedAt > statusAt

isBlockedQueue :: Bool -> ReportedQueue -> Bool
isBlockedQueue queueExists rq = queueExists && reportList rq == RLBlocked

subtractReport :: QueueReport -> ReportedQueue -> ReportedQueue
subtractReport r rq@ReportedQueue {reportCount, newReportCount} = rq {reportCount = n, newReportCount = min n n'}
  where
    n = max 0 $ reportCount - 1
    n' = if isNewReport rq r then max 0 $ newReportCount - 1 else newReportCount

addStoredReport :: (QueueReportId, QueueReport) -> [(QueueReportId, QueueReport)] -> [(QueueReportId, QueueReport)]
addStoredReport r@(_, QueueReport {reportedAt = RoundedSystemTime t}) rs
  | length rs < maxQueueReports = r : rs
  | otherwise = r : filter ((/= dropped) . Just . fst) rs
  where
    oldestFirst = reverse rs
    dropped = fst <$> (find (isOld . snd) oldestFirst <|> listToMaybe oldestFirst)
    isOld QueueReport {comment, reportedAt} = T.null comment && reportedAt < RoundedSystemTime (t - oldReportAge)

shortLinkId :: ConnShortLink 'CMContact -> LinkId
shortLinkId (CSLContact _ _ _ k) = fst $ contactShortLinkKdf k

contactLinkQueueId :: ContactLink -> Either LinkId SenderId
contactLinkQueueId = \case
  CLShort l -> Left $ shortLinkId l
  CLFull (CRContactUri ConnReqUriData {crSmpQueues = q :| _} _) -> Right $ queueId q

isServerLink :: C.KeyHash -> ContactLink -> Bool
isServerLink serverIdentity link =
  B.length s <= maxLinkLength && strDecode s == Right link && case link of
    CLShort _ -> True
    CLFull (CRContactUri ConnReqUriData {crSmpQueues = q :| _} _) -> keyHash (qServer q) == serverIdentity
  where
    s = strEncode link

maxLinkLength :: Int
maxLinkLength = 4096

maxQueueReports :: Int
maxQueueReports = 200

oldReportAge :: Int64
oldReportAge = 72 * 3600

instance StrEncoding ReportedQueue where
  strEncode ReportedQueue {reportedQueueId, queueRecipientId, queueSenderId, queueLinkId, link, reportStatus, statusAt, reportCount, newReportCount} =
    B.unwords
      [ strEncode reportedQueueId,
        strEncode queueRecipientId,
        strEncode queueSenderId,
        strEncode queueLinkId,
        strEncode link,
        strEncode reportStatus,
        strEncode statusAt,
        strEncode reportCount,
        strEncode newReportCount
      ]
  strP = do
    reportedQueueId <- strP_
    queueRecipientId <- strP_
    queueSenderId <- strP_
    queueLinkId <- strP_
    link <- strDecode <$?> A.takeTill (== ' ') <* A.space
    reportStatus <- strP_
    statusAt <- strP_
    reportCount <- strP_
    newReportCount <- strP
    pure ReportedQueue {reportedQueueId, queueRecipientId, queueSenderId, queueLinkId, link, reportStatus, statusAt, reportCount, newReportCount}

instance StrEncoding QueueReport where
  strEncode QueueReport {reason, comment, reportedAt} =
    B.unwords [maybe "other" strEncode reason, strEncode reportedAt, LB.toStrict $ J.encode comment]
  strP = do
    reason <- ("other" $> Nothing <|> Just <$> strP) <* A.space
    reportedAt <- strP <* A.space
    comment <- JT.parseEither J.parseJSON <$?> J.json'
    pure QueueReport {reason, comment, reportedAt}

instance StrEncoding ReportStatus where
  strEncode = \case
    RSNew -> "new"
    RSReview -> "review"
    RSBlocked r -> "blocked=" <> strEncode r
    RSDismissed -> "dismissed"
    RSUnblocked -> "unblocked"
  strP =
    A.takeTill (\c -> c == ' ' || c == '=') >>= \case
      "new" -> pure RSNew
      "review" -> pure RSReview
      "blocked" -> RSBlocked <$> (A.char '=' *> strP)
      "dismissed" -> pure RSDismissed
      "unblocked" -> pure RSUnblocked
      _ -> fail "bad ReportStatus"

$(JQ.deriveJSON (taggedObjectJSON $ dropPrefix "Entity") ''ServerEntityStatus)

$(JQ.deriveJSON defaultJSON ''QueueReport)

$(JQ.deriveJSON (taggedObjectJSON $ dropPrefix "RS") ''ReportStatus)

$(JQ.deriveJSON defaultJSON ''ReportedQueue)

$(JQ.deriveJSON (enumJSON $ dropPrefix "RL") ''ReportList)

$(JQ.deriveJSON defaultJSON {J.fieldLabelModifier = dropPrefix "count"} ''ReportCounts)

#if defined(dbServerPostgres)
deriving newtype instance FromField ReportedQueueId

deriving newtype instance ToField ReportedQueueId

deriving newtype instance FromField QueueReportId

deriving newtype instance ToField QueueReportId

instance FromField ReportStatus where fromField = fromTextField_ $ eitherToMaybe . strDecode . encodeUtf8

instance ToField ReportStatus where toField = toField . decodeLatin1 . strEncode

instance FromField ServerEntityStatus where fromField = fromTextField_ $ eitherToMaybe . strDecode . encodeUtf8

instance ToField ServerEntityStatus where toField = toField . decodeLatin1 . strEncode
#endif
