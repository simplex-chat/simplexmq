{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE MultiWayIf #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TupleSections #-}
{-# LANGUAGE TypeApplications #-}

module Simplex.Messaging.Crypto.ShortLink
  ( contactShortLinkKdf,
    invShortLinkKdf,
    encodeSignLinkData,
    encodeSignFixedData,
    encodeSignUserData,
    newOwnerAuth,
    encryptLinkData,
    encryptFixedData,
    encryptUserData,
    decryptLinkData,
    decryptFixedData,
    decryptUnverifiedUserData,
  )
where

import Control.Concurrent.STM
import Control.Monad (unless)
import Control.Monad.Except
import Control.Monad.IO.Class
import Crypto.Random (ChaChaDRG)
import Data.Bifunctor (first)
import Data.Bitraversable (bimapM)
import Data.ByteString (ByteString)
import qualified Data.ByteString as B
import qualified Data.ByteString.Short as SB
import Simplex.Messaging.Agent.Client (cryptoError)
import Simplex.Messaging.Agent.Protocol
import qualified Simplex.Messaging.Crypto as C
import Simplex.Messaging.Encoding
import Simplex.Messaging.Protocol (EncDataBytes (..), EntityId (..), LinkId, QueueLinkData)
import Simplex.Messaging.Util (liftEitherWith)

fixedDataPaddedLength :: Int
fixedDataPaddedLength = 2008 -- 2048 - 24 (nonce) - 16 (auth tag)

userDataPaddedLength :: Int
userDataPaddedLength = 13784 -- 13824 - 24 - 16

contactShortLinkKdf :: LinkKey -> (LinkId, C.SbKey)
contactShortLinkKdf (LinkKey k) =
  let (lnkId, sbKey) = B.splitAt 24 $ C.hkdf "" k "SimpleXContactLink" 56
   in (EntityId $ SB.toShort lnkId, C.unsafeSbKey sbKey)

invShortLinkKdf :: LinkKey -> C.SbKey
invShortLinkKdf (LinkKey k) = C.unsafeSbKey $ C.hkdf "" k "SimpleXInvLink" 32

encodeSignLinkData :: forall c. ConnectionModeI c => C.KeyPairEd25519 -> VersionRangeSMPA -> ConnectionRequestUri c -> Maybe ByteString -> UserConnLinkData c -> (LinkKey, (ByteString, ByteString))
encodeSignLinkData keys@(_, pk) agentVRange connReq linkEntityId userData =
  let (linkKey, fd) = encodeSignFixedData keys agentVRange connReq linkEntityId
      md = encodeSignUserData (sConnectionMode @c) pk agentVRange userData
   in (linkKey, (fd, md))

encodeSignFixedData :: ConnectionModeI c => C.KeyPairEd25519 -> VersionRangeSMPA -> ConnectionRequestUri c -> Maybe ByteString -> (LinkKey, ByteString)
encodeSignFixedData (rootKey, pk) agentVRange connReq linkEntityId =
  let fd = smpEncode FixedLinkData {agentVRange, rootKey, linkConnReq = binaryConnReq connReq, linkEntityId}
   in (LinkKey (C.sha3_256 fd), encodeSign pk fd)

encodeSignUserData :: ConnectionModeI c => SConnectionMode c -> C.PrivateKeyEd25519 -> VersionRangeSMPA -> UserConnLinkData c -> ByteString
encodeSignUserData _ pk agentVRange userLinkData =
  encodeSign pk $ smpEncode $ connLinkData agentVRange userLinkData

connLinkData :: VersionRangeSMPA -> UserConnLinkData c -> ConnLinkData c
connLinkData vr = \case
  UserInvLinkData d -> InvitationLinkData vr d
  UserContactLinkData d -> ContactLinkData vr d

encodeSign :: C.PrivateKeyEd25519 -> ByteString -> ByteString
encodeSign pk s = smpEncode (C.sign' pk s) <> s

-- | Generate a new owner key pair and create OwnerAuth signed by the authorizing key.
-- ownerId is application-specific (e.g., MemberId in chat).
newOwnerAuth :: TVar ChaChaDRG -> OwnerId -> C.PrivateKeyEd25519 -> IO (C.PrivateKeyEd25519, OwnerAuth)
newOwnerAuth g ownerId signingKey = do
  (ownerKey, ownerPrivKey) <- atomically $ C.generateKeyPair @'C.Ed25519 g
  let authOwnerSig = C.sign' signingKey $ ownerId <> C.encodePubKey ownerKey
  pure (ownerPrivKey, OwnerAuth {ownerId, ownerKey, authOwnerSig})

encryptLinkData :: TVar ChaChaDRG -> C.SbKey -> (ByteString, ByteString) -> ExceptT AgentErrorType IO QueueLinkData
encryptLinkData g k = bimapM (encryptFixedData g k) (encryptUserData g k)

encryptFixedData :: TVar ChaChaDRG -> C.SbKey -> ByteString -> ExceptT AgentErrorType IO EncDataBytes
encryptFixedData g k s = encryptData g k fixedDataPaddedLength s

encryptUserData :: TVar ChaChaDRG -> C.SbKey -> ByteString -> ExceptT AgentErrorType IO EncDataBytes
encryptUserData g k s = encryptData g k userDataPaddedLength s

encryptData :: TVar ChaChaDRG -> C.SbKey -> Int -> ByteString -> ExceptT AgentErrorType IO EncDataBytes
encryptData g k len s = do
  nonce <- liftIO $ atomically $ C.randomCbNonce g
  ct <- liftEitherWith cryptoError $ C.sbEncrypt k nonce s len
  pure $ EncDataBytes $ smpEncode nonce <> ct

decryptLinkData :: forall c. ConnectionModeI c => LinkKey -> C.SbKey -> QueueLinkData -> Either AgentErrorType (FixedLinkData c, ConnLinkData c)
decryptLinkData linkKey k (encFD, encMD) = do
  fd'@FixedLinkData {rootKey} <- decryptFixedData linkKey k encFD
  (sig2, md) <- decryptSigned k encMD
  md' <- decodeLinkData @(ConnLinkData c) md
  let signedBy k' = C.verify' k' sig2 md
  case md' of
    InvitationLinkData {} -> unless (signedBy rootKey) $ linkDataErr "user data signature"
    ContactLinkData _ UserContactData {owners} -> do
      first (AGENT . A_LINK) $ validateLinkOwners rootKey owners
      unless (signedBy rootKey || any (signedBy . ownerKey) owners) $ linkDataErr "user data signature"
  Right (fd', md')

decryptFixedData :: ConnectionModeI c => LinkKey -> C.SbKey -> EncDataBytes -> Either AgentErrorType (FixedLinkData c)
decryptFixedData linkKey k encFD = do
  (sig, fd) <- decryptSigned k encFD
  fd'@FixedLinkData {rootKey} <- decodeLinkData fd
  if
    | LinkKey (C.sha3_256 fd) /= linkKey -> linkDataErr "link data hash"
    | not (C.verify' rootKey sig fd) -> linkDataErr "link data signature"
    | otherwise -> Right fd'

decryptUnverifiedUserData :: ConnectionModeI c => C.SbKey -> QueueLinkData -> Either AgentErrorType (ConnLinkData c)
decryptUnverifiedUserData k (_, encMD) = decodeLinkData . snd =<< decryptSigned k encMD

decryptSigned :: C.SbKey -> EncDataBytes -> Either AgentErrorType (C.Signature 'C.Ed25519, ByteString)
decryptSigned k (EncDataBytes d) = do
  (nonce, Tail ct) <- decodeLinkData d
  (sig, Tail s) <- decodeLinkData =<< first cryptoError (C.sbDecrypt k nonce ct)
  pure (sig, s)

decodeLinkData :: Encoding a => ByteString -> Either AgentErrorType a
decodeLinkData = first (const $ AGENT $ A_MESSAGE "parse link data") . smpDecode

linkDataErr :: String -> Either AgentErrorType a
linkDataErr = Left . AGENT . A_LINK
