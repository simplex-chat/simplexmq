{-# LANGUAGE ForeignFunctionInterface #-}

module Simplex.Messaging.Crypto.SNTRUP761.Bindings.FFI
  ( c_sntrup761_keypair,
    c_sntrup761_enc,
    c_sntrup761_dec,
  ) where

import Foreign
import Foreign.C

-- int sntrup761_keypair (uint8_t *pk, uint8_t *sk, const uint8_t *random);
foreign import ccall "sntrup761_keypair"
  c_sntrup761_keypair :: Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> IO CInt

-- int sntrup761_enc (uint8_t *c, uint8_t *k, const uint8_t *pk, const uint8_t *random);
foreign import ccall "sntrup761_enc"
  c_sntrup761_enc :: Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> IO CInt

-- void sntrup761_dec (uint8_t *k, const uint8_t *c, const uint8_t *sk);
foreign import ccall "sntrup761_dec"
  c_sntrup761_dec :: Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> IO ()
