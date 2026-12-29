{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE StrictData #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE TupleSections #-}

module Simplex.Messaging.Agent.Store.SQLite.DB
  ( BoolInt (..),
    Binary (..),
    Connection (..),
    SlowQueryStats (..),
    TrackQueries (..),
    FromField (..),
    ToField (..),
    SQLError,
    open,
    close,
    execute,
    execute_,
    executeMany,
    query,
    query_,
    blobFieldDecoder,
    fromTextField_,
  )
where

import Control.Concurrent.STM
import Control.Exception
import Control.Monad (forM_, void, when, (<$!>))
import qualified Data.Aeson.TH as J
import Data.ByteString (ByteString)
import Data.ByteString.Short (ShortByteString)
import qualified Data.ByteString.Short as SB
import Data.IORef
import Data.Int (Int64)
import Data.Map.Strict (Map)
import qualified Data.Map.Strict as M
import Data.Text (Text)
import qualified Data.Text as T
import Data.Time (diffUTCTime, getCurrentTime)
import Data.Typeable (Typeable)
import Database.SQLite.Simple (FromRow, ResultError (..), Query, SQLData (..), SQLError, ToRow)
import qualified Database.SQLite.Simple as SQL
import Database.SQLite.Simple.FromField (FieldParser, FromField (..), returnError)
import Database.SQLite.Simple.Internal (Field (..))
import Database.SQLite.Simple.Ok (Ok (Ok))
import Database.SQLite.Simple.ToField (ToField (..))
import qualified Database.SQLite3 as SQLite3
import Simplex.Messaging.Parsers (defaultJSON)
import Simplex.Messaging.TMap (TMap)
import qualified Simplex.Messaging.TMap as TM
import Simplex.Messaging.Util (diffToMicroseconds, tshow)

newtype BoolInt = BI {unBI :: Bool}
  deriving newtype (FromField, ToField)

newtype Binary a = Binary {fromBinary :: a}
  deriving newtype (FromField, ToField)

instance ToField ShortByteString where toField = toField . SB.fromShort

instance FromField ShortByteString where fromField f = SB.toShort <$!> fromField f

data Connection = Connection
  { conn :: SQL.Connection,
    track :: TrackQueries,
    slow :: TMap Query SlowQueryStats,
    statements :: Maybe (IORef (Map Query SQL.Statement))
  }

data TrackQueries = TQAll | TQSlow Int64 | TQOff
  deriving (Eq)

data SlowQueryStats = SlowQueryStats
  { count :: Int64,
    timeMax :: Int64,
    timeAvg :: Int64,
    errs :: Map Text Int
  }
  deriving (Show)

timeIt :: Connection -> Query -> IO a -> IO a
timeIt Connection {slow, track} sql a
  | track == TQOff = makeQuery
  | otherwise = do
      t <- getCurrentTime
      r <- makeQuery
      t' <- getCurrentTime
      let diff = diffToMicroseconds $ diffUTCTime t' t
      when (trackQuery diff) $ atomically $ TM.alter (updateQueryStats diff) sql slow
      pure r
  where
    makeQuery =
      a `catch` \e -> do
        atomically $ TM.alter (Just . updateQueryErrors e) sql slow
        throwIO e
    trackQuery diff = case track of
      TQOff -> False
      TQSlow t -> diff > t
      TQAll -> True
    updateQueryErrors :: SomeException -> Maybe SlowQueryStats -> SlowQueryStats
    updateQueryErrors e Nothing = SlowQueryStats 0 0 0 $ M.singleton (tshow e) 1
    updateQueryErrors e (Just st@SlowQueryStats {errs}) =
      st {errs = M.alter (Just . maybe 1 (+ 1)) (tshow e) errs}
    updateQueryStats :: Int64 -> Maybe SlowQueryStats -> Maybe SlowQueryStats
    updateQueryStats diff Nothing = Just $ SlowQueryStats 1 diff diff M.empty
    updateQueryStats diff (Just SlowQueryStats {count, timeMax, timeAvg, errs}) =
      Just $
        SlowQueryStats
          { count = count + 1,
            timeMax = max timeMax diff,
            timeAvg = (timeAvg * count + diff) `div` (count + 1),
            errs
          }

open :: String -> TrackQueries -> Bool -> IO Connection
open f track cacheStatements = do
  conn <- SQL.open f
  slow <- TM.emptyIO
  statements <- if cacheStatements then Just <$> newIORef M.empty else pure Nothing
  pure Connection {conn, slow, track, statements}

close :: Connection -> IO ()
close Connection {conn, statements} = mask_ $ do
  forM_ statements $ \cache -> mapM_ SQL.closeStatement =<< atomicModifyIORef' cache (M.empty,)
  SQL.close conn

withStatement :: Connection -> Query -> (SQL.Statement -> IO a) -> IO a
withStatement Connection {conn, statements} sql = maybe (SQL.withStatement conn sql) (withCachedStatement conn sql) statements

withCachedStatement :: SQL.Connection -> Query -> IORef (Map Query SQL.Statement) -> (SQL.Statement -> IO a) -> IO a
withCachedStatement conn sql statements = bracket statement resetStatement
  where
    statement = readIORef statements >>= maybe prepare pure . M.lookup sql
    prepare = do
      stmt <- SQL.openStatement conn sql
      modifyIORef' statements $ M.insert sql stmt
      pure stmt
    resetStatement (SQL.Statement stmt) = SQLite3.reset stmt >> SQLite3.clearBindings stmt

step :: SQL.Statement -> IO ()
step = void . SQLite3.step . SQL.unStatement

readRows :: FromRow r => SQL.Statement -> IO [r]
readRows stmt = go []
  where
    go rs = SQL.nextRow stmt >>= maybe (pure $ reverse rs) (go . (: rs))

execute :: ToRow q => Connection -> Query -> q -> IO ()
execute c sql q = timeIt c sql $ withStatement c sql $ \stmt -> SQL.bind stmt q >> step stmt
{-# INLINE execute #-}

execute_ :: Connection -> Query -> IO ()
execute_ c sql = timeIt c sql $ withStatement c sql step
{-# INLINE execute_ #-}

executeMany :: ToRow q => Connection -> Query -> [q] -> IO ()
executeMany c sql qs = timeIt c sql $ withStatement c sql $ \stmt -> forM_ qs $ \q -> SQL.withBind stmt q $ step stmt
{-# INLINE executeMany #-}

query :: (ToRow q, FromRow r) => Connection -> Query -> q -> IO [r]
query c sql q = timeIt c sql $ withStatement c sql $ \stmt -> SQL.bind stmt q >> readRows stmt
{-# INLINE query #-}

query_ :: FromRow r => Connection -> Query -> IO [r]
query_ c sql = timeIt c sql $ withStatement c sql readRows
{-# INLINE query_ #-}

blobFieldDecoder :: Typeable k => (ByteString -> Either String k) -> FieldParser k
blobFieldDecoder dec = \case
  f@(Field (SQLBlob b) _) ->
    case dec b of
      Right k -> Ok k
      Left e -> returnError ConversionFailed f ("couldn't parse field: " ++ e)
  f -> returnError ConversionFailed f "expecting SQLBlob column type"

fromTextField_ :: Typeable a => (Text -> Maybe a) -> Field -> Ok a
fromTextField_ fromText = \case
  f@(Field (SQLText t) _) ->
    case fromText t of
      Just x -> Ok x
      _ -> returnError ConversionFailed f ("invalid text: " <> T.unpack t)
  f -> returnError ConversionFailed f "expecting SQLText column type"

$(J.deriveJSON defaultJSON ''SlowQueryStats)
