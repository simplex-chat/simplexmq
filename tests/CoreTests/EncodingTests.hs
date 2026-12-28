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
import qualified Data.ByteString.Base64.URL as U
import Data.ByteString.Builder (toLazyByteString)
import Data.ByteString.Builder.Extra (toLazyByteStringWith, untrimmedStrategy)
import Data.ByteString.Char8 (ByteString)
import qualified Data.ByteString.Char8 as B
import Data.ByteString.Internal (w2c)
import qualified Data.ByteString.Lazy.Char8 as LB
import qualified Data.ByteString.Short as SB
import Data.Int (Int64)
import Data.List.NonEmpty (NonEmpty (..))
import qualified Data.List.NonEmpty as L
import qualified Data.Map.Strict as M
import Data.String (fromString)
import qualified Data.Text as T
import Data.Text.Encoding (encodeUtf8)
import Data.Time.Clock.POSIX (posixSecondsToUTCTime)
import Data.Time.Clock.System (SystemTime (..), getSystemTime, utcToSystemTime)
import Data.Time.ISO8601 (parseISO8601)
import Data.Word (Word16, Word32, Word8)
import qualified Simplex.FileTransfer.Protocol as XP
import Simplex.FileTransfer.Server.Stats (getFileServerStatsData, newFileServerStats)
import qualified Simplex.FileTransfer.Transport as XT
import qualified Simplex.Messaging.Agent.Protocol as AP
import qualified Simplex.Messaging.Crypto as C
import qualified Simplex.Messaging.Crypto.Ratchet as CR
import Simplex.Messaging.Crypto.SNTRUP761.Bindings (sntrup761Enc, sntrup761Keypair)
import Simplex.Messaging.Encoding
import qualified Simplex.Messaging.Encoding.Builder as BB
import Simplex.Messaging.Encoding.String
import Simplex.Messaging.Eth.RLP (RLPItem (..))
import qualified Simplex.Messaging.Notifications.Protocol as NP
import qualified Simplex.Messaging.Notifications.Transport as NT
import Simplex.Messaging.Parsers (parseAll)
import Simplex.Messaging.Protocol (ProtocolServer (..), XFTPServer)
import qualified Simplex.Messaging.Protocol as SMP
import Simplex.Messaging.Server.NtfStore (MsgNtf (..), NtfLogRecord (..))
import Simplex.Messaging.Server.QueueStore.QueueInfo (QSub (..), QSubThread (..), QueueInfo (..))
import Simplex.Messaging.Server.Stats (getServerStatsData, newServerStats)
import Simplex.Messaging.Server.StoreLog (StoreLogRecord (..))
import Simplex.Messaging.ServiceScheme (ServiceScheme (..), SrvLoc (..))
import Simplex.Messaging.Transport (HandshakeError (..), SMPVersion, THandleParams (..), TransportError (..), TransportPeer (..), currentClientSMPRelayVersion, smpBlockSize, supportedServerSMPRelayVRange)
import Simplex.Messaging.Transport.Client (TransportHost (..))
import Simplex.Messaging.Version (Version, maxVersion)
import System.Environment (lookupEnv)
import Test.Hspec hiding (fit, it)
import Test.Hspec.QuickCheck (modifyMaxSuccess)
import Test.QuickCheck hiding (Large)
import Util

int64 :: Int64
int64 = 1234567890123456789

s64 :: ByteString
s64 = B.pack $ map (w2c . fromIntegral . (int64 `shiftR`)) [56, 48, 40, 32, 24, 16, 8, 0]

