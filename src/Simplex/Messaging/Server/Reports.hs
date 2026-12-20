{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}

module Simplex.Messaging.Server.Reports
  ( ReportedLink (..),
    LinkReport (..),
    LinkStatus (..),
    LinkList (..),
    LinkContent (..),
    ReportStore,
    ReportLogRecord (..),
    newReportStore,
    closeReportStore,
    addReport,
    setLinkStatus,
    deleteReportedLink,
    getReportedLink,
    getReportedLinks,
    linkList,
    shortLinkId,
    linkContent,
    maxCommentLength,
    maxPendingLinks,
    maxStoredReports,
  ) where

import Control.Applicative ((<|>))
import Control.Concurrent.STM
import Control.Logger.Simple
import Control.Monad
import Data.Aeson ((.!=), (.:), (.:?))
import qualified Data.Aeson as J
import qualified Data.Aeson.Parser as J
import qualified Data.Aeson.Types as JT
import qualified Data.Attoparsec.ByteString.Char8 as A
import Data.Bifunctor (bimap)
import Data.ByteString.Char8 (ByteString)
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy.Char8 as LB
import Data.Functor (($>))
import Data.List (sortOn)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as M
import Data.Ord (Down (..))
import Data.Text (Text)
import qualified Data.Text as T
import Simplex.Messaging.Agent.Protocol (AConnShortLink (..), AgentErrorType, ConnLinkData, ConnShortLink (..), ConnectionMode (..), FixedLinkData, linkUserData')
import Simplex.Messaging.Compression (limitDecompress')
import Simplex.Messaging.Crypto.ShortLink (contactShortLinkKdf, decryptLinkData, invShortLinkKdf)
import Simplex.Messaging.Encoding.String
import Simplex.Messaging.Protocol (BlockingReason, LinkId, QueueLinkData)
import Simplex.Messaging.Server.StoreLog (closeStoreLog, readLogLines, readWriteStoreLog, writeStoreLogRecord)
import Simplex.Messaging.Server.StoreLog.Types (StoreLog)
import Simplex.Messaging.SystemTime
import Simplex.Messaging.Util ((<$?>))
import System.IO (IOMode (..))

data LinkReport = LinkReport
  { reason :: Maybe BlockingReason,
    comment :: Text,
    reportedAt :: SystemSeconds
  }
  deriving (Eq, Show)

data LinkStatus
  = LSNew
  | LSReview
  | LSBlocked BlockingReason
  | LSDismissed
  | LSUnblocked
  deriving (Eq, Show)

data LinkList = LLNew | LLReview | LLBlocked | LLProcessed
  deriving (Eq, Ord, Show, Enum, Bounded)

data ReportedLink = ReportedLink
  { link :: AConnShortLink,
    linkStatus :: LinkStatus,
    statusAt :: SystemSeconds,
    reportCount :: Int,
    reports :: [LinkReport]
  }
  deriving (Show)

data ReportLogRecord
  = RLReport AConnShortLink LinkReport
  | RLStatus AConnShortLink LinkStatus SystemSeconds
  | RLCount AConnShortLink Int
  | RLDelete LinkId
  deriving (Eq, Show)

data ReportStore = ReportStore
  { links :: TVar (Map LinkId ReportedLink),
    storeLog :: StoreLog 'WriteMode
  }

data LinkContent = LinkContent
  { displayName :: Text,
    fullName :: Text,
    description :: Maybe Text,
    image :: Maybe Text,
    message :: Maybe Text
  }
  deriving (Eq, Show)

maxCommentLength :: Int
maxCommentLength = 1000

maxPendingLinks :: Int
maxPendingLinks = 1000

maxStoredReports :: Int
maxStoredReports = 20

maxLinkDataLength :: Int
maxLinkDataLength = 262144

linkList :: LinkStatus -> LinkList
linkList = \case
  LSNew -> LLNew
  LSReview -> LLReview
  LSBlocked _ -> LLBlocked
  LSDismissed -> LLProcessed
  LSUnblocked -> LLProcessed

shortLinkId :: AConnShortLink -> LinkId
shortLinkId (ACSL _ l) = case l of
  CSLInvitation _ _ lnkId _ -> lnkId
  CSLContact _ _ _ k -> fst $ contactShortLinkKdf k

newReportStore :: FilePath -> IO ReportStore
newReportStore f = do
  links <- newTVarIO M.empty
  storeLog <- readWriteStoreLog readReports writeReports f links
  pure ReportStore {links, storeLog}
  where
    readReports path ls = readLogLines False path $ \_ s -> case strDecode s of
      Right r -> atomically $ modifyTVar' ls $ applyRecord r
      Left e -> logError $ "reports log: " <> T.pack e
    writeReports sl ls = readTVarIO ls >>= mapM_ (mapM_ (writeStoreLogRecord sl) . linkRecords) . M.elems
    linkRecords ReportedLink {link, linkStatus, statusAt, reportCount, reports} =
      map (RLReport link) (reverse reports)
        <> [RLStatus link linkStatus statusAt]
        <> [RLCount link reportCount | reportCount /= length reports]

closeReportStore :: ReportStore -> IO ()
closeReportStore = closeStoreLog . storeLog

applyRecord :: ReportLogRecord -> Map LinkId ReportedLink -> Map LinkId ReportedLink
applyRecord = \case
  RLReport link r@LinkReport {reportedAt} -> M.alter (Just . maybe (newLink link r reportedAt) (addLinkReport r)) (shortLinkId link)
  RLStatus link linkStatus ts -> M.alter (Just . maybe (ReportedLink link linkStatus ts 0 []) (\rl -> rl {linkStatus, statusAt = ts})) (shortLinkId link)
  RLCount link reportCount -> M.adjust (\rl -> rl {reportCount}) (shortLinkId link)
  RLDelete lnkId -> M.delete lnkId
  where
    newLink link r ts = ReportedLink {link, linkStatus = LSNew, statusAt = ts, reportCount = 1, reports = [r]}
    addLinkReport r@LinkReport {reportedAt} rl@ReportedLink {linkStatus, reportCount, reports} =
      let (linkStatus', statusAt') = if linkList linkStatus == LLProcessed then (LSNew, reportedAt) else (linkStatus, statusAt rl)
       in rl {linkStatus = linkStatus', statusAt = statusAt', reportCount = reportCount + 1, reports = take maxStoredReports (r : reports)}

addReport :: ReportStore -> AConnShortLink -> LinkReport -> IO Bool
addReport st link r = do
  added <- atomically $ do
    ls <- readTVar (links st)
    let pending = M.size $ M.filter ((`elem` [LLNew, LLReview]) . linkList . linkStatus) ls
    if M.member (shortLinkId link) ls || pending < maxPendingLinks
      then modifyTVar' (links st) (applyRecord record) $> True
      else pure False
  when added $ writeStoreLogRecord (storeLog st) record
  pure added
  where
    record = RLReport link r

setLinkStatus :: ReportStore -> AConnShortLink -> LinkStatus -> SystemSeconds -> IO ()
setLinkStatus st link status ts = updateStore st $ RLStatus link status ts

deleteReportedLink :: ReportStore -> LinkId -> IO ()
deleteReportedLink st = updateStore st . RLDelete

updateStore :: ReportStore -> ReportLogRecord -> IO ()
updateStore st r = do
  atomically $ modifyTVar' (links st) (applyRecord r)
  writeStoreLogRecord (storeLog st) r

getReportedLink :: ReportStore -> LinkId -> IO (Maybe ReportedLink)
getReportedLink st lnkId = M.lookup lnkId <$> readTVarIO (links st)

getReportedLinks :: ReportStore -> IO (Map LinkList [(LinkId, ReportedLink)])
getReportedLinks st = groupLinks <$> readTVarIO (links st)
  where
    groupLinks = M.map (sortOn (Down . statusAt . snd)) . M.fromListWith (<>) . map (\l@(_, rl) -> (linkList $ linkStatus rl, [l])) . M.toList

linkContent :: AConnShortLink -> QueueLinkData -> Either String LinkContent
linkContent (ACSL _ l) d = do
  s <- case l of
    CSLInvitation _ _ _ k -> userData $ decryptLinkData @'CMInvitation k (invShortLinkKdf k) d
    CSLContact _ _ _ k -> userData $ decryptLinkData @'CMContact k (snd $ contactShortLinkKdf k) d
  s' <- case B.uncons s of
    Just ('X', compressed) -> limitDecompress' maxLinkDataLength compressed
    _ -> Right s
  J.eitherDecodeStrict s' >>= JT.parseEither contentP
  where
    userData :: Either AgentErrorType (FixedLinkData c, ConnLinkData c) -> Either String ByteString
    userData = bimap show (linkUserData' . snd)
    contentP = J.withObject "link data" $ \o -> do
      profile <- o .: "profile" <|> o .: "groupProfile" <|> o .: "relayProfile"
      message <- o .:? "message" >>= fmap join . mapM (.:? "text")
      J.withObject "profile" (profileP message) profile
    profileP message p = do
      displayName <- p .: "displayName"
      fullName <- p .:? "fullName" .!= ""
      shortDescr <- p .:? "shortDescr"
      descr <- p .:? "description"
      image <- (>>= imageUri) <$> p .:? "image"
      pure LinkContent {displayName, fullName, description = shortDescr <|> descr, image, message}
    imageUri i = if "data:image/" `T.isPrefixOf` i then Just i else Nothing

instance StrEncoding LinkStatus where
  strEncode = \case
    LSNew -> "new"
    LSReview -> "review"
    LSBlocked r -> "blocked=" <> strEncode r
    LSDismissed -> "dismissed"
    LSUnblocked -> "unblocked"
  strP =
    A.takeTill (\c -> c == ' ' || c == '=') >>= \case
      "new" -> pure LSNew
      "review" -> pure LSReview
      "blocked" -> LSBlocked <$> (A.char '=' *> strP)
      "dismissed" -> pure LSDismissed
      "unblocked" -> pure LSUnblocked
      _ -> fail "bad LinkStatus"

instance StrEncoding LinkReport where
  strEncode LinkReport {reason, comment, reportedAt} =
    B.unwords [maybe "other" strEncode reason, strEncode reportedAt, LB.toStrict $ J.encode comment]
  strP = do
    reason <- ("other" $> Nothing <|> Just <$> strP) <* A.space
    reportedAt <- strP <* A.space
    comment <- JT.parseEither J.parseJSON <$?> J.json'
    pure LinkReport {reason, comment, reportedAt}

instance StrEncoding ReportLogRecord where
  strEncode = \case
    RLReport link r -> strEncode (Str "report", link, r)
    RLStatus link status ts -> strEncode (Str "status", link, status, ts)
    RLCount link n -> strEncode (Str "count", link, n)
    RLDelete lnkId -> strEncode (Str "delete", lnkId)
  strP =
    A.takeTill (== ' ') >>= \case
      "report" -> RLReport <$> _strP <*> _strP
      "status" -> RLStatus <$> _strP <*> _strP <*> _strP
      "count" -> RLCount <$> _strP <*> _strP
      "delete" -> RLDelete <$> _strP
      _ -> fail "bad ReportLogRecord"
