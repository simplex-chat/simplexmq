{-# LANGUAGE GADTs #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}
{-# OPTIONS_GHC -Wno-orphans #-}

module CoreTests.CryptoTests (cryptoTests) where

import Control.Concurrent (forkIO, newEmptyMVar, putMVar, takeMVar)
import Control.Concurrent.Async (mapConcurrently)
import Control.Concurrent.STM
import Control.Exception (evaluate)
import Control.Monad (forM, forM_, zipWithM)
import Control.Monad.Except
import Crypto.Cipher.AES (AES256)
import qualified Crypto.Cipher.Types as AES
import qualified Crypto.Cipher.XSalsa as XSalsa
import Crypto.Error (throwCryptoError)
import qualified Crypto.Number.Serialize as BE
import Crypto.Number.Serialize.LE (i2ospOf_)
import qualified Crypto.PubKey.Curve25519 as X25519
import qualified Crypto.PubKey.RSA as RSA
import Crypto.Random (ChaChaDRG, drgNewSeed, seedFromInteger)
import qualified Data.Aeson as J
import Data.Bifunctor (first, second)
import Data.Bits (xor)
import qualified Data.ByteArray as BA
import qualified Data.ByteArray.Encoding as BAE
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy.Char8 as LB
import Data.Char (toUpper)
import Data.Either (isLeft, isRight)
import Data.Int (Int64)
import Data.List (mapAccumL, unfoldr)
import Data.List.NonEmpty (NonEmpty (..))
import qualified Data.List.NonEmpty as NE
import qualified Data.Map.Strict as M
import qualified Data.Text as T
import Data.Text.Encoding (encodeUtf8)
import Data.Time.Calendar (fromGregorian)
import Data.Time.Clock (UTCTime (..))
import qualified Data.Text.Lazy as LT
import qualified Data.Text.Lazy.Encoding as LE
import Data.Tuple (swap)
import Data.Type.Equality
import Data.Word (Word8)
import qualified Data.X509 as X
import qualified Data.X509.CertificateStore as XS
import qualified Data.X509.File as XF
import qualified Data.X509.Validation as XV
import Foreign (allocaBytes)
import Foreign.C.Types (CInt)
import qualified SMPClient
import qualified Simplex.Messaging.Crypto as C
import qualified Simplex.Messaging.Crypto.Lazy as LC
import Simplex.Messaging.Crypto.BBS
import Simplex.Messaging.Crypto.Entitlement
import Simplex.Messaging.Crypto.SNTRUP761.Bindings
import Simplex.Messaging.Crypto.SNTRUP761.Bindings.Defines
import Simplex.Messaging.Crypto.SNTRUP761.Bindings.FFI (c_sntrup761_enc, c_sntrup761_keypair)
import Simplex.Messaging.Encoding (Encoding, Large (..), buildBytes, smpDecode, smpEncode)
import qualified Simplex.Messaging.Encoding.Builder as BB
import Simplex.Messaging.Encoding.String (strDecode, strEncode)
import Simplex.Messaging.Transport.Client
import Simplex.Messaging.Transport.Credentials (genCredentials)
import System.Environment (lookupEnv)
import System.Timeout (timeout)
import Test.Hspec hiding (fit, it)
import Test.Hspec.QuickCheck (modifyMaxSuccess)
import Test.QuickCheck hiding (Large)
import Util

cryptoTests :: Spec
cryptoTests = do
  modifyMaxSuccess (const 10000) . describe "padding / unpadding" $ do
    it "should pad / unpad string" . property $ \(s, paddedLen) ->
      let b = encodeUtf8 $ T.pack s
          len = B.length b
          padded = C.pad (BB.bytes b) paddedLen
       in if len < 2 ^ (16 :: Int) - 3 && len <= paddedLen - 2
            then (padded >>= C.unPad) == Right b
            else padded == Left C.CryptoLargeMsgError
    it "pad should fail on large string" $ do
      C.pad "abc" 5 `shouldBe` Right "\000\003abc"
      C.pad "abc" 4 `shouldBe` Left C.CryptoLargeMsgError
      let s = B.replicate 65533 'a'
      (C.pad (BB.bytes s) 65535 >>= C.unPad) `shouldBe` Right s
      C.pad (BB.bytes $ B.replicate 65534 'a') 65536 `shouldBe` Left C.CryptoLargeMsgError
      C.pad (BB.bytes $ B.replicate 65535 'a') 65537 `shouldBe` Left C.CryptoLargeMsgError
    it "unpad should fail on invalid string" $ do
      C.unPad "\000\000" `shouldBe` Right ""
      C.unPad "\000" `shouldBe` Left C.CryptoInvalidMsgError
      C.unPad "" `shouldBe` Left C.CryptoInvalidMsgError
    it "unpad should fail on shorter string" $ do
      C.unPad "\000\003abc" `shouldBe` Right "abc"
      C.unPad "\000\003ab" `shouldBe` Left C.CryptoInvalidMsgError
  modifyMaxSuccess (const 10000) . describe "lazy padding / unpadding" $ do
    it "should pad / unpad lazy bytestrings" . property $ \(s, paddedLen) ->
      let b = LE.encodeUtf8 $ LT.pack s
          len = LB.length b
          padded = LC.pad b len paddedLen
       in if len <= paddedLen - 8
            then (padded >>= LC.unPad) == Right b
            else padded == Left C.CryptoLargeMsgError
    it "pad should support large string" $ do
      LC.pad "abc" 3 11 `shouldBe` Right "\000\000\000\000\000\000\000\003abc"
      LC.pad "abc" 3 10 `shouldBe` Left C.CryptoLargeMsgError
      let s = LB.replicate 100000 'a'
      (LC.pad s 100000 100100 >>= LC.unPad) `shouldBe` Right s
      (LC.pad s 100000 100008 >>= LC.unPad) `shouldBe` Right s
      (LC.pad s 100000 100007 >>= LC.unPad) `shouldBe` Left C.CryptoLargeMsgError
    it "pad should truncate string if a shorter length is passed and unpad incorrectly when longer length is passed" $ do
      let s = LB.replicate 10000 'a'
      (LC.pad s 9000 10100 >>= LC.unPad) `shouldBe` Right (LB.take 9000 s)
      (LC.pad s 11000 11100 >>= LC.unPad) `shouldBe` Right (s <> LB.replicate 92 '#') -- 92 = pad size, it is not truncated in this case
    it "unpad should fail on invalid string" $ do
      LC.unPad "\000\000\000\000\000\000\000\000" `shouldBe` Right ""
      LC.unPad "\000\000" `shouldBe` Left C.CryptoInvalidMsgError
      LC.unPad "" `shouldBe` Left C.CryptoInvalidMsgError
    it "unpad won't fail on shorter string" $ do
      LC.unPad "\000\000\000\000\000\000\000\003abc" `shouldBe` Right "abc"
      LC.unPad "\000\000\000\000\000\000\000\003ab" `shouldBe` Right "ab"
    it "should pad / unpad file" testPadUnpadFile
  describe "Ed signatures" $ do
    describe "Ed25519" $ testSignature C.SEd25519
    describe "Ed448" $ testSignature C.SEd448
  describe "DH X25519 + cryptobox" $ do
    testDHCryptoBox
    it "should not decrypt with zero DH secret" testDHCryptoBoxZeroSecret
  describe "secretbox" testSecretBox
  it "XSalsa20 output should have the headroom for the tag" testXSalsa20Headroom
  it "should encrypt / decrypt empty string without padding" testSecretBoxEmpty
  describe "lazy secretbox" $ do
    testLazySecretBox
    testLazySecretBoxFile
    testLazySecretBoxTailTag
    testLazySecretBoxFileTailTag
  describe "AES GCM" $ do
    testAESGCM
  describe "X509 key encoding" $ do
    describe "Ed25519" $ testEncoding C.SEd25519
    describe "Ed448" $ testEncoding C.SEd448
    describe "X25519" $ testEncoding C.SX25519
    describe "X448" $ testEncoding C.SX448
  describe "X509 chains" $ do
    it "should validate certificates" testValidateX509
    it "should validate a session certificate signed by the online certificate" testValidateSessionCertificate
  describe "sntrup761" $ do
    it "should enc/dec key" testSNTRUP761
    it "should reject malformed KEM encodings" testSNTRUP761RejectsMalformedEncodings
    it "should fail key generation with degenerate RNG" testSNTRUP761KeypairDegenerateRNG
    it "should match known answer tests" testSNTRUP761KnownAnswers
    it "should match the fixtures of key generation, encapsulation and decapsulation" testSNTRUP761Fixtures
    it "should decapsulate the ciphertexts of the fixtures with their secret keys" testSNTRUP761FixtureSecretKeys
    modifyMaxSuccess (const 20) $ it "should derive implicit rejection key from modified ciphertext" testSNTRUP761ModifiedCiphertext
    it "should derive implicit rejection key from invalid ciphertext and from other secret key" testSNTRUP761RejectedCiphertexts
    modifyMaxSuccess (const 20) $ it "should derive implicit rejection key for arbitrary secret keys and ciphertexts" testSNTRUP761ArbitrarySecretKeys
    it "should generate equal keys and ciphertexts in concurrent threads" testSNTRUP761ConcurrentThreads
  describe "BBS+" $ do
    it "should sign and verify" testBBSSignVerify
    it "should derive public key from secret key" testBBSPublicKeyDerivation
    it "should generate and verify proof" testBBSProofRoundtrip
    it "should reject tampered proof" testBBSTamperedProof
    it "should reject wrong disclosed message" testBBSWrongMessage
    it "should reject wrong public key" testBBSWrongKey
    it "should reject invalid proof parameters" testBBSInvalidProofParams
    it "should produce unlinkable proofs" testBBSUnlinkable
    it "should produce proof of expected size" testBBSProofSize
    it "should roundtrip JSON and reject wrong-length input" testBBSJSON
  describe "Entitlement" $ do
    it "should sign, prove and verify, bound to the presentation header" testEntitlementRoundtrip
    it "should decode all issuer keys" testEntitlementIssuerKeys

instance Eq C.APublicKey where
  C.APublicKey a k == C.APublicKey a' k' = case testEquality a a' of
    Just Refl -> k == k'
    Nothing -> False

instance Eq C.APrivateKey where
  C.APrivateKey a k == C.APrivateKey a' k' = case testEquality a a' of
    Just Refl -> k == k'
    Nothing -> False

testPadUnpadFile :: HasTestEnv => IO ()
testPadUnpadFile = do
  let f = testPath "testpad"
      paddedLen = 1024 * 1024
      len = 1000000
      s = LB.replicate len 'a'
  Right s' <- pure $ LC.pad s len paddedLen
  LB.writeFile (f <> ".padded") s'
  Right s'' <- LC.unPad <$> LB.readFile (f <> ".padded")
  s'' `shouldBe` s

testSignature :: (C.AlgorithmI a, C.SignatureAlgorithm a) => C.SAlgorithm a -> Spec
testSignature alg = it "should sign / verify string" . ioProperty $ do
  g <- C.newRandom
  (k, pk) <- atomically $ C.generateSignatureKeyPair alg g
  pure $ \s -> let b = encodeUtf8 $ T.pack s in C.verify k (C.sign pk b) b

testDHCryptoBox :: Spec
testDHCryptoBox = it "should encrypt / decrypt string with asymmetric DH keys" . ioProperty $ do
  g <- C.newRandom
  (sk, spk) <- atomically $ C.generateKeyPair g
  (rk, rpk) <- atomically $ C.generateKeyPair g
  nonce <- atomically $ C.randomCbNonce g
  pure $ \(s, pad) ->
    let b = encodeUtf8 $ T.pack s
        paddedLen = B.length b + abs pad + 2
        cipher = C.cbEncrypt (C.dh' rk spk) nonce (BB.bytes b) paddedLen
        plain = C.cbDecrypt (C.dh' sk rpk) nonce =<< cipher
     in isRight cipher && cipher /= plain && Right b == plain

testDHCryptoBoxZeroSecret :: IO ()
testDHCryptoBoxZeroSecret = do
  g <- C.newRandom
  (_, pk) <- atomically $ C.generateKeyPair g
  nonce <- atomically $ C.randomCbNonce g
  mapM_ (decryptWithKey pk nonce) [u + b | u <- us, b <- [0, 2 ^ (255 :: Int)]]
  where
    p = 2 ^ (255 :: Int) - 19
    us = [0, 1, 325606250916557431795983626356110631294008115727848805560023387167927233504, 39382357235489614581723060781553021112529911719440698176882885853963445705823, p - 1, p, p + 1]
    decryptWithKey pk nonce u = do
      let k = C.PublicKeyX25519 . throwCryptoError . X25519.publicKey $ (i2ospOf_ 32 u :: B.ByteString)
          secret = C.dh' k pk
      Right cipher <- pure $ C.cbEncrypt secret nonce "hello" 64
      C.cbDecrypt secret nonce cipher `shouldBe` Left C.CBDecryptError

testSecretBox :: Spec
testSecretBox = it "should encrypt / decrypt string with a random symmetric key" . ioProperty $ do
  g <- C.newRandom
  k <- atomically $ C.randomSbKey g
  nonce <- atomically $ C.randomCbNonce g
  pure $ \(s, pad) ->
    let b = encodeUtf8 $ T.pack s
        pad' = min (abs pad) 100000
        paddedLen = B.length b + pad' + 2
        cipher = C.sbEncrypt k nonce (BB.bytes b) paddedLen
        plain = C.sbDecrypt k nonce =<< cipher
     in isRight cipher && cipher /= plain && Right b == plain

testXSalsa20Headroom :: IO ()
testXSalsa20Headroom = do
  let st = XSalsa.initialize 20 (B.replicate 32 'k') (B.replicate 24 'n')
      (C.Headroom h s, _) = XSalsa.combine st $ C.Headroom 0 "message"
  (h, B.length s) `shouldBe` (16, 23)

testSecretBoxEmpty :: IO ()
testSecretBoxEmpty = do
  g <- C.newRandom
  k1 <- atomically $ C.randomSbKey g
  k2 <- atomically $ C.randomSbKey g
  nonce <- atomically $ C.randomCbNonce g
  let c1 = C.sbEncryptNoPad k1 nonce ""
      c2 = C.sbEncryptNoPad k2 nonce ""
  (B.length c1, B.length c2) `shouldBe` (16, 16)
  c1 `shouldNotBe` c2
  C.sbDecryptNoPad k1 nonce c1 `shouldBe` Right ""
  C.sbDecryptNoPad k2 nonce c2 `shouldBe` Right ""

testLazySecretBox :: Spec
testLazySecretBox = it "should lazily encrypt / decrypt string with a random symmetric key" . ioProperty $ do
  g <- C.newRandom
  k <- atomically $ C.randomSbKey g
  nonce <- atomically $ C.randomCbNonce g
  pure $ \(s, pad) ->
    let b = LE.encodeUtf8 $ LT.pack s
        len = LB.length b
        pad' = min (abs pad) 100000
        paddedLen = len + pad' + 8
        cipher = LC.sbEncrypt k nonce b len paddedLen
        plain = LC.sbDecrypt k nonce =<< cipher
     in isRight cipher && cipher /= plain && Right b == plain

testLazySecretBoxFile :: Spec
testLazySecretBoxFile = it "should lazily encrypt / decrypt file with a random symmetric key" $ do
  g <- C.newRandom
  k <- atomically $ C.randomSbKey g
  nonce <- atomically $ C.randomCbNonce g
  let f = testPath "testsecretbox"
      paddedLen = 4 * 1024 * 1024
      len = 4 * 1000 * 1000 :: Int64
      s = LC.fastReplicate len 'a'
  Right s' <- pure $ LC.sbEncrypt k nonce s len paddedLen
  LB.writeFile (f <> ".encrypted") s'
  Right s'' <- LC.sbDecrypt k nonce <$> LB.readFile (f <> ".encrypted")
  s'' `shouldBe` s

testLazySecretBoxTailTag :: Spec
testLazySecretBoxTailTag = it "should lazily encrypt / decrypt string with a random symmetric key (tail tag)" . ioProperty $ do
  g <- C.newRandom
  k <- atomically $ C.randomSbKey g
  nonce <- atomically $ C.randomCbNonce g
  pure $ \(s, pad) ->
    let b = LE.encodeUtf8 $ LT.pack s
        len = LB.length b
        pad' = min (abs pad) 100000
        paddedLen = len + pad' + 8
        cipher = LC.sbEncryptTailTag k nonce b len paddedLen
        plain = LC.sbDecryptTailTag k nonce paddedLen =<< cipher
     in isRight cipher && cipher /= (snd <$> plain) && Right (True, b) == plain

testLazySecretBoxFileTailTag :: Spec
testLazySecretBoxFileTailTag = it "should lazily encrypt / decrypt file with a random symmetric key (tail tag)" $ do
  g <- C.newRandom
  k <- atomically $ C.randomSbKey g
  nonce <- atomically $ C.randomCbNonce g
  let f = testPath "testsecretbox"
      paddedLen = 4 * 1024 * 1024
      len = 4 * 1000 * 1000 :: Int64
      s = LC.fastReplicate len 'a'
  Right s' <- pure $ LC.sbEncryptTailTag k nonce s len paddedLen
  LB.writeFile (f <> ".encrypted") s'
  Right (auth, s'') <- LC.sbDecryptTailTag k nonce paddedLen <$> LB.readFile (f <> ".encrypted")
  s'' `shouldBe` s
  auth `shouldBe` True

testAESGCM :: Spec
testAESGCM = it "should encrypt / decrypt string with a random symmetric key" $ do
  g <- C.newRandom
  k <- atomically $ C.randomAesKey g
  iv <- atomically $ C.randomGCMIV g
  s <- atomically $ C.randomBytes 100 g
  Right (tag, cipher) <- runExceptT $ C.encryptAESNoPad k iv s
  Right plain <- runExceptT $ C.decryptAESNoPad k iv cipher tag
  cipher `shouldNotBe` plain
  s `shouldBe` plain

testEncoding :: C.AlgorithmI a => C.SAlgorithm a -> Spec
testEncoding alg = it "should encode / decode key" . ioProperty $ do
  g <- C.newRandom
  (k, pk) <- atomically $ C.generateAKeyPair alg g
  pure $ \(_ :: Int) ->
    C.decodePubKey (C.encodePubKey k) == Right k
      && C.decodePrivKey (C.encodePrivKey pk) == Right pk

testValidateX509 :: IO ()
testValidateX509 = do
  let checkChain = validateCertificateChain SMPClient.testKeyHash "localhost" "5223" . X.CertificateChain
  checkChain [] `shouldReturn` [XV.EmptyChain]

  ca : _ <- XS.readCertificates "tests/fixtures/ca.crt"

  server : _ <- XS.readCertificates "tests/fixtures/server.crt"
  checkChain [server, ca] `shouldReturn` []

  ca2 : _ <- XS.readCertificates "tests/fixtures/ca2.crt"

  -- signed by another CA
  server2 : _ <- XS.readCertificates "tests/fixtures/server2.crt"
  checkChain [server2, ca2] `shouldReturn` [XV.UnknownCA]

  -- messed up key rotation or other configuration problems
  checkChain [server2, ca] `shouldReturn` [XV.InvalidSignature XV.SignatureInvalid]

  checkChain [server, ca, ca, ca] `shouldReturn` []
  checkChain [server, ca, ca2] `shouldReturn` [XV.InvalidSignature XV.SignatureInvalid]
  checkChain [server, ca, ca, ca2] `shouldReturn` [XV.InvalidSignature XV.SignatureInvalid]
  checkChain [server2, ca, ca2] `shouldReturn` [XV.InvalidSignature XV.SignatureInvalid, XV.InvalidSignature XV.SignatureInvalid]

  -- self-signed, unrelated to CA
  ss : _ <- XS.readCertificates "tests/fixtures/ss.crt"
  checkChain [ss, ca] `shouldReturn` [XV.SelfSigned]

  let rsaKey = X.PubKeyRSA $ RSA.PublicKey 1024 (2 ^ (8192 :: Int) - 1) 65537
      rsaCert = fst $ X.objectToSignedExact (\_ -> ("", X.SignatureALG_IntrinsicHash X.PubKeyALG_Ed448, ())) (X.getCertificate server) {X.certPubKey = rsaKey}
  checkChain [rsaCert, ca] `shouldReturn` [XV.InvalidSignature XV.SignatureUnimplemented]

  g <- C.newRandom
  root <- genCredentials g Nothing (1, 24) "root"
  op <- genCredentials g (Just root) (1, 24) "operator"
  ident <- genCredentials g (Just op) (1, 24) "identity"
  leaf <- genCredentials g (Just ident) (1, 24) "leaf"
  expiredOp <- genCredentials g (Just root) (48, -24) "operator"
  expiredOpIdent <- genCredentials g (Just expiredOp) (1, 24) "identity"
  expiredOpLeaf <- genCredentials g (Just expiredOpIdent) (1, 24) "leaf"
  let checkPinned creds = validateCertificateChain (C.certificateFingerprint $ snd $ creds !! 1) "localhost" "5223" $ X.CertificateChain $ map snd creds
  checkPinned [leaf, ident, op] `shouldReturn` []
  checkPinned [expiredOpLeaf, expiredOpIdent, expiredOp] `shouldReturn` [XV.Expired]
  checkPinned [leaf, ident] `shouldReturn` [XV.UnknownCA]
  otherCA <- genCredentials g Nothing (1, 24) "other"
  otherLeaf <- genCredentials g (Just otherCA) (1, 24) "leaf"
  checkPinned [otherLeaf, ident, otherCA] `shouldReturn` [XV.UnknownCA, XV.UnknownCA]

testValidateSessionCertificate :: IO ()
testValidateSessionCertificate = do
  [offline] <- XS.readCertificates "tests/fixtures/ca.crt"
  [online] <- XS.readCertificates "tests/fixtures/server.crt"
  [onlineKey] <- XF.readKeyFile "tests/fixtures/server.key"
  Right onlineSignKey <- pure $ C.x509ToPrivate' onlineKey
  g <- C.newRandom
  (_, session) <- genCredentials g (Just (C.signatureKeyPair onlineSignKey, online)) (1, 24) "session"
  validateCertificateChain (C.certificateFingerprint online) "localhost" "5223" (X.CertificateChain [session, online, offline]) `shouldReturn` []

testSNTRUP761 :: IO ()
testSNTRUP761 = do
  drg <- C.newRandom
  (pk, sk) <- sntrup761Keypair drg
  (c, KEMSharedKey k) <- sntrup761Enc drg pk
  KEMSharedKey k' <- sntrup761Dec c sk
  k' `shouldBe` k

testSNTRUP761KeypairDegenerateRNG :: IO ()
testSNTRUP761KeypairDegenerateRNG = do
  -- constant byte 0 draws invertible g = -(1 + x + ... + x^760), byte 0x20 draws g = 0
  keypairWithConstantRNG 0 `shouldReturn` Just 0
  keypairWithConstantRNG 0x20 `shouldReturn` Just (-1)
  where
    keypairWithConstantRNG :: Word8 -> IO (Maybe CInt)
    keypairWithConstantRNG b = do
      result <- newEmptyMVar
      -- timeout cannot interrupt a foreign call, so the call runs in another thread
      _ <- forkIO $
        BA.withByteArray (BA.replicate c_SNTRUP761_KEYPAIR_RANDOM_SIZE b :: BA.Bytes) $ \random ->
          allocaBytes c_SNTRUP761_PUBLICKEY_SIZE $ \pkPtr ->
            allocaBytes c_SNTRUP761_SECRETKEY_SIZE $ \skPtr ->
              c_sntrup761_keypair pkPtr skPtr random >>= putMVar result
      timeout 10000000 $ takeMVar result

testSNTRUP761RejectsMalformedEncodings :: IO ()
testSNTRUP761RejectsMalformedEncodings = do
  smpDecode @KEMPublicKey (buildBytes . smpEncode $ Large shortPublicKey) `shouldSatisfy` isLeft
  strDecode @KEMPublicKey (buildBytes $ strEncode shortPublicKey) `shouldSatisfy` isLeft
  smpDecode @KEMPublicKey (buildBytes . smpEncode $ Large validPublicKey) `shouldSatisfy` isRight
  strDecode @KEMPublicKey (buildBytes $ strEncode validPublicKey) `shouldSatisfy` isRight
  smpDecode @KEMCiphertext (buildBytes . smpEncode $ Large shortCiphertext) `shouldSatisfy` isLeft
  strDecode @KEMCiphertext (buildBytes $ strEncode shortCiphertext) `shouldSatisfy` isLeft
  smpDecode @KEMCiphertext (buildBytes . smpEncode $ Large validCiphertext) `shouldSatisfy` isRight
  strDecode @KEMCiphertext (buildBytes $ strEncode validCiphertext) `shouldSatisfy` isRight
  smpDecode @KEMSecretKey (buildBytes . smpEncode $ Large shortSecretKey) `shouldSatisfy` isLeft
  strDecode @KEMSecretKey (buildBytes $ strEncode shortSecretKey) `shouldSatisfy` isLeft

shortPublicKey :: B.ByteString
shortPublicKey = B.replicate (c_SNTRUP761_PUBLICKEY_SIZE - 1) 'p'

validPublicKey :: B.ByteString
validPublicKey = B.replicate c_SNTRUP761_PUBLICKEY_SIZE 'p'

shortCiphertext :: B.ByteString
shortCiphertext = B.replicate (c_SNTRUP761_CIPHERTEXT_SIZE - 1) 'c'

validCiphertext :: B.ByteString
validCiphertext = B.replicate c_SNTRUP761_CIPHERTEXT_SIZE 'c'

shortSecretKey :: B.ByteString
shortSecretKey = B.replicate (c_SNTRUP761_SECRETKEY_SIZE - 1) 's'

testSNTRUP761KnownAnswers :: IO ()
testSNTRUP761KnownAnswers = do
  [_, _, _, sha256] <- B.lines <$> B.readFile "tests/fixtures/sntrup761/SOURCE"
  BAE.convertToBase BAE.Base16 . C.sha256Hash <$> B.readFile katFile `shouldReturn` sha256
  let seeds = unfoldr (Just . katRandomBytes 48) $ katRandom $ B.pack ['\0' .. '\47']
  entries <- zipWithM katEntry [0 .. 99] seeds
  B.concat ("# kem/sntrup761\n\n" : entries) `shouldMatchRsp` katFile
  where
    katFile = "tests/fixtures/sntrup761/kat_kem.rsp"

katEntry :: Int -> B.ByteString -> IO B.ByteString
katEntry count seed = do
  let (keypairRandom, r) = katRequests (replicate (2 * 761) 4 <> [191]) $ katRandom seed
  (pk, sk) <- keypairFromRandom keypairRandom
  (ct, ss) <- encFromRandom pk $ fst $ katRequests (replicate 761 4) r
  decBytes ct sk `shouldReturn` ss
  pure $ rspEntry count [("seed", seed), ("pk", pk), ("sk", sk), ("ct", ct), ("ss", ss)]

data KATRandom = KATRandom AES256 Integer

katRandom :: B.ByteString -> KATRandom
katRandom seed = katRandomState $ BA.xor seed $ katBlocks 3 $ KATRandom (katCipher $ B.replicate 32 '\0') 0

katRandomBytes :: Int -> KATRandom -> (B.ByteString, KATRandom)
katRandomBytes n r = (B.take n s, katRandomState $ B.drop (16 * k) s)
  where
    k = (n + 15) `div` 16
    s = katBlocks (k + 3) r

katBlocks :: Int -> KATRandom -> B.ByteString
katBlocks k (KATRandom cipher v) = AES.ecbEncrypt cipher $ B.concat [BE.i2ospOf_ 16 $ (v + i) `mod` 2 ^ (128 :: Int) | i <- [1 .. toInteger k]]

katRandomState :: B.ByteString -> KATRandom
katRandomState s = KATRandom (katCipher $ B.take 32 s) (BE.os2ip $ B.drop 32 s)

katCipher :: B.ByteString -> AES256
katCipher = throwCryptoError . AES.cipherInit

katRequests :: [Int] -> KATRandom -> (B.ByteString, KATRandom)
katRequests sizes r = first B.concat $ swap $ mapAccumL (\r' size -> swap $ katRandomBytes size r') r sizes

testSNTRUP761Fixtures :: IO ()
testSNTRUP761Fixtures = do
  fixtures <- mapM fixtureValues [0 .. 99]
  write <- (Just "1" ==) <$> lookupEnv "SNTRUP761_WRITE_FIXTURES"
  let matchOrWrite = if write then flip B.writeFile else shouldMatchRsp
  B.concat (zipWith rspEntry [0 ..] $ map (map $ second C.sha256Hash) fixtures) `matchOrWrite` "tests/fixtures/sntrup761/hashes.rsp"
  B.concat (zipWith rspEntry [0 .. 9] fixtures) `matchOrWrite` "tests/fixtures/sntrup761/full.rsp"

fixtureValues :: Int -> IO [(B.ByteString, B.ByteString)]
fixtureValues n = do
  inputs <- fixtureInputs n
  let input = (M.fromList inputs M.!)
  drg <- fixtureDRG n
  (pk, sk) <- keypairBytes drg
  (ct, ss) <- encBytes drg pk
  (ctArbitraryPk, ssArbitraryPk) <- encBytes drg $ input "pk_arbitrary"
  (ctOnesPk, ssOnesPk) <- encBytes drg $ B.replicate c_SNTRUP761_PUBLICKEY_SIZE '\255'
  decBytes ct sk `shouldReturn` ss
  let values = [("pk", pk), ("sk", sk), ("ct", ct), ("ss", ss), ("ct_pk_arbitrary", ctArbitraryPk), ("ss_pk_arbitrary", ssArbitraryPk), ("ct_pk_ones", ctOnesPk), ("ss_pk_ones", ssOnesPk)]
  ((inputs <> values) <>) <$> rejectionKeys n sk ct (input "ct_arbitrary") ctArbitraryPk

fixtureInputs :: Int -> IO [(B.ByteString, B.ByteString)]
fixtureInputs n = do
  drg <- fixtureDRG n
  forM sizes $ \(name, size) -> (,) name <$> atomically (C.randomBytes size drg)
  where
    sizes =
      [ ("random_keypair", c_SNTRUP761_KEYPAIR_RANDOM_SIZE),
        ("random_enc", c_SNTRUP761_ENC_RANDOM_SIZE),
        ("random_enc_pk_arbitrary", c_SNTRUP761_ENC_RANDOM_SIZE),
        ("random_enc_pk_ones", c_SNTRUP761_ENC_RANDOM_SIZE),
        ("pk_arbitrary", c_SNTRUP761_PUBLICKEY_SIZE),
        ("ct_arbitrary", c_SNTRUP761_CIPHERTEXT_SIZE)
      ]

fixtureDRG :: Int -> IO (TVar ChaChaDRG)
fixtureDRG = newTVarIO . drgNewSeed . seedFromInteger . toInteger

testSNTRUP761FixtureSecretKeys :: IO ()
testSNTRUP761FixtureSecretKeys = do
  entries <- rspEntries <$> B.readFile "tests/fixtures/sntrup761/full.rsp"
  map fst entries `shouldBe` [0 .. 9]
  forM_ entries $ \(n, values) -> do
    let value = (values M.!)
        sk = value "sk"
    decBytes (value "ct") sk `shouldReturn` value "ss"
    rejected <- rejectionKeys n sk (value "ct") (value "ct_arbitrary") (value "ct_pk_arbitrary")
    forM_ rejected $ \(name, k) -> (name, k) `shouldBe` (name, value name)

rejectionKeys :: Int -> B.ByteString -> B.ByteString -> B.ByteString -> B.ByteString -> IO [(B.ByteString, B.ByteString)]
rejectionKeys n sk ct arbitraryCt otherCt =
  forM ciphertexts $ \(name, c) -> (,) name <$> decBytes c sk
  where
    ciphertexts =
      [ ("dec_zero", B.replicate c_SNTRUP761_CIPHERTEXT_SIZE '\0'),
        ("dec_ones", B.replicate c_SNTRUP761_CIPHERTEXT_SIZE '\255'),
        ("dec_arbitrary", arbitraryCt),
        ("dec_modified", B.take pos ct <> B.singleton (toEnum $ fromEnum (B.index ct pos) `xor` 1) <> B.drop (pos + 1) ct),
        ("dec_other", otherCt)
      ]
    pos = n * c_SNTRUP761_CIPHERTEXT_SIZE `div` 100

shouldMatchRsp :: B.ByteString -> FilePath -> Expectation
shouldMatchRsp text path = rspDifference text <$> B.readFile path `shouldReturn` Nothing

rspDifference :: B.ByteString -> B.ByteString -> Maybe (B.ByteString, B.ByteString)
rspDifference generated committed = go "" (B.split '\n' generated) (B.split '\n' committed)
  where
    go count (l : ls) (l' : ls') | l == l' = go (if "count = " `B.isPrefixOf` l then l else count) ls ls'
    go count (l : _) _ = Just (count, valueName l)
    go count _ (l' : _) = Just (count, valueName l')
    go _ [] [] = Nothing
    valueName = fst . B.breakSubstring " = "

rspEntry :: Int -> [(B.ByteString, B.ByteString)] -> B.ByteString
rspEntry count values = B.concat $ ["count = ", B.pack (show count), "\n"] <> concatMap (\(name, v) -> [name, " = ", hex v, "\n"]) values <> ["\n"]
  where
    hex = B.map toUpper . BAE.convertToBase BAE.Base16

rspEntries :: B.ByteString -> [(Int, M.Map B.ByteString B.ByteString)]
rspEntries = map entry . NE.groupBy (\_ l -> not $ "count = " `B.isPrefixOf` l) . filter (not . B.null) . B.lines
  where
    entry (countLine :| valueLines) = (read $ B.unpack $ snd $ field countLine, M.fromList $ map (second unhex . field) valueLines)
    field = second (B.drop 3) . B.breakSubstring " = "
    unhex = either error id . BAE.convertFromBase BAE.Base16

keypairBytes :: TVar ChaChaDRG -> IO (B.ByteString, B.ByteString)
keypairBytes drg = do
  (pk, sk) <- sntrup761Keypair drg
  (,) <$> kemBytes pk <*> kemBytes sk

encBytes :: TVar ChaChaDRG -> B.ByteString -> IO (B.ByteString, B.ByteString)
encBytes drg pk = do
  (ct, KEMSharedKey ss) <- sntrup761Enc drg =<< kemFromBytes pk
  ctBytes <- kemBytes ct
  pure (ctBytes, BA.convert ss)

keypairFromRandom :: B.ByteString -> IO (B.ByteString, B.ByteString)
keypairFromRandom random = do
  ((r, pk), sk) <-
    BA.allocRet c_SNTRUP761_SECRETKEY_SIZE $ \skPtr ->
      BA.allocRet c_SNTRUP761_PUBLICKEY_SIZE $ \pkPtr ->
        BA.withByteArray random $ c_sntrup761_keypair pkPtr skPtr
  r `shouldBe` 0
  pure (pk, sk)

encFromRandom :: B.ByteString -> B.ByteString -> IO (B.ByteString, B.ByteString)
encFromRandom pk random =
  BA.allocRet c_SNTRUP761_SIZE $ \ssPtr ->
    BA.alloc c_SNTRUP761_CIPHERTEXT_SIZE $ \ctPtr ->
      BA.withByteArray pk $ \pkPtr ->
        BA.withByteArray random $ c_sntrup761_enc ctPtr ssPtr pkPtr

decBytes :: B.ByteString -> B.ByteString -> IO B.ByteString
decBytes ct sk = do
  c <- kemFromBytes ct
  key <- kemFromBytes sk
  KEMSharedKey ss <- sntrup761Dec c key
  pure $ BA.convert ss

kemBytes :: Encoding k => k -> IO B.ByteString
kemBytes k = do
  Right (Large s) <- pure . smpDecode . buildBytes $ smpEncode k
  pure s

kemFromBytes :: Encoding k => B.ByteString -> IO k
kemFromBytes s = do
  Right k <- pure . smpDecode . buildBytes . smpEncode $ Large s
  pure k

testSNTRUP761ModifiedCiphertext :: Property
testSNTRUP761ModifiedCiphertext = forAll (choose (0, c_SNTRUP761_CIPHERTEXT_SIZE - 1)) $ \pos (NonZero (b :: Word8)) -> ioProperty $ do
  drg <- C.newRandom
  (pk, sk) <- sntrup761Keypair drg
  (c, KEMSharedKey k) <- sntrup761Enc drg pk
  KEMSharedKey k' <- sntrup761Dec c sk
  cBytes <- kemBytes c
  let flipped = B.singleton $ toEnum $ fromEnum (B.index cBytes pos) `xor` fromIntegral b
  c' <- kemFromBytes $ B.take pos cBytes <> flipped <> B.drop (pos + 1) cBytes
  KEMSharedKey r <- sntrup761Dec c' sk
  rejectionKey <- implicitRejectionKey sk c'
  pure $ k' == k && r /= k && BA.convert r == rejectionKey

testSNTRUP761RejectedCiphertexts :: IO ()
testSNTRUP761RejectedCiphertexts = do
  drg <- C.newRandom
  (pk, sk) <- sntrup761Keypair drg
  (_, otherSk) <- sntrup761Keypair drg
  (c, _) <- sntrup761Enc drg pk
  zeroes <- kemFromBytes $ B.replicate c_SNTRUP761_CIPHERTEXT_SIZE '\0'
  ones <- kemFromBytes $ B.replicate c_SNTRUP761_CIPHERTEXT_SIZE '\255'
  forM_ [(c, otherSk), (zeroes, sk), (ones, sk)] $ \(ct, key) -> do
    KEMSharedKey r <- sntrup761Dec ct key
    rejectionKey <- implicitRejectionKey key ct
    BA.convert r `shouldBe` rejectionKey

implicitRejectionKey :: KEMSecretKey -> KEMCiphertext -> IO B.ByteString
implicitRejectionKey sk c = do
  skBytes <- kemBytes sk
  cBytes <- kemBytes c
  let rho = B.take smallBytes $ B.drop (2 * smallBytes + c_SNTRUP761_PUBLICKEY_SIZE) skBytes
  pure $ hashPrefix '\0' $ hashPrefix '\3' rho <> cBytes
  where
    smallBytes = 191
    hashPrefix b = B.take 32 . C.sha512Hash . B.cons b

testSNTRUP761ArbitrarySecretKeys :: Property
testSNTRUP761ArbitrarySecretKeys =
  forAll (randomBytes c_SNTRUP761_CIPHERTEXT_SIZE) $ \cBytes ->
    forAll (randomBytes c_SNTRUP761_SECRETKEY_SIZE) $ \skBytes -> ioProperty $ do
      c <- kemFromBytes cBytes
      sk <- kemFromBytes skBytes
      KEMSharedKey r <- sntrup761Dec c sk
      (BA.convert r ==) <$> implicitRejectionKey sk c
  where
    randomBytes n = B.pack <$> vectorOf n (choose ('\0', '\255'))

testSNTRUP761ConcurrentThreads :: IO ()
testSNTRUP761ConcurrentThreads = do
  let cases = [0 .. 15]
  inOneThread <- mapM fixtureValues cases
  mapConcurrently fixtureValues cases `shouldReturn` inOneThread

-- BBS+ tests

bbsHeader :: BBSHeader
bbsHeader = BBSHeader "SimpleX"

bbsMessages :: [B.ByteString]
bbsMessages = ["secret_master_key", "2026-07-31", "supporter"]

bbsDisclosedIdxs :: [Int]
bbsDisclosedIdxs = [1, 2]

bbsDisclosedMsgs :: [B.ByteString]
bbsDisclosedMsgs = ["2026-07-31", "supporter"]

testBBSSignVerify :: IO ()
testBBSSignVerify = do
  Right (pk, sk) <- bbsKeyGen
  let BBSSecretKey skBs = sk
      BBSPublicKey pkBs = pk
  B.length skBs `shouldBe` 32
  B.length pkBs `shouldBe` 96
  Right sig <- bbsSign sk bbsHeader bbsMessages
  let BBSSignature sigBs = sig
  B.length sigBs `shouldBe` 80
  bbsVerify pk sig bbsHeader bbsMessages >>= (`shouldBe` True)
  bbsVerify pk sig bbsHeader ["wrong", "2026-07-31", "supporter"] >>= (`shouldBe` False)

testBBSPublicKeyDerivation :: IO ()
testBBSPublicKeyDerivation = do
  Right (pk, sk) <- bbsKeyGen
  -- the public key derived from the secret key matches the one keygen returned
  bbsPublicKey sk >>= (`shouldBe` Right pk)

testBBSProofRoundtrip :: IO ()
testBBSProofRoundtrip = do
  Right (pk, sk) <- bbsKeyGen
  Right sig <- bbsSign sk bbsHeader bbsMessages
  let ph = BBSPresHeader "test-nonce-1"
  Right proof <- bbsProofGen pk sig bbsHeader ph bbsDisclosedIdxs bbsMessages
  result <- bbsProofVerify pk proof bbsHeader ph bbsDisclosedIdxs 3 bbsDisclosedMsgs
  result `shouldBe` True

testBBSTamperedProof :: IO ()
testBBSTamperedProof = do
  Right (pk, sk) <- bbsKeyGen
  Right sig <- bbsSign sk bbsHeader bbsMessages
  let ph = BBSPresHeader "test-nonce-2"
  Right (BBSProof proofBs) <- bbsProofGen pk sig bbsHeader ph bbsDisclosedIdxs bbsMessages
  forM_ [10, 58, 106, 175, 207, 239, 271, 303] $ \i -> do
    let flipped = B.singleton $ toEnum $ fromEnum (B.index proofBs i) `xor` 1
        tampered = BBSProof $ B.take i proofBs <> flipped <> B.drop (i + 1) proofBs
    result <- bbsProofVerify pk tampered bbsHeader ph bbsDisclosedIdxs 3 bbsDisclosedMsgs
    result `shouldBe` False

testBBSWrongMessage :: IO ()
testBBSWrongMessage = do
  Right (pk, sk) <- bbsKeyGen
  Right sig <- bbsSign sk bbsHeader bbsMessages
  let ph = BBSPresHeader "test-nonce-3"
  Right proof <- bbsProofGen pk sig bbsHeader ph bbsDisclosedIdxs bbsMessages
  result <- bbsProofVerify pk proof bbsHeader ph bbsDisclosedIdxs 3 ["2026-07-31", "business"]
  result `shouldBe` False

testBBSWrongKey :: IO ()
testBBSWrongKey = do
  Right (pk, sk) <- bbsKeyGen
  Right (pk2, _) <- bbsKeyGen
  Right sig <- bbsSign sk bbsHeader bbsMessages
  let ph = BBSPresHeader "test-nonce-4"
  Right proof <- bbsProofGen pk sig bbsHeader ph bbsDisclosedIdxs bbsMessages
  result <- bbsProofVerify pk2 proof bbsHeader ph bbsDisclosedIdxs 3 bbsDisclosedMsgs
  result `shouldBe` False

testBBSInvalidProofParams :: IO ()
testBBSInvalidProofParams = do
  Right (pk, sk) <- bbsKeyGen
  Right sig <- bbsSign sk bbsHeader bbsMessages
  let ph = BBSPresHeader "test-nonce-invalid"
  Right proof <- bbsProofGen pk sig bbsHeader ph bbsDisclosedIdxs bbsMessages
  bbsProofGen pk sig bbsHeader ph [2, 1] bbsMessages
    `shouldReturn` Left "bbsProofGen: invalid disclosed indexes"
  bbsProofGen pk sig bbsHeader ph [1, 1] bbsMessages
    `shouldReturn` Left "bbsProofGen: invalid disclosed indexes"
  bbsProofGen pk sig bbsHeader ph [3] bbsMessages
    `shouldReturn` Left "bbsProofGen: invalid disclosed indexes"
  bbsProofVerify pk proof bbsHeader ph bbsDisclosedIdxs 3 ["2026-07-31"]
    >>= (`shouldBe` False)
  bbsProofVerify pk proof bbsHeader ph [2, 1] 3 bbsDisclosedMsgs
    >>= (`shouldBe` False)
  bbsProofVerify pk proof bbsHeader ph bbsDisclosedIdxs 4 bbsDisclosedMsgs
    >>= (`shouldBe` False)
  bbsProofVerify pk proof bbsHeader ph [] (-1) []
    >>= (`shouldBe` False)

testBBSUnlinkable :: IO ()
testBBSUnlinkable = do
  Right (pk, sk) <- bbsKeyGen
  Right sig <- bbsSign sk bbsHeader bbsMessages
  let ph1 = BBSPresHeader "nonce-contact-1"
      ph2 = BBSPresHeader "nonce-contact-2"
  Right (BBSProof proof1) <- bbsProofGen pk sig bbsHeader ph1 bbsDisclosedIdxs bbsMessages
  Right (BBSProof proof2) <- bbsProofGen pk sig bbsHeader ph2 bbsDisclosedIdxs bbsMessages
  proof1 `shouldNotBe` proof2
  bbsProofVerify pk (BBSProof proof1) bbsHeader ph1 bbsDisclosedIdxs 3 bbsDisclosedMsgs >>= (`shouldBe` True)
  bbsProofVerify pk (BBSProof proof2) bbsHeader ph2 bbsDisclosedIdxs 3 bbsDisclosedMsgs >>= (`shouldBe` True)

testBBSProofSize :: IO ()
testBBSProofSize = do
  Right (pk, sk) <- bbsKeyGen
  Right sig <- bbsSign sk bbsHeader bbsMessages
  let ph = BBSPresHeader "test-nonce-size"
  Right (BBSProof proofBs) <- bbsProofGen pk sig bbsHeader ph bbsDisclosedIdxs bbsMessages
  B.length proofBs `shouldBe` 304 -- 272 + 32 * 1 undisclosed

testBBSJSON :: IO ()
testBBSJSON = do
  Right (pk, sk) <- bbsKeyGen
  Right sig <- bbsSign sk bbsHeader bbsMessages
  let ph = BBSPresHeader "json-nonce"
  Right proof <- bbsProofGen pk sig bbsHeader ph bbsDisclosedIdxs bbsMessages
  -- valid values roundtrip through JSON
  J.decode (J.encode sk) `shouldBe` Just sk
  J.decode (J.encode pk) `shouldBe` Just pk
  J.decode (J.encode sig) `shouldBe` Just sig
  J.decode (J.encode proof) `shouldBe` Just proof
  -- FromJSON must reject wrong-length input (regression: StrJSON length validation)
  (J.decode (J.encode (BBSSecretKey (B.replicate 16 '\0'))) :: Maybe BBSSecretKey) `shouldBe` Nothing
  (J.decode (J.encode (BBSSignature (B.replicate 10 '\0'))) :: Maybe BBSSignature) `shouldBe` Nothing

testEntitlementRoundtrip :: IO ()
testEntitlementRoundtrip = do
  Right (pk, sk) <- bbsKeyGen
  let keys = M.singleton 1 pk
      mk = MasterKey (B.replicate 32 '\7')
      ent = Entitlement {entitlementName = "supporter", expiresAt = UTCTime (fromGregorian 2030 1 1) 0, extraInfo = ""}
      ph = BBSPresHeader "session-id"
  Right cred <- signEntitlement sk 1 mk ent
  verifyCredential pk cred `shouldReturn` True
  Right proof <- generateEntitlementProof keys cred ph
  verifyEntitlement keys ph proof `shouldReturn` EVValid
  -- a different presentation header does not verify (session binding)
  verifyEntitlement keys (BBSPresHeader "other") proof `shouldReturn` EVInvalid
  -- an unknown issuer key index is distinguished from an invalid proof
  verifyEntitlement (M.singleton 2 pk) ph proof `shouldReturn` EVUnknownIssuer
  -- the protocol encoding of the proof roundtrips
  smpDecode (buildBytes $ smpEncode proof) `shouldBe` Right proof

testEntitlementIssuerKeys :: IO ()
testEntitlementIssuerKeys = do
  mapM_ evaluate entitlementIssuerKeys
  M.size entitlementIssuerKeys `shouldBe` 8