primitives :: [Word8] -> String -> Word32 -> Int64 -> Int -> [(SizedBuilder, ByteString)]
primitives ws s w i n =
  [ (BB.bytes bs, bs),
    (BB.lazyBytes $ LB.fromChunks [B.take 3 bs, B.drop 3 bs], bs),
    (BB.text t, encodeUtf8 t),
    (BB.byteArray bs, bs),
    (BB.shortBytes $ SB.toShort bs, bs),
    (BB.char c, B.singleton c),
    (BB.word8 $ fromIntegral w, B.singleton c),
    (BB.word16 $ fromIntegral w, bigEndian 2 w),
    (BB.word32 w, bigEndian 4 w),
    (BB.int64 i, bigEndian 8 i),
    (BB.fill n' '#', B.replicate n' '#'),
    (BB.base64Url bs, U.encode bs),
    (fromString s, B.pack s),
    ("a literal", "a literal"),
    (BB.word8Dec w8, B.pack $ show w8),
    (BB.word16Dec w16, B.pack $ show w16),
    (BB.word32Dec w, B.pack $ show w),
    (BB.intDec n, B.pack $ show n),
    (BB.int64Dec i, B.pack $ show i),
    (mempty, "")
  ]
  where
    bs = B.pack $ map w2c ws
    t = T.pack s
    c = w2c $ fromIntegral w
    w8 = fromIntegral w :: Word8
    w16 = fromIntegral w :: Word16
    n' = n `mod` 20000 - 10
    bigEndian :: Integral a => Int -> a -> ByteString
    bigEndian k x = B.pack [w2c . fromIntegral $ toInteger x `shiftR` (8 * j) | j <- [k - 1, k - 2 .. 0]]

encodingTests :: Spec
encodingTests = modifyMaxSuccess (const 1000) $ do
  describe "Encoding Int64" $ do
    it "should encode and decode Int64 example" $ do
      s64 `shouldBe` "\17\34\16\244\125\233\129\21"
      buildBytes (smpEncode int64) `shouldBe` s64
      parseAll smpP s64 `shouldBe` Right int64
    it "parse(encode(Int64) should equal the same Int64" . property $
      \i -> parseAll smpP (buildBytes $ smpEncode i) == Right (i :: Int64)
  describe "Encoding SystemTime" $ do
    it "should encode and decode SystemTime" $ do
      t <- getSystemTime
      testSystemTime t
      Just t' <- pure $ utcToSystemTime <$> parseISO8601 "2022-01-01T10:24:05.000Z"
      systemSeconds t' `shouldBe` 1641032645
      testSystemTime t'
    it "parse(encode(SystemTime) should equal the same Int64" . property $
      \i -> parseAll smpP (buildBytes $ smpEncode i) == Right (i :: Int64)
  describe "Encoding ShortByteString" $ do
    it "should have the binary encoding of ByteString" . property $ \(ws :: [Word8]) ->
      let s = B.pack $ map w2c $ take 255 ws
       in smpEncode (SB.toShort s) == smpEncode s && smpDecode (buildBytes $ smpEncode s) == Right (SB.toShort s)
    it "should have the string encoding of ByteString" . property $ \(ws :: [Word8]) ->
      let s = B.pack $ map w2c ws
       in strEncode (SB.toShort s) == strEncode s && strDecode (buildBytes $ strEncode s) == Right (SB.toShort s)
  describe "Sized builders" $ do
    it "should build the bytes of each primitive" . property $ \ws s w i n ->
      all (\(b, s') -> buildBytes b == s' && builderLength b == B.length s') $ primitives ws s w i n
    it "should build a concatenation in one chunk of its length" . property $ \ws s w i n ->
      let (bs, ss) = unzip $ primitives ws s w i n
          b = mconcat bs
          len = builderLength b
       in buildBytes b == B.concat ss
            && len == B.length (buildBytes b)
            && length (LB.toChunks $ toLazyByteStringWith (untrimmedStrategy len len) LB.empty (toBuilder b)) <= 1
    it "should write decimal numbers at the bounds of their types" $
      mapM_
        (\(b, s) -> (buildBytes b, builderLength b) `shouldBe` (B.pack s, length s))
        [ (BB.word8Dec maxBound, show (maxBound :: Word8)),
          (BB.word16Dec maxBound, show (maxBound :: Word16)),
          (BB.word32Dec maxBound, show (maxBound :: Word32)),
          (BB.intDec minBound, show (minBound :: Int)),
          (BB.intDec maxBound, show (maxBound :: Int)),
          (BB.int64Dec minBound, show (minBound :: Int64)),
          (BB.int64Dec maxBound, show (maxBound :: Int64)),
          (BB.int64Dec (-10), "-10"),
          (BB.int64Dec (-9), "-9"),
          (BB.intDec 0, "0"),
          (BB.intDec 9, "9"),
          (BB.intDec 10, "10")
        ]
    it "should write base64url as base64-bytestring" . property $ \(ws :: [Word8]) ->
      let s = B.pack $ map w2c ws
       in buildBytes (BB.base64Url s) == U.encode s && builderLength (BB.base64Url s) == B.length (U.encode s)
    it "should write large primitives across the buffers of a lazy ByteString" $ do
      let s = B.pack $ map (w2c . fromIntegral) [0 .. 20000 :: Int]
          b = BB.bytes "prefix" <> BB.base64Url s <> BB.byteArray s <> BB.fill 20000 '#'
          expected = "prefix" <> U.encode s <> s <> B.replicate 20000 '#'
      buildBytes b `shouldBe` expected
      LB.toStrict (toLazyByteString $ toBuilder b) `shouldBe` expected
    it "should parse TailBuilder as the bytes it encodes" . property $ \(ws :: [Word8]) ->
      let s = B.pack $ map w2c ws
       in ((\(TailBuilder b) -> buildBytes b) <$> smpDecode (buildBytes . smpEncode . TailBuilder $ BB.bytes s)) == Right s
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
        all (\w -> strDecode (buildBytes . strEncode $ THIPv6 w) == Right (THIPv6 w)) [(a, b, c, d), (0, 0, 0xffff, d), (0, 0, 0, d)]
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
      smpDecode (buildBytes $ smpEncode t) `shouldBe` Right t {systemNanoseconds = 0}
    (#==#) :: (StrEncoding s, Eq s, Show s) => s -> ByteString -> Expectation
    (#==#) x s = do
      buildBytes (strEncode x) `shouldBe` s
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
  (ownerPub, ownerPriv) <- atomically $ C.generateKeyPair @'C.Ed25519 g
  (ratchetPub2, _) <- atomically $ C.generateKeyPair @'C.X448 g
  (kemPub, kemSec) <- sntrup761Keypair g
  (kemCt, kemSs) <- sntrup761Enc g kemPub
  let statsTime = posixSecondsToUTCTime 1641032645
  smpStats <- getServerStatsData =<< newServerStats statsTime
  xftpStats <- getFileServerStatsData =<< newFileServerStats statsTime
  let smpServer = either error id $ strDecode "smp://LcJUMfVhwD8yxjAiSaDzzGF3-kLG4Uh0Fl_ZIjrRwjI=@smp.simplex.im,o.onion:5223"
      queueInfo mkInfo v = mkInfo v AP.SMPQueueAddress {AP.smpServer, AP.senderId = SMP.EntityId . SB.toShort $ testBytes 24, AP.dhPublicKey = dhPub, AP.queueMode = Nothing}
      nonce = either error id . C.cbNonce $ testBytes 24
      sbKey = C.unsafeSbKey $ testBytes 32
      dhSecret = C.dh' dhPub dhPriv
      msgId = either error id . SMP.mkMsgId . SB.toShort $ testBytes 24
      orError = either (const "error") id
      bin :: Encoding a => a -> ByteString
      bin = buildBytes . smpEncode
      str :: StrEncoding a => a -> ByteString
      str = buildBytes . strEncode
      proto :: SMP.ProtocolEncoding v e c => Version v -> c -> ByteString
      proto v = buildBytes . SMP.encodeProtocol v
      ntfV = maxVersion NT.supportedServerNTFVRange
      entityId = SMP.EntityId . SB.toShort $ testBytes 24
      queueUri = AP.SMPQueueUri SMP.supportedSMPClientVRange AP.SMPQueueAddress {AP.smpServer, AP.senderId = entityId, AP.dhPublicKey = dhPub, AP.queueMode = Nothing}
      crData = AP.ConnReqUriData {AP.crScheme = SSSimplex, AP.crAgentVRange = AP.supportedSMPAgentVRange, AP.crSmpQueues = queueUri :| [], AP.crClientData = Just $ T.pack "client \233"}
      e2eParams = CR.E2ERatchetParams CR.currentE2EEncryptVersion ratchetPub ratchetPub2 (Just $ CR.RKParamsProposed kemPub)
      e2eParamsUri = CR.E2ERatchetParamsUri CR.supportedE2EEncryptVRange ratchetPub ratchetPub2 (Just $ CR.RKParamsProposed kemPub)
      ratchetKeyId = AP.RatchetKeyId . SB.toShort $ testBytes 16
      invReq = AP.CRInvitationUri crData e2eParamsUri
      contactReq = AP.CRContactUri crData $ Just (ratchetKeyId, e2eParamsUri)
      shortLink = AP.CSLContact AP.SLSServer AP.CCTGroup smpServer . AP.LinkKey $ testBytes 32
      ownerAuth = AP.OwnerAuth {AP.ownerId = testBytes 12, AP.ownerKey = ownerPub, AP.authOwnerSig = C.sign' ownerPriv $ testBytes 44}
      contactData = AP.UserContactData {AP.direct = True, AP.owners = [ownerAuth], AP.relays = [shortLink], AP.userData = AP.UserLinkData $ testBytes 50, AP.ratchetKeys = Just (ratchetKeyId, e2eParamsUri)}
      message = SMP.Message msgId (MkSystemTime 1641032645 0) SMP.noMsgFlags . C.unsafeMaxLenBS $ testBytes 100
      padded n = orError $ C.pad (BB.bytes $ testBytes n) 100
      maxLenEncrypted n = C.cbEncryptMaxLenBS dhSecret nonce $ C.unsafeMaxLenBS @16 (testBytes n)
      transmissionBuilder :: SMP.ProtocolEncoding SMPVersion e c => Bool -> c -> SizedBuilder
      transmissionBuilder implySessId cmd = SMP.encodeTransmission (fixtureTHandleParams implySessId) (SMP.CorrId $ testBytes 24, SMP.EntityId . SB.toShort $ testBytes 24, cmd)
      transmission :: SMP.ProtocolEncoding SMPVersion e c => Bool -> c -> ByteString
      transmission implySessId = buildBytes . transmissionBuilder implySessId
      forAuth :: Bool -> SMP.Cmd -> [ByteString]
      forAuth implySessId cmd =
        let SMP.TransmissionForAuth {SMP.tForAuth, SMP.tToSend} = SMP.encodeTransmissionForAuth (fixtureTHandleParams implySessId) (SMP.CorrId $ testBytes 24, SMP.EntityId . SB.toShort $ testBytes 24, cmd)
         in [tForAuth, buildBytes tToSend]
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
    [ ("Char", bin 'x'),
      ("Bool True", bin True),
      ("Bool False", bin False),
      ("Word16", bin (0x1234 :: Word16)),
      ("Word32", bin (0x12345678 :: Word32)),
      ("Int64", bin int64),
      ("Int64 negative", bin (-2 :: Int64)),
      ("ByteString empty", bin ("" :: ByteString)),
      ("ByteString 255", bin $ testBytes 255),
      ("ShortByteString", bin . SB.toShort $ testBytes 100),
      ("Maybe Nothing", bin (Nothing :: Maybe ByteString)),
      ("Maybe Just", bin . Just $ testBytes 10),
      ("Tail", bin . Tail $ testBytes 300),
      ("Large", bin . Large $ testBytes 300),
      ("SystemTime", bin $ MkSystemTime 1641032645 123),
      ("Text", bin $ T.pack "text \233\8364"),
      ("String", bin ("string" :: String)),
      ("NonEmpty", bin ('a' :| "bc")),
      ("EncList", bin $ EncList [True, False]),
      ("tuple 2", bin ('a', True)),
      ("tuple 3", bin ('a', True, testBytes 3)),
      ("tuple 4", bin ('a', True, testBytes 3, int64)),
      ("tuple 5", bin ('a', True, testBytes 3, int64, Just 'b')),
      ("tuple 6", bin ('a', True, testBytes 3, int64, Just 'b', Large "large")),
      ("tuple 7", bin ('a', True, testBytes 3, int64, Just 'b', Large "large", 'c')),
      ("tuple 8", bin ('a', True, testBytes 3, int64, Just 'b', Large "large", 'c', Tail "tail")),
      ("smpEncodeList", buildBytes $ smpEncodeList ["a" :: ByteString, "bc"]),
      ("pad 0", padded 0),
      ("pad 98", padded 98),
      ("pad 99", padded 99),
      ("pad 65533", orError $ C.pad (BB.bytes $ testBytes 65533) 65535),
      ("pad 65534", orError $ C.pad (BB.bytes $ testBytes 65534) 65536),
      ("cbEncrypt", orError $ C.cbEncrypt dhSecret nonce (BB.bytes $ testBytes 50) 100),
      ("cbEncryptNoPad", C.cbEncryptNoPad dhSecret nonce $ testBytes 50),
      ("sbEncrypt", orError $ C.sbEncrypt sbKey nonce (BB.bytes $ testBytes 50) 100),
      ("cbEncryptMaxLenBS 0", maxLenEncrypted 0),
      ("cbEncryptMaxLenBS 16", maxLenEncrypted 16),
      ("cbEncryptMaxLenBS 17", maxLenEncrypted 17),
      ("cbAuthenticate", let C.CbAuthenticator s = C.cbAuthenticate dhPub dhPriv nonce (testBytes 50) in s),
      ("ClientMessage PHEmpty", bin . SMP.ClientMessage SMP.PHEmpty . Tail $ testBytes 50),
      ("ClientMessage PHConfirmation", bin . SMP.ClientMessage (SMP.PHConfirmation authPub) . TailBuilder . BB.bytes $ testBytes 50),
      ("ClientMsgEnvelope", bin . SMP.ClientMsgEnvelope (SMP.PubHeader SMP.currentSMPClientVersion $ Just dhPub) nonce $ testBytes 50),
      ("tEncodeBatch1", buildBytes $ SMP.tEncodeBatch1 True (Nothing, transmissionBuilder True SMP.OK)),
      ("IV", bin . C.IV $ testBytes 16),
      ("AuthTag", bin . C.AuthTag . AES.AuthTag . BA.convert $ testBytes 16),
      ("CbNonce", bin nonce),
      ("PublicKey X25519", bin dhPub),
      ("APublicAuthKey Ed25519", bin authPub),
      ("MsgHeader", bin CR.MsgHeader {CR.msgMaxVersion = CR.currentE2EEncryptVersion, CR.msgDHRs = ratchetPub, CR.msgKEM = Nothing, CR.msgPN = 7, CR.msgNs = 8}),
      ("ERR STORE", transmission True . SMP.ERR . SMP.STORE $ T.pack "store \233"),
      ("APrivHeader", bin $ AP.APrivHeader 5 (testBytes 32)),
      ("AgentMessage A_MSG 150", bin . AP.AgentMessage (AP.APrivHeader 5 $ testBytes 32) . AP.A_MSG $ testBytes 150),
      ("AgentMessage A_MSG 12000", bin . AP.AgentMessage (AP.APrivHeader 5 $ testBytes 32) . AP.A_MSG $ testBytes 12000),
      ("AgentMessage HELLO", bin $ AP.AgentMessage (AP.APrivHeader 1 "") AP.HELLO),
      ("AgentMessage A_RCVD", bin . AP.AgentMessage (AP.APrivHeader 6 $ testBytes 32) . AP.A_RCVD $ AP.AMessageReceipt 5 (testBytes 32) "info" :| []),
      ("AgentMessage EREADY", bin . AP.AgentMessage (AP.APrivHeader 7 $ testBytes 32) $ AP.EREADY 4),
      ("AgentConnInfo", bin . AP.AgentConnInfo $ testBytes 100),
      ("AgentConnInfoReply", bin . AP.AgentConnInfoReply (queueInfo AP.SMPQueueInfo SMP.currentSMPClientVersion :| []) $ testBytes 100),
      ("AgentRejection", bin . AP.AgentRejection $ testBytes 20),
      ("AgentServiceResponse", bin . AP.AgentServiceResponse $ testBytes 20),
      ("AgentMsgEnvelope", bin . AP.AgentMsgEnvelope AP.currentSMPAgentVersion . TailBuilder . BB.bytes $ testBytes 15000),
      ("AgentConfirmation", bin . AP.AgentConfirmation AP.currentSMPAgentVersion Nothing . Tail $ testBytes 1000),
      ("AgentInvitation", bin . AP.AgentInvitation AP.currentSMPAgentVersion invReq . Tail $ testBytes 100),
      ("AgentContactRequest", bin . AP.AgentContactRequest AP.currentSMPAgentVersion (CR.AE2ERatchetParams CR.SRKSProposed e2eParams) ratchetKeyId . Tail $ testBytes 100),
      ("AgentRatchetKey", bin . AP.AgentRatchetKey AP.currentSMPAgentVersion e2eParams . Tail $ testBytes 100),
      ("OwnerAuth", bin ownerAuth),
      ("ContactLinkData", bin $ AP.ContactLinkData AP.supportedSMPAgentVRange contactData),
      ("KEMPublicKey", bin kemPub),
      ("KEMSecretKey", bin kemSec),
      ("KEMCiphertext", bin kemCt),
      ("KEMSharedKey", bin kemSs),
      ("TransportError BLOCK", bin TEBadBlock),
      ("TransportError HANDSHAKE IDENTITY", bin $ TEHandshake IDENTITY),
      ("XFTPErrorType CMD", bin . XT.CMD $ SMP.SYNTAX),
      ("XFTPErrorType BLOCKED", bin . XT.BLOCKED $ SMP.BlockingInfo SMP.BRContent Nothing),
      ("str ConnectionRequestUri invitation", str invReq),
      ("str ConnectionRequestUri contact", str contactReq),
      ("str ConnShortLink", str shortLink),
      ("str E2ERatchetParamsUri", str e2eParamsUri),
      ("str StoreLogRecord SecureQueue", str $ SecureQueue entityId authPub),
      ("str StoreLogRecord DeleteQueue", str $ DeleteQueue entityId),
      ("str Message", str message),
      ("str MessageQuota", str . SMP.MessageQuota msgId $ MkSystemTime 1641032645 0),
      ("RLPItem string 300", bin . RLPBytes $ testBytes 300),
      ("RLPItem list 60", bin $ RLPList [RLPBytes $ testBytes 30, RLPBytes $ testBytes 30]),
      ("ConnReqUriData", bin crData),
      ("NTF command TCRN", proto ntfV . NP.NtfCmd NP.SToken $ NP.TCRN 20),
      ("NTF command SCHK", proto ntfV $ NP.NtfCmd NP.SSubscription NP.SCHK),
      ("NTF response NRTknId", proto ntfV $ NP.NRTknId entityId dhPub),
      ("NTF response NRErr", proto ntfV $ NP.NRErr SMP.AUTH),
      ("XFTP command FADD", proto XT.fileStorageTimeXFTPVersion . XP.FileCmd XP.SFSender $ XP.FADD (authPub :| [])),
      ("XFTP command FGET", proto XT.fileStorageTimeXFTPVersion . XP.FileCmd XP.SFRecipient $ XP.FGET dhPub),
      ("XFTP response FRSndIds", proto XT.fileStorageTimeXFTPVersion $ XP.FRSndIds entityId (entityId :| []) Nothing),
      ("XFTP response FRFile", proto XT.fileStorageTimeXFTPVersion $ XP.FRFile dhPub nonce),
      ("XFTP response FRErr", proto XT.fileStorageTimeXFTPVersion $ XP.FRErr XT.AUTH),
      ("XFTPClientHandshake", bin XT.XFTPClientHandshake {XT.xftpVersion = XT.fileStorageTimeXFTPVersion, XT.keyHash = C.KeyHash . SB.toShort $ testBytes 32, XT.entitlementProof = Nothing}),
      ("QueueInfo", bin QueueInfo {qiSnd = True, qiNtf = False, qiSub = Just QSub {qSubThread = QSubThread, qDelivered = Just $ T.pack "msg"}, qiSize = 3, qiMsg = Nothing}),
      ("str ServerStatsData", str smpStats),
      ("str FileServerStatsData", str xftpStats),
      ("str NLRv1", str . NLRv1 entityId $ MsgNtf msgId (MkSystemTime 1641032645 0) nonce (testBytes 100)),
      ("serializeCommand ACK", AP.serializeCommand . AP.ACK 5 . Just $ testBytes 20),
      ("serializeCommand LET", AP.serializeCommand . AP.LET (SB.toShort $ testBytes 12) $ testBytes 30),
      ("serializeCommand SWCH", AP.serializeCommand AP.SWCH)
    ]
      <> [ ("SMPQueueInfo " <> name, bin $ queueInfo AP.SMPQueueInfo v)
         | (name, v) <- [("v1", SMP.initialSMPClientVersion), ("v2", SMP.srvHostnamesSMPClientVersion), ("v3", SMP.sndAuthKeySMPClientVersion), ("v4", SMP.shortLinksSMPClientVersion)]
         ]
      <> [ ("batchTransmissions' " <> B.pack (show n), B.concat [buildBytes s | SMP.TBTransmissions s _ _ <- SMP.batchTransmissions' (fixtureTHandleParams True) $ L.fromList (replicate n (Right (Nothing, transmissionBuilder True (SMP.Cmd SMP.SRecipient SMP.SUB)), ()))])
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
