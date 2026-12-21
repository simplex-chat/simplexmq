{-# LANGUAGE CPP #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE KindSignatures #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}

module Simplex.Messaging.Server.QueueStore
  ( QueueRec (..),
    NtfCreds (..),
    ServiceRec (..),
    CertFingerprint,
    ServerEntityStatus (..),
    QueueReport (..),
    ReportStatus (..),
    ReportedQueueId,
    ReportedQueue (..),
    ReportList (..),
    isSecuredMsgQueue,
    reportList,
    statusReportList,
    maxPendingQueues,
    maxQueueReports,
  ) where

import Control.Applicative (optional, (<|>))
import qualified Data.Aeson as J
import qualified Data.Aeson.Parser as J
import qualified Data.Aeson.Types as JT
import qualified Data.Attoparsec.ByteString.Char8 as A
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy.Char8 as LB
import Data.Functor (($>))
import Data.Int (Int64)
import Data.List.NonEmpty (NonEmpty)
import Data.Maybe (isJust)
import Data.Text (Text)
import qualified Data.X509 as X
import qualified Data.X509.Validation as XV
import Simplex.Messaging.Agent.Protocol (AConnShortLink)
import Simplex.Messaging.Encoding
import Simplex.Messaging.Encoding.String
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

type ReportedQueueId = Int64

data ReportedQueue = ReportedQueue
  { reportedQueueId :: ReportedQueueId,
    queueRecipientId :: Maybe RecipientId,
    link :: AConnShortLink,
    reportStatus :: ReportStatus,
    statusAt :: SystemSeconds,
    reportCount :: Int,
    newReportCount :: Int
  }
  deriving (Eq, Show)

data ReportList = RLNew | RLReview | RLReported | RLBlocked | RLProcessed
  deriving (Eq, Ord, Show, Enum, Bounded)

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

maxPendingQueues :: Int
maxPendingQueues = 1000

maxQueueReports :: Int
maxQueueReports = 200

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

#if defined(dbServerPostgres)
instance FromField ReportStatus where fromField = fromTextField_ $ eitherToMaybe . strDecode . encodeUtf8

instance ToField ReportStatus where toField = toField . decodeLatin1 . strEncode

instance FromField ServerEntityStatus where fromField = fromTextField_ $ eitherToMaybe . strDecode . encodeUtf8

instance ToField ServerEntityStatus where toField = toField . decodeLatin1 . strEncode
#endif
