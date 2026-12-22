{-# LANGUAGE DataKinds #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE StandaloneDeriving #-}
{-# LANGUAGE TypeApplications #-}
{-# OPTIONS_GHC -Wno-orphans #-}
{-# OPTIONS_GHC -fno-warn-unticked-promoted-constructors #-}
{-# OPTIONS_GHC -fno-warn-redundant-constraints #-}

module AgentTests.DoubleRatchetTests where

import Control.Concurrent.STM
import Control.Monad (forM_, when)
import Control.Monad.Except
import Control.Monad.IO.Class
import Crypto.Cipher.AES (AES256)
import Crypto.Error (throwCryptoError)
import qualified Crypto.PubKey.Curve25519 as X25519
import qualified Crypto.PubKey.Curve448 as X448
import Crypto.Random (ChaChaDRG)
import Data.Aeson (FromJSON, ToJSON, (.=))
import qualified Data.Aeson as J
import qualified Data.ByteArray as BA
import qualified Data.ByteArray.Encoding as BAE
import Data.ByteString.Char8 (ByteString)
import qualified Data.ByteString.Char8 as B
import qualified Data.Map.Strict as M
import Data.Type.Equality
import Simplex.Messaging.Crypto (Algorithm (..), AlgorithmI, CryptoError, DhAlgorithm)
import qualified Simplex.Messaging.Crypto as C
import Simplex.Messaging.Crypto.Ratchet
import Simplex.Messaging.Crypto.SNTRUP761.Bindings
import Simplex.Messaging.Encoding
import Simplex.Messaging.Encoding.String (Str (..))
import Simplex.Messaging.Parsers (parseAll)
import Simplex.Messaging.Util ((<$$>))
import Simplex.Messaging.Version
import Test.Hspec hiding (fit, it)
import Util

doubleRatchetTests :: Spec
doubleRatchetTests = do
  describe "double-ratchet encryption/decryption" $ do
    it "should serialize and parse message header" $ do
      testAlgs $ testMessageHeader currentE2EEncryptVersion
    describe "message tests" $ runMessageTests (initRatchets RDerivationV3) False
    describe "message tests, version 2 ratchets, sent by v7.0" $ runMessageTests (initRatchetsV2 (withTVar encryptV70 noSndKEM) (decrypt' noRcvKEM)) False
    describe "message tests, version 2 ratchets, received by v7.0" $ runMessageTests (initRatchetsV2 (encrypt' noSndKEM) (withTVar decryptV70 noRcvKEM)) False
    describe "message tests, version 2 ratchets, sent by v7.1.0" $ runMessageTests (initRatchetsV2 (withTVar encryptV710 noSndKEM) (decrypt' noRcvKEM)) False
    describe "message tests, version 3 ratchets raised to version 4" $ runMessageTests initRatchetsRaisedToV4 False
    it "should keep version 3 derivations in ratchets raised to version 4" $ withRatchets_ @X448 initRatchetsRaisedToV4 testRaisedRatchetVersion
    it "should keep the maximum version of the last header decrypted with ratchet keys" $ withRatchets_ @X448 initRatchetsRaisedToV4 testPeerMaxVersion
    it "should encode/decode ratchet as JSON" $ do
      testAlgs testKeyJSON
      testAlgs $ testRatchetJSON RDerivationV3
      testVersionJSON
    it "should decode v2 Ratchet with default field values" $ testDecodeV2RatchetJSON
    it "should agree the same ratchet parameters" $ testAlgs testX3dh
    it "should agree the same ratchet parameters with version 1" $ testAlgs testX3dhV1
    it "should reject low-order DH keys in key agreement" $ testAlgs $ testX3dhLowOrderKeys RDerivationV3
    it "should reject low-order DH key in message header" $ testAlgs $ testRatchetStepLowOrderKey RDerivationV3
  describe "post-quantum hybrid KEM double-ratchet algorithm" $ do
    describe "hybrid KEM key agreement" $ do
      it "should propose KEM during agreement, but no shared secret" $ testAlgs testPqX3dhProposeInReply
      it "should agree shared secret using KEM" $ testAlgs testPqX3dhProposeAccept
      it "should reject proposed KEM in reply" $ testAlgs testPqX3dhProposeReject
      it "should agree different PQ associated data with substituted KEM key" $ testAlgs testPqX3dhSubstitutedKem
      it "should allow second proposal in reply" $ testAlgs testPqX3dhProposeAgain
    describe "hybrid KEM key agreement errors" $ do
      it "should fail if reply contains acceptance without proposal" $ testAlgs testPqX3dhAcceptWithoutProposalError
    describe "ratchet encryption/decryption" $ do
      it "should serialize and parse public KEM params" testKEMParams
      it "should serialize and parse message header" $ testAlgs testMessageHeaderKEM
      describe "message tests, KEM proposed" $ runMessageTests (initRatchetsKEMProposed RDerivationV3) True
      describe "message tests, KEM accepted" $ runMessageTests (initRatchetsKEMAccepted RDerivationV3) False
      describe "message tests, KEM proposed again in reply" $ runMessageTests (initRatchetsKEMProposedAgain RDerivationV3) True
      it "should disable and re-enable KEM" $ withRatchets_ @X25519 (initRatchetsKEMAccepted RDerivationV3) testDisableEnableKEM
      it "should disable and re-enable KEM (always set PQEncryption)" $ withRatchets_ @X25519 (initRatchetsKEMAccepted RDerivationV3) testDisableEnableKEMStrict
      it "should enable KEM when it was not enabled in handshake" $ withRatchets_ @X25519 (initRatchets RDerivationV3) testEnableKEM
      it "should enable KEM when it was not enabled in handshake (always set PQEncryption)" $ withRatchets_ @X25519 (initRatchets RDerivationV3) testEnableKEMStrict
  describe "derivations of version 4" $ do
    it "should create ratchets with the creation version and the transcript code" testRatchetsV4
    it "should encode/decode ratchet as JSON" $ testAlgs $ testRatchetJSON derivationV4
    it "should derive initial keys and codes as stated in the RFC" testX3dhVectors
    it "should derive root keys as stated in the RFC" testRootKdfVectors
    it "should derive other root keys when DH key order, KEM key or ciphertext differ" testRootKdfBinding
    it "should reject low-order DH keys in key agreement" $ testAlgs $ testX3dhLowOrderKeys derivationV4
    it "should reject low-order DH key in message header" $ testAlgs $ testRatchetStepLowOrderKey derivationV4
    describe "message tests" $ runMessageTests (initRatchets derivationV4) False
    describe "message tests, KEM proposed" $ runMessageTests (initRatchetsKEMProposed derivationV4) True
    describe "message tests, KEM accepted" $ runMessageTests (initRatchetsKEMAccepted derivationV4) False
    describe "message tests, KEM proposed again in reply" $ runMessageTests (initRatchetsKEMProposedAgain derivationV4) True
    it "should disable and re-enable KEM" $ withRatchets_ @X25519 (initRatchetsKEMAccepted derivationV4) testDisableEnableKEM
    it "should enable KEM when it was not enabled in handshake" $ withRatchets_ @X25519 (initRatchets derivationV4) testEnableKEM

runMessageTests ::
  (forall a. (AlgorithmI a, DhAlgorithm a) => IO (Ratchet a, Ratchet a, Encrypt a, Decrypt a, EncryptDecryptSpec a)) ->
  Bool ->
  Spec
runMessageTests initRatchets_ agreeRatchetKEMs = do
  it "should encrypt and decrypt messages" $ run $ testEncryptDecrypt agreeRatchetKEMs
  it "should encrypt and decrypt skipped messages" $ run $ testSkippedMessages agreeRatchetKEMs
  it "should encrypt and decrypt many messages" $ run $ testManyMessages agreeRatchetKEMs
  it "should allow skipped after ratchet advance" $ run $ testSkippedAfterRatchetAdvance agreeRatchetKEMs
  where
    run :: (forall a. (AlgorithmI a, DhAlgorithm a) => TestRatchets a) -> IO ()
    run test = do
      withRatchets_ @X25519 initRatchets_ test
      withRatchets_ @X448 initRatchets_ test

testAlgs :: (forall a. (AlgorithmI a, DhAlgorithm a) => C.SAlgorithm a -> IO ()) -> IO ()
testAlgs test = test C.SX25519 >> test C.SX448

paddedMsgLen :: Int
paddedMsgLen = 100

fullMsgLen :: Ratchet a -> Int
fullMsgLen Ratchet {rcSupportKEM} = headerLenLength + fullHeaderLen rcSupportKEM + C.authTagSize + paddedMsgLen
  where
    headerLenLength = 3 -- two bytes are added because of two Large used in new encoding

testMessageHeader :: forall a. AlgorithmI a => VersionE2E -> C.SAlgorithm a -> Expectation
testMessageHeader v _ = do
  (k, _) <- atomically . C.generateKeyPair @a =<< C.newRandom
  let hdr = MsgHeader {msgMaxVersion = v, msgDHRs = k, msgKEM = Nothing, msgPN = 0, msgNs = 0}
  smpDecode (smpEncode hdr) `shouldBe` Right hdr

testKEMParams :: Expectation
testKEMParams = do
  g <- C.newRandom
  (kem, _) <- sntrup761Keypair g
  let kemParams = ARKP SRKSProposed $ RKParamsProposed kem
  parseAll (smpP @ARKEMParams) (smpEncode kemParams) `shouldBe` Right kemParams
  (kem', _) <- sntrup761Keypair g
  (ct, _) <- sntrup761Enc g kem
  let kemParams' = ARKP SRKSAccepted $ RKParamsAccepted ct kem'
  parseAll (smpP @ARKEMParams) (smpEncode kemParams') `shouldBe` Right kemParams'

testMessageHeaderKEM :: forall a. AlgorithmI a => C.SAlgorithm a -> Expectation
testMessageHeaderKEM _ = do
  g <- C.newRandom
  (k, _) <- atomically $ C.generateKeyPair @a g
  (kem, _) <- sntrup761Keypair g
  let msgMaxVersion = currentE2EEncryptVersion
      msgKEM = Just . ARKP SRKSProposed $ RKParamsProposed kem
      hdr = MsgHeader {msgMaxVersion, msgDHRs = k, msgKEM, msgPN = 0, msgNs = 0}
  smpDecode (smpEncode hdr) `shouldBe` Right hdr
  (kem', _) <- sntrup761Keypair g
  (ct, _) <- sntrup761Enc g kem
  let msgKEM' = Just . ARKP SRKSAccepted $ RKParamsAccepted ct kem'
      hdr' = MsgHeader {msgMaxVersion, msgDHRs = k, msgKEM = msgKEM', msgPN = 0, msgNs = 0}
  smpDecode (smpEncode hdr') `shouldBe` Right hdr'

pattern Decrypted :: ByteString -> Either CryptoError (Either CryptoError ByteString)
pattern Decrypted msg <- Right (Right msg)

type Encrypt a = TVar (TVar ChaChaDRG, Ratchet a, SkippedMsgKeys) -> ByteString -> IO (Either CryptoError ByteString)

type Decrypt a = TVar (TVar ChaChaDRG, Ratchet a, SkippedMsgKeys) -> ByteString -> IO (Either CryptoError (Either CryptoError ByteString))

type EncryptDecryptSpec a = (TVar (TVar ChaChaDRG, Ratchet a, SkippedMsgKeys), ByteString) -> TVar (TVar ChaChaDRG, Ratchet a, SkippedMsgKeys) -> Expectation

type TestRatchets a =
  TVar (TVar ChaChaDRG, Ratchet a, SkippedMsgKeys) ->
  TVar (TVar ChaChaDRG, Ratchet a, SkippedMsgKeys) ->
  Encrypt a ->
  Decrypt a ->
  EncryptDecryptSpec a ->
  IO ()

deriving instance Eq (Ratchet a)

deriving instance Eq (SndRatchet a)

deriving instance Eq RcvRatchet

deriving instance Eq RatchetKEM

deriving instance Eq RatchetKEMAccepted

deriving instance Eq RatchetInitParams

deriving instance Eq RatchetKey

instance Eq ARKEMParams where
  (ARKP s ps) == (ARKP s' ps') = case testEquality s s' of
    Just Refl -> ps == ps'
    Nothing -> False

deriving instance Eq (MsgHeader a)

initRatchetKEM :: (AlgorithmI a, DhAlgorithm a) => TVar (TVar ChaChaDRG, Ratchet a, SkippedMsgKeys) -> TVar (TVar ChaChaDRG, Ratchet a, SkippedMsgKeys) -> IO ()
initRatchetKEM s r = encryptDecrypt (Just $ PQEncOn) (const ()) (const ()) (s, "initialising ratchet") r

testEncryptDecrypt :: (AlgorithmI a, DhAlgorithm a) => Bool -> TestRatchets a
testEncryptDecrypt agreeRatchetKEMs alice bob encrypt decrypt (#>) = do
  when agreeRatchetKEMs $ initRatchetKEM bob alice >> initRatchetKEM alice bob
  (bob, "hello alice") #> alice
  (alice, "hello bob") #> bob
  Right b1 <- encrypt bob "how are you, alice?"
  Right b2 <- encrypt bob "are you there?"
  Right b3 <- encrypt bob "hey?"
  Right a1 <- encrypt alice "how are you, bob?"
  Right a2 <- encrypt alice "are you there?"
  Right a3 <- encrypt alice "hey?"
  Decrypted "how are you, alice?" <- decrypt alice b1
  Decrypted "are you there?" <- decrypt alice b2
  Decrypted "hey?" <- decrypt alice b3
  Decrypted "how are you, bob?" <- decrypt bob a1
  Decrypted "are you there?" <- decrypt bob a2
  Decrypted "hey?" <- decrypt bob a3
  (bob, "I'm here, all good") #> alice
  (alice, "I'm here too, same") #> bob
  pure ()

testSkippedMessages :: (AlgorithmI a, DhAlgorithm a) => Bool -> TestRatchets a
testSkippedMessages agreeRatchetKEMs alice bob encrypt decrypt _ = do
  when agreeRatchetKEMs $ initRatchetKEM bob alice >> initRatchetKEM alice bob
  Right msg1 <- encrypt bob "hello alice"
  Right msg2 <- encrypt bob "hello there again"
  Right msg3 <- encrypt bob "are you there?"
  Decrypted "are you there?" <- decrypt alice msg3
  Right (Left C.CERatchetDuplicateMessage) <- decrypt alice msg3
  Decrypted "hello there again" <- decrypt alice msg2
  Decrypted "hello alice" <- decrypt alice msg1
  pure ()

testManyMessages :: (AlgorithmI a, DhAlgorithm a) => Bool -> TestRatchets a
testManyMessages agreeRatchetKEMs alice bob _ _ (#>) = do
  when agreeRatchetKEMs $ initRatchetKEM bob alice >> initRatchetKEM alice bob
  (bob, "b1") #> alice
  (bob, "b2") #> alice
  (bob, "b3") #> alice
  (bob, "b4") #> alice
  (alice, "a5") #> bob
  (alice, "a6") #> bob
  (alice, "a7") #> bob
  (bob, "b8") #> alice
  (alice, "a9") #> bob
  (alice, "a10") #> bob
  (bob, "b11") #> alice
  (bob, "b12") #> alice
  (alice, "a14") #> bob
  (bob, "b15") #> alice
  (bob, "b16") #> alice

testSkippedAfterRatchetAdvance :: (AlgorithmI a, DhAlgorithm a) => Bool -> TestRatchets a
testSkippedAfterRatchetAdvance agreeRatchetKEMs alice bob encrypt decrypt (#>) = do
  when agreeRatchetKEMs $ initRatchetKEM bob alice >> initRatchetKEM alice bob
  (bob, "b1") #> alice
  Right b2 <- encrypt bob "b2"
  Right b3 <- encrypt bob "b3"
  Right b4 <- encrypt bob "b4"
  (alice, "a5") #> bob
  Right b5 <- encrypt bob "b5"
  Right b6 <- encrypt bob "b6"
  (bob, "b7") #> alice
  Right b8 <- encrypt bob "b8"
  Right b9 <- encrypt bob "b9"
  (alice, "a10") #> bob
  Right b11 <- encrypt bob "b11"
  Right b12 <- encrypt bob "b12"
  (alice, "a14") #> bob
  Decrypted "b12" <- decrypt alice b12
  Decrypted "b2" <- decrypt alice b2
  -- fails on duplicate message
  Left C.CERatchetHeader <- decrypt alice b2
  (alice, "a15") #> bob
  Right a16 <- encrypt bob "a16"
  Right a17 <- encrypt bob "a17"
  Decrypted "b8" <- decrypt alice b8
  Decrypted "b3" <- decrypt alice b3
  Decrypted "b4" <- decrypt alice b4
  Decrypted "b5" <- decrypt alice b5
  Decrypted "b6" <- decrypt alice b6
  (alice, "a18") #> bob
  Decrypted "a16" <- decrypt alice a16
  Decrypted "a17" <- decrypt alice a17
  Decrypted "b9" <- decrypt alice b9
  Decrypted "b11" <- decrypt alice b11
  pure ()

testDisableEnableKEM :: forall a. (AlgorithmI a, DhAlgorithm a) => TestRatchets a
testDisableEnableKEM alice bob _ _ _ = do
  (bob, "hello alice") !#> alice
  (alice, "hello bob") !#> bob
  (bob, "disabling KEM") !#>\ alice
  (alice, "still disabling KEM") !#> bob
  (bob, "now KEM is disabled") \#> alice
  (alice, "KEM is disabled for both sides") \#> bob
  (bob, "trying to enable KEM") \#>! alice
  (alice, "but unless alice enables it too it won't enable") \#> bob
  (bob, "KEM is disabled") \#> alice
  (alice, "KEM is disabled for both sides") \#> bob
  (bob, "enabling KEM again") \#>! alice
  (alice, "and alice accepts it this time") \#>! bob
  (bob, "still enabling KEM") \#>! alice
  (alice, "now KEM is enabled") !#> bob
  (bob, "KEM is enabled for both sides") !#> alice

testDisableEnableKEMStrict :: forall a. (AlgorithmI a, DhAlgorithm a) => TestRatchets a
testDisableEnableKEMStrict alice bob _ _ _ = do
  (bob, "hello alice") !#>! alice
  (alice, "hello bob") !#>! bob
  (bob, "disabling KEM") !#>\ alice
  (alice, "still disabling KEM") !#>! bob
  (bob, "now KEM is disabled") \#>\ alice
  (alice, "KEM is disabled for both sides") \#>\ bob
  (bob, "trying to enable KEM") \#>! alice
  (alice, "but unless alice enables it too it won't enable") \#>\ bob
  (bob, "KEM is disabled") \#>! alice
  (alice, "KEM is disabled for both sides") \#>\ bob
  (bob, "enabling KEM again") \#>! alice
  (alice, "and alice accepts it this time") \#>! bob
  (bob, "still enabling KEM") \#>! alice
  (alice, "now KEM is enabled") !#>! bob
  (bob, "KEM is enabled for both sides") !#>! alice

testEnableKEM :: forall a. (AlgorithmI a, DhAlgorithm a) => TestRatchets a
testEnableKEM alice bob _ _ _ = do
  (bob, "hello alice") \#> alice
  (alice, "hello bob") \#> bob
  (bob, "enabling KEM") \#>! alice
  (bob, "KEM not enabled yet") \#>! alice
  (alice, "accepting KEM") \#>! bob
  (alice, "KEM not enabled yet here too") \#>! bob
  (bob, "KEM is still not enabled") \#>! alice
  (alice, "now KEM is enabled") !#>! bob
  (bob, "now KEM is enabled for both sides") !#> alice
  (alice, "still enabled for both sides") !#> bob
  (bob, "still enabled for both sides 2") !#> alice
  (alice, "disabling KEM") !#>\ bob
  (bob, "KEM not disabled yet") !#> alice
  (alice, "KEM disabled") \#> bob
  (bob, "KEM disabled on both sides") \#> alice

testEnableKEMStrict :: forall a. (AlgorithmI a, DhAlgorithm a) => TestRatchets a
testEnableKEMStrict alice bob _ _ _ = do
  (bob, "hello alice") \#>\ alice
  (alice, "hello bob") \#>\ bob
  (bob, "enabling KEM") \#>! alice
  (bob, "KEM not enabled yet") \#>! alice
  (alice, "accepting KEM") \#>! bob
  (alice, "KEM not enabled yet here too") \#>! bob
  (bob, "KEM is still not enabled") \#>! alice
  (alice, "now KEM is enabled") !#>! bob
  (bob, "now KEM is enabled for both sides") !#>! alice
  (alice, "still enabled for both sides") !#>! bob
  (bob, "still enabled for both sides 2") !#>! alice
  (alice, "disabling KEM") !#>\ bob
  (bob, "KEM not disabled yet") !#>! alice
  (alice, "KEM disabled") \#>\ bob
  (bob, "KEM disabled on both sides") \#>! alice
  (alice, "KEM still disabled 1") \#>\ bob
  (bob, "KEM still disabled 2") \#>! alice
  (alice, "KEM still disabled 3") \#>\ bob
  (bob, "KEM still disabled 4") \#>! alice
  (alice, "KEM still disabled 5") \#>\ bob
  (bob, "KEM still disabled 6") \#>! alice

testRaisedRatchetVersion :: (AlgorithmI a, DhAlgorithm a) => TestRatchets a
testRaisedRatchetVersion alice bob encrypt decrypt (#>) = do
  testEncryptDecrypt False alice bob encrypt decrypt (#>)
  forM_ [alice, bob] $ \r -> do
    (_, Ratchet {rcVersion = RatchetVersions {current}, rcCreatedVersion, rcPeerMaxVersion}, _) <- readTVarIO r
    (current, rcCreatedVersion, rcPeerMaxVersion) `shouldBe` (VersionE2E 4, Nothing, Just (VersionE2E 4))

testPeerMaxVersion :: (AlgorithmI a, DhAlgorithm a) => TestRatchets a
testPeerMaxVersion alice bob _ decrypt _ = do
  peerMaxVersion `shouldReturn` Nothing
  Right b1 <- encrypt (VersionE2E 3) "b1"
  Right b2 <- encrypt (VersionE2E 4) "b2"
  Decrypted "b2" <- decrypt alice b2
  peerMaxVersion `shouldReturn` Just (VersionE2E 4)
  Decrypted "b1" <- decrypt alice b1
  peerMaxVersion `shouldReturn` Just (VersionE2E 4)
  Right b3 <- encrypt (VersionE2E 3) "b3"
  Decrypted "b3" <- decrypt alice b3
  peerMaxVersion `shouldReturn` Just (VersionE2E 3)
  where
    encrypt v = withTVar (encrypt_ v Nothing) noSndKEM bob
    peerMaxVersion = (\(_, Ratchet {rcPeerMaxVersion}, _) -> rcPeerMaxVersion) <$> readTVarIO alice

testKeyJSON :: forall a. AlgorithmI a => C.SAlgorithm a -> IO ()
testKeyJSON _ = do
  (k, pk) <- atomically . C.generateKeyPair @a =<< C.newRandom
  testEncodeDecode k
  testEncodeDecode pk

testRatchetJSON :: forall a. (AlgorithmI a, DhAlgorithm a) => RatchetDerivation -> C.SAlgorithm a -> IO ()
testRatchetJSON d _ = do
  (alice, bob, _, _, _) <- initRatchets @a d
  testEncodeDecode alice
  testEncodeDecode bob

testRatchetsV4 :: IO ()
testRatchetsV4 = do
  (alice, bob, _, _, _) <- initRatchets @X448 derivationV4
  forM_ [alice, bob] $ \Ratchet {rcCreatedVersion, rcTranscriptCode} -> do
    rcCreatedVersion `shouldBe` Just (VersionE2E 4)
    rcTranscriptCode `shouldBe` Just (Str $ unhex transcriptCodeV4)

testVersionJSON :: IO ()
testVersionJSON = do
  testEncodeDecode $ rv 1 1
  testEncodeDecode $ rv 1 2
  -- let bad = RVersions 2 1
  -- Left err <- pure $ J.eitherDecode' @RatchetVersions (J.encode bad)
  -- err `shouldContain` "bad version range"
  testDecodeRV $ (1 :: Int, 2 :: Int)
  testDecodeRV $ J.object ["current" .= (1 :: Int), "maxSupported" .= (2 :: Int)]
  where
    rv v1 v2 = RatchetVersions (VersionE2E v1) (VersionE2E v2)
    testDecodeRV :: ToJSON a => a -> Expectation
    testDecodeRV a = J.eitherDecode' (J.encode a) `shouldBe` Right (rv 1 2)

testDecodeV2RatchetJSON :: IO ()
testDecodeV2RatchetJSON = do
  let v2RatchetJSON = "{\"rcVersion\":[2,2],\"rcAD\":\"2GEJrq48TmQse6NR16I-hrI0tSySZQ57E_g46nDceAPRAiF6j0drq26RTE7be6X7uiB4RaGJGf4QRXzcYuVtWw==\",\"rcDHRs\":\"TUM0Q0FRQXdCUVlESzJWdUJDSUVJRkNYbUxtSHQ3SUNfeHpGTi1Qb3ZqTVQ3S2p6XzZlZlBjOG9fRFY2RWxKOQ==\",\"rcRK\":\"BOX2X7YW5qDSp2XknY_lqacSrtDqQNPvS6iJlZIs3G0=\",\"rcNs\":0,\"rcNr\":0,\"rcPN\":0,\"rcNHKs\":\"IMouSkXUvzT_mo0WM-pqEUK09-HTLk9WOTCFQglyQxU=\",\"rcNHKr\":\"g-tus1clYPV0rGlzkf5a959tUqDYQVZ1FpcPeXdKwxI=\"}"
  Right (r :: Ratchet X25519) <- pure $ J.eitherDecodeStrict' v2RatchetJSON
  rcVCPQ r `shouldBe` Nothing
  rcCreatedVersion r `shouldBe` Nothing
  rcPeerMaxVersion r `shouldBe` Nothing
  rcTranscriptCode r `shouldBe` Nothing
  rcSupportKEM r `shouldBe` PQSupportOff
  rcEnableKEM r `shouldBe` PQEncOff
  rcSndKEM r `shouldBe` PQEncOff
  rcRcvKEM r `shouldBe` PQEncOff

testEncodeDecode :: (Eq a, Show a, ToJSON a, FromJSON a) => a -> Expectation
testEncodeDecode x = do
  let j = J.encode x
      x' = J.eitherDecode' j
  x' `shouldBe` Right x

testX3dh :: forall a. (AlgorithmI a, DhAlgorithm a) => C.SAlgorithm a -> IO ()
testX3dh _ = do
  g <- C.newRandom
  let v = currentE2EEncryptVersion
  (pksBob@(_, _, Nothing), AE2ERatchetParams _ e2eBob) <- liftIO $ generateSndE2EParams @a g v Nothing
  (pksAlice@(_, _, Nothing), e2eAlice) <- liftIO $ generateRcvE2EParams @a g v PQSupportOff
  let paramsBob = pqX3dhSnd RDerivationV3 pksBob e2eAlice
  paramsAlice <- runExceptT $ pqX3dhRcv RDerivationV3 pksAlice e2eBob
  paramsAlice `shouldBe` paramsBob

testX3dhV1 :: forall a. (AlgorithmI a, DhAlgorithm a) => C.SAlgorithm a -> IO ()
testX3dhV1 _ = do
  g <- C.newRandom
  (pksBob@(_, _, Nothing), AE2ERatchetParams _ e2eBob) <- liftIO $ generateSndE2EParams @a g (VersionE2E 1) Nothing
  (pksAlice@(_, _, Nothing), e2eAlice) <- liftIO $ generateRcvE2EParams @a g (VersionE2E 1) PQSupportOff
  let paramsBob = pqX3dhSnd RDerivationV3 pksBob e2eAlice
  paramsAlice <- runExceptT $ pqX3dhRcv RDerivationV3 pksAlice e2eBob
  paramsAlice `shouldBe` paramsBob

testX3dhLowOrderKeys :: forall a. (AlgorithmI a, DhAlgorithm a) => RatchetDerivation -> C.SAlgorithm a -> IO ()
testX3dhLowOrderKeys d _ = do
  g <- C.newRandom
  let v = currentE2EEncryptVersion
  (pksBob, AE2ERatchetParams _ e2eBob@(E2ERatchetParams _ bk1 bk2 _)) <- liftIO $ generateSndE2EParams @a g v Nothing
  (pksAlice, e2eAlice@(E2ERatchetParams _ ak1 ak2 _)) <- liftIO $ generateRcvE2EParams @a g v PQSupportOff
  Right _ <- pure $ pqX3dhSnd d pksBob e2eAlice
  Right _ <- runExceptT $ pqX3dhRcv d pksAlice e2eBob
  let params k1 k2 = E2ERatchetParams v k1 k2 Nothing :: E2ERatchetParams 'RKSProposed a
  forM_ (lowOrderKeys ak1) $ \k -> do
    pqX3dhSnd d pksBob (params k ak2) `shouldBe` Left C.CERatchetHeader
    pqX3dhSnd d pksBob (params ak1 k) `shouldBe` Left C.CERatchetHeader
    runExceptT (pqX3dhRcv d pksAlice $ params k bk2) `shouldReturn` Left C.CERatchetHeader
    runExceptT (pqX3dhRcv d pksAlice $ params bk1 k) `shouldReturn` Left C.CERatchetHeader

testRatchetStepLowOrderKey :: forall a. (AlgorithmI a, DhAlgorithm a) => RatchetDerivation -> C.SAlgorithm a -> IO ()
testRatchetStepLowOrderKey d _ = do
  g <- C.newRandom
  (alice, Ratchet {rcSnd = Just SndRatchet {rcHKs}, rcAD = Str ad}, _, _, _) <- initRatchets @a d
  let decryptWithKey k = do
        let hdr = MsgHeader {msgMaxVersion = currentE2EEncryptVersion, msgDHRs = k, msgKEM = Nothing, msgPN = 0, msgNs = 0}
            iv = C.IV $ B.replicate (C.ivSize @AES256) '\0'
        Right (tag, body) <- runExceptT $ C.encryptAEAD rcHKs iv (paddedHeaderLen PQSupportOff) ad (smpEncode hdr)
        let emHeader = smpEncode (currentE2EEncryptVersion, iv, tag, Large body)
        runExceptT $ rcDecrypt g alice M.empty $ smpEncode (Large emHeader, tag, Tail ("message" :: ByteString))
  (validKey, _) <- atomically $ C.generateKeyPair @a g
  decryptWithKey validKey >>= \case
    Right (Left C.AESDecryptError, _, _) -> pure ()
    _ -> expectationFailure "header with valid key should be decrypted and ratchet advanced"
  forM_ (lowOrderKeys validKey) $ \k ->
    decryptWithKey k >>= \case
      Left e -> e `shouldBe` C.CERatchetHeader
      Right _ -> expectationFailure "ratchet should not advance with low-order key"

lowOrderKeys :: DhAlgorithm a => C.PublicKey a -> [C.PublicKey a]
lowOrderKeys = \case
  C.PublicKeyX25519 k -> C.PublicKeyX25519 . throwCryptoError . X25519.publicKey <$> lowOrderPoints (BA.length k)
  C.PublicKeyX448 k -> C.PublicKeyX448 . throwCryptoError . X448.publicKey <$> lowOrderPoints (BA.length k)
  where
    lowOrderPoints n = [B.replicate n '\0', B.cons '\1' $ B.replicate (n - 1) '\0']

testX3dhVectors :: IO ()
testX3dhVectors = do
  let offerK1 = x448Key $ B.replicate 56 '\x11'
      offerK2 = x448Key $ B.replicate 56 '\x22'
      replyK1 = x448Key $ B.replicate 56 '\x33'
      replyK2 = x448Key $ B.replicate 56 '\x44'
      params pk1 pk2 = E2ERatchetParams (VersionE2E 3) (C.publicKey pk1) (C.publicKey pk2) Nothing :: RcvE2ERatchetParams 'X448
      x3dhKeys RatchetInitParams {sndHK = C.Key hk, rcvNextHK = C.Key nhk, ratchetKey = RatchetKey rk} = hk <> nhk <> rk
      vectors =
        [ (RDerivationV3, "dcee83d9817192f959603a332dee7f04f22c4b73c53a04a32d88574ab18019b688d2e60da888f80c56834852298ff83c82354ae8be6461210a1e1b2c85cd7ed2128f397328c8b4c59d2f6f348934fec6a71ffab634faef526b6b19ca3c790600", Nothing),
          (derivationV4, "676093c07874f0ad0ae1fd1dfba663ab8aa7b126ec9badc9b0256f1d28def27af9455606479f2435564eef14ccc8d68f879571c31a22bda11cf5c8e132cd9d71c2cbdec4f0432c750535fad7921460a20ddcff28b746c755dc111f6798976085", Just transcriptCodeV4)
        ]
  forM_ vectors $ \(d, keys, transcriptCode) -> do
    Right (paramsReply, Nothing) <- pure $ pqX3dhSnd d (replyK1, replyK2, Nothing) (params offerK1 offerK2)
    Right (paramsOffer@RatchetInitParams {assocData, rcVerifyCodePQ, rcVerifyCodeTranscript}, Nothing) <- runExceptT $ pqX3dhRcv d (offerK1, offerK2, Nothing) (params replyK1 replyK2)
    paramsOffer `shouldBe` paramsReply
    x3dhKeys paramsOffer `shouldBe` unhex keys
    assocData `shouldBe` Str (unhex "cee158ab1851a4ca0fc33aa716c3ec8eb50a9890a33685a501a7e3a05cf85af18b820c4f89ad00f4f8143dbc8c829c13cf0c24733034fcd2b1a0c38170e994f11bb7f2b26d2b92f08d2f770578d0382532d58a5c2884a497c2779e5c7d7549d670a4f2d2289a73a3c434e3ea542b67cb")
    rcVerifyCodePQ `shouldBe` Str (unhex "4a07b58a6eac6bc35d0ddee37aa67e10ac5e9f699894bcca8e8f9647c476ba68")
    rcVerifyCodeTranscript `shouldBe` Str . unhex <$> transcriptCode

testRootKdfVectors :: IO ()
testRootKdfVectors = do
  Right stepKemKey <- pure $ smpDecode $ smpEncode $ Large $ B.replicate 1158 'K'
  Right stepKemCt <- pure $ smpDecode $ smpEncode $ Large $ B.replicate 1039 'C'
  Right stepKemSS <- pure $ smpDecode $ smpEncode $ B.replicate 32 'S'
  let rk = RatchetKey $ B.pack ['\0' .. '\31']
      pk = x448Key $ unhex "9a8f4925d1519f5775cf46b04b5800d4ee9ee8bae8bc5565d498c28dd9c9baf574a9419744897391006382a6f127ab1d9ac2d8c0a598726b"
      k = C.publicKey $ x448Key $ unhex "1c306a7ac2a0e2e0990b294470cba339e6453772b075811d8fad0d1d6927c120bb5ee8972b0d3e21374c9c921b09d1b0366f10b65173992d"
      step = RatchetKEMStep {stepKemKey, stepKemCt, stepKemSS}
      kdf v rootStep kem = kdfBytes <$> rootKdf v rootStep rk k pk kem
      v4 = Just transcriptE2EEncryptVersion
  kdf Nothing SendingChain Nothing `shouldBe` Right (unhex "08f4e29aaf1f136c23dacf59ddac5b15c83512b4c33e2b6d3ed0bd788c36c2f88249ff6e51680c0b21acc2af7647093f7074924e27c19852ca281865e093ed0498f192acf7f737b73cba02fce19a238c4292aba4e42f9c8027ebd772783dd079")
  kdf Nothing SendingChain (Just step) `shouldBe` Right (unhex "3211773616f077c0a488cc8461506cf19ca030f546df175c9bad60c5bc66113ae9b52f44a50451e509b96bfd47321300caf5620a99cf43f3e866b05e387889f552b91e78d074bf104d097af567085564830da352dbd658a00af0ba603e7fc0a3")
  kdf v4 SendingChain Nothing `shouldBe` Right (unhex "c94b85d87a8018d626457541627924f9c454fc1b52929e8077fd32e34b3d52bc812530ef0dfac0aaafe7234b747abfb375f868b560a89c7c9c66d5b7e694e3458674ad6b4ee4f4cbaa1a06886fdac371728228b97a61e383eb6c6546c68e34b9")
  kdf v4 ReceivingChain (Just step) `shouldBe` Right (unhex "74b94dbc90eac0a38d30af7de92020c005424d72de74cd2f382f0664ff05c649ead11d3312ea1a4223dc2f6055424da67058eda4f3186edefa4abdbc039e8170e70cec7985450a1ff897068adad22517780b794d9be230a6dcc96ca0262e7976")
  where
    kdfBytes (RatchetKey rk', RatchetKey ck, C.Key nhk) = rk' <> ck <> nhk

testRootKdfBinding :: IO ()
testRootKdfBinding = do
  g <- C.newRandom
  (k, _) <- atomically $ C.generateKeyPair @X448 g
  (_, pk) <- atomically $ C.generateKeyPair @X448 g
  (kemKey, _) <- sntrup761Keypair g
  (kemKey', _) <- sntrup761Keypair g
  (kemCt, kemSS) <- sntrup761Enc g kemKey
  (kemCt', _) <- sntrup761Enc g kemKey
  let rk = RatchetKey $ B.replicate 32 '\1'
      step = RatchetKEMStep {stepKemKey = kemKey, stepKemCt = kemCt, stepKemSS = kemSS}
      kdf v rootStep kem = rootKdf v rootStep rk k pk kem
      v4 = Just transcriptE2EEncryptVersion
  kdf v4 SendingChain (Just step) `shouldNotBe` kdf v4 ReceivingChain (Just step)
  kdf v4 SendingChain (Just step) `shouldNotBe` kdf v4 SendingChain (Just step {stepKemKey = kemKey'})
  kdf v4 SendingChain (Just step) `shouldNotBe` kdf v4 SendingChain (Just step {stepKemCt = kemCt'})
  kdf v4 SendingChain (Just step) `shouldNotBe` kdf Nothing SendingChain (Just step)
  kdf Nothing SendingChain (Just step) `shouldBe` kdf Nothing ReceivingChain (Just step {stepKemKey = kemKey', stepKemCt = kemCt'})

x448Key :: ByteString -> C.PrivateKey 'X448
x448Key = C.PrivateKeyX448 . throwCryptoError . X448.secretKey

unhex :: ByteString -> ByteString
unhex = either error id . BAE.convertFromBase BAE.Base16

testPqX3dhProposeInReply :: forall a. (AlgorithmI a, DhAlgorithm a) => C.SAlgorithm a -> IO ()
testPqX3dhProposeInReply _ = do
  g <- C.newRandom
  let v = currentE2EEncryptVersion
  -- initiate (no KEM)
  (pksAlice@(_, _, Nothing), e2eAlice) <- liftIO $ generateRcvE2EParams @a g v PQSupportOff
  -- propose KEM in reply
  (pksBob@(_, _, Just _), AE2ERatchetParams _ e2eBob) <- liftIO $ generateSndE2EParams @a g v (Just $ AUseKEM SRKSProposed ProposeKEM)
  Right paramsBob <- pure $ pqX3dhSnd RDerivationV3 pksBob e2eAlice
  Right paramsAlice <- runExceptT $ pqX3dhRcv RDerivationV3 pksAlice e2eBob
  paramsAlice `compatibleRatchets` paramsBob

testPqX3dhProposeAccept :: forall a. (AlgorithmI a, DhAlgorithm a) => C.SAlgorithm a -> IO ()
testPqX3dhProposeAccept _ = do
  g <- C.newRandom
  let v = currentE2EEncryptVersion
  -- initiate (propose KEM)
  (pksAlice@(_, _, Just _), e2eAlice) <- liftIO $ generateRcvE2EParams @a g v PQSupportOn
  E2ERatchetParams _ _ _ (Just (RKParamsProposed aliceKem)) <- pure e2eAlice
  -- accept KEM
  (pksBob@(_, _, Just _), AE2ERatchetParams _ e2eBob) <- liftIO $ generateSndE2EParams @a g v (Just $ AUseKEM SRKSAccepted $ AcceptKEM aliceKem)
  Right paramsBob <- pure $ pqX3dhSnd RDerivationV3 pksBob e2eAlice
  Right paramsAlice <- runExceptT $ pqX3dhRcv RDerivationV3 pksAlice e2eBob
  paramsAlice `compatibleRatchets` paramsBob

testPqX3dhSubstitutedKem :: forall a. (AlgorithmI a, DhAlgorithm a) => C.SAlgorithm a -> IO ()
testPqX3dhSubstitutedKem _ = do
  g <- C.newRandom
  let v = currentE2EEncryptVersion
  (pksAlice@(_, _, Just _), e2eAlice) <- liftIO $ generateRcvE2EParams @a g v PQSupportOn
  (_, E2ERatchetParams _ _ _ (Just (RKParamsProposed mallorysKem))) <- liftIO $ generateRcvE2EParams @a g v PQSupportOn
  (pksBob@(_, _, Just _), AE2ERatchetParams _ e2eBob) <- liftIO $ generateSndE2EParams @a g v (Just $ AUseKEM SRKSAccepted $ AcceptKEM mallorysKem)
  Right (paramsBob, _) <- pure $ pqX3dhSnd RDerivationV3 pksBob e2eAlice
  Right (paramsAlice, _) <- runExceptT $ pqX3dhRcv RDerivationV3 pksAlice e2eBob
  assocData paramsAlice `shouldBe` assocData paramsBob
  rcVerifyCodePQ paramsAlice `shouldNotBe` rcVerifyCodePQ paramsBob

testPqX3dhProposeReject :: forall a. (AlgorithmI a, DhAlgorithm a) => C.SAlgorithm a -> IO ()
testPqX3dhProposeReject _ = do
  g <- C.newRandom
  let v = currentE2EEncryptVersion
  -- initiate (propose KEM)
  (pksAlice@(_, _, Just _), e2eAlice) <- liftIO $ generateRcvE2EParams @a g v PQSupportOn
  E2ERatchetParams _ _ _ (Just (RKParamsProposed _)) <- pure e2eAlice
  -- reject KEM
  (pksBob@(_, _, Nothing), AE2ERatchetParams _ e2eBob) <- liftIO $ generateSndE2EParams @a g v Nothing
  Right paramsBob <- pure $ pqX3dhSnd RDerivationV3 pksBob e2eAlice
  Right paramsAlice <- runExceptT $ pqX3dhRcv RDerivationV3 pksAlice e2eBob
  paramsAlice `compatibleRatchets` paramsBob

testPqX3dhAcceptWithoutProposalError :: forall a. (AlgorithmI a, DhAlgorithm a) => C.SAlgorithm a -> IO ()
testPqX3dhAcceptWithoutProposalError _ = do
  g <- C.newRandom
  let v = currentE2EEncryptVersion
  -- initiate (no KEM)
  (pksAlice@(_, _, Nothing), e2eAlice) <- liftIO $ generateRcvE2EParams @a g v PQSupportOff
  E2ERatchetParams _ _ _ Nothing <- pure e2eAlice
  -- incorrectly accept KEM
  -- we don't have key in proposal, so we just generate it
  (k, _) <- sntrup761Keypair g
  (pksBob@(_, _, Just _), AE2ERatchetParams _ e2eBob) <- liftIO $ generateSndE2EParams @a g v (Just $ AUseKEM SRKSAccepted $ AcceptKEM k)
  pqX3dhSnd RDerivationV3 pksBob e2eAlice `shouldBe` Left C.CERatchetKEMState
  runExceptT (pqX3dhRcv RDerivationV3 pksAlice e2eBob) `shouldReturn` Left C.CERatchetKEMState

testPqX3dhProposeAgain :: forall a. (AlgorithmI a, DhAlgorithm a) => C.SAlgorithm a -> IO ()
testPqX3dhProposeAgain _ = do
  g <- C.newRandom
  let v = currentE2EEncryptVersion
  -- initiate (propose KEM)
  (pksAlice@(_, _, Just _), e2eAlice) <- liftIO $ generateRcvE2EParams @a g v PQSupportOn
  E2ERatchetParams _ _ _ (Just (RKParamsProposed _)) <- pure e2eAlice
  -- propose KEM again in reply - this is not an error
  (pksBob@(_, _, Just _), AE2ERatchetParams _ e2eBob) <- liftIO $ generateSndE2EParams @a g v (Just $ AUseKEM SRKSProposed ProposeKEM)
  Right paramsBob <- pure $ pqX3dhSnd RDerivationV3 pksBob e2eAlice
  Right paramsAlice <- runExceptT $ pqX3dhRcv RDerivationV3 pksAlice e2eBob
  paramsAlice `compatibleRatchets` paramsBob

compatibleRatchets :: (RatchetInitParams, x) -> (RatchetInitParams, x) -> Expectation
compatibleRatchets
  (RatchetInitParams {assocData, rcVerifyCodePQ, ratchetKey, sndHK, rcvNextHK, kemAccepted}, _)
  (RatchetInitParams {assocData = ad, rcVerifyCodePQ = vcPQ, ratchetKey = rk, sndHK = shk, rcvNextHK = rnhk, kemAccepted = ka}, _) = do
    assocData == ad && rcVerifyCodePQ == vcPQ && ratchetKey == rk && sndHK == shk && rcvNextHK == rnhk `shouldBe` True
    case (kemAccepted, ka) of
      (Just RatchetKEMAccepted {rcPQRr, rcPQRss, rcPQRct}, Just RatchetKEMAccepted {rcPQRr = pqk, rcPQRss = pqss, rcPQRct = pqct}) ->
        pqk /= rcPQRr && pqss == rcPQRss && pqct == rcPQRct `shouldBe` True
      (Nothing, Nothing) -> pure ()
      _ -> expectationFailure "RatchetInitParams params are not compatible"

encryptDecrypt :: (AlgorithmI a, DhAlgorithm a) => Maybe PQEncryption -> (Ratchet a -> ()) -> (Ratchet a -> ()) -> EncryptDecryptSpec a
encryptDecrypt pqEnc validSnd validRcv (alice, msg) bob = do
  Right msg' <- withTVar (encrypt_ currentE2EEncryptVersion pqEnc) validSnd alice msg
  Decrypted msg'' <- decrypt' validRcv bob msg'
  msg'' `shouldBe` msg

-- enable KEM (currently disabled)
(\#>!) :: (AlgorithmI a, DhAlgorithm a) => EncryptDecryptSpec a
(s, msg) \#>! r = encryptDecrypt (Just PQEncOn) noSndKEM noRcvKEM (s, msg) r

-- enable KEM (currently enabled)
(!#>!) :: (AlgorithmI a, DhAlgorithm a) => EncryptDecryptSpec a
(s, msg) !#>! r = encryptDecrypt (Just PQEncOn) hasSndKEM hasRcvKEM (s, msg) r

-- KEM enabled (no user preference)
(!#>) :: (AlgorithmI a, DhAlgorithm a) => EncryptDecryptSpec a
(s, msg) !#> r = encryptDecrypt Nothing hasSndKEM hasRcvKEM (s, msg) r

-- disable KEM (currently enabled)
(!#>\) :: (AlgorithmI a, DhAlgorithm a) => EncryptDecryptSpec a
(s, msg) !#>\ r = encryptDecrypt (Just PQEncOff) hasSndKEM hasRcvKEM (s, msg) r

-- disable KEM (currently disabled)
(\#>\) :: (AlgorithmI a, DhAlgorithm a) => EncryptDecryptSpec a
(s, msg) \#>\ r = encryptDecrypt (Just PQEncOff) noSndKEM noSndKEM (s, msg) r

-- KEM disabled (no user preference)
(\#>) :: (AlgorithmI a, DhAlgorithm a) => EncryptDecryptSpec a
(s, msg) \#> r = encryptDecrypt Nothing noSndKEM noSndKEM (s, msg) r

withRatchets_ :: IO (Ratchet a, Ratchet a, Encrypt a, Decrypt a, EncryptDecryptSpec a) -> TestRatchets a -> Expectation
withRatchets_ initRatchets_ test = do
  ga <- C.newRandom
  gb <- C.newRandom
  (a, b, encrypt, decrypt, (#>)) <- initRatchets_
  alice <- newTVarIO (ga, a, M.empty)
  bob <- newTVarIO (gb, b, M.empty)
  test alice bob encrypt decrypt (#>) `shouldReturn` ()

initRatchets :: (AlgorithmI a, DhAlgorithm a) => RatchetDerivation -> IO (Ratchet a, Ratchet a, Encrypt a, Decrypt a, EncryptDecryptSpec a)
initRatchets d = do
  g <- C.newRandom
  let v = currentE2EEncryptVersion
  (pksBob@(_, _, Nothing), AE2ERatchetParams _ e2eBob) <- liftIO $ generateSndE2EParams g v Nothing
  (pksAlice@(_, pkAlice2, Nothing), e2eAlice) <- liftIO $ generateRcvE2EParams g v PQSupportOff
  Right paramsBob <- pure $ pqX3dhSnd d pksBob e2eAlice
  Right paramsAlice <- runExceptT $ pqX3dhRcv d pksAlice e2eBob
  (_, pkBob3) <- atomically $ C.generateKeyPair g
  let vs = testRatchetVersions
  Right bob <- pure $ initSndRatchet vs (C.publicKey pkAlice2) pkBob3 paramsBob
  let alice = initRcvRatchet vs pkAlice2 paramsAlice PQSupportOff
  pure (alice, bob, encrypt' noSndKEM, decrypt' noRcvKEM, (\#>))

initRatchetsKEMProposed :: forall a. (AlgorithmI a, DhAlgorithm a) => RatchetDerivation -> IO (Ratchet a, Ratchet a, Encrypt a, Decrypt a, EncryptDecryptSpec a)
initRatchetsKEMProposed d = do
  g <- C.newRandom
  let v = currentE2EEncryptVersion
  -- initiate (no KEM)
  (pksAlice@(_, pkAlice2, Nothing), e2eAlice) <- liftIO $ generateRcvE2EParams g v PQSupportOff
  -- propose KEM in reply
  let useKem = AUseKEM SRKSProposed ProposeKEM
  (pksBob@(_, _, Just _), AE2ERatchetParams _ e2eBob) <- liftIO $ generateSndE2EParams g v (Just useKem)
  Right paramsBob <- pure $ pqX3dhSnd d pksBob e2eAlice
  Right paramsAlice <- runExceptT $ pqX3dhRcv d pksAlice e2eBob
  (_, pkBob3) <- atomically $ C.generateKeyPair g
  let vs = testRatchetVersions
  Right bob <- pure $ initSndRatchet vs (C.publicKey pkAlice2) pkBob3 paramsBob
  let alice = initRcvRatchet vs pkAlice2 paramsAlice PQSupportOn
  pure (alice, bob, encrypt' hasSndKEM, decrypt' hasRcvKEM, (!#>))

initRatchetsKEMAccepted :: forall a. (AlgorithmI a, DhAlgorithm a) => RatchetDerivation -> IO (Ratchet a, Ratchet a, Encrypt a, Decrypt a, EncryptDecryptSpec a)
initRatchetsKEMAccepted d = do
  g <- C.newRandom
  let v = currentE2EEncryptVersion
  -- initiate (propose)
  (pksAlice@(_, pkAlice2, Just _), e2eAlice) <- liftIO $ generateRcvE2EParams g v PQSupportOn
  E2ERatchetParams _ _ _ (Just (RKParamsProposed aliceKem)) <- pure e2eAlice
  -- accept
  let useKem = AUseKEM SRKSAccepted (AcceptKEM aliceKem)
  (pksBob@(_, _, Just _), AE2ERatchetParams _ e2eBob) <- liftIO $ generateSndE2EParams g v (Just useKem)
  Right paramsBob <- pure $ pqX3dhSnd d pksBob e2eAlice
  Right paramsAlice <- runExceptT $ pqX3dhRcv d pksAlice e2eBob
  (_, pkBob3) <- atomically $ C.generateKeyPair g
  let vs = testRatchetVersions
  Right bob <- pure $ initSndRatchet vs (C.publicKey pkAlice2) pkBob3 paramsBob
  let alice = initRcvRatchet vs pkAlice2 paramsAlice PQSupportOn
  pure (alice, bob, encrypt' hasSndKEM, decrypt' hasRcvKEM, (!#>))

initRatchetsKEMProposedAgain :: forall a. (AlgorithmI a, DhAlgorithm a) => RatchetDerivation -> IO (Ratchet a, Ratchet a, Encrypt a, Decrypt a, EncryptDecryptSpec a)
initRatchetsKEMProposedAgain d = do
  g <- C.newRandom
  let v = currentE2EEncryptVersion
  -- initiate (propose KEM)
  (pksAlice@(_, pkAlice2, Just _), e2eAlice) <- liftIO $ generateRcvE2EParams g v PQSupportOn
  -- propose KEM again in reply
  let useKem = AUseKEM SRKSProposed ProposeKEM
  (pksBob@(_, _, Just _), AE2ERatchetParams _ e2eBob) <- liftIO $ generateSndE2EParams g v (Just useKem)
  Right paramsBob <- pure $ pqX3dhSnd d pksBob e2eAlice
  Right paramsAlice <- runExceptT $ pqX3dhRcv d pksAlice e2eBob
  (_, pkBob3) <- atomically $ C.generateKeyPair g
  let vs = testRatchetVersions
  Right bob <- pure $ initSndRatchet vs (C.publicKey pkAlice2) pkBob3 paramsBob
  let alice = initRcvRatchet vs pkAlice2 paramsAlice PQSupportOn
  pure (alice, bob, encrypt' hasSndKEM, decrypt' hasRcvKEM, (!#>))

initRatchetsV2 :: (AlgorithmI a, DhAlgorithm a) => Encrypt a -> Decrypt a -> IO (Ratchet a, Ratchet a, Encrypt a, Decrypt a, EncryptDecryptSpec a)
initRatchetsV2 encrypt decrypt = do
  (alice, bob, _, _, _) <- initRatchets RDerivationV3
  let vs = RatchetVersions (VersionE2E 2) (VersionE2E 2)
      (s, msg) #> r = do
        Right msg' <- encrypt s msg
        decrypt r msg' `shouldReturn` Right (Right msg)
  pure (alice {rcVersion = vs}, bob {rcVersion = vs}, encrypt, decrypt, (#>))

initRatchetsRaisedToV4 :: (AlgorithmI a, DhAlgorithm a) => IO (Ratchet a, Ratchet a, Encrypt a, Decrypt a, EncryptDecryptSpec a)
initRatchetsRaisedToV4 = do
  (alice, bob, _, decrypt, _) <- initRatchets RDerivationV3
  let vs = RatchetVersions (VersionE2E 3) (VersionE2E 4)
      encrypt = withTVar (encrypt_ (VersionE2E 4) Nothing) noSndKEM
      (s, msg) #> r = do
        Right msg' <- encrypt s msg
        decrypt r msg' `shouldReturn` Right (Right msg)
  pure (alice {rcVersion = vs}, bob {rcVersion = vs}, encrypt, decrypt, (#>))

derivationV4 :: RatchetDerivation
derivationV4 = RDerivationV4 $ TranscriptHash $ C.sha3_256 "transcript"

transcriptCodeV4 :: ByteString
transcriptCodeV4 = "d6bde08d8d07c3df0902147d73a31a486567e3a5d597c644bcdb1d8e2a5142fe"

testRatchetVersions :: RatchetVersions
testRatchetVersions =
  let v = maxVersion supportedE2EEncryptVRange
   in RatchetVersions v v

encrypt_ :: AlgorithmI a => VersionE2E -> Maybe PQEncryption -> (TVar ChaChaDRG, Ratchet a, SkippedMsgKeys) -> ByteString -> IO (Either CryptoError (ByteString, Ratchet a, SkippedMsgDiff))
encrypt_ v pqEnc_ (_, rc, _) msg =
  -- print msg >>
  runExceptT encrypt
    >>= either (pure . Left) checkLength
  where
    encrypt = do
      (mek, rc') <- rcEncryptHeader rc pqEnc_ v
      msg' <- rcEncryptMsg mek paddedMsgLen msg
      pure (msg', rc')
    checkLength (msg', rc') = do
      B.length msg' `shouldBe` fullMsgLen rc'
      pure $ Right (msg', rc', SMDNoChange)

decrypt_ :: (AlgorithmI a, DhAlgorithm a) => (TVar ChaChaDRG, Ratchet a, SkippedMsgKeys) -> ByteString -> IO (Either CryptoError (Either CryptoError ByteString, Ratchet a, SkippedMsgDiff))
decrypt_ (g, rc, smks) msg = runExceptT $ rcDecrypt g rc smks msg

encrypt' :: AlgorithmI a => (Ratchet a -> ()) -> Encrypt a
encrypt' = withTVar $ encrypt_ currentE2EEncryptVersion Nothing

decrypt' :: (AlgorithmI a, DhAlgorithm a) => (Ratchet a -> ()) -> Decrypt a
decrypt' = withTVar decrypt_

encryptV70 :: forall a. AlgorithmI a => (TVar ChaChaDRG, Ratchet a, SkippedMsgKeys) -> ByteString -> IO (Either CryptoError (ByteString, Ratchet a, SkippedMsgDiff))
encryptV70 (_, rc@Ratchet {rcVersion = RatchetVersions {current}, rcDHRs, rcPN, rcNs, rcSnd}, _) msg = runExceptT $ do
  (mek@MsgEncryptKey {msgRcAD, msgEncHeader}, rc'@Ratchet {rcVersion = RatchetVersions {maxSupported}}) <- rcEncryptHeader rc Nothing currentE2EEncryptVersion
  msg' <-
    if current >= VersionE2E 3
      then rcEncryptMsg mek paddedMsgLen msg
      else do
        Just SndRatchet {rcHKs} <- pure rcSnd
        Right (_ :: VersionE2E, iv, _ :: C.AuthTag, Large _) <- pure $ smpDecode msgEncHeader
        (tag, hdr) <- C.encryptAEAD rcHKs iv 88 msgRcAD $ smpEncode (maxSupported, C.publicKey rcDHRs, rcPN, rcNs)
        let emHeader = smpEncode (current, iv, tag) <> smpEncode hdr
        Right (Large _, emAuthTag :: C.AuthTag, Tail emBody) <- smpDecode <$> rcEncryptMsg (mek {msgEncHeader = emHeader} :: MsgEncryptKey a) paddedMsgLen msg
        pure $ smpEncode (emHeader, emAuthTag, Tail emBody)
  pure (msg', rc', SMDNoChange)

decryptV70 :: forall a. (AlgorithmI a, DhAlgorithm a) => (TVar ChaChaDRG, Ratchet a, SkippedMsgKeys) -> ByteString -> IO (Either CryptoError (Either CryptoError ByteString, Ratchet a, SkippedMsgDiff))
decryptV70 st@(_, Ratchet {rcAD = Str ad, rcRcv, rcNHKr}, smks) msg = do
  Right (Large emHeader, _ :: C.AuthTag, Tail _) <- pure $ smpDecode msg
  Right (v, iv, tag, Large body) <- pure $ smpDecode emHeader
  let hks = maybe [] (\RcvRatchet {rcHKr} -> [rcHKr]) rcRcv <> [rcNHKr] <> M.keys smks
  forM_ hks $ \hk -> do
    hdr_ <- runExceptT $ C.decryptAEAD hk iv ad body tag
    forM_ hdr_ $ \hdr -> msgHeaderV70 @a v hdr `shouldBe` ((\(h, Tail _) -> h) <$> smpDecode hdr)
  decrypt_ st msg

msgHeaderV70 :: AlgorithmI a => VersionE2E -> ByteString -> Either String (MsgHeader a)
msgHeaderV70 v hdr
  | v >= VersionE2E 3 = (\(h, Tail _) -> h) <$> smpDecode hdr
  | otherwise = (\(msgMaxVersion, msgDHRs, msgPN, msgNs, Tail _) -> MsgHeader {msgMaxVersion, msgDHRs, msgKEM = Nothing, msgPN, msgNs}) <$> smpDecode hdr

encryptV710 :: forall a. AlgorithmI a => (TVar ChaChaDRG, Ratchet a, SkippedMsgKeys) -> ByteString -> IO (Either CryptoError (ByteString, Ratchet a, SkippedMsgDiff))
encryptV710 (_, rc@Ratchet {rcVersion = RatchetVersions {current}}, _) msg = runExceptT $ do
  (mek@MsgEncryptKey {msgEncHeader}, rc') <- rcEncryptHeader rc Nothing currentE2EEncryptVersion
  msg' <- rcEncryptMsg (mek {msgEncHeader = smpEncode current <> B.drop 2 msgEncHeader} :: MsgEncryptKey a) paddedMsgLen msg
  pure (msg', rc', SMDNoChange)

noSndKEM :: Ratchet a -> ()
noSndKEM Ratchet {rcSndKEM = PQEncOn} = error "snd ratchet has KEM"
noSndKEM _ = ()

noRcvKEM :: Ratchet a -> ()
noRcvKEM Ratchet {rcRcvKEM = PQEncOn} = error "rcv ratchet has KEM"
noRcvKEM _ = ()

hasSndKEM :: Ratchet a -> ()
hasSndKEM Ratchet {rcSndKEM = PQEncOn} = ()
hasSndKEM _ = error "snd ratchet has no KEM"

hasRcvKEM :: Ratchet a -> ()
hasRcvKEM Ratchet {rcRcvKEM = PQEncOn} = ()
hasRcvKEM _ = error "rcv ratchet has no KEM"

withTVar ::
  AlgorithmI a =>
  ((TVar ChaChaDRG, Ratchet a, SkippedMsgKeys) -> ByteString -> IO (Either e (r, Ratchet a, SkippedMsgDiff))) ->
  (Ratchet a -> ()) ->
  TVar (TVar ChaChaDRG, Ratchet a, SkippedMsgKeys) ->
  ByteString ->
  IO (Either e r)
withTVar op valid rcVar msg = do
  (g, rc, smks) <- readTVarIO rcVar
  applyDiff smks <$$> (testEncodeDecode rc >> op (g, rc, smks) msg)
    >>= \case
      Right (res, rc', smks') -> valid rc' `seq` atomically (writeTVar rcVar (g, rc', smks')) >> pure (Right res)
      Left e -> pure $ Left e
  where
    applyDiff smks (res, rc', smDiff) = (res, rc', applySMDiff smks smDiff)
