{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE KindSignatures #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# OPTIONS_GHC -fno-warn-orphans #-}

module Simplex.Messaging.Server.StoreLog
  ( StoreLog, -- constructors are not exported
    StoreLogRecord (..), -- used in tests
    openWriteStoreLog,
    openReadStoreLog,
    storeLogFilePath,
    closeStoreLog,
    writeStoreLogRecord,
    logCreateQueue,
    logCreateLink,
    logDeleteLink,
    logSecureQueue,
    logUpdateKeys,
    logAddNotifier,
    logSuspendQueue,
    logBlockQueue,
    logUnblockQueue,
    logDeleteQueue,
    logDeleteNotifier,
    logUpdateQueueTime,
    logNewService,
    logQueueService,
    logReportedQueue,
    logReportStatus,
    logCreateReport,
    logLinkReport,
    logAddedReport,
    logRemoveReport,
    logRemoveFromReports,
    logLastReportId,
    logLastReportedQueueId,
    logReportSent,
    readWriteStoreLog,
    readLogLines,
    foldLogLines,
  )
where

import Control.Applicative (optional, (<|>))
import qualified Control.Exception as E
import Control.Logger.Simple
import Control.Monad
import qualified Data.Attoparsec.ByteString.Char8 as A
import qualified Data.ByteString.Char8 as B
import Data.Functor (($>))
import Data.List (sortOn, stripPrefix)
import Data.List.NonEmpty (NonEmpty)
import Data.Maybe (mapMaybe)
import qualified Data.Text as T
import Data.Time.Clock (UTCTime, addUTCTime, getCurrentTime, nominalDay)
import Data.Time.Format.ISO8601 (iso8601Show, iso8601ParseM)
import GHC.IO (catchAny)
import Simplex.Messaging.Encoding
import qualified Simplex.Messaging.Encoding.Builder as BB
import Simplex.Messaging.Encoding.String
import Simplex.Messaging.Protocol
import Simplex.Messaging.Server.QueueStore
import Simplex.Messaging.Server.StoreLog.Types
import Simplex.Messaging.SystemTime
import Simplex.Messaging.Util (ifM, tshow, unlessM, whenM)
import System.Directory (doesFileExist, listDirectory, removeFile, renameFile)
import System.IO
import System.FilePath (takeDirectory, takeFileName)

data StoreLogRecord
  = CreateQueue RecipientId QueueRec
  | CreateLink RecipientId LinkId QueueLinkData
  | DeleteLink RecipientId
  | SecureQueue QueueId SndPublicAuthKey
  | UpdateKeys RecipientId (NonEmpty RcvPublicAuthKey)
  | AddNotifier QueueId NtfCreds
  | SuspendQueue QueueId
  | BlockQueue QueueId BlockingInfo
  | UnblockQueue QueueId
  | DeleteQueue QueueId
  | DeleteNotifier QueueId
  | UpdateTime QueueId SystemDate
  | NewService ServiceRec
  | QueueService RecipientId ASubscriberParty (Maybe ServiceId)
  | SetReportedQueue ReportedQueue
  | AddReport ReportedQueueId QueueReportId QueueReport
  | SetReportStatus ReportedQueueId ReportStatus SystemSeconds QueueReportId Int Int
  | DeleteReport ReportedQueueId QueueReportId
  | DeleteReports ReportedQueueId
  | CreateReport QueueReportId Bool QueueReport
  | LinkReport ReportedQueueId QueueReportId
  | RemoveReport QueueReportId
  | RemoveFromReports ReportedQueueId
  | LastReportId QueueReportId
  | LastReportedQueueId ReportedQueueId
  | ReportSent QueueReportId
  | ReportUnsent QueueReportId
  deriving (Show)

data SLRTag
  = CreateQueue_
  | CreateLink_
  | DeleteLink_
  | SecureQueue_
  | UpdateKeys_
  | AddNotifier_
  | SuspendQueue_
  | BlockQueue_
  | UnblockQueue_
  | DeleteQueue_
  | DeleteNotifier_
  | UpdateTime_
  | NewService_
  | QueueService_
  | SetReportedQueue_
  | AddReport_
  | SetReportStatus_
  | DeleteReport_
  | DeleteReports_
  | CreateReport_
  | LinkReport_
  | RemoveReport_
  | RemoveFromReports_
  | LastReportId_
  | LastReportedQueueId_
  | ReportSent_
  | ReportUnsent_

instance StrEncoding QueueRec where
  strEncode QueueRec {recipientKeys, rcvDhSecret, rcvServiceId, senderId, senderKey, queueMode, queueData, notifier, status, updatedAt} =
    mconcat
      [ p "rk=" recipientKeys,
        p " rdh=" rcvDhSecret,
        p " sid=" senderId,
        p " sk=" senderKey,
        maybe "" ((" queue_mode=" <>) . smpEncode) queueMode,
        opt " link_id=" (fst <$> queueData),
        opt " queue_data=" (snd <$> queueData),
        opt " notifier=" notifier,
        opt " updated_at=" updatedAt,
        statusStr,
        opt " rsrv=" rcvServiceId
      ]
    where
      p :: StrEncoding a => SizedBuilder -> a -> SizedBuilder
      p param = (param <>) . strEncode
      opt :: StrEncoding a => SizedBuilder -> Maybe a -> SizedBuilder
      opt = maybe "" . p
      statusStr = case status of
        EntityActive -> ""
        _ -> " status=" <> strEncode status

  strP = do
    recipientKeys <- "rk=" *> strP_
    rcvDhSecret <- "rdh=" *> strP_
    senderId <- "sid=" *> strP_
    senderKey <- "sk=" *> strP
    queueMode <-
      toQueueMode <$> (" sndSecure=" *> strP)
        <|> Just <$> (" queue_mode=" *> smpP)
        <|> pure Nothing -- unknown queue mode, we cannot imply that it is contact address
    queueData <- optional $ (,) <$> (" link_id=" *> strP) <*> (" queue_data=" *> strP)
    notifier <- optional $ " notifier=" *> strP
    updatedAt <- optional $ " updated_at=" *> strP
    status <- (" status=" *> strP) <|> pure EntityActive
    rcvServiceId <- optional $ " rsrv=" *> strP
    pure
      QueueRec
        { recipientKeys,
          rcvDhSecret,
          senderId,
          senderKey,
          queueMode,
          queueData,
          notifier,
          status,
          updatedAt,
          rcvServiceId
        }
    where
      toQueueMode sndSecure = Just $ if sndSecure then QMMessaging else QMContact

instance StrEncoding SLRTag where
  strEncode = \case
    CreateQueue_ -> "CREATE"
    CreateLink_ -> "LINK"
    DeleteLink_ -> "LDELETE"
    SecureQueue_ -> "SECURE"
    UpdateKeys_ -> "KEYS"
    AddNotifier_ -> "NOTIFIER"
    SuspendQueue_ -> "SUSPEND"
    BlockQueue_ -> "BLOCK"
    UnblockQueue_ -> "UNBLOCK"
    DeleteQueue_ -> "DELETE"
    DeleteNotifier_ -> "NDELETE"
    UpdateTime_ -> "TIME"
    NewService_ -> "NEW_SERVICE"
    QueueService_ -> "QUEUE_SERVICE"
    SetReportedQueue_ -> "RQUEUE"
    AddReport_ -> "REPORT"
    SetReportStatus_ -> "RSTATUS"
    DeleteReport_ -> "RREMOVE"
    DeleteReports_ -> "RDELETE"
    CreateReport_ -> "RNEW"
    LinkReport_ -> "RLINK"
    RemoveReport_ -> "RDROP"
    RemoveFromReports_ -> "RUNLINK"
    LastReportId_ -> "RLAST"
    LastReportedQueueId_ -> "RQLAST"
    ReportSent_ -> "RSENT"
    ReportUnsent_ -> "RUNSENT"

  strP =
    A.choice
      [ "CREATE" $> CreateQueue_,
        "LINK" $> CreateLink_,
        "LDELETE" $> DeleteLink_,
        "SECURE" $> SecureQueue_,
        "KEYS" $> UpdateKeys_,
        "NOTIFIER" $> AddNotifier_,
        "SUSPEND" $> SuspendQueue_,
        "BLOCK" $> BlockQueue_,
        "UNBLOCK" $> UnblockQueue_,
        "DELETE" $> DeleteQueue_,
        "NDELETE" $> DeleteNotifier_,
        "TIME" $> UpdateTime_,
        "NEW_SERVICE" $> NewService_,
        "QUEUE_SERVICE" $> QueueService_,
        "RQUEUE" $> SetReportedQueue_,
        "REPORT" $> AddReport_,
        "RSTATUS" $> SetReportStatus_,
        "RREMOVE" $> DeleteReport_,
        "RDELETE" $> DeleteReports_,
        "RNEW" $> CreateReport_,
        "RLINK" $> LinkReport_,
        "RDROP" $> RemoveReport_,
        "RUNLINK" $> RemoveFromReports_,
        "RLAST" $> LastReportId_,
        "RQLAST" $> LastReportedQueueId_,
        "RSENT" $> ReportSent_,
        "RUNSENT" $> ReportUnsent_
      ]

instance StrEncoding StoreLogRecord where
  strEncode = \case
    CreateQueue rId q -> BB.joinWith ' ' [strEncode CreateQueue_, "rid=" <> strEncode rId, strEncode q]
    CreateLink rId lnkId d -> strEncode (CreateLink_, rId, lnkId, d)
    DeleteLink rId -> strEncode (DeleteLink_, rId)
    SecureQueue rId sKey -> strEncode (SecureQueue_, rId, sKey)
    UpdateKeys rId rKeys -> strEncode (UpdateKeys_, rId, rKeys)
    AddNotifier rId ntfCreds -> strEncode (AddNotifier_, rId, ntfCreds)
    SuspendQueue rId -> strEncode (SuspendQueue_, rId)
    BlockQueue rId info -> strEncode (BlockQueue_, rId, info)
    UnblockQueue rId -> strEncode (UnblockQueue_, rId)
    DeleteQueue rId -> strEncode (DeleteQueue_, rId)
    DeleteNotifier rId -> strEncode (DeleteNotifier_, rId)
    UpdateTime rId t ->  strEncode (UpdateTime_, rId, t)
    NewService sr -> strEncode (NewService_, sr)
    QueueService rId party serviceId -> strEncode (QueueService_, rId, party, serviceId)
    SetReportedQueue rq -> strEncode (SetReportedQueue_, rq)
    AddReport rqId rId r -> strEncode (AddReport_, rqId, rId, r)
    SetReportStatus rqId status ts rId n n' -> strEncode (SetReportStatus_, rqId, status, ts, rId, n, n')
    DeleteReport rqId rId -> strEncode (DeleteReport_, rqId, rId)
    DeleteReports rqId -> strEncode (DeleteReports_, rqId)
    CreateReport rId sent r -> BB.joinWith ' ' $ [strEncode CreateReport_, strEncode rId] <> ["unsent" | not sent] <> [strEncode r]
    LinkReport rqId rId -> strEncode (LinkReport_, rqId, rId)
    RemoveReport rId -> strEncode (RemoveReport_, rId)
    RemoveFromReports rqId -> strEncode (RemoveFromReports_, rqId)
    LastReportId rId -> strEncode (LastReportId_, rId)
    LastReportedQueueId rqId -> strEncode (LastReportedQueueId_, rqId)
    ReportSent rId -> strEncode (ReportSent_, rId)
    ReportUnsent rId -> strEncode (ReportUnsent_, rId)

  strP =
    strP_ >>= \case
      CreateQueue_ -> CreateQueue <$> ("rid=" *> strP_) <*> strP
      CreateLink_ -> CreateLink <$> strP_ <*> strP_ <*> strP
      DeleteLink_ -> DeleteLink <$> strP
      SecureQueue_ -> SecureQueue <$> strP_ <*> strP
      UpdateKeys_ -> UpdateKeys <$> strP_ <*> strP
      AddNotifier_ -> AddNotifier <$> strP_ <*> strP
      SuspendQueue_ -> SuspendQueue <$> strP
      BlockQueue_ -> BlockQueue <$> strP_ <*> strP
      UnblockQueue_ -> UnblockQueue <$> strP
      DeleteQueue_ -> DeleteQueue <$> strP
      DeleteNotifier_ -> DeleteNotifier <$> strP
      UpdateTime_ -> UpdateTime <$> strP_ <*> strP
      NewService_ -> NewService <$> strP
      QueueService_ -> QueueService <$> strP_ <*> strP_ <*> strP
      SetReportedQueue_ -> SetReportedQueue <$> strP
      AddReport_ -> AddReport <$> strP_ <*> strP_ <*> strP
      SetReportStatus_ -> SetReportStatus <$> strP_ <*> strP_ <*> strP_ <*> strP_ <*> strP_ <*> strP
      DeleteReport_ -> DeleteReport <$> strP_ <*> strP
      DeleteReports_ -> DeleteReports <$> strP
      CreateReport_ -> CreateReport <$> strP_ <*> ("unsent " $> False <|> pure True) <*> strP
      LinkReport_ -> LinkReport <$> strP_ <*> strP
      RemoveReport_ -> RemoveReport <$> strP
      RemoveFromReports_ -> RemoveFromReports <$> strP
      LastReportId_ -> LastReportId <$> strP
      LastReportedQueueId_ -> LastReportedQueueId <$> strP
      ReportSent_ -> ReportSent <$> strP
      ReportUnsent_ -> ReportUnsent <$> strP

