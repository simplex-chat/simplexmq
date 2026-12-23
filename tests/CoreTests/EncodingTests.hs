{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE FlexibleContexts #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}

module CoreTests.EncodingTests where

import Control.Concurrent.STM (atomically, newTVarIO)
import qualified Crypto.Cipher.Types as AES
import Crypto.Random (drgNewSeed, seedFromInteger)
import Data.Bits (shiftR)
import qualified Data.ByteArray as BA
import qualified Data.ByteArray.Encoding as BAE
import Data.ByteString.Char8 (ByteString)
import qualified Data.ByteString.Char8 as B
import Data.ByteString.Internal (w2c)
import qualified Data.ByteString.Short as SB
import Data.Int (Int64)
import Data.List.NonEmpty (NonEmpty (..))
import qualified Data.List.NonEmpty as L
import qualified Data.Map.Strict as M
import qualified Data.Text as T
import Data.Time.Clock.System (SystemTime (..), getSystemTime, utcToSystemTime)
import Data.Time.ISO8601 (parseISO8601)
import Data.Word (Word16, Word32, Word8)
import qualified Simplex.Messaging.Agent.Protocol as AP
import qualified Simplex.Messaging.Crypto as C
import qualified Simplex.Messaging.Crypto.Ratchet as CR
import Simplex.Messaging.Encoding
import Simplex.Messaging.Encoding.String
import Simplex.Messaging.Parsers (parseAll)
import Simplex.Messaging.Protocol (ProtocolServer (..), XFTPServer)
import qualified Simplex.Messaging.Protocol as SMP
import Simplex.Messaging.ServiceScheme (ServiceScheme (..), SrvLoc (..))
import Simplex.Messaging.Transport (SMPVersion, THandleParams (..), TransportPeer (..), currentClientSMPRelayVersion, smpBlockSize, supportedServerSMPRelayVRange)
import Simplex.Messaging.Transport.Client (TransportHost (..))
import System.Environment (lookupEnv)
import Test.Hspec hiding (fit, it)
import Test.Hspec.QuickCheck (modifyMaxSuccess)
import Test.QuickCheck hiding (Large)
import Util

int64 :: Int64
int64 = 1234567890123456789

s64 :: ByteString
s64 = B.pack $ map (w2c . fromIntegral . (int64 `shiftR`)) [56, 48, 40, 32, 24, 16, 8, 0]

encodingTests :: Spec
encodingTests = modifyMaxSuccess (const 1000) $ do
  describe "Encoding Int64" $ do
    it "should encode and decode Int64 example" $ do
      s64 `shouldBe` "\17\34\16\244\125\233\129\21"
      smpEncode int64 `shouldBe` s64
      parseAll smpP s64 `shouldBe` Right int64
    it "parse(encode(Int64) should equal the same Int64" . property $
      \i -> parseAll smpP (smpEncode i) == Right (i :: Int64)
  describe "Encoding SystemTime" $ do
    it "should encode and decode SystemTime" $ do
      t <- getSystemTime
      testSystemTime t
      Just t' <- pure $ utcToSystemTime <$> parseISO8601 "2022-01-01T10:24:05.000Z"
      systemSeconds t' `shouldBe` 1641032645
      testSystemTime t'
    it "parse(encode(SystemTime) should equal the same Int64" . property $
      \i -> parseAll smpP (smpEncode i) == Right (i :: Int64)
  describe "Encoding ShortByteString" $ do
    it "should have the binary encoding of ByteString" . property $ \(ws :: [Word8]) ->
      let s = B.pack $ map w2c $ take 255 ws
       in smpEncode (SB.toShort s) == smpEncode s && smpDecode (smpEncode s) == Right (SB.toShort s)
    it "should have the string encoding of ByteString" . property $ \(ws :: [Word8]) ->
      let s = B.pack $ map w2c ws
       in strEncode (SB.toShort s) == strEncode s && strDecode (strEncode s) == Right (SB.toShort s)
  describe "Encoding transport hosts" $ do
    describe "domain name hosts" $ do
      it "should encode / decode domain name" $ THDomainName "smp.simplex.im" #==# "smp.simplex.im"
      it "should not allow whitespace or punctuation" $ do
        shouldNotParse @TransportHost "smp,simplex.im" "endOfInput"
        shouldNotParse @TransportHost "smp:simplex.im" "endOfInput"
        shouldNotParse @TransportHost "smp#simplex.im" "endOfInput"
        shouldNotParse @TransportHost "smp simplex.im" "endOfInput"
        shouldNotParse @TransportHost "smp\nsimplex.im" "endOfInput"
        shouldNotParse @TransportHost "smp\0simplex.im" "endOfInput"
        shouldReject @TransportHost "\0"
    describe "onion hosts" $ do
      it "should encode / decode onion host" $ THOnionHost "beccx4yfxxbvyhqypaavemqurytl6hozr47wfc7uuecacjqdvwpw2xid.onion" #==# "beccx4yfxxbvyhqypaavemqurytl6hozr47wfc7uuecacjqdvwpw2xid.onion"
      it "should only allow latin letters and digits" $ do
        shouldNotParse @TransportHost "beccx4yfxxbvyhqypaavemqurytl 6hozr47wfc7uuecacjqdvwpw2xid.onion" "endOfInput"
        shouldNotParse @TransportHost "beccx4yfxxbvyhqypaavemqurytl\n6hozr47wfc7uuecacjqdvwpw2xid.onion" "endOfInput"
        shouldNotParse @TransportHost "bèccx4yfxxbvyhqypaavemqurytl6hozr47wfc7uuecacjqdvwpw2xid.onion" "Failed reading: empty"
    describe "IP address hosts" $ do
      it "should encode / decode IP address" $ THIPv4 (192, 168, 0, 1) #==# "192.168.0.1"
      it "should encode / decode IPv4-mapped and IPv4-compatible IPv6 address" $ do
        THIPv6 (0, 0, 0xffff, 0x7f000001) #==# "::ffff:127.0.0.1"
        THIPv6 (0, 0, 0, 0x7f000001) #==# "::127.0.0.1"
      it "should encode / decode any IPv6 address" . property $ \(a, b, c, d) ->
        all (\w -> strDecode (strEncode $ THIPv6 w) == Right (THIPv6 w)) [(a, b, c, d), (0, 0, 0xffff, d), (0, 0, 0, d)]
      it "should be valid" $ do
        THDomainName "192.168.1" #==# "192.168.1"
        THDomainName "192.256.0.1" #==# "192.256.0.1"
        THDomainName "192.168.0.-1" #==# "192.168.0.-1"
        shouldNotParse @TransportHost "192.168.0.0.1" "endOfInput"
        -- brackets are reserved for IPv6 literals
        shouldReject @TransportHost "[simplex.chat]"
        shouldReject @TransportHost "[smp.simplex.im]"
  describe "Encoding service locations" $ do
    it "should parse bracketed IPv6 host with port" $ do
      strDecode @ServiceScheme "https://[2001:db8::1]:8443/"
        `shouldBe` Right (SSAppServer $ SrvLoc "2001:db8::1" "8443")
      strEncode (SSAppServer $ SrvLoc "2001:db8::1" "8443")
        `shouldBe` "https://[2001:db8::1]:8443/"
    it "should reject bracketed non-IPv6 host" $
      shouldReject @ServiceScheme "https://[simplex.chat]:8443/"
  describe "Encoding protocol servers" $ do
    it "should parse bracketed IPv6 server host with port" $
      case strDecode @XFTPServer "xftp://1234-w==@[2001:db8::1]:443" of
        Left err -> expectationFailure err
        Right (ProtocolServer _ parsedHost parsedPort _) -> do
          parsedHost `shouldBe` (ipv6Host :| [])
          parsedPort `shouldBe` "443"
    it "should reject bracketed non-IPv6 server host" $
      shouldReject @XFTPServer "xftp://1234-w==@[simplex.chat]:443"
  describe "Encoding fixtures" $
    it "should encode values as the committed fixtures" testEncodingFixtures
  where
    ipv6Host :: TransportHost
    ipv6Host = either error id $ strDecode "2001:db8::1"
    testSystemTime :: SystemTime -> Expectation
    testSystemTime t = do
      smpEncode t `shouldBe` smpEncode (systemSeconds t)
      smpDecode (smpEncode t) `shouldBe` Right t {systemNanoseconds = 0}
    (#==#) :: (StrEncoding s, Eq s, Show s) => s -> ByteString -> Expectation
    (#==#) x s = do
      strEncode x `shouldBe` s
      strDecode s `shouldBe` Right x
    shouldNotParse :: forall s. (StrEncoding s, Eq s, Show s) => ByteString -> String -> Expectation
    shouldNotParse s err = strDecode s `shouldBe` (Left err :: Either String s)
    shouldReject :: forall s. (StrEncoding s, Show s) => ByteString -> Expectation
    shouldReject s = case strDecode s :: Either String s of
      Left _ -> pure ()
      Right a -> expectationFailure $ "expected parse failure, got " <> show a

encodingFixturesFile :: FilePath
encodingFixturesFile = "tests/fixtures/encodings.txt"

testEncodingFixtures :: IO ()
testEncodingFixtures = do
  write <- (Just "1" ==) <$> lookupEnv "ENCODING_WRITE_FIXTURES"
  fixtures <- B.unlines . map (\(name, s) -> name <> " = " <> fixtureValue s) <$> encodingFixtures
  if write
    then B.writeFile encodingFixturesFile fixtures
    else fixtureDifferences fixtures <$> B.readFile encodingFixturesFile `shouldReturn` []

fixtureValue :: ByteString -> ByteString
fixtureValue s
  | B.length s <= 256 = BAE.convertToBase BAE.Base16 s
  | otherwise = "sha256 " <> BAE.convertToBase BAE.Base16 (C.sha256Hash s)

fixtureDifferences :: ByteString -> ByteString -> [ByteString]
fixtureDifferences generated committed = [name | name <- M.keys $ M.union g c, M.lookup name g /= M.lookup name c]
  where
    g = fixtureEntries generated
    c = fixtureEntries committed
    fixtureEntries = M.fromList . map (B.breakSubstring " = ") . B.lines

encodingFixtures :: IO [(ByteString, ByteString)]
encodingFixtures = do
  g <- newTVarIO . drgNewSeed $ seedFromInteger 1
  (dhPub, dhPriv) <- atomically $ C.generateKeyPair @'C.X25519 g
  (authPub, _) <- atomically $ C.generateAuthKeyPair C.SEd25519 g
  (ratchetPub, _) <- atomically $ C.generateKeyPair @'C.X448 g
  let smpServer = either error id $ strDecode "smp://LcJUMfVhwD8yxjAiSaDzzGF3-kLG4Uh0Fl_ZIjrRwjI=@smp.simplex.im,o.onion:5223"
      queueInfo mkInfo v = mkInfo v AP.SMPQueueAddress {AP.smpServer, AP.senderId = SMP.EntityId . SB.toShort $ testBytes 24, AP.dhPublicKey = dhPub, AP.queueMode = Nothing}
      nonce = either error id . C.cbNonce $ testBytes 24
      sbKey = C.unsafeSbKey $ testBytes 32
      dhSecret = C.dh' dhPub dhPriv
      msgId = either error id . SMP.mkMsgId . SB.toShort $ testBytes 24
      orError = either (const "error") id
      padded n = orError $ C.pad (testBytes n) 100
      maxLenEncrypted n = C.cbEncryptMaxLenBS dhSecret nonce $ C.unsafeMaxLenBS @16 (testBytes n)
      transmission :: SMP.ProtocolEncoding SMPVersion e c => Bool -> c -> ByteString
      transmission implySessId cmd = SMP.encodeTransmission (fixtureTHandleParams implySessId) (SMP.CorrId $ testBytes 24, SMP.EntityId . SB.toShort $ testBytes 24, cmd)
      forAuth :: Bool -> SMP.Cmd -> [ByteString]
      forAuth implySessId cmd =
        let SMP.TransmissionForAuth {SMP.tForAuth, SMP.tToSend} = SMP.encodeTransmissionForAuth (fixtureTHandleParams implySessId) (SMP.CorrId $ testBytes 24, SMP.EntityId . SB.toShort $ testBytes 24, cmd)
         in [tForAuth, tToSend]
      sendCmd n = SMP.Cmd SMP.SSender $ SMP.SEND SMP.noMsgFlags (testBytes n)
      commands =
        [ ("SUB", SMP.Cmd SMP.SRecipient SMP.SUB),
          ("KEY", SMP.Cmd SMP.SRecipient $ SMP.KEY authPub),
          ("GET", SMP.Cmd SMP.SRecipient SMP.GET),
          ("ACK", SMP.Cmd SMP.SRecipient $ SMP.ACK msgId),
          ("OFF", SMP.Cmd SMP.SRecipient SMP.OFF),
          ("DEL", SMP.Cmd SMP.SRecipient SMP.DEL),
          ("SKEY", SMP.Cmd SMP.SSender $ SMP.SKEY authPub),
          ("SEND 0", sendCmd 0),
          ("SEND 16000", sendCmd 16000),
          ("PING", SMP.Cmd SMP.SIdleClient SMP.PING)
        ]
      brokerMsgs =
        [ ("OK", SMP.OK),
          ("END", SMP.END),
          ("PONG", SMP.PONG),
          ("MSG", SMP.MSG $ SMP.RcvMessage msgId (SMP.EncRcvMsgBody $ testBytes 16000)),
          ("ERR AUTH", SMP.ERR SMP.AUTH),
          ("ERR CMD SYNTAX", SMP.ERR $ SMP.CMD SMP.SYNTAX),
          ("NMSG", SMP.NMSG nonce $ testBytes 128)
        ]
  pure $
    [ ("Char", smpEncode 'x'),
      ("Bool True", smpEncode True),
      ("Bool False", smpEncode False),
      ("Word16", smpEncode (0x1234 :: Word16)),
      ("Word32", smpEncode (0x12345678 :: Word32)),
      ("Int64", smpEncode int64),
      ("Int64 negative", smpEncode (-2 :: Int64)),
      ("ByteString empty", smpEncode ("" :: ByteString)),
      ("ByteString 255", smpEncode $ testBytes 255),
      ("ShortByteString", smpEncode . SB.toShort $ testBytes 100),
      ("Maybe Nothing", smpEncode (Nothing :: Maybe ByteString)),
      ("Maybe Just", smpEncode . Just $ testBytes 10),
      ("Tail", smpEncode . Tail $ testBytes 300),
      ("Large", smpEncode . Large $ testBytes 300),
      ("SystemTime", smpEncode $ MkSystemTime 1641032645 123),
      ("Text", smpEncode $ T.pack "text \233\8364"),
      ("String", smpEncode ("string" :: String)),
      ("NonEmpty", smpEncode ('a' :| "bc")),
      ("EncList", smpEncode $ EncList [True, False]),
      ("tuple 2", smpEncode ('a', True)),
      ("tuple 3", smpEncode ('a', True, testBytes 3)),
      ("tuple 4", smpEncode ('a', True, testBytes 3, int64)),
      ("tuple 5", smpEncode ('a', True, testBytes 3, int64, Just 'b')),
      ("tuple 6", smpEncode ('a', True, testBytes 3, int64, Just 'b', Large "large")),
      ("tuple 7", smpEncode ('a', True, testBytes 3, int64, Just 'b', Large "large", 'c')),
      ("tuple 8", smpEncode ('a', True, testBytes 3, int64, Just 'b', Large "large", 'c', Tail "tail")),
      ("smpEncodeList", smpEncodeList ["a" :: ByteString, "bc"]),
      ("pad 0", padded 0),
      ("pad 98", padded 98),
      ("pad 99", padded 99),
      ("pad 65533", orError $ C.pad (testBytes 65533) 65535),
      ("pad 65534", orError $ C.pad (testBytes 65534) 65536),
      ("cbEncrypt", orError $ C.cbEncrypt dhSecret nonce (testBytes 50) 100),
      ("cbEncryptNoPad", C.cbEncryptNoPad dhSecret nonce $ testBytes 50),
      ("sbEncrypt", orError $ C.sbEncrypt sbKey nonce (testBytes 50) 100),
      ("cbEncryptMaxLenBS 0", maxLenEncrypted 0),
      ("cbEncryptMaxLenBS 16", maxLenEncrypted 16),
      ("cbEncryptMaxLenBS 17", maxLenEncrypted 17),
      ("cbAuthenticate", let C.CbAuthenticator s = C.cbAuthenticate dhPub dhPriv nonce (testBytes 50) in s),
      ("ClientMessage PHEmpty", smpEncode . SMP.ClientMessage SMP.PHEmpty $ testBytes 50),
      ("ClientMessage PHConfirmation", smpEncode . SMP.ClientMessage (SMP.PHConfirmation authPub) $ testBytes 50),
      ("ClientMsgEnvelope", smpEncode . SMP.ClientMsgEnvelope (SMP.PubHeader SMP.currentSMPClientVersion $ Just dhPub) nonce $ testBytes 50),
      ("tEncodeBatch1", SMP.tEncodeBatch1 True (Nothing, transmission True SMP.OK)),
      ("IV", smpEncode . C.IV $ testBytes 16),
      ("AuthTag", smpEncode . C.AuthTag . AES.AuthTag . BA.convert $ testBytes 16),
      ("CbNonce", smpEncode nonce),
      ("PublicKey X25519", smpEncode dhPub),
      ("APublicAuthKey Ed25519", smpEncode authPub),
      ("MsgHeader", smpEncode CR.MsgHeader {CR.msgMaxVersion = CR.currentE2EEncryptVersion, CR.msgDHRs = ratchetPub, CR.msgKEM = Nothing, CR.msgPN = 7, CR.msgNs = 8}),
      ("ERR STORE", transmission True . SMP.ERR . SMP.STORE $ T.pack "store \233"),
      ("APrivHeader", smpEncode $ AP.APrivHeader 5 (testBytes 32)),
      ("AgentMessage A_MSG 150", smpEncode . AP.AgentMessage (AP.APrivHeader 5 $ testBytes 32) . AP.A_MSG $ testBytes 150),
      ("AgentMessage A_MSG 12000", smpEncode . AP.AgentMessage (AP.APrivHeader 5 $ testBytes 32) . AP.A_MSG $ testBytes 12000),
      ("AgentMessage HELLO", smpEncode $ AP.AgentMessage (AP.APrivHeader 1 "") AP.HELLO),
      ("AgentMessage A_RCVD", smpEncode . AP.AgentMessage (AP.APrivHeader 6 $ testBytes 32) . AP.A_RCVD $ AP.AMessageReceipt 5 (testBytes 32) "info" :| []),
      ("AgentMessage EREADY", smpEncode . AP.AgentMessage (AP.APrivHeader 7 $ testBytes 32) $ AP.EREADY 4),
      ("AgentConnInfo", smpEncode . AP.AgentConnInfo $ testBytes 100),
      ("AgentConnInfoReply", smpEncode . AP.AgentConnInfoReply (queueInfo AP.SMPQueueInfo SMP.currentSMPClientVersion :| []) $ testBytes 100),
      ("AgentRejection", smpEncode . AP.AgentRejection $ testBytes 20),
      ("AgentServiceResponse", smpEncode . AP.AgentServiceResponse $ testBytes 20),
      ("AgentMsgEnvelope", smpEncode . AP.AgentMsgEnvelope AP.currentSMPAgentVersion $ testBytes 15000),
      ("AgentConfirmation", smpEncode . AP.AgentConfirmation AP.currentSMPAgentVersion Nothing $ testBytes 1000)
    ]
      <> [ ("SMPQueueInfo " <> name, smpEncode $ queueInfo AP.SMPQueueInfo v)
           | (name, v) <- [("v1", SMP.initialSMPClientVersion), ("v2", SMP.srvHostnamesSMPClientVersion), ("v3", SMP.sndAuthKeySMPClientVersion), ("v4", SMP.shortLinksSMPClientVersion)]
         ]
      <> [ ("batchTransmissions' " <> B.pack (show n), B.concat [s | SMP.TBTransmissions s _ _ <- SMP.batchTransmissions' (fixtureTHandleParams True) $ L.fromList (replicate n (Right (Nothing, transmission True (SMP.Cmd SMP.SRecipient SMP.SUB)), ()))])
           | n <- [1, 2, 255]
         ]
      <> [("transmission " <> name <> sessId, transmission implySessId cmd) | (name, cmd) <- commands, (sessId, implySessId) <- sessIds]
      <> [("transmission " <> name <> sessId, transmission implySessId msg) | (name, msg) <- brokerMsgs, (sessId, implySessId) <- sessIds]
      <> [("encodeTransmissionForAuth " <> name <> sessId <> part, s) | (name, cmd) <- commands, (sessId, implySessId) <- sessIds, (part, s) <- zip [" tForAuth", " tToSend"] $ forAuth implySessId cmd]
  where
    sessIds = [("", True), (" with session ID", False)]

fixtureTHandleParams :: Bool -> THandleParams SMPVersion 'TClient
fixtureTHandleParams implySessId =
  THandleParams
    { sessionId = SB.toShort $ testBytes 32,
      blockSize = smpBlockSize,
      thVersion = currentClientSMPRelayVersion,
      thServerVRange = supportedServerSMPRelayVRange,
      thAuth = Nothing,
      implySessId,
      encryptBlock = Nothing,
      serviceAuth = True,
      serverInfo = Nothing
    }

testBytes :: Int -> ByteString
testBytes n = B.pack . take n $ cycle ['\0' .. '\255']
