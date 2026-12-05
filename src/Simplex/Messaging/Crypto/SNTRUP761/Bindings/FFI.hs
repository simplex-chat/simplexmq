{-# LANGUAGE ForeignFunctionInterface #-}

module Simplex.Messaging.Crypto.SNTRUP761.Bindings.FFI
  ( c_sntrup761_keypair,
    c_sntrup761_enc,
    c_sntrup761_dec,
    c_previous_sntrup761_keypair,
    c_previous_sntrup761_enc,
    c_previous_sntrup761_dec,
    c_simplex_libntruprime_keypair,
    c_simplex_libntruprime_enc,
    c_simplex_libntruprime_dec,
  ) where

import Foreign
import Foreign.C
import Simplex.Messaging.Crypto.SNTRUP761.Bindings.RNG (RNGContext, RNGFunc)

foreign import ccall "simplex_sntrup761_keypair"
  c_sntrup761_keypair :: Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> IO CInt

foreign import ccall "simplex_sntrup761_enc"
  c_sntrup761_enc :: Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> IO ()

foreign import ccall "simplex_sntrup761_dec"
  c_sntrup761_dec :: Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> IO ()

foreign import ccall "sntrup761_keypair"
  c_previous_sntrup761_keypair :: Ptr Word8 -> Ptr Word8 -> Ptr RNGContext -> FunPtr RNGFunc -> IO CInt

foreign import ccall "sntrup761_enc"
  c_previous_sntrup761_enc :: Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> Ptr RNGContext -> FunPtr RNGFunc -> IO ()

foreign import ccall "sntrup761_dec"
  c_previous_sntrup761_dec :: Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> IO ()

foreign import ccall "simplex_libntruprime_keypair"
  c_simplex_libntruprime_keypair :: Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> IO CInt

foreign import ccall "simplex_libntruprime_enc"
  c_simplex_libntruprime_enc :: Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> IO ()

foreign import ccall "simplex_libntruprime_dec"
  c_simplex_libntruprime_dec :: Ptr Word8 -> Ptr Word8 -> Ptr Word8 -> IO ()