openWriteStoreLog :: Bool -> FilePath -> IO (StoreLog 'WriteMode)
openWriteStoreLog append f = do
  h <- openFile f $ if append then AppendMode else WriteMode
  hSetBuffering h LineBuffering
  pure $ WriteStoreLog f h

openReadStoreLog :: FilePath -> IO (StoreLog 'ReadMode)
openReadStoreLog f = do
  unlessM (doesFileExist f) (writeFile f "")
  ReadStoreLog f <$> openFile f ReadMode

storeLogFilePath :: StoreLog a -> FilePath
storeLogFilePath = \case
  WriteStoreLog f _ -> f
  ReadStoreLog f _ -> f

closeStoreLog :: StoreLog a -> IO ()
closeStoreLog = \case
  WriteStoreLog _ h -> close_ h
  ReadStoreLog _ h -> close_ h
  where
    close_ h = hClose h `catchAny` \e -> logError ("STORE: closeStoreLog, error closing, " <> tshow e)

writeStoreLogRecord :: StrEncoding r => StoreLog 'WriteMode -> r -> IO ()
writeStoreLogRecord (WriteStoreLog _ h) r = E.uninterruptibleMask_ $ do
  B.hPut h . buildBytes $ strEncode r <> BB.char '\n' -- hPutStrLn makes write non-atomic for length > 1024
  hFlush h

logCreateQueue :: StoreLog 'WriteMode -> RecipientId -> QueueRec -> IO ()
logCreateQueue s rId q = writeStoreLogRecord s $ CreateQueue rId q

logCreateLink :: StoreLog 'WriteMode -> RecipientId -> LinkId -> QueueLinkData -> IO ()
logCreateLink s rId lnkId d = writeStoreLogRecord s $ CreateLink rId lnkId d

logDeleteLink :: StoreLog 'WriteMode -> RecipientId -> IO ()
logDeleteLink s = writeStoreLogRecord s . DeleteLink

logSecureQueue :: StoreLog 'WriteMode -> QueueId -> SndPublicAuthKey -> IO ()
logSecureQueue s qId sKey = writeStoreLogRecord s $ SecureQueue qId sKey

logUpdateKeys :: StoreLog 'WriteMode -> QueueId -> NonEmpty RcvPublicAuthKey -> IO ()
logUpdateKeys s rId rKeys = writeStoreLogRecord s $ UpdateKeys rId rKeys

logAddNotifier :: StoreLog 'WriteMode -> QueueId -> NtfCreds -> IO ()
logAddNotifier s qId ntfCreds = writeStoreLogRecord s $ AddNotifier qId ntfCreds

logSuspendQueue :: StoreLog 'WriteMode -> QueueId -> IO ()
logSuspendQueue s = writeStoreLogRecord s . SuspendQueue

logBlockQueue :: StoreLog 'WriteMode -> QueueId -> BlockingInfo -> IO ()
logBlockQueue s qId info = writeStoreLogRecord s $ BlockQueue qId info

logUnblockQueue :: StoreLog 'WriteMode -> QueueId -> IO ()
logUnblockQueue s = writeStoreLogRecord s . UnblockQueue

logDeleteQueue :: StoreLog 'WriteMode -> QueueId -> IO ()
logDeleteQueue s = writeStoreLogRecord s . DeleteQueue

logDeleteNotifier :: StoreLog 'WriteMode -> QueueId -> IO ()
logDeleteNotifier s = writeStoreLogRecord s . DeleteNotifier

logUpdateQueueTime :: StoreLog 'WriteMode -> QueueId -> SystemDate -> IO ()
logUpdateQueueTime s qId t = writeStoreLogRecord s $ UpdateTime qId t

logNewService :: StoreLog 'WriteMode -> ServiceRec -> IO ()
logNewService s  = writeStoreLogRecord s . NewService

logQueueService :: (PartyI p, ServiceParty p) => StoreLog 'WriteMode -> RecipientId -> SParty p -> Maybe ServiceId -> IO ()
logQueueService s rId party = writeStoreLogRecord s . QueueService rId (ASP party)

logReportedQueue :: StoreLog 'WriteMode -> ReportedQueue -> IO ()
logReportedQueue s = writeStoreLogRecord s . SetReportedQueue

logReportStatus :: StoreLog 'WriteMode -> ReportedQueueId -> ReportStatus -> SystemSeconds -> QueueReportId -> Int -> Int -> IO ()
logReportStatus s rqId status ts rId n n' = writeStoreLogRecord s $ SetReportStatus rqId status ts rId n n'

logCreateReport :: StoreLog 'WriteMode -> QueueReportId -> Bool -> QueueReport -> IO ()
logCreateReport s rId sent r = writeStoreLogRecord s $ CreateReport rId sent r

logLinkReport :: StoreLog 'WriteMode -> ReportedQueueId -> QueueReportId -> IO ()
logLinkReport s rqId rId = writeStoreLogRecord s $ LinkReport rqId rId

logAddedReport :: StoreLog 'WriteMode -> Maybe QueueReport -> Maybe ReportedQueue -> ReportedQueueId -> QueueReportId -> IO ()
logAddedReport s r_ rq_ rqId rId = do
  mapM_ (logCreateReport s rId True) r_
  mapM_ (logReportedQueue s) rq_
  logLinkReport s rqId rId

logRemoveReport :: StoreLog 'WriteMode -> QueueReportId -> IO ()
logRemoveReport s = writeStoreLogRecord s . RemoveReport

logRemoveFromReports :: StoreLog 'WriteMode -> ReportedQueueId -> IO ()
logRemoveFromReports s = writeStoreLogRecord s . RemoveFromReports

logLastReportId :: StoreLog 'WriteMode -> QueueReportId -> IO ()
logLastReportId s = writeStoreLogRecord s . LastReportId

logLastReportedQueueId :: StoreLog 'WriteMode -> ReportedQueueId -> IO ()
logLastReportedQueueId s = writeStoreLogRecord s . LastReportedQueueId

logReportSent :: StoreLog 'WriteMode -> QueueReportId -> Bool -> IO ()
logReportSent s rId sent = writeStoreLogRecord s $ if sent then ReportSent rId else ReportUnsent rId

readWriteStoreLog :: (FilePath -> s -> IO ()) -> (StoreLog 'WriteMode -> s -> IO ()) -> FilePath -> s -> IO (StoreLog 'WriteMode)
readWriteStoreLog readStore writeStore f st =
  ifM
    (doesFileExist tempBackup)
    (useTempBackup >> readWriteLog)
    (ifM (doesFileExist f) readWriteLog (writeLog "creating store log..."))
  where
    f' = T.pack f
    tempBackup = f <> ".start"
    useTempBackup = do
      -- preserve current file, use temp backup
      logWarn $ "Server terminated abnormally on last start, restoring state from " <> T.pack tempBackup
      whenM (doesFileExist f) $ do
        renameFile f (f <> ".bak")
        logNote $ "preserved incomplete state " <> f' <> " as " <> (f' <> ".bak")
      renameFile tempBackup f
    readWriteLog = do
      -- log backup is made in two steps to mitigate the crash during the compacting.
      -- Temporary backup file .start will be used when it is present.
      readStore f st
      renameFile f tempBackup -- 1) make temp backup
      s <- writeLog "compacting store log (do not terminate)..." -- 2) save state
      renameBackup -- 3) timed backup
      removeStoreLogBackups f
      pure s
    writeLog msg = do
      s <- openWriteStoreLog False f
      logNote msg
      writeStore s st
      pure s
    renameBackup = do
      ts <- getCurrentTime
      let timedBackup = f <> "." <> iso8601Show ts
      renameFile tempBackup timedBackup
      logNote $ "original state preserved as " <> T.pack timedBackup

