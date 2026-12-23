{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE ExplicitNamespaces #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE OverloadedLists #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}
{-# OPTIONS_GHC -Wno-orphans #-}
{-# OPTIONS_GHC -fno-warn-ambiguous-fields #-}

module AgentTests.ConnectionRequestTests
  ( connectionRequestTests,
    connReqData,
    queueAddr,
    testE2ERatchetParams12,
    contactConnRequest,
    invConnRequest,
  ) where

import AgentTests.EqInstances ()
import Control.Concurrent.STM (atomically)
import Control.Monad (forM_)
import Data.ByteString (ByteString)
import qualified Data.ByteString.Char8 as B
import Data.Either (isLeft)
import Network.HTTP.Types (urlEncode)
import Simplex.Messaging.Agent.Protocol
import qualified Simplex.Messaging.Crypto as C
import Simplex.Messaging.Crypto.Ratchet
import Simplex.Messaging.Crypto.SNTRUP761.Bindings (sntrup761Enc, sntrup761Keypair)
import Simplex.Messaging.Encoding
import Simplex.Messaging.Encoding.String
import Simplex.Messaging.Protocol (EntityId (..), ProtocolServer (..), QueueMode (..), currentSMPClientVersion, data VersionSMPC)
import Simplex.Messaging.ServiceScheme (ServiceScheme (..))
import Simplex.Messaging.Version
import Test.Hspec hiding (fit, it)
import Util

srv :: SMPServer
srv = SMPServer "smp.simplex.im,jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion" "5223" (C.KeyHash "\215m\248\251")

srv1 :: SMPServer
srv1 = SMPServer "smp.simplex.im" "5223" (C.KeyHash "\215m\248\251")

queueAddr :: SMPQueueAddress
queueAddr =
  SMPQueueAddress
    { smpServer = srv,
      senderId = EntityId "\223\142z\251",
      dhPublicKey = testDhKey,
      queueMode = Just QMMessaging
    }

queueAddrNoQM :: SMPQueueAddress
queueAddrNoQM = queueAddr {queueMode = Nothing}

queueAddrContact :: SMPQueueAddress
queueAddrContact = queueAddr {queueMode = Just QMContact}

queueAddr1 :: SMPQueueAddress
queueAddr1 = queueAddr {smpServer = srv1}

queueAddrNoPort :: SMPQueueAddress
queueAddrNoPort = queueAddr {smpServer = srv {port = ""}}

queueAddrNoPortNoQM :: SMPQueueAddress
queueAddrNoPortNoQM = queueAddrNoQM {smpServer = srv {port = ""}}

queueAddrNoPort1 :: SMPQueueAddress
queueAddrNoPort1 = queueAddr {smpServer = srv1 {port = ""}}

-- version range includes version 1 and it uses legacy encoding
queue :: SMPQueueUri
queue = SMPQueueUri (mkVersionRange (VersionSMPC 1) currentSMPClientVersion) queueAddr

queueNoQM :: SMPQueueUri
queueNoQM = SMPQueueUri (mkVersionRange (VersionSMPC 1) currentSMPClientVersion) queueAddrNoQM

queueContact :: SMPQueueUri
queueContact = SMPQueueUri (mkVersionRange (VersionSMPC 1) currentSMPClientVersion) queueAddrContact

queueStr :: ByteString
queueStr = "smp://1234-w==@smp.simplex.im:5223/3456-w==#/?v=1-4&dh=" <> url testDhKeyStr <> "&q=m&k=s" <> "&srv=jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion"

queueStrNoQM :: ByteString
queueStrNoQM = "smp://1234-w==@smp.simplex.im:5223/3456-w==#/?v=1-4&dh=" <> url testDhKeyStr <> "&srv=jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion"

queueStrContact :: ByteString
queueStrContact = "smp://1234-w==@smp.simplex.im:5223/3456-w==#/?v=1-4&dh=" <> url testDhKeyStr <> "&q=c" <> "&srv=jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion"

queue1 :: SMPQueueUri
queue1 = SMPQueueUri (mkVersionRange (VersionSMPC 1) currentSMPClientVersion) queueAddr1

queue1Str :: ByteString
queue1Str = "smp://1234-w==@smp.simplex.im:5223/3456-w==#/?v=1-4&dh=" <> url testDhKeyStr <> "&q=m&k=s"

queueV1 :: SMPQueueUri
queueV1 = SMPQueueUri (mkVersionRange (VersionSMPC 1) (VersionSMPC 1)) queueAddrNoQM

queueV1NoPort :: SMPQueueUri
queueV1NoPort = (queueV1 :: SMPQueueUri) {queueAddress = queueAddrNoPortNoQM}

-- version range 2-3 uses new encoding
-- it is fixed/changed in v5.8.2.
queueNew :: SMPQueueUri
queueNew = SMPQueueUri (mkVersionRange (VersionSMPC 2) currentSMPClientVersion) queueAddr

queueNewStr :: ByteString
queueNewStr = "smp://1234-w==@smp.simplex.im,jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion:5223/3456-w==#/?v=2-4&dh=" <> url testDhKeyStr <> "&q=m&k=s"

queueNewStr' :: ByteString
queueNewStr' = "smp://1234-w==@smp.simplex.im,jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion:5223/3456-w==#/?v=2-4&dh=" <> testDhKeyStr <> "&q=m&k=s"

queueNewNoPort :: SMPQueueUri
queueNewNoPort = (queueNew :: SMPQueueUri) {queueAddress = queueAddrNoPort}

queueNew1 :: SMPQueueUri
queueNew1 = SMPQueueUri (mkVersionRange (VersionSMPC 2) currentSMPClientVersion) queueAddr1

queueNew1Str :: ByteString
queueNew1Str = "smp://1234-w==@smp.simplex.im:5223/3456-w==#/?v=2-4&dh=" <> url testDhKeyStr <> "&q=m&k=s"

queueNew1NoPort :: SMPQueueUri
queueNew1NoPort = (queueNew1 :: SMPQueueUri) {queueAddress = queueAddrNoPort1}

testDhKey :: C.PublicKeyX25519
testDhKey = "MCowBQYDK2VuAyEAjiswwI3O/NlS8Fk3HJUW870EY2bAwmttMBsvRB9eV3o="

testDhKeyStr :: ByteString
testDhKeyStr = strEncode testDhKey

connReqData :: ConnReqUriData
connReqData =
  ConnReqUriData
    { crScheme = SSSimplex,
      crAgentVRange = supportedSMPAgentVRange,
      crSmpQueues = [queue],
      crClientData = Nothing
    }

connReqDataNoQM :: ConnReqUriData
connReqDataNoQM = connReqData {crSmpQueues = [queueNoQM]}

connReqDataContact :: ConnReqUriData
connReqDataContact = connReqData {crSmpQueues = [queueContact]}

connReqData1 :: ConnReqUriData
connReqData1 = connReqData {crSmpQueues = [queue1]}

connReqDataV1 :: ConnReqUriData
connReqDataV1 = connReqData {crAgentVRange = mkVersionRange (VersionSMPA 1) (VersionSMPA 1)}

connReqDataV6 :: ConnReqUriData
connReqDataV6 = connReqData {crAgentVRange = mkVersionRange (VersionSMPA 6) (VersionSMPA 6)}

connReqDataNew :: ConnReqUriData
connReqDataNew = connReqData {crSmpQueues = [queueNew]}

connReqDataNew1 :: ConnReqUriData
connReqDataNew1 = connReqData {crSmpQueues = [queueNew1]}

testDhPubKey :: C.PublicKeyX448
testDhPubKey = "MEIwBQYDK2VvAzkAmKuSYeQ/m0SixPDS8Wq8VBaTS1cW+Lp0n0h4Diu+kUpR+qXx4SDJ32YGEFoGFGSbGPry5Ychr6U="

testE2ERatchetParams :: RcvE2ERatchetParamsUri 'C.X448
testE2ERatchetParams = E2ERatchetParamsUri (mkVersionRange (VersionE2E 3) (VersionE2E 3)) testDhPubKey testDhPubKey Nothing

testE2ERatchetParamsStrUri :: ByteString
testE2ERatchetParamsStrUri = "v%3D3%26x3dh%3DMEIwBQYDK2VvAzkAmKuSYeQ_m0SixPDS8Wq8VBaTS1cW-Lp0n0h4Diu-kUpR-qXx4SDJ32YGEFoGFGSbGPry5Ychr6U%3D%2CMEIwBQYDK2VvAzkAmKuSYeQ_m0SixPDS8Wq8VBaTS1cW-Lp0n0h4Diu-kUpR-qXx4SDJ32YGEFoGFGSbGPry5Ychr6U%3D"

testE2ERatchetParams12 :: RcvE2ERatchetParamsUri 'C.X448
testE2ERatchetParams12 = E2ERatchetParamsUri supportedE2EEncryptVRange testDhPubKey testDhPubKey Nothing

connectionRequest :: AConnectionRequestUri
connectionRequest = ACR SCMInvitation invConnRequest

invConnRequest :: ConnectionRequestUri 'CMInvitation
invConnRequest = CRInvitationUri connReqData testE2ERatchetParams

connectionRequestNoQM :: AConnectionRequestUri
connectionRequestNoQM = ACR SCMInvitation $ CRInvitationUri connReqDataNoQM testE2ERatchetParams

connectionRequestContact :: AConnectionRequestUri
connectionRequestContact = ACR SCMContact $ CRContactUri connReqDataContact Nothing

connectionRequestV1 :: AConnectionRequestUri
connectionRequestV1 = ACR SCMInvitation $ CRInvitationUri connReqDataV1 testE2ERatchetParams

connectionRequest1 :: AConnectionRequestUri
connectionRequest1 = ACR SCMInvitation $ CRInvitationUri connReqData1 testE2ERatchetParams

connectionRequestNew :: AConnectionRequestUri
connectionRequestNew = ACR SCMInvitation $ CRInvitationUri connReqDataNew testE2ERatchetParams

connectionRequestNew1 :: AConnectionRequestUri
connectionRequestNew1 = ACR SCMInvitation $ CRInvitationUri connReqDataNew1 testE2ERatchetParams

contactAddress :: AConnectionRequestUri
contactAddress = ACR SCMContact $ contactConnRequest

contactConnRequest :: ConnectionRequestUri 'CMContact
contactConnRequest = CRContactUri connReqData Nothing

contactAddressDR :: AConnectionRequestUri
contactAddressDR = ACR SCMContact $ CRContactUri connReqData (Just (RatchetKeyId "0123456789abcdef", testE2ERatchetParams))

contactAddressV6 :: AConnectionRequestUri
contactAddressV6 = ACR SCMContact $ CRContactUri connReqDataV6 Nothing

contactAddressNew :: AConnectionRequestUri
contactAddressNew = ACR SCMContact $ CRContactUri connReqDataNew Nothing

connectionRequest2queues :: AConnectionRequestUri
connectionRequest2queues = ACR SCMInvitation $ CRInvitationUri connReqData {crSmpQueues = [queue, queue]} testE2ERatchetParams

connectionRequest2queuesNew :: AConnectionRequestUri
connectionRequest2queuesNew = ACR SCMInvitation $ CRInvitationUri connReqDataNew {crSmpQueues = [queueNew, queueNew]} testE2ERatchetParams

contactAddress2queues :: AConnectionRequestUri
contactAddress2queues = ACR SCMContact $ CRContactUri connReqData {crSmpQueues = [queue, queue]} Nothing

contactAddress2queuesNew :: AConnectionRequestUri
contactAddress2queuesNew = ACR SCMContact $ CRContactUri connReqDataNew {crSmpQueues = [queueNew, queueNew]} Nothing

connectionRequestClientDataEmpty :: AConnectionRequestUri
connectionRequestClientDataEmpty = ACR SCMInvitation $ CRInvitationUri connReqData {crClientData = Just "{}"} testE2ERatchetParams

contactAddressClientData :: AConnectionRequestUri
contactAddressClientData = ACR SCMContact $ CRContactUri connReqData {crClientData = Just "{\"type\":\"group_link\", \"group_link_id\":\"abc\"}"} Nothing

-- binary encoding is defined only for BinaryConnectionRequestUri; drop the address keys for the round-trip
aBinaryConnReq :: AConnectionRequestUri -> ABinaryConnectionRequestUri
aBinaryConnReq (ACR m cr) = ABCR m (binaryConnReq cr)

url :: ByteString -> ByteString
url = urlEncode True

(==#) :: (StrEncoding a, HasCallStack) => a -> ByteString -> Expectation
a ==# s = strEncode a `shouldBe` s

(#==) :: (StrEncoding a, Eq a, Show a, HasCallStack) => a -> ByteString -> Expectation
a #== s = strDecode s `shouldBe` Right a

(#==#) :: (StrEncoding a, Eq a, Show a, HasCallStack) => a -> ByteString -> Expectation
a #==# s = do
  a ==# s
  a #== s

connectionRequestTests :: Spec
connectionRequestTests =
  describe "connection request parsing / serializing" $ do
    it "should serialize and parse SMP queue URIs" $ do
      queue #==# queueStr
      queue #== ("smp://1234-w==@smp.simplex.im:5223/3456-w==#" <> testDhKeyStr <> "/?v=1-4&extra_param=abc&srv=jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion&q=m&k=s")
      queueNoQM #==# queueStrNoQM
      queueContact #==# queueStrContact
      queue1 #==# queue1Str
      queueNew #==# queueNewStr
      queueNew #== queueNewStr'
      queueNew1 #==# queueNew1Str
      queueNewNoPort #==# ("smp://1234-w==@smp.simplex.im,jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion/3456-w==#/?v=2-4&dh=" <> url testDhKeyStr <> "&q=m&k=s")
      queueNew1NoPort #==# ("smp://1234-w==@smp.simplex.im/3456-w==#/?v=2-4&dh=" <> url testDhKeyStr <> "&q=m&k=s")
      queueV1 #==# ("smp://1234-w==@smp.simplex.im:5223/3456-w==#/?v=1&dh=" <> url testDhKeyStr <> "&srv=jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion")
      queueV1 #== ("smp://1234-w==@smp.simplex.im,jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion:5223/3456-w==#" <> testDhKeyStr)
      queueV1 #== ("smp://1234-w==@smp.simplex.im:5223/3456-w==#/?extra_param=abc&v=1&dh=" <> testDhKeyStr <> "&srv=jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion")
      queueV1 #== ("smp://1234-w==@smp.simplex.im:5223/3456-w==#" <> testDhKeyStr <> "/?v=1&extra_param=abc&srv=jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion")
      queueV1NoPort #==# ("smp://1234-w==@smp.simplex.im/3456-w==#/?v=1&dh=" <> url testDhKeyStr <> "&srv=jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion")
      queueV1NoPort #== ("smp://1234-w==@smp.simplex.im/3456-w==#/?v=1-1&dh=" <> url testDhKeyStr <> "&srv=jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion")
      queueV1NoPort #== ("smp://1234-w==@smp.simplex.im,jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion/3456-w==#" <> testDhKeyStr)
    it "should serialize and parse connection invitations and contact addresses" $ do
      connectionRequest #==# ("simplex:/invitation#/?v=6-8&smp=" <> url queueStr <> "&e2e=" <> testE2ERatchetParamsStrUri)
      connectionRequest #== ("https://simplex.chat/invitation#/?v=6-8&smp=" <> url queueStr <> "&e2e=" <> testE2ERatchetParamsStrUri)
      connectionRequestNoQM #==# ("simplex:/invitation#/?v=6-8&smp=" <> url queueStrNoQM <> "&e2e=" <> testE2ERatchetParamsStrUri)
      connectionRequest1 #==# ("simplex:/invitation#/?v=6-8&smp=" <> url queue1Str <> "&e2e=" <> testE2ERatchetParamsStrUri)
      connectionRequest2queues #==# ("simplex:/invitation#/?v=6-8&smp=" <> url (queueStr <> ";" <> queueStr) <> "&e2e=" <> testE2ERatchetParamsStrUri)
      connectionRequestNew #==# ("simplex:/invitation#/?v=6-8&smp=" <> url queueNewStr <> "&e2e=" <> testE2ERatchetParamsStrUri)
      connectionRequestNew1 #==# ("simplex:/invitation#/?v=6-8&smp=" <> url queueNew1Str <> "&e2e=" <> testE2ERatchetParamsStrUri)
      connectionRequest2queuesNew #==# ("simplex:/invitation#/?v=6-8&smp=" <> url (queueNewStr <> ";" <> queueNewStr) <> "&e2e=" <> testE2ERatchetParamsStrUri)
      connectionRequestV1 #== ("https://simplex.chat/invitation#/?v=1&smp=" <> url queueStr <> "&e2e=" <> testE2ERatchetParamsStrUri)
      connectionRequestClientDataEmpty #==# ("simplex:/invitation#/?v=6-8&smp=" <> url queueStr <> "&e2e=" <> testE2ERatchetParamsStrUri <> "&data=" <> url "{}")
      contactAddress #==# ("simplex:/contact#/?v=6-8&smp=" <> url queueStr)
      contactAddressDR #==# ("simplex:/contact#/?v=6-8&smp=" <> url queueStr <> "&e2e=" <> testE2ERatchetParamsStrUri <> "&rk=MDEyMzQ1Njc4OWFiY2RlZg%3D%3D")
      contactAddress #== ("https://simplex.chat/contact#/?v=6-8&smp=" <> url queueStr)
      contactAddress2queues #==# ("simplex:/contact#/?v=6-8&smp=" <> url (queueStr <> ";" <> queueStr))
      contactAddressNew #==# ("simplex:/contact#/?v=6-8&smp=" <> url queueNewStr)
      contactAddress2queuesNew #==# ("simplex:/contact#/?v=6-8&smp=" <> url (queueNewStr <> ";" <> queueNewStr))
      contactAddressV6 #==# ("simplex:/contact#/?v=6&smp=" <> url queueStr)
      contactAddressV6 #== ("https://simplex.chat/contact#/?v=1&smp=" <> url queueStr) -- adjusted to v6
      contactAddressV6 #== ("https://simplex.chat/contact#/?v=1-2&smp=" <> url queueStr) -- adjusted to v6
      contactAddressV6 #== ("https://simplex.chat/contact#/?v=2-2&smp=" <> url queueStr)
      contactAddressClientData #==# ("simplex:/contact#/?v=6-8&smp=" <> url queueStr <> "&data=" <> url "{\"type\":\"group_link\", \"group_link_id\":\"abc\"}")
    it "should reject KEM ciphertext without KEM key in e2e params" $
      strDecode @(RcvE2ERatchetParamsUri 'C.X448) (strEncode testE2ERatchetParams <> "&kem_ct=" <> strEncode (B.replicate 1039 '\0'))
        `shouldSatisfy` isLeft
    it "should serialize / parse queue address, connection invitations and contact addresses as binary" $ do
      smpEncodingTest queue
      smpEncodingTest queueNoQM -- this passes, no queue mode patch in SMPQueueUri encoding
      -- smpEncodingTest queueContact -- this fails until SMP client min version is >= sndAuthKeySMPClientVersion
      smpEncodingTest queue1
      smpEncodingTest queueNew
      smpEncodingTest queueNew1
      smpEncodingTest queueNewNoPort
      smpEncodingTest queueNew1NoPort
      smpEncodingTest queueV1
      smpEncodingTest queueV1NoPort
      smpEncodingTest (aBinaryConnReq connectionRequest)
      -- smpEncodingTest connectionRequestNoQM -- this fails, because of queue mode patch
      smpEncodingTest (aBinaryConnReq connectionRequestContact) -- this passes because of queue mode patch in ConnReqUriData encoding
      smpEncodingTest (aBinaryConnReq connectionRequest1)
      smpEncodingTest (aBinaryConnReq connectionRequest2queues)
      smpEncodingTest (aBinaryConnReq connectionRequestNew)
      smpEncodingTest (aBinaryConnReq connectionRequestNew1)
      smpEncodingTest (aBinaryConnReq connectionRequest2queuesNew)
      smpEncodingTest (aBinaryConnReq connectionRequestClientDataEmpty)
      smpEncodingTest (aBinaryConnReq contactAddress)
      smpEncodingTest (aBinaryConnReq contactAddress2queues)
      smpEncodingTest (aBinaryConnReq contactAddressNew)
      smpEncodingTest (aBinaryConnReq contactAddress2queuesNew)
      smpEncodingTest (aBinaryConnReq contactAddressV6)
      smpEncodingTest (aBinaryConnReq contactAddressClientData)
    it "should serialize / parse short links" $ do
      CSLContact SLSServer CCTContact srv (LinkKey "0123456789abcdef0123456789abcdef") #==# "https://smp.simplex.im/a#MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY?h=jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion&p=5223&c=1234-w"
      CSLContact SLSServer CCTGroup srv (LinkKey "0123456789abcdef0123456789abcdef") #==# "https://smp.simplex.im/g#MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY?h=jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion&p=5223&c=1234-w"
      CSLContact SLSServer CCTContact shortSrv (LinkKey "0123456789abcdef0123456789abcdef") #==# "https://smp.simplex.im/a#MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY"
      CSLInvitation SLSServer srv (EntityId "0123456789abcdef01234567") (LinkKey "0123456789abcdef0123456789abcdef") #==# "https://smp.simplex.im/i#MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3/MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY?h=jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion&p=5223&c=1234-w"
      CSLInvitation SLSServer shortSrv (EntityId "0123456789abcdef01234567") (LinkKey "0123456789abcdef0123456789abcdef") #==# "https://smp.simplex.im/i#MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3/MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY"
      CSLContact SLSSimplex CCTContact srv (LinkKey "0123456789abcdef0123456789abcdef") #==# "simplex:/a#MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY?h=smp.simplex.im%2Cjjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion&p=5223&c=1234-w"
      CSLContact SLSSimplex CCTGroup srv (LinkKey "0123456789abcdef0123456789abcdef") #==# "simplex:/g#MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY?h=smp.simplex.im%2Cjjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion&p=5223&c=1234-w"
      CSLContact SLSSimplex CCTContact shortSrv (LinkKey "0123456789abcdef0123456789abcdef") #==# "simplex:/a#MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY?h=smp.simplex.im"
      CSLInvitation SLSSimplex srv (EntityId "0123456789abcdef01234567") (LinkKey "0123456789abcdef0123456789abcdef") #==# "simplex:/i#MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3/MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY?h=smp.simplex.im%2Cjjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion&p=5223&c=1234-w"
      CSLInvitation SLSSimplex shortSrv (EntityId "0123456789abcdef01234567") (LinkKey "0123456789abcdef0123456789abcdef") #==# "simplex:/i#MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3/MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY?h=smp.simplex.im"
    it "should parse simplex: links without the slash after the scheme" $ do
      let channel = CSLContact SLSSimplex CCTChannel shortSrv (LinkKey "0123456789abcdef0123456789abcdef")
          name = SimplexNameInfo NTPublicGroup (SimplexDomain TLDSimplex "alice" [])
      contactAddress #== ("simplex:contact#/?v=6-8&smp=" <> url queueStr)
      connectionRequest #== ("simplex:invitation#/?v=6-8&smp=" <> url queueStr <> "&e2e=" <> testE2ERatchetParamsStrUri)
      channel #==# "simplex:/c#MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY?h=smp.simplex.im"
      channel #== "simplex:c#MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY?h=smp.simplex.im"
      name #== "simplex:/name#alice.simplex"
      name #== "simplex:name#alice.simplex"
      (strDecode "https://simplex.chat/name#alice.simplex" :: Either String SimplexNameInfo) `shouldSatisfy` isLeft
      (strDecode "simplex:namealice" :: Either String SimplexNameInfo) `shouldSatisfy` isLeft
    it "should shorten / restore short links" $ do
      let contact = CSLContact SLSServer CCTContact
      shortenShortLink [srv] (contact srv (LinkKey "0123456789abcdef0123456789abcdef"))
        `shouldBe` contact shortSrv (LinkKey "0123456789abcdef0123456789abcdef")
      -- won't shorten link that uses only onion host from preset server
      shortenShortLink [srv] (contact srvOnion (LinkKey "0123456789abcdef0123456789abcdef"))
        `shouldBe` contact srvOnion (LinkKey "0123456789abcdef0123456789abcdef")
      -- will shorten link that uses only public host from preset server
      shortenShortLink [srv] (contact srv1 (LinkKey "0123456789abcdef0123456789abcdef"))
        `shouldBe` contact shortSrv (LinkKey "0123456789abcdef0123456789abcdef")
      shortenShortLink [srv] (contact srv2 (LinkKey "0123456789abcdef0123456789abcdef"))
        `shouldBe` contact srv2 (LinkKey "0123456789abcdef0123456789abcdef")
      restoreShortLink [srv] (contact shortSrv (LinkKey "0123456789abcdef0123456789abcdef"))
        `shouldBe` contact srv (LinkKey "0123456789abcdef0123456789abcdef")
      -- won't change link that has only public host of preset server with keyhash
      restoreShortLink [srv] (contact srv1 (LinkKey "0123456789abcdef0123456789abcdef"))
        `shouldBe` contact srv1 (LinkKey "0123456789abcdef0123456789abcdef")
      restoreShortLink [srv2] (contact shortSrv (LinkKey "0123456789abcdef0123456789abcdef"))
        `shouldBe` contact shortSrv (LinkKey "0123456789abcdef0123456789abcdef")
      restoreShortLink [srv] (contact srv2 (LinkKey "0123456789abcdef0123456789abcdef"))
        `shouldBe` contact srv2 (LinkKey "0123456789abcdef0123456789abcdef")
      Right (lnk :: ConnShortLink 'CMContact) <- pure $ strDecode "https://localhost/a#4AkRDmhf64tdRlN406g8lJRg5OCmhD6ynIhi6glOcCM?p=7001&c=LcJUMfVhwD8yxjAiSaDzzGF3-kLG4Uh0Fl_ZIjrRwjI"
      Right (lnk' :: ConnShortLink 'CMContact) <- pure $ strDecode "https://localhost/a#4AkRDmhf64tdRlN406g8lJRg5OCmhD6ynIhi6glOcCM"
      let presetSrv :: SMPServer = "smp://LcJUMfVhwD8yxjAiSaDzzGF3-kLG4Uh0Fl_ZIjrRwjI=@localhost:7001"
      shortenShortLink [presetSrv] lnk `shouldBe` lnk'
      restoreShortLink [presetSrv] lnk' `shouldBe` lnk
      Right (inv :: ConnShortLink 'CMInvitation) <- pure $ strDecode "https://localhost/i#tnUaHYp8saREmyEHR93SBpl8ySHBchOt/LJ1ZQUzxH9Udb0jw5wmJACv5o6oe8e7BsX_hUCUMTSY?p=7001&c=LcJUMfVhwD8yxjAiSaDzzGF3-kLG4Uh0Fl_ZIjrRwjI"
      Right (inv' :: ConnShortLink 'CMInvitation) <- pure $ strDecode "https://localhost/i#tnUaHYp8saREmyEHR93SBpl8ySHBchOt/LJ1ZQUzxH9Udb0jw5wmJACv5o6oe8e7BsX_hUCUMTSY"
      shortenShortLink [presetSrv] inv `shouldBe` inv'
      restoreShortLink [presetSrv] inv' `shouldBe` inv
    it "should serialize and parse service RPC agent messages" $ do
      let qInfo = SMPQueueInfo currentSMPClientVersion queueAddr
      smpEncodingTest $ AgentServiceRequest [qInfo] Nothing "service request payload"
      smpEncodingTest $ AgentServiceResponse "service response payload"
      smpEncodingTest $ AgentRejection "rejected: not allowed"
    it "should serialize and parse ratchet key info" $ do
      smpDecode "R" `shouldBe` Right (AgentRatchetInfo RatchetInfo {answeredKeyHash = Nothing, infoMaxVersion = Nothing})
      smpDecode "R1\3abcd" `shouldBe` Right (AgentRatchetInfo RatchetInfo {answeredKeyHash = Just "abc", infoMaxVersion = Nothing})
      smpDecode "R1\3abc\0\4def" `shouldBe` Right (AgentRatchetInfo RatchetInfo {answeredKeyHash = Just "abc", infoMaxVersion = Just (VersionE2E 4)})
      smpDecode "R0\0\4" `shouldBe` Right (AgentRatchetInfo RatchetInfo {answeredKeyHash = Nothing, infoMaxVersion = Just (VersionE2E 4)})
      smpEncodingTest $ AgentRatchetInfo RatchetInfo {answeredKeyHash = Just "0123456789abcdef0123456789abcdef", infoMaxVersion = Nothing}
      smpEncodingTest $ AgentRatchetInfo RatchetInfo {answeredKeyHash = Just "0123456789abcdef0123456789abcdef", infoMaxVersion = Just (VersionE2E 4)}
      smpEncodingTest $ AgentRatchetInfo RatchetInfo {answeredKeyHash = Nothing, infoMaxVersion = Just (VersionE2E 3)}
      smpEncode (AgentRatchetInfo RatchetInfo {answeredKeyHash = Just "abc", infoMaxVersion = Just (VersionE2E 4)}) `shouldBe` "R1\3abc\0\4"
    it "should serialize and parse kept offers" $ do
      smpEncodingTest $ KORange $ mkVersionRange (VersionE2E 3) (VersionE2E 4)
      smpEncodingTest $ KOInvitation invConnRequest
      smpEncodingTest $ KOKeyMessage $ RatchetKeyMessage (E2ERatchetParams (VersionE2E 3) testDhPubKey testDhPubKey Nothing) (VersionE2E 4)
    it "should serialize and parse setup transcripts" $ do
      g <- C.newRandom
      (kemKey, _) <- sntrup761Keypair g
      (kemCt, _) <- sntrup761Enc g kemKey
      let acceptedReply = AE2ERatchetParams SRKSAccepted $ E2ERatchetParams (VersionE2E 4) testDhPubKey testDhPubKey (Just $ RKParamsAccepted kemCt kemKey)
      transcriptEncodingTest $ ConnectTranscript (invitationOffer invConnRequest) testReply
      transcriptEncodingTest $ ConnectTranscript (invitationOffer invConnRequest) acceptedReply
      transcriptEncodingTest $ ConnectTranscript (addressOffer connReqData (RatchetKeyId "key", testE2ERatchetParams)) testReply
      transcriptEncodingTest $ RenegotiationTranscript (keyMessage $ VersionE2E 4) (keyMessage $ VersionE2E 3)
      transcriptEncodingTest $ RenegotiationTranscript (RatchetKeyMessage (E2ERatchetParams (VersionE2E 3) testDhPubKey testDhPubKey (Just $ RKParamsProposed kemKey)) (VersionE2E 4)) (keyMessage $ VersionE2E 4)
    it "should hash renegotiations that differ in a maximum version or in the order of key messages differently" $ do
      g <- C.newRandom
      dhKey' <- fst <$> atomically (C.generateKeyPair g)
      let hashOf offerMsg replyMsg = (\(TranscriptHash h) -> h) $ transcriptHash $ RenegotiationTranscript offerMsg replyMsg
          otherMsg = RatchetKeyMessage (E2ERatchetParams (VersionE2E 3) dhKey' testDhPubKey Nothing) (VersionE2E 4)
          base = hashOf (keyMessage $ VersionE2E 4) otherMsg
      forM_ @[]
        [ hashOf (keyMessage $ VersionE2E 3) otherMsg,
          hashOf (keyMessage $ VersionE2E 4) (RatchetKeyMessage (E2ERatchetParams (VersionE2E 3) dhKey' testDhPubKey Nothing) (VersionE2E 3)),
          hashOf otherMsg (keyMessage $ VersionE2E 4)
        ]
        (`shouldNotBe` base)
    it "should hash setups that differ in any field of the offer or the reply differently" $ do
      g <- C.newRandom
      dhKey' <- fst <$> atomically (C.generateKeyPair g)
      (kemKey, _) <- sntrup761Keypair g
      (kemCt, _) <- sntrup761Enc g kemKey
      let hashOf offer r = (\(TranscriptHash h) -> h) $ transcriptHash $ ConnectTranscript offer r
          offerWith crData e2eParams = invitationOffer $ CRInvitationUri crData e2eParams
          withQueue q = connReqData {crSmpQueues = [q]}
          withAddr a = withQueue $ SMPQueueUri (mkVersionRange (VersionSMPC 1) currentSMPClientVersion) a
          addr s sndId dhKey = withAddr SMPQueueAddress {smpServer = s, senderId = sndId, dhPublicKey = dhKey, queueMode = Just QMMessaging}
          e2eParams vr kem_ = E2ERatchetParamsUri vr testDhPubKey testDhPubKey kem_
          reply = AE2ERatchetParams SRKSProposed . E2ERatchetParams (VersionE2E 4) testDhPubKey testDhPubKey
          base = hashOf (offerWith connReqData testE2ERatchetParams) testReply
      hashOf (offerWith (addr srv (EntityId "\223\142z\251") testDhKey) testE2ERatchetParams) testReply `shouldBe` base
      hashOf (offerWith (withQueue queueNew) testE2ERatchetParams) testReply `shouldBe` base
      hashOf (offerWith (withQueue queue1) testE2ERatchetParams) testReply `shouldBe` base
      let keySet = (RatchetKeyId "key", testE2ERatchetParams)
      hashOf (addressOffer (withAddr queueAddrNoQM) keySet) testReply `shouldBe` hashOf (addressOffer (withAddr queueAddrContact) keySet) testReply
      forM_ @[]
        [ hashOf (offerWith (withQueue queueV1) testE2ERatchetParams) testReply,
          hashOf (offerWith (addr srv (EntityId "other") testDhKey) testE2ERatchetParams) testReply,
          hashOf (offerWith (addr srv (EntityId "\223\142z\251") dhKey') testE2ERatchetParams) testReply,
          hashOf (offerWith (addr (SMPServer "smp.simplex.im" "5223" (C.KeyHash "other")) (EntityId "\223\142z\251") testDhKey) testE2ERatchetParams) testReply,
          hashOf (offerWith (withAddr queueAddrNoQM) testE2ERatchetParams) testReply,
          hashOf (offerWith connReqData {crClientData = Just "data"} testE2ERatchetParams) testReply,
          hashOf (offerWith connReqData $ e2eParams (mkVersionRange (VersionE2E 3) (VersionE2E 4)) Nothing) testReply,
          hashOf (offerWith connReqData $ e2eParams (versionToRange $ VersionE2E 3) (Just $ RKParamsProposed kemKey)) testReply,
          hashOf (addressOffer connReqData (RatchetKeyId "key", testE2ERatchetParams)) testReply,
          hashOf (offerWith connReqData testE2ERatchetParams) (reply $ Just $ RKParamsProposed kemKey),
          hashOf (offerWith connReqData testE2ERatchetParams) (AE2ERatchetParams SRKSProposed $ E2ERatchetParams (VersionE2E 3) testDhPubKey testDhPubKey Nothing),
          hashOf (offerWith connReqData testE2ERatchetParams) (AE2ERatchetParams SRKSAccepted $ E2ERatchetParams (VersionE2E 4) testDhPubKey testDhPubKey (Just $ RKParamsAccepted kemCt kemKey))
        ]
        (`shouldNotBe` base)
  where
    transcriptEncodingTest :: HasCallStack => SetupTranscript -> Expectation
    transcriptEncodingTest t = (smpEncode <$> smpDecode @SetupTranscript (smpEncode t)) `shouldBe` Right (smpEncode t)
    testReply :: SndE2ERatchetParams 'C.X448
    testReply = AE2ERatchetParams SRKSProposed $ E2ERatchetParams (VersionE2E 4) testDhPubKey testDhPubKey Nothing
    keyMessage :: VersionE2E -> RatchetKeyMessage
    keyMessage = RatchetKeyMessage (E2ERatchetParams (VersionE2E 3) testDhPubKey testDhPubKey Nothing)
    smpEncodingTest :: (Encoding a, Eq a, Show a, HasCallStack) => a -> Expectation
    smpEncodingTest a = smpDecode (smpEncode a) `shouldBe` Right a

shortSrv :: SMPServer
shortSrv = SMPServer "smp.simplex.im" "" (C.KeyHash "")

srvOnion :: SMPServer
srvOnion = SMPServer "jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion" "" (C.KeyHash "\215m\248\251")

srv2 :: SMPServer
srv2 = SMPServer "smp2.simplex.im,jjbyvoemxysm7qxap7m5d5m35jzv5qq6gnlv7s4rsn7tdwwmuqciwpid.onion" "" (C.KeyHash "\215m\248\251")
