{-# LANGUAGE CPP #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE TypeApplications #-}
{-# LANGUAGE PatternSynonyms #-}

module Simplex.Messaging.Crypto.SNTRUP761.Bindings
  ( KEMPublicKey,
    KEMSecretKey,
    KEMCiphertext,
    KEMSharedKey,
    pattern KEMPublicKey,
    pattern KEMSharedKey,
    KEMKeyPair,
    sntrup761Keypair,
    sntrup761KeypairWith,
    sntrup761Enc,
    sntrup761EncWith,
    sntrup761Dec,
    BufferKEM,
    openSSHKEM,
    libntruprimeKEM,
    bufferKeypair,
    bufferEnc,
    bufferDec,
    KEMTimes (..),
    sntrup761Times,
  ) where

import Control.Concurrent (MVar, newMVar, withMVar)
import Control.Concurrent.STM
import Control.Exception (throwIO)
import Control.Monad (replicateM_, when)
import Crypto.Random (ChaChaDRG)
import Data.Aeson (FromJSON (..), ToJSON (..))
import qualified Data.Aeson.TH as JQ
import Data.Bifunctor (bimap)
import Data.ByteArray (ScrubbedBytes)
import qualified Data.ByteArray as BA
import Data.ByteString (ByteString)
import Data.Text (Text)
import Foreign (Ptr, Word8)
import Foreign.C (CInt)
import GHC.Clock (getMonotonicTimeNSec)
import Simplex.Messaging.Agent.Store.DB (FromField (..), ToField (..))
import qualified Simplex.Messaging.Crypto as C
import Simplex.Messaging.Crypto.SNTRUP761.Bindings.Defines
import Simplex.Messaging.Crypto.SNTRUP761.Bindings.FFI
import Simplex.Messaging.Crypto.SNTRUP761.Bindings.RNG (rngFuncPtr, withDRG)
import Simplex.Messaging.Encoding
import Simplex.Messaging.Encoding.String
import Simplex.Messaging.Parsers (defaultJSON)
import Simplex.Messaging.Util ((<$?>))
import System.IO.Unsafe (unsafePerformIO)

newtype KEMPublicKey = KEMPublicKey_ ByteString
  deriving (Eq, Show)

newtype KEMSecretKey = KEMSecretKey ScrubbedBytes
  deriving (Eq, Show)

newtype KEMCiphertext = KEMCiphertext ByteString
  deriving (Eq, Show)

newtype KEMSharedKey = KEMSharedKey_ ScrubbedBytes
  deriving (Eq, Show)

pattern KEMPublicKey :: ByteString -> KEMPublicKey
pattern KEMPublicKey s <- KEMPublicKey_ s

pattern KEMSharedKey :: ScrubbedBytes -> KEMSharedKey
pattern KEMSharedKey s <- KEMSharedKey_ s

{-# COMPLETE KEMPublicKey #-}

{-# COMPLETE KEMSharedKey #-}

type KEMKeyPair = (KEMPublicKey, KEMSecretKey)

sntrup761Keypair :: TVar ChaChaDRG -> IO KEMKeyPair
sntrup761Keypair = sntrup761KeypairWith . drgRandom

sntrup761KeypairWith :: (Int -> IO ScrubbedBytes) -> IO KEMKeyPair
sntrup761KeypairWith = bufferKeypair openSSHKEM

bufferKeypair :: BufferKEM -> (Int -> IO ScrubbedBytes) -> IO KEMKeyPair
bufferKeypair BufferKEM {bufferKeypairFFI} random = keypair (10 :: Int)
  where
    keypair 0 = throwIO C.CryptoKEMKeyGenError
    keypair attempts = do
      ((r, pk), sk) <-
        BA.allocRet c_SNTRUP761_SECRETKEY_SIZE $ \skPtr ->
          BA.allocRet c_SNTRUP761_PUBLICKEY_SIZE $ \pkPtr ->
            withRandom random c_SNTRUP761_KEYPAIR_RANDOM_SIZE $ bufferKeypairFFI pkPtr skPtr
      if r == 0 then pure (KEMPublicKey_ pk, KEMSecretKey sk) else keypair (attempts - 1)

sntrup761Enc :: TVar ChaChaDRG -> KEMPublicKey -> IO (KEMCiphertext, KEMSharedKey)
sntrup761Enc = sntrup761EncWith . drgRandom

sntrup761EncWith :: (Int -> IO ScrubbedBytes) -> KEMPublicKey -> IO (KEMCiphertext, KEMSharedKey)
sntrup761EncWith = bufferEnc openSSHKEM

bufferEnc :: BufferKEM -> (Int -> IO ScrubbedBytes) -> KEMPublicKey -> IO (KEMCiphertext, KEMSharedKey)
bufferEnc BufferKEM {bufferEncFFI} random (KEMPublicKey pk) =
  BA.withByteArray pk $ \pkPtr ->
    bimap KEMCiphertext KEMSharedKey_
      <$> BA.allocRet
        c_SNTRUP761_SIZE
        ( \kPtr ->
            BA.alloc c_SNTRUP761_CIPHERTEXT_SIZE $ \cPtr ->
              withRandom random c_SNTRUP761_ENC_RANDOM_SIZE $ bufferEncFFI cPtr kPtr pkPtr
        )

sntrup761Dec :: KEMCiphertext -> KEMSecretKey -> IO KEMSharedKey
sntrup761Dec = bufferDec openSSHKEM

bufferDec :: BufferKEM -> KEMCiphertext -> KEMSecretKey -> IO KEMSharedKey
bufferDec = decapsulate . bufferDecFFI

decapsulate :: (Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> IO ()) -> KEMCiphertext -> KEMSecretKey -> IO KEMSharedKey
decapsulate dec (KEMCiphertext c) (KEMSecretKey sk) =
  BA.withByteArray sk $ \skPtr ->
    BA.withByteArray c $ \cPtr ->
      KEMSharedKey_
        <$> BA.alloc c_SNTRUP761_SIZE (\kPtr -> dec kPtr cPtr skPtr)

data BufferKEM = BufferKEM
  { bufferKeypairFFI :: Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> IO CInt,
    bufferEncFFI :: Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> IO (),
    bufferDecFFI :: Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> IO ()
  }

openSSHKEM :: BufferKEM
openSSHKEM = BufferKEM c_sntrup761_keypair c_sntrup761_enc c_sntrup761_dec

libntruprimeKEM :: BufferKEM
libntruprimeKEM = BufferKEM c_simplex_libntruprime_keypair c_simplex_libntruprime_enc c_simplex_libntruprime_dec

drgRandom :: TVar ChaChaDRG -> Int -> IO ScrubbedBytes
drgRandom drg n = atomically $ C.randomBytes' n drg

withRandom :: (Int -> IO ScrubbedBytes) -> Int -> (Ptr Word8 -> IO a) -> IO a
withRandom random n action = do
  bytes <- random n
  when (BA.length bytes /= n) $ throwIO $ userError $ "SNTRUP761 randomness must be " <> show n <> " bytes, got " <> show (BA.length bytes)
  withMVar randomLock $ \_ -> BA.withByteArray bytes action

randomLock :: MVar ()
randomLock = unsafePerformIO $ newMVar ()
{-# NOINLINE randomLock #-}

previousKeypair :: TVar ChaChaDRG -> IO KEMKeyPair
previousKeypair drg = do
  ((r, pk), sk) <-
    BA.allocRet c_SNTRUP761_SECRETKEY_SIZE $ \skPtr ->
      BA.allocRet c_SNTRUP761_PUBLICKEY_SIZE $ \pkPtr ->
        withDRG drg $ \cxtPtr -> c_previous_sntrup761_keypair pkPtr skPtr cxtPtr rngFuncPtr
  when (r /= 0) $ throwIO C.CryptoKEMKeyGenError
  pure (KEMPublicKey_ pk, KEMSecretKey sk)

previousEnc :: TVar ChaChaDRG -> KEMPublicKey -> IO (KEMCiphertext, KEMSharedKey)
previousEnc drg (KEMPublicKey pk) =
  BA.withByteArray pk $ \pkPtr ->
    bimap KEMCiphertext KEMSharedKey_
      <$> BA.allocRet
        c_SNTRUP761_SIZE
        ( \kPtr ->
            BA.alloc c_SNTRUP761_CIPHERTEXT_SIZE $ \cPtr ->
              withDRG drg $ \cxtPtr -> c_previous_sntrup761_enc cPtr kPtr pkPtr cxtPtr rngFuncPtr
        )

data KEMTimes = KEMTimes
  { implementation :: Text,
    keyPairMs :: Double,
    encapsulationMs :: Double,
    decapsulationMs :: Double,
    totalMs :: Double
  }
  deriving (Show)

sntrup761Times :: TVar ChaChaDRG -> Int -> IO [KEMTimes]
sntrup761Times drg rounds =
  sequence
    [ kemTimes "previous" (previousKeypair drg) (previousEnc drg) (decapsulate c_previous_sntrup761_dec),
      kemTimes "OpenSSH, used for messages" (sntrup761Keypair drg) (sntrup761Enc drg) sntrup761Dec,
      kemTimes "libntruprime" (bufferKeypair libntruprimeKEM random) (bufferEnc libntruprimeKEM random) (bufferDec libntruprimeKEM)
    ]
  where
    random = drgRandom drg
    kemTimes implementation keypair enc dec = do
      (keyPairMs, (pk, sk)) <- timed keypair
      (encapsulationMs, (c, _)) <- timed $ enc pk
      (decapsulationMs, _) <- timed $ dec c sk
      pure KEMTimes {implementation, keyPairMs, encapsulationMs, decapsulationMs, totalMs = keyPairMs + encapsulationMs + decapsulationMs}
    timed :: IO a -> IO (Double, a)
    timed action = do
      r <- action
      start <- getMonotonicTimeNSec
      replicateM_ rounds action
      end <- getMonotonicTimeNSec
      pure (fromIntegral (end - start) / 1e6 / fromIntegral rounds, r)

parseKey :: BA.ByteArrayAccess bs => (bs -> key) -> String -> Int -> bs -> Either String key
parseKey kCon name expected s
  | len == expected = Right $ kCon s
  | otherwise = Left $ name <> " must be " <> show expected <> " bytes, got " <> show len
  where
    len = BA.length s    

instance Encoding KEMSecretKey where
  smpEncode (KEMSecretKey c) = smpEncode . Large $ BA.convert c
  smpP = parseKey KEMSecretKey "SNTRUP761 secret key" c_SNTRUP761_SECRETKEY_SIZE . BA.convert . unLarge <$?> smpP

instance StrEncoding KEMSecretKey where
  strEncode (KEMSecretKey pk) = strEncode (BA.convert pk :: ByteString)
  strP = parseKey KEMSecretKey "SNTRUP761 secret key" c_SNTRUP761_SECRETKEY_SIZE . BA.convert <$?> strP @ByteString

instance Encoding KEMPublicKey where
  smpEncode (KEMPublicKey pk) = smpEncode . Large $ BA.convert pk
  smpP = parseKey KEMPublicKey_ "SNTRUP761 public key" c_SNTRUP761_PUBLICKEY_SIZE . unLarge <$?> smpP

instance StrEncoding KEMPublicKey where
  strEncode (KEMPublicKey pk) = strEncode (BA.convert pk :: ByteString)
  strP = parseKey KEMPublicKey_ "SNTRUP761 public key" c_SNTRUP761_PUBLICKEY_SIZE <$?> strP @ByteString

instance Encoding KEMCiphertext where
  smpEncode (KEMCiphertext c) = smpEncode . Large $ BA.convert c
  smpP = parseKey KEMCiphertext "SNTRUP761 ciphertext" c_SNTRUP761_CIPHERTEXT_SIZE . unLarge <$?> smpP

instance Encoding KEMSharedKey where
  smpEncode (KEMSharedKey c) = smpEncode (BA.convert c :: ByteString)
  smpP = KEMSharedKey_ . BA.convert <$> smpP @ByteString

instance StrEncoding KEMCiphertext where
  strEncode (KEMCiphertext pk) = strEncode (BA.convert pk :: ByteString)
  strP = parseKey KEMCiphertext "SNTRUP761 ciphertext" c_SNTRUP761_CIPHERTEXT_SIZE <$?> strP @ByteString

instance StrEncoding KEMSharedKey where
  strEncode (KEMSharedKey pk) = strEncode (BA.convert pk :: ByteString)
  strP = KEMSharedKey_ . BA.convert <$> strP @ByteString

instance ToJSON KEMSecretKey where
  toJSON = strToJSON
  toEncoding = strToJEncoding

instance FromJSON KEMSecretKey where
  parseJSON = strParseJSON "KEMSecretKey"

instance ToJSON KEMPublicKey where
  toJSON = strToJSON
  toEncoding = strToJEncoding

instance FromJSON KEMPublicKey where
  parseJSON = strParseJSON "KEMPublicKey"

instance ToJSON KEMCiphertext where
  toJSON = strToJSON
  toEncoding = strToJEncoding

instance FromJSON KEMCiphertext where
  parseJSON = strParseJSON "KEMCiphertext"

instance ToField KEMSharedKey where
  toField (KEMSharedKey k) = toField (BA.convert k :: ByteString)

instance FromField KEMSharedKey where
#if defined(dbPostgres)
  fromField f dat = KEMSharedKey_ . BA.convert @ByteString <$> fromField f dat
#else
  fromField f = KEMSharedKey_ . BA.convert @ByteString <$> fromField f
#endif

instance ToJSON KEMSharedKey where
  toJSON = strToJSON
  toEncoding = strToJEncoding

instance FromJSON KEMSharedKey where
  parseJSON = strParseJSON "KEMSharedKey"

$(JQ.deriveJSON defaultJSON ''KEMTimes)