removeStoreLogBackups :: FilePath -> IO ()
removeStoreLogBackups f = do
  ts <- getCurrentTime
  times <- sortOn fst . mapMaybe backupPathTime <$> listDirectory (takeDirectory f)
  let new = addUTCTime (- nominalDay) ts
      old = addUTCTime (- oldBackupTTL) ts
      times1 = filter ((< new) . fst) times -- exclude backups newer than 24 hours
      times2 = take (length times1 - minOldBackups) times1 -- keep 3 backups older than 24 hours
      toDelete = map snd $ filter ((< old) . fst) times2 -- remove all backups older than 21 day
  mapM_ removeFile toDelete
  when (length toDelete > 0) $ do
    putStrLn $ "Removed " <> show (length toDelete) <> " backups:"
    mapM_ putStrLn toDelete
  where
    backupPathTime :: FilePath -> Maybe (UTCTime, FilePath)
    backupPathTime p = do
      s <- stripPrefix backupPathPfx p
      t <- iso8601ParseM s
      pure (t, f <> "." <> s)
    backupPathPfx = takeFileName f <> "."
    minOldBackups = 3
    oldBackupTTL = 21 * nominalDay

readLogLines :: Bool -> FilePath -> (Bool -> B.ByteString -> IO ()) -> IO ()
readLogLines tty f action = foldLogLines tty f (const action) ()

foldLogLines :: Bool -> FilePath -> (a -> Bool -> B.ByteString -> IO a) -> a -> IO a
foldLogLines tty f action initValue = do
  (count :: Int, acc) <- withFile f ReadMode $ \h -> ifM (hIsEOF h) (pure (0, initValue)) (loop h 0 initValue)
  putStrLn $ progress count
  pure acc
  where
    loop h !i !acc = do
      s <- B.hGetLine h
      eof <- hIsEOF h
      acc' <- action acc eof s
      let i' = i + 1
      when (tty && i' `mod` 100000 == 0) $ putStr (progress i' <> "\r") >> hFlush stdout
      if eof then pure (i', acc') else loop h i' acc'
    progress i = "Processed: " <> show i <> " log lines"
