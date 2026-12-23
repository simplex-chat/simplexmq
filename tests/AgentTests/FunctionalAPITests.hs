{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE CPP #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE ExplicitNamespaces #-}
{-# LANGUAGE FlexibleContexts #-}
{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE InstanceSigs #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE NumericUnderscores #-}
{-# LANGUAGE OverloadedLists #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE PatternSynonyms #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TupleSections #-}
{-# LANGUAGE TypeApplications #-}
{-# OPTIONS_GHC -Wno-orphans #-}

module AgentTests.FunctionalAPITests
  ( functionalAPITests,
    functionalAPITimingTests,
    testServerMatrix2,
    withAgentClientsCfg2,
    withAgentClientsCfgServers2,
    getSMPAgentClient',
    withAgent,
    withAgentClients2,
    withAgentClients3,
    makeConnection,
    exchangeGreetings,
    switchComplete,
    fastSwitchComplete,
    createConnection,
    joinConnection,
    allowConnection,
    subscribeConnection,
    sendMessage,
    ackMessage,
    runRight,
    runRight_,
    inAnyOrder,
    get,
    get',
    rfGet,
    sfGet,
    nGet,
    pGet,
    getInAnyOrder,
    withUP,
    ackGetNext,
    (##>),
    (=##>),
    data CON,
    data CONF,
    data INFO,
    data REQ,
    data Msg,
    data Msg',
    data SENT,
    agentCfgVPrevPQ,
    agentCfgV7,
    testServerInformation,
#if defined(dbPostgres)
    workItemReadTests,
    connectionDeletionTests,
#endif
  )
where

import AgentTests.ConnectionRequestTests (connReqData, queueAddr, testE2ERatchetParams12)
import AgentTests.EqInstances ()
import Control.Concurrent (forkIO, killThread, threadDelay)
import Control.Monad
import Control.Monad.Except
import Control.Monad.Reader
import Crypto.Error (throwCryptoError)
import qualified Crypto.PubKey.Curve25519 as X25519
import Data.Bifunctor (first)
import qualified Data.ByteString.Base64 as B64
import Data.ByteString.Char8 (ByteString)
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Short as SB
import Data.Either (partitionEithers)
import Data.Int (Int64)
import Data.List (find, isInfixOf, isPrefixOf, isSuffixOf)
import Data.List.NonEmpty (NonEmpty (..))
import qualified Data.Map as M
import Data.Maybe (isJust, isNothing)
import qualified Data.Set as S
import Data.String (fromString)
import qualified Data.Text as T
import Data.Text.Encoding (decodeLatin1)
import qualified Data.Text.IO as T
import Data.Time.Clock (diffUTCTime, getCurrentTime)
import Data.Time.Clock.System (SystemTime (..), getSystemTime)
import Data.Tuple (swap)
import Data.Type.Equality (testEquality, (:~:) (Refl))
import Data.Word (Word16)
import qualified Data.X509.CertificateStore as XS
import GHC.Stack (withFrozenCallStack)
import SMPAgentClient
import SMPClient
import Simplex.Messaging.Agent hiding (acceptContact, createConnection, getConnShortLink, joinConnection, sendMessage, setConnShortLink)
import qualified Simplex.Messaging.Agent as A
import Simplex.Messaging.Agent.Client (AgentOpState (..), ProtocolTestFailure (..), ProtocolTestStep (..), ServerQueueInfo (..), UserNetworkInfo (..), UserNetworkType (..), sendAgentMessage, waitForUserNetwork)
import Simplex.Messaging.Agent.Env.SQLite (AgentConfig (..), Env (..), InitialAgentServers (..), createAgentStore)
import Simplex.Messaging.Agent.Protocol hiding (CON, CONF, INFO, REQ, SENT)
import qualified Simplex.Messaging.Agent.Protocol as A
import Simplex.Messaging.Agent.Store (AgentCommand (AInternalCommand), Connection' (..), InternalCommand (ICAllowSecure, ICDuplexSecure), SomeConn' (..), StoredRcvQueue (..), StoredSndQueue (..))
import Simplex.Messaging.Agent.Store.AgentStore (createCommand, deleteRatchetKeyHashesExpired, deleteSndMsgsExpired, getConn, getConnIds, getRatchetX3dhKeys, setKeptOffer)
import Simplex.Messaging.Agent.Store.Common (DBStore (..), withTransaction)
import Simplex.Messaging.Agent.Store.Interface
import qualified Simplex.Messaging.Agent.Store.DB as DB
import Simplex.Messaging.Agent.Store.Shared (MigrationConfig (..), MigrationConfirmation (..), MigrationError (..))
import Simplex.Messaging.Client (data NRMInteractive, NetworkConfig (..), NetworkTimeout (..), ProtocolClientConfig (..), TransportSessionMode (..), defaultClientConfig, defaultSMPClientConfig, getProtocolClient, sendSMPMessage)
import qualified Simplex.Messaging.Crypto as C
import Simplex.Messaging.Crypto.File (CryptoFile (..))
import Simplex.Messaging.Crypto.Ratchet (InitialKeys (..), PQEncryption (..), PQSupport (..), data IKPQOff, data IKPQOn, data PQEncOff, data PQEncOn, data PQSupportOff, data PQSupportOn)
import qualified Simplex.Messaging.Crypto.Ratchet as CR
import Simplex.Messaging.Encoding
import Simplex.Messaging.Encoding.String
import Simplex.Messaging.Protocol (BasicAuth, ErrorType (..), MsgBody, NetworkError (..), ProtocolServer (..), SubscriptionMode (..), supportedSMPClientVRange)
import qualified Simplex.Messaging.Protocol as SMP
import Simplex.Messaging.Protocol.Types
import Simplex.Messaging.Server.Env.STM (AStoreType (..), ServerConfig (..), ServerStoreCfg (..), StorePaths (..))
import Simplex.Messaging.Server.Expiration
import Simplex.Messaging.Server.Information (ServerPublicInfo (..))
import Simplex.Messaging.Server.MsgStore.Types (SMSType (..), SQSType (..))
import Simplex.Messaging.Server.QueueStore.QueueInfo
import Simplex.Messaging.Server.StoreLog (StoreLogRecord (..))
import Simplex.Messaging.Transport (ASrvTransport, SMPVersion, VersionSMP, currentServerSMPRelayVersion, minClientSMPRelayVersion, minServerSMPRelayVersion, alpnSupportedSMPHandshakes)
import Simplex.Messaging.Transport.Server (ServerCredentials (..), TransportServerConfig (..))
import Simplex.Messaging.Util (bshow, diffToMicroseconds)
import Simplex.Messaging.Version (VersionRange (..))
import qualified Simplex.Messaging.Version as V
import Simplex.Messaging.Version.Internal (Version (..))
import System.Directory (copyFile, removeFile, renameFile)
import System.FilePath ((</>))
import Test.Hspec hiding (fit, it)
import UnliftIO
import Util
import XFTPClient (testXFTPServer, withXFTPServerThreadOn)

#if defined(dbPostgres)
import Database.PostgreSQL.Simple (Only (..), Query)
import Fixtures
import Simplex.Messaging.Agent.Client (withStoreIsolation', withWork, withWorkItems)
import Simplex.Messaging.Agent.Env.SQLite (AM)
import Simplex.Messaging.Agent.Store (AgentCommand (AClientCommand), InternalId (..))
import Simplex.Messaging.Agent.Store.AgentStore (createNtfSubscription, createServer, createSndFile, deleteConn, deleteSndMsgDelivery, getNextNtfSubNTFActions, getNextNtfSubSMPActions, getNextSndFileToPrepare, getPendingServerCommand, startPreparedSndFile)
import Simplex.Messaging.Agent.Store.Common (IsolationLevel (..))
import Simplex.Messaging.Agent.Store.Entity (DBEntityId' (..))
import Simplex.Messaging.Notifications.Types (NtfAgentSubStatus (NASNew), NtfSubAction (NSANtf, NSASMP), NtfSubNTFAction (NSACreate), NtfSubSMPAction (NSASmpKey), newNtfSubscription)
#endif
#if defined(dbServerPostgres)
import qualified Database.PostgreSQL.Simple as PSQL
import qualified Simplex.Messaging.Agent.Store.Postgres as Postgres
import qualified Simplex.Messaging.Agent.Store.Postgres.Common as Postgres
import Simplex.Messaging.Server.MsgStore.Postgres (PostgresQueue)
import Simplex.Messaging.Server.QueueStore.Postgres
import Simplex.Messaging.Server.QueueStore.Postgres.Migrations
import Simplex.Messaging.Server.QueueStore.Types (QueueStoreClass (..))
#endif

type AEntityTransmission e = (ACorrId, ConnId, AEvent e)

-- deriving instance Eq (ValidFileDescription p)

shouldRespond :: (HasCallStack, MonadUnliftIO m, Eq a, Show a) => m a -> a -> m ()
a `shouldRespond` r = withFrozenCallStack $ withTimeout a (`shouldBe` r)

(##>) :: (HasCallStack, MonadUnliftIO m) => m (AEntityTransmission e) -> AEntityTransmission e -> m ()
a ##> t = a `shouldRespond` t

(=##>) :: (Show a, HasCallStack, MonadUnliftIO m) => m a -> (HasCallStack => a -> Bool) -> m ()
a =##> p =
  withTimeout a $ \r -> do
    unless (p r) $ liftIO $ putStrLn $ "value failed predicate: " <> show r
    r `shouldSatisfy` p

withTimeout :: (HasCallStack, MonadUnliftIO m) => m a -> (HasCallStack => a -> Expectation) -> m ()
withTimeout a test =
  timeout 10_000000 a >>= \case
    Nothing -> error "operation timed out"
    Just t -> liftIO $ test t

get :: (MonadIO m, HasCallStack) => AgentClient -> m (AEntityTransmission 'AEConn)
get c = withFrozenCallStack $ get' @'AEConn c

rfGet :: (MonadIO m, HasCallStack) => AgentClient -> m (AEntityTransmission 'AERcvFile)
rfGet c = withFrozenCallStack $ get' @'AERcvFile c

sfGet :: (MonadIO m, HasCallStack) => AgentClient -> m (AEntityTransmission 'AESndFile)
sfGet c = withFrozenCallStack $ get' @'AESndFile c

nGet :: (MonadIO m, HasCallStack) => AgentClient -> m (AEntityTransmission 'AENone)
nGet c = withFrozenCallStack $ get' @'AENone c

get' :: forall e m. (MonadIO m, AEntityI e, HasCallStack) => AgentClient -> m (AEntityTransmission e)
get' c = withFrozenCallStack $ do
  (corrId, connId, AEvt e cmd) <- pGet c
  case testEquality e (sAEntity @e) of
    Just Refl -> pure (corrId, connId, cmd)
    _ -> error $ "unexpected command " <> show cmd

pGet :: forall m. MonadIO m => AgentClient -> m ATransmission
pGet c = pGet' c True

pGet' :: forall m. MonadIO m => AgentClient -> Bool -> m ATransmission
pGet' c skipWarn = do
  t@(_, _, AEvt _ cmd) <- atomically (readTBQueue $ subQ c)
  case cmd of
    CONNECT {} -> pGet c
    DISCONNECT {} -> pGet c
    ERR (BROKER _ (NETWORK _)) -> pGet c
    MWARN {} | skipWarn -> pGet c
    RFWARN {} | skipWarn -> pGet c
    SFWARN {} | skipWarn -> pGet c
    _ -> pure t

waitDisconnected :: HasCallStack => AgentClient -> IO ()
waitDisconnected c =
  timeout 5000000 (atomically $ readTBQueue $ subQ c) >>= \case
    Just (_, _, AEvt SAENone (CONNECT _ _)) -> waitDisconnected c
    Just (_, _, AEvt SAENone (DISCONNECT _ _)) -> pure ()
    r -> error $ "expected DISCONNECT, received " <> show r

pattern CONF :: ConfirmationId -> [SMPServer] -> ConnInfo -> AEvent e
pattern CONF conId srvs connInfo <- A.CONF conId PQSupportOn srvs connInfo

pattern INFO :: ConnInfo -> AEvent 'AEConn
pattern INFO connInfo = A.INFO PQSupportOn connInfo

pattern REQ :: InvitationId -> NonEmpty SMPServer -> ConnInfo -> AEvent e
pattern REQ invId srvs connInfo <- A.REQ invId PQSupportOn srvs connInfo _ _

pattern CON :: AEvent 'AEConn
pattern CON = A.CON PQEncOn

pattern Msg :: MsgBody -> AEvent e
pattern Msg msgBody <- MSG MsgMeta {integrity = MsgOk, pqEncryption = PQEncOn} _ msgBody

pattern Msg' :: AgentMsgId -> PQEncryption -> MsgBody -> AEvent e
pattern Msg' aMsgId pq msgBody <- MSG MsgMeta {integrity = MsgOk, recipient = (aMsgId, _), pqEncryption = pq} _ msgBody

pattern MsgErr :: AgentMsgId -> MsgErrorType -> MsgBody -> AEvent 'AEConn
pattern MsgErr msgId err msgBody <- MSG MsgMeta {recipient = (msgId, _), integrity = MsgError err} _ msgBody

pattern MsgErr' :: AgentMsgId -> MsgErrorType -> PQEncryption -> MsgBody -> AEvent 'AEConn
pattern MsgErr' msgId err pq msgBody <- MSG MsgMeta {recipient = (msgId, _), integrity = MsgError err, pqEncryption = pq} _ msgBody

pattern SENT :: AgentMsgId -> AEvent 'AEConn
pattern SENT msgId = A.SENT msgId Nothing

pattern Rcvd :: AgentMsgId -> AEvent 'AEConn
pattern Rcvd agentMsgId <- RCVD MsgMeta {integrity = MsgOk} [MsgReceipt {agentMsgId, msgRcptStatus = MROk}]

pattern Rcvd' :: AgentMsgId -> AgentMsgId -> AEvent 'AEConn
pattern Rcvd' aMsgId rcvdMsgId <- RCVD MsgMeta {integrity = MsgOk, recipient = (aMsgId, _)} [MsgReceipt {agentMsgId = rcvdMsgId, msgRcptStatus = MROk}]

smpCfgVPrev :: HasTestEnv => ProtocolClientConfig SMPVersion
smpCfgVPrev =
  (smpCfg agentCfg)
    { serverVRange = prevRange $ serverVRange $ smpCfg agentCfg,
      proxiedRelayVRange = prevRange $ proxiedRelayVRange $ smpCfg agentCfg
    }

-- ntfCfgVPrev :: ProtocolClientConfig NTFVersion
-- ntfCfgVPrev = (ntfCfg agentCfg) {clientALPN = Nothing, serverVRange = V.mkVersionRange (VersionNTF 1) (VersionNTF 1)}

-- currently, previous e2e version is not supported
agentCfgVPrev :: HasTestEnv => AgentConfig
agentCfgVPrev = agentCfgVPrevPQ -- {e2eEncryptVRange = prevRange $ e2eEncryptVRange agentCfg}

agentCfgVPrevPQ :: HasTestEnv => AgentConfig
agentCfgVPrevPQ =
  agentCfg
    { sndAuthAlg = C.AuthAlg C.SEd25519,
      smpAgentVRange = prevRange $ smpAgentVRange agentCfg,
      smpClientVRange = prevRange $ smpClientVRange agentCfg,
      smpCfg = smpCfgVPrev
      -- ntfCfg = ntfCfgVPrev -- previous version is not supported
    }

agentCfgRatchetVPrev :: HasTestEnv => AgentConfig
agentCfgRatchetVPrev = agentCfg {e2eEncryptVRange = prevRange $ e2eEncryptVRange agentCfg}

initAgentServersLongConnect :: HasTestEnv => InitialAgentServers
initAgentServersLongConnect = initAgentServers {netCfg = (netCfg initAgentServers) {tcpConnectTimeout = NetworkTimeout 15_000000 15_000000}}

mkVersionRange :: Word16 -> Word16 -> VersionRange v
mkVersionRange v1 v2 = V.mkVersionRange (Version v1) (Version v2)

runRight_ :: (Eq e, Show e, HasCallStack) => ExceptT e IO () -> Expectation
runRight_ action = withFrozenCallStack $ runExceptT action `shouldReturn` Right ()

runRight :: (Show e, HasCallStack) => ExceptT e IO a -> IO a
runRight action =
  runExceptT action >>= \case
    Right x -> pure x
    Left e -> error $ "Unexpected error: " <> show e

runLeft :: (Show a, HasCallStack) => ExceptT e IO a -> IO e
runLeft action =
  runExceptT action >>= \case
    Right x -> error $ "unexpected result " <> show x
    Left e -> pure e

getInAnyOrder :: HasCallStack => AgentClient -> [ATransmission -> Bool] -> Expectation
getInAnyOrder c ts = withFrozenCallStack $ inAnyOrder (pGet c) ts

getInAnyOrderWith :: HasCallStack => AgentClient -> [ATransmission -> Bool] -> (ATransmission -> Maybe a) -> IO a
getInAnyOrderWith c ps0 f = go Nothing ps0
  where
    go (Just r) [] = pure r
    go r_ ps = do
      t <- 5000000 `timeout` pGet c >>= maybe (error "getInAnyOrderWith timeout") pure
      case (r_, f t, break ($ t) ps) of
        (Nothing, Just r, _) -> go (Just r) ps
        (_, _, (ps1, _ : ps2)) -> go r_ (ps1 <> ps2)
        _ -> error $ "unexpected event: " <> show t

inAnyOrder :: (Show a, MonadUnliftIO m, HasCallStack) => m a -> [a -> Bool] -> m ()
inAnyOrder _ [] = pure ()
inAnyOrder g rs = withFrozenCallStack $ do
  r <- 5000000 `timeout` g >>= maybe (error "inAnyOrder timeout") pure
  let rest = filter (not . expected r) rs
  if length rest < length rs
    then inAnyOrder g rest
    else error $ "unexpected event: " <> show r
  where
    expected :: a -> (a -> Bool) -> Bool
    expected r rp = rp r

createConnection :: ConnectionModeI c => AgentClient -> UserId -> Bool -> SConnectionMode c -> Maybe CRClientData -> SubscriptionMode -> AE (ConnId, ConnectionRequestUri c)
createConnection c userId enableNtfs cMode clientData subMode = do
  (connId, CCLink cReq _) <- A.createConnection c NRMInteractive userId enableNtfs True cMode Nothing clientData IKPQOn False subMode
  pure (connId, cReq)

joinConnection :: AgentClient -> UserId -> Bool -> ConnectionRequestUri c -> ConnInfo -> SubscriptionMode -> AE (ConnId, SndQueueSecured)
joinConnection c userId enableNtfs cReq connInfo subMode = do
  (connId, _) <- A.prepareConnectionToJoin c userId enableNtfs cReq PQSupportOn
  sndSecure <- A.joinConnection c NRMInteractive userId connId enableNtfs cReq connInfo PQSupportOn subMode
  pure (connId, sndSecure)

allowConnection :: AgentClient -> ConnId -> ConfirmationId -> ConnInfo -> AE ()
allowConnection c connId confId ownConnInfo = do
  allowConnectionAsync c "" connId confId ownConnInfo
  get c ##> ("", connId, OK)

acceptContact :: AgentClient -> UserId -> ConnId -> Bool -> ConfirmationId -> ConnInfo -> PQSupport -> SubscriptionMode -> AE SndQueueSecured
acceptContact c = A.acceptContact c NRMInteractive

subscribeConnection :: AgentClient -> ConnId -> AE ()
subscribeConnection c connId = subscribeWithUP c [connId] []

subscribeWithUP :: HasCallStack => AgentClient -> [ConnId] -> [ATransmission -> Bool] -> AE ()
subscribeWithUP c connIds ps = do
  srvs <- forM connIds $ \connId -> do
    ConnectionStats {rcvQueuesInfo} <- getConnectionServers c connId
    pure $ map (\RcvQueueInfo {rcvServer} -> rcvServer) rcvQueuesInfo
  subscribeAllConnections c False Nothing
  liftIO $ getInAnyOrder c $ map up (S.toList $ S.fromList $ concat srvs) <> ps
  where
    up srv = \case
      ("", "", AEvt SAENone (UP srv' cs)) -> srv' == srv && all (`elem` connIds) cs
      _ -> False

sendMessage :: AgentClient -> ConnId -> SMP.MsgFlags -> MsgBody -> AE AgentMsgId
sendMessage c connId msgFlags msgBody = do
  (msgId, pqEnc) <- A.sendMessage c connId PQEncOn msgFlags msgBody
  liftIO $ pqEnc `shouldBe` PQEncOn
  pure msgId

ackMessage :: AgentClient -> ConnId -> AgentMsgId -> Maybe MsgReceiptInfo -> AE ()
ackMessage c connId msgId rcptInfo_ = do
  ackMessageAsync c "" connId msgId rcptInfo_
  get c ##> ("", connId, OK)

deleteConnection :: AgentClient -> ConnId -> AE ()
deleteConnection c connId = do
  deleteConnectionsAsync c False [connId]
  get c =##> \case ("", "", DEL_RCVQS [(connId', _, _, Nothing)]) -> connId' == connId; _ -> False
  get c =##> \case ("", "", DEL_CONNS [connId']) -> connId' == connId; _ -> False

getConnShortLink :: AgentClient -> UserId -> ConnShortLink c -> AE (FixedLinkData c, ConnLinkData c, ConnectionRequestUri c)
getConnShortLink c = A.getConnShortLink c NRMInteractive

setConnShortLink :: AgentClient -> ConnId -> SConnectionMode c -> UserConnLinkData c -> Maybe CRClientData -> AE (ConnShortLink c)
setConnShortLink c connId cMode uld cd = A.setConnShortLink c NRMInteractive connId cMode uld cd False Nothing

functionalAPITests :: (ASrvTransport, AStoreType) -> Spec
functionalAPITests ps = do
  describe "Establishing duplex connection" $ do
    testMatrix2 ps runAgentClientTest
    it "should connect when server with multiple identities is stored" $
      withSmpServer ps testServerMultipleIdentities
    it "should connect with two peers" $
      withSmpServer ps testAgentClient3
    it "should establish connection without PQ encryption and enable it" $
      withSmpServer ps testEnablePQEncryption
    it "should refuse joining already used invitation and keep connection" $
      withSmpServer ps testJoinUsedInvitation
    it "should refuse confirmation with client version below the version of its agent" $
      withSmpServer ps testConfClientVersionBelowAgentVersion
    it "should refuse confirmation with sender key" $
      withSmpServer ps testConfirmationWithSenderKey
    it "should end commands of the earlier handshake with version error" $
      withSmpServer ps testEarlierHandshakeCommands
    it "should refuse invitation with queue that sender cannot secure" $
      withSmpServer ps testInvitationWithoutSenderSecure
    it "should refuse reply queue that sender cannot secure" $
      withSmpServer ps testReplyQueueWithoutSenderSecure
    it "should create X25519 sender keys" $
      withSmpServer ps testX25519SndKeys
  describe "Duplex connection - delivery stress test" $ do
    describe "one way (50)" $ testMatrix2Stress ps $ runAgentClientStressTestOneWay 50
    describe "one way (200)" $ testMatrix2Stress ps $ runAgentClientStressTestOneWay 200
    describe "two way concurrently (50)" $ testMatrix2Stress ps $ runAgentClientStressTestConc 50
    describe "two way concurrently (200)" $ testMatrix2Stress ps $ runAgentClientStressTestConc 200
  describe "Establishing duplex connection, different PQ settings" $ do
    testPQMatrix2 ps $ runAgentClientTestPQ True
  describe "Establishing duplex connection v2, different Ratchet versions" $
    testRatchetMatrix2 ps runAgentClientTest
  describe "Establish duplex connection via contact address" $ do
    testMatrix2 ps runAgentClientContactTest
    it "should not decrypt contact request with zero DH secret" $ testContactRequestZeroSecret ps
    describe "should delete contact request when it is accepted" $ do
      it "request without double ratchet" $ withSmpServer ps $ testDeleteAcceptedContactRequest False False
      it "request without double ratchet, async accept" $ withSmpServer ps $ testDeleteAcceptedContactRequest False True
      it "request with double ratchet" $ withSmpServer ps $ testDeleteAcceptedContactRequest True False
      it "request with double ratchet, async accept" $ withSmpServer ps $ testDeleteAcceptedContactRequest True True
      it "request without double ratchet, async accept retried after error" $ withSmpServer ps $ testAcceptContactAsyncRetry False
      it "request with double ratchet, async accept retried after error" $ withSmpServer ps $ testAcceptContactAsyncRetry True
    it "should delete contact request without sending rejection" $ withSmpServer ps testDeleteRequestInvitation
    it "should join contact address with SMP client versions below 3" $ withSmpServer ps testJoinAddressOldClientVersion
  describe "Establish duplex connection via contact address, different PQ settings" $ do
    testPQMatrix2NoInv ps $ runAgentClientContactTestPQ True True
  describe "Establish duplex connection via contact address v2, different Ratchet versions" $
    testRatchetMatrix2 ps runAgentClientContactTest
  describe "Establish duplex connection via contact address, different PQ settings (3 clients)" $ do
    testPQMatrix3 ps $ runAgentClientContactTestPQ3 True
  describe "contact address with DR" $ do
    describe "Establish duplex connection via contact address with DR" $
      testContactDRMatrix ps
    describe "Establish duplex connection creating contact address with DR" $ do
      it "createConnection, IKPQOn" $ runCreateConnectionDRTest_ False IKPQOn PQSupportOn ps
      it "createConnection, IKUsePQ" $ runCreateConnectionDRTest_ False IKUsePQ PQSupportOn ps
      it "createConnectionAsync, IKPQOn" $ runCreateConnectionDRTest_ True IKPQOn PQSupportOn ps
      it "createConnectionAsync, IKUsePQ" $ runCreateConnectionDRTest_ True IKUsePQ PQSupportOn ps
    it "should preserve address DR keys when the link data is updated" $
      testAddressUpdatePreservesDRKeys ps
    it "should rotate address DR keys, keeping old keys for stale requesters until pruned" $
      testAddressKeyRotation ps
    it "should add DR keys to an existing address via setConnShortLink" $
      testAddDRViaSetConnShortLink ps
    it "should resume DR accept after a transient failure (reuse the send queue and ratchet)" $
      testAcceptContactDRResumeAfterOffline ps
    it "should store the ratchet when DR accept is prepared" $
      withSmpServer ps $ testAcceptContactDRPrepared False
    it "should create the ratchet at DR accept when the prepared connection has none" $
      withSmpServer ps $ testAcceptContactDRPrepared True
    it "should support rejecting contact request" $
      withSmpServer ps testRejectContactRequest
    it "should communicate rejection reason via double ratchet" $
      withSmpServer ps testRejectContactRequestDR
    it "should communicate rejection reason via double ratchet (async)" $
      withSmpServer ps testRejectContactRequestDRAsync
    it "should send a service request and receive the response (async reply)" $
      withSmpServer ps testServiceRequestResponseAsync
    it "should reject a service request with a reason" $
      withSmpServer ps testServiceRequestRejected
    it "should verify a signed service request (async)" $
      withSmpServer ps testSignedServiceRequestAsync
    it "should deliver a service response across server outages" $
      testServiceRequestResilient ps
  describe "Changing connection user id" $ do
    it "should change user id for new connections" $ do
      withSmpServer ps testUpdateConnectionUserId
  describe "Establishing connection asynchronously" $ do
    it "should connect with initiating client going offline" $
      withSmpServer ps testAsyncInitiatingOffline
    it "should connect with joining client going offline before its queue activation" $
      withSmpServer ps testAsyncJoiningOfflineBeforeActivation
    it "should connect with both clients going offline" $
      withSmpServer ps testAsyncBothOffline
    it "should connect on the second attempt if server was offline" $
      testAsyncServerOffline ps
    it "should restore confirmation after client restart" $
      testAllowConnectionClientRestart ps
  describe "Establishing connections with user retries" $ do
    describe "Via invitation" $ do
      it "should connect after errors" $ testInvitationErrors ps False
      it "should connect after errors with client restarts" $ testInvitationErrors ps True
    describe "Via contact" $ do
      it "should connect after errors" $ testContactErrors ps False
      it "should connect after errors with client restarts" $ testContactErrors ps True
  describe "Short connection links" $ do
    describe "should connect via 1-time short link" $ testProxyMatrix ps testInvitationShortLink
    describe "should connect via 1-time short link with async join" $ testProxyMatrix ps testInvitationShortLinkAsync
    describe "should connect via contact short link" $ testProxyMatrix ps testContactShortLink
    describe "should add short link to existing contact and connect" $ testProxyMatrix ps testAddContactShortLink
    describe "server restart" $ do
      it "should get 1-time link data after restart" $ testInvitationShortLinkRestart ps
      it "should connect via contact short link after restart" $ testContactShortLinkRestart ps
      it "should connect via added contact short link after restart" $ testAddContactShortLinkRestart ps
      it "should refuse contact short link with another server key hash" $ testContactShortLinkKeyHash ps
    it "should create and get short links with the old contact queues" $ testOldContactQueueShortLink ps
    it "should connect via prepared connection link" $ testPrepareCreateConnectionLink ps
    it "should connect via prepared invitation link" $ testPrepareCreateInvitationLink ps
    it "should not create connection for prepared invitation link with too large data" $ testPrepareInvitationLinkTooLarge ps
    it "should not create connection for prepared contact link with too large data" $ testPrepareContactLinkTooLarge ps
    it "should connect via short link prepared for existing contact connection" $ testPrepareConnShortLink ps
  describe "Message delivery" $ do
    describe "update connection agent version on received messages" $ do
      it "should increase if compatible, shouldn'ps decrease" $
        testIncreaseConnAgentVersion ps
      it "should increase to max compatible version" $
        testIncreaseConnAgentVersionMaxCompatible ps
      it "should increase when connection was negotiated on different versions" $
        testIncreaseConnAgentVersionStartDifferentVersion ps
    -- TODO PQ tests for upgrading connection to PQ encryption
    it "should deliver message after client restart" $
      testDeliverClientRestart ps
    it "should deliver message after client restart while another server does not respond to subscriptions" $
      testDeliverBeforeSubscriptions ps
    it "should deliver messages to the user once, even if repeat delivery is made by the server (no ACK)" $
      testDuplicateMessage ps
    it "should deliver message again after client restart when a message was sent after it" $
      testDuplicateMessageAfterSent ps
    it "should acknowledge a message again after it is deleted" $
      withSmpServer ps testAckDeletedMessage
    it "should report error via msg integrity on skipped messages" $
      testSkippedMessages ps
    it "should connect to the server when server goes up if it initially was down" $
      testDeliveryAfterSubscriptionError ps
    it "should deliver messages if one of connections has quota exceeded" $
      testMsgDeliveryQuotaExceeded ps
    describe "message expiration" $ do
      it "should expire one message" $ testExpireMessage ps
      it "should expire multiple messages" $ testExpireManyMessages ps
      it "should expire one message if quota is exceeded" $ testExpireMessageQuota ps
      it "should expire multiple messages if quota is exceeded" $ testExpireManyMessagesQuota ps
      it "should report expired message when the next message is QCONT" $ testExpireMessageBeforeQCONT ps
    describe "joining a full contact address" $ do
      it "should retry joining until the address has space" $ testJoinFullContactAsync ps
      it "should fail joining after quota exceeded timeout" $ testJoinFullContactAsyncExpire ps
    it "should drop message after too many receive attempts" $ testDropMsgAfterRcvAttempts ps
#if !defined(dbPostgres)
    -- TODO [postgres] restore from outdated db backup (we use copyFile/renameFile for sqlite)
    describe "Ratchet synchronization" $ do
      it "should report ratchet de-synchronization, synchronize ratchets" $
        testRatchetSync ps
      it "should synchronize ratchets after server being offline" $
        testRatchetSyncServerOffline ps
      it "should synchronize ratchets after client restart" $
        testRatchetSyncClientRestart ps
      it "should synchronize ratchets after suspend/foreground" $
        testRatchetSyncSuspendForeground ps
      it "should synchronize ratchets when clients start synchronization simultaneously" $
        testRatchetSyncSimultaneous ps
      it "should ignore replayed ratchet key after expired hashes are deleted" $
        testRatchetSyncReplayedKey ps
      it "should synchronize ratchets when synchronization is forced again" $
        testRatchetSyncRepeated ps
      it "should not mark ratchet key as processed when ratchet recreation fails" $
        testRatchetSyncFailedKeyNotProcessed ps
      it "should not store reply ratchet key when ratchet recreation fails" $
        testRatchetSyncFailedRecreationNoReply ps
      it "should not store ratchet key when starting synchronization fails" $
        testRatchetSyncStartFailedNoKey ps
#endif
    describe "Subscription mode OnlyCreate" $ do
      it "messages delivered only when polled" $
        withSmpServer ps testOnlyCreatePull
  describe "Inactive client disconnection" $ do
    it "should disconnect clients without subs if they were inactive longer than TTL" $
      testInactiveNoSubs ps
    it "should NOT disconnect inactive clients when they have subscriptions" $
      testInactiveWithSubs ps
    it "should NOT disconnect active clients" $
      testActiveClientNotDisconnected ps
  describe "Starting agent" $
    it "should not start agent after the start timed out" testAgentStartTimeout
  describe "Suspending agent" $ do
    it "should update client when agent is suspended" $
      withSmpServer ps testSuspendingAgent
    it "should complete sending messages when agent is suspended" $
      testSuspendingAgentCompleteSending ps
    it "should suspend agent on timeout, even if pending messages not sent" $
      testSuspendingAgentTimeout ps
    it "should send messages queued after file is sent before agent is suspended" $
      testSuspendingAgentCompleteSendingFile ps
  describe "Batching SMP commands" $ do
    it "should subscribe to multiple (200) subscriptions with batching" $
      testBatchedSubscriptions 200 20 ps
    it "should subscribe to multiple (6) subscriptions with batching" $
      testBatchedSubscriptions 6 3 ps
    it "should subscribe to multiple connections with pending messages" $
      withSmpServer ps $
        testBatchedPendingMessages 10 5
  describe "Batch send messages" $ do
    it "should send multiple messages to the same connection" $ withSmpServer ps testSendMessagesB
    it "should send messages to the 2 connections" $ withSmpServer ps testSendMessagesB2
  describe "Async agent commands" $ do
    describe "connect using async agent commands" $
      testBasicMatrix2 ps testAsyncCommands
    it "should add short link data using async agent command" $
      testSetConnShortLinkAsync ps
    it "should get short link data and join connection using async agent commands" $
      testGetConnShortLinkAsync ps
    it "should restore and complete async commands on restart" $
      testAsyncCommandsRestore ps
    it "should run async commands in the order they were created when the clock is set back" $
      testAsyncCommandsOrder ps
    it "should run async commands of a server after its subscriptions while another server does not respond" $
      testAsyncCommandsAfterServerSubscriptions ps
    describe "accept connection using async command" $
      testBasicMatrix2 ps testAcceptContactAsync
    it "should delete connections using async command when server connection fails" $
      testDeleteConnectionAsync ps
    it "join connection when reply queue creation fails" $
      testJoinConnectionAsyncReplyError ps
    describe "delete connection waiting for delivery" $ do
      it "should delete connection immediately if there are no pending messages" $
        testWaitDeliveryNoPending ps
      it "should delete connection after waiting for delivery to complete" $
        testWaitDelivery ps
      it "should delete connection if message can't be delivered due to AUTH error" $
        testWaitDeliveryAUTHErr ps
      it "should delete connection by timeout even if message wasn't delivered" $
        testWaitDeliveryTimeout ps
      it "should delete connection by timeout, message in progress can be delivered" $
        testWaitDeliveryTimeout2 ps
  describe "Users" $ do
    it "should create and delete user with connections" $
      withSmpServer ps testUsers
    it "should create and delete user without connections" $
      withSmpServer ps testDeleteUserQuietly
    it "should create and delete user with connections when server connection fails" $
      testUsersNoServer ps
    it "should connect two users and switch session mode" $
      withSmpServer ps testTwoUsers
  describe "Client service certificates" $ do
    it "should connect, subscribe and reconnect as a service" $ testClientServiceConnection ps
    it "should re-subscribe when service ID changed" $ testClientServiceIDChange ps
    it "should clear pending service sub when service unavailable" $ testServiceUnavailableClearsPending ps
    it "should recover when service ID changes on reconnect" $ testServiceIdChangeOnReconnect ps
    it "should handle service unavailable on startup" $ testServiceUnavailableOnStartup ps
    it "migrate connections to and from service" $ testMigrateConnectionsToService ps
  describe "Connection switch" $ do
    describe "should switch delivery to the new queue with fast rotation" $
      testServerMatrix2 ps testFastSwitchConnection
    it "should switch delivery to the new queue when the old server is down" $
      testFastSwitchDeadOldServer ps
    it "should drain the old queue after QEND on the new queue" $
      testFastSwitchDrainOldQueue ps
    it "should drain the old queue after QEND on the new queue and restart" $
      testFastSwitchDrainOldQueueRestart ps
    describe "should switch delivery to the new queue" $
      testServerMatrix2 ps testSwitchConnection
    describe "should switch to new queue asynchronously" $
      testServerMatrix2 ps testSwitchAsync
    describe "should delete connection during switch" $
      testServerMatrix2 ps testSwitchDelete
    describe "should abort switch in Started phase" $
      testServerMatrix2 ps testAbortSwitchStarted
    describe "should abort switch in Started phase, reinitiate immediately" $
      testServerMatrix2 ps testAbortSwitchStartedReinitiate
    describe "should prohibit to abort switch in Secured phase" $
      testServerMatrix2 ps testCannotAbortSwitchSecured
    describe "should switch two connections simultaneously" $
      testServerMatrix2 ps testSwitch2Connections
    describe "should switch two connections simultaneously, abort one" $
      testServerMatrix2 ps testSwitch2ConnectionsAbort1
  describe "SMP basic auth" $ do
    forM_ ([prevVersion currentServerSMPRelayVersion, currentServerSMPRelayVersion] :: [VersionSMP]) $ \v -> do
      let baseId = 1
          sqSecured = True
      describe ("v" <> show v <> ": with server auth") $ do
        --                                       allow NEW | server auth, v | clnt1 auth, v  | clnt2 auth, v    |  2 - success, 1 - JOIN fail, 0 - NEW fail
        it "success                " $ testBasicAuth ps True (Just "abcd", v) (Just "abcd", v) (Just "abcd", v) sqSecured baseId `shouldReturn` 2
        it "disabled               " $ testBasicAuth ps False (Just "abcd", v) (Just "abcd", v) (Just "abcd", v) sqSecured baseId `shouldReturn` 0
        it "NEW fail, no auth      " $ testBasicAuth ps True (Just "abcd", v) (Nothing, v) (Just "abcd", v) sqSecured baseId `shouldReturn` 0
        it "NEW fail, bad auth     " $ testBasicAuth ps True (Just "abcd", v) (Just "wrong", v) (Just "abcd", v) sqSecured baseId `shouldReturn` 0
        it "JOIN fail, no auth     " $ testBasicAuth ps True (Just "abcd", v) (Just "abcd", v) (Nothing, v) sqSecured baseId `shouldReturn` 1
        it "JOIN fail, bad auth    " $ testBasicAuth ps True (Just "abcd", v) (Just "abcd", v) (Just "wrong", v) sqSecured baseId `shouldReturn` 1
      describe ("v" <> show v <> ": no server auth") $ do
        it "success     " $ testBasicAuth ps True (Nothing, v) (Nothing, v) (Nothing, v) sqSecured baseId `shouldReturn` 2
        it "srv disabled" $ testBasicAuth ps False (Nothing, v) (Nothing, v) (Nothing, v) sqSecured baseId `shouldReturn` 0
        it "auth fst    " $ testBasicAuth ps True (Nothing, v) (Just "abcd", v) (Nothing, v) sqSecured baseId `shouldReturn` 2
        it "auth snd    " $ testBasicAuth ps True (Nothing, v) (Nothing, v) (Just "abcd", v) sqSecured baseId `shouldReturn` 2
        it "auth both   " $ testBasicAuth ps True (Nothing, v) (Just "abcd", v) (Just "abcd", v) sqSecured baseId `shouldReturn` 2
        it "auth, disabled" $ testBasicAuth ps False (Nothing, v) (Just "abcd", v) (Just "abcd", v) sqSecured baseId `shouldReturn` 0
  describe "SMP server test via agent API" $ do
    it "should pass without basic auth" $ testSMPServerConnectionTest ps Nothing (noAuthSrv testSMPServer2) `shouldReturn` Right (Just (Right testServerInformation))
    let srv1 :: HasTestEnv => SMPServer
        srv1 = testSMPServer2 {keyHash = "1234"}
    it "should fail with incorrect fingerprint" $ do
      testSMPServerConnectionTest ps Nothing (noAuthSrv srv1) `shouldReturn` Left (ProtocolTestFailure TSConnect $ BROKER (B.unpack $ strEncode srv1) $ NETWORK NEUnknownCAError)
    describe "server with password" $ do
      let auth = Just "abcd"
          srv :: HasTestEnv => Maybe BasicAuth -> SMPServerWithAuth
          srv = ProtoServerWithAuth testSMPServer2
          authErr :: HasTestEnv => ProtocolTestFailure
          authErr = ProtocolTestFailure TSCreateQueue $ SMP (B.unpack $ strEncode testSMPServer2) AUTH
      it "should pass with correct password" $ testSMPServerConnectionTest ps auth (srv auth) `shouldReturn` Right (Just (Right testServerInformation))
      it "should fail without password" $ testSMPServerConnectionTest ps auth (srv Nothing) `shouldReturn` Left authErr
      it "should fail with incorrect password" $ testSMPServerConnectionTest ps auth (srv $ Just "wrong") `shouldReturn` Left authErr
  describe "getConnectionVerifyCodes" $
    it "should return the same codes for both peers" $
      withSmpServer ps testConnectionVerifyCodes
  describe "E2E encryption version 4" $ do
    describe "via invitation" $ testE2EVersionMatrix ps makeConnection
    describe "via contact address" $ testE2EVersionMatrix ps makeContactConnection
    describe "via short link of address with key set" $ testE2EVersionMatrix ps $ makeKeySetConnection True
    describe "via full link of address with key set" $ testE2EVersionMatrix ps $ makeKeySetConnection False
    describe "address key sets" $ do
      it "should publish a new key set when the offered range changes" $ withSmpServer ps testKeySetRange
      it "should publish the newest key set without a record of publication" $ withSmpServer ps testKeySetPublication
      it "should keep a key set until three newer key sets are published" $ testKeySetRemoval ps
      it "should keep an address without key sets without them" $ withSmpServer ps testNoKeySets
      it "should refuse a request through an earlier key set with a lower version" $ withSmpServer ps testEarlierKeySetVersion
      it "should refuse a request through an earlier key set without a KEM key" $ withSmpServer ps testEarlierKeySetKEM
    it "should agree version 3 with an agent of an earlier release" $
      withSmpServer ps $ testE2EVersion agentCfg agentCfgRatchetVPrev makeConnection (version4 True) (version4 True) False
    it "should keep version 3 of existing connections and offer their upgrade" $
      withSmpServer ps testUpgradeVersion4
    it "should keep version 4 connections working when version 4 is turned off" $
      withSmpServer ps testVersion4AfterTurnedOff
    it "should keep the version chosen when the connection was prepared" $ do
      withSmpServer ps $ testPreparedJoinVersion True True
      withSmpServer ps $ testPreparedJoinVersion False False
    it "should keep the offer fixed when the connection to an address was prepared" $ do
      withSmpServer ps $ testPreparedContactJoinVersion True True
      withSmpServer ps $ testPreparedContactJoinVersion False False
    it "should refuse a setup with a lowered version range" $
      withSmpServer ps testLoweredVersionRange
    it "should refuse a setup with a lowered version range in the invitation to an address" $
      withSmpServer ps testLoweredContactInvitationRange
    it "should keep the offer of a retried join to an address" $ testRetriedContactJoinVersion ps
    it "should refuse a setup when the offer was changed" $
      withSmpServer ps testChangedOffer
    it "should keep the KEM key in the full link of a version 4 invitation" $ do
      withSmpServer ps $ testFullLinkKemKey True True
      withSmpServer ps $ testFullLinkKemKey False False
    describe "refusal of version 3" $ do
      it "should offer only version 4" $ withSmpServer ps testRefusalOffers
      it "should refuse an offer with maximum version 3" $ withSmpServer ps testRefusedVersion3Offer
      describe "should complete a setup prepared before the refusal was turned on" $ do
        it "via invitation" $ withSmpServer ps $ testPreparedBeforeRefusal makeInvitationConnection_
        it "via contact address" $ withSmpServer ps $ testPreparedBeforeRefusal makeContactConnection_
        it "via short link of address with key set" $ withSmpServer ps $ testPreparedBeforeRefusal $ makeKeySetConnection_ True
        it "via full link of address with key set" $ withSmpServer ps $ testPreparedBeforeRefusal $ makeKeySetConnection_ False
    describe "renegotiation" $ do
      it "both off: version 3" $ withSmpServer ps $ testRenegotiationVersion (version4 False) (version4 False) False
      it "first on, second off: version 3" $ withSmpServer ps $ testRenegotiationVersion (version4 True) (version4 False) False
      it "first off, second on: version 3" $ withSmpServer ps $ testRenegotiationVersion (version4 False) (version4 True) False
      it "both on: version 4" $ withSmpServer ps $ testRenegotiationVersion (version4 True) (version4 True) True
      it "first with the refusal, second off: version 3" $ withSmpServer ps $ testRenegotiationVersion refusal (version4 False) False
      it "first off, second with the refusal: version 3" $ withSmpServer ps $ testRenegotiationVersion (version4 False) refusal False
      it "should keep a renegotiated version 4 connection working when version 4 is turned off" $
        withSmpServer ps testRenegotiatedVersion4TurnedOff
      it "should keep the maximum sent in the ratchet key message" $ testRenegotiationKeptMax ps
      it "should refuse a renegotiation whose maximum versions were lowered" $ testRenegotiationLoweredVersions ps
  describe "Delivery receipts" $ do
    it "should send and receive delivery receipt" $ withSmpServer ps testDeliveryReceipts
    it "should deliver receipt again after client restart without acknowledgement" $ testDuplicateReceipt ps False False
    it "should deliver receipt again after client restart before its status is saved" $ testDuplicateReceipt ps True False
    it "should deliver receipt again after client restart when a message was sent after it" $ testDuplicateReceipt ps False True
    it "should delete sent message after its receipt is acknowledged" $ withSmpServer ps testReceiptDeletesSentMessage
    it "should accept and delete receipt for deleted sent message" $ withSmpServer ps testReceiptForDeletedSentMessage
    it "send delivery receipts concurrently with messages" $ testDeliveryReceiptsConcurrent ps
  describe "Connections with apps of earlier versions" $ do
    describe "app with agent versions 2-6, client versions 1-3, e2e versions 2-3" $
      appVersionTests ps 6 (appVersionsCfg (2, 6) (1, 3) (2, 3))
    describe "app with agent versions 2-7, client versions 1-3, e2e versions 2-3" $
      appVersionTests ps 7 (appVersionsCfg (2, 7) (1, 3) (2, 3))
    describe "app with agent versions 2-7, client versions 1-4, e2e versions 2-3" $
      appVersionTests ps 7 (appVersionsCfg (2, 7) (1, 4) (2, 3))
    describe "app with agent versions 6-8, client versions 1-4, e2e version 3" $
      appVersionTests ps 8 (appVersionsCfg (6, 8) (1, 4) (3, 3))

functionalAPITimingTests :: (ASrvTransport, AStoreType) -> Spec
functionalAPITimingTests ps = do
  describe "user network info" $ do
    it "should wait for user network" testWaitForUserNetwork
    it "should not reset online to offline if happens too quickly" testDoNotResetOnlineToOffline
    it "should resume multiple threads" testResumeMultipleThreads
  describe "SMP queue info" $ do
    it "server should respond with queue and subscription information" $
      withSmpServer ps testServerQueueInfo
  case ps of
    (_, ASType SQSMemory _) ->
      describe "Client notices" $ do
        it "should create client notice" $ testClientNotice ps
    _ -> pure ()

testBasicAuth :: HasTestEnv => (ASrvTransport, AStoreType) -> Bool -> (Maybe BasicAuth, VersionSMP) -> (Maybe BasicAuth, VersionSMP) -> (Maybe BasicAuth, VersionSMP) -> SndQueueSecured -> AgentMsgId -> IO Int
testBasicAuth (t, msType) allowNewQueues srv@(srvAuth, srvVersion) clnt1 clnt2 sqSecured baseId = do
  let testCfg = updateCfg (cfgMS msType) $ \cfg' -> cfg' {allowNewQueues, newQueueBasicAuth = srvAuth, smpServerVRange = V.mkVersionRange minServerSMPRelayVersion srvVersion}
      canCreate1 = canCreateQueue allowNewQueues srv clnt1
      canCreate2 = canCreateQueue allowNewQueues srv clnt2
      expected
        | canCreate1 && canCreate2 = 2
        | canCreate1 = 1
        | otherwise = 0
  created <- withSmpServerConfigOn t testCfg testPort $ \_ -> testCreateQueueAuth clnt1 clnt2 sqSecured baseId
  created `shouldBe` expected
  pure created

canCreateQueue :: Bool -> (Maybe BasicAuth, VersionSMP) -> (Maybe BasicAuth, VersionSMP) -> Bool
canCreateQueue allowNew (srvAuth, _) (clntAuth, _) =
  allowNew && (isNothing srvAuth || srvAuth == clntAuth)

testMatrix2 :: HasCallStack => (ASrvTransport, AStoreType) -> (HasTestEnv => PQSupport -> SndQueueSecured -> Bool -> AgentClient -> AgentClient -> AgentMsgId -> IO ()) -> Spec
testMatrix2 ps runTest = do
  it "current, via proxy" $ withSmpServerProxy ps $ runTestCfgServers2 agentCfg agentCfg initAgentServersProxy 1 $ runTest PQSupportOn True True
  it "current" $ withSmpServer ps $ runTestCfg2 agentCfg agentCfg 1 $ runTest PQSupportOn True False
  it "prev" $ withSmpServer ps $ runTestCfg2 agentCfgVPrev agentCfgVPrev 1 $ runTest PQSupportOff True False
  it "prev to current" $ withSmpServer ps $ runTestCfg2 agentCfgVPrev agentCfg 1 $ runTest PQSupportOff True False
  it "current to prev" $ withSmpServer ps $ runTestCfg2 agentCfg agentCfgVPrev 1 $ runTest PQSupportOff True False

testMatrix2Stress :: HasCallStack => (ASrvTransport, AStoreType) -> (HasTestEnv => PQSupport -> Bool -> AgentClient -> AgentClient -> AgentMsgId -> IO ()) -> Spec
testMatrix2Stress ps runTest = do
  it "current, via proxy" $ withSmpServerProxy ps $ runTestCfgServers2 aCfg aCfg initAgentServersProxy 1 $ runTest PQSupportOn True
  it "current" $ withSmpServer ps $ runTestCfg2 aCfg aCfg 1 $ runTest PQSupportOn False
  it "prev" $ withSmpServer ps $ runTestCfg2 aCfgVPrev aCfgVPrev 1 $ runTest PQSupportOff False
  it "prev to current" $ withSmpServer ps $ runTestCfg2 aCfgVPrev aCfg 1 $ runTest PQSupportOff False
  it "current to prev" $ withSmpServer ps $ runTestCfg2 aCfg aCfgVPrev 1 $ runTest PQSupportOff False
  where
    aCfg, aCfgVPrev :: HasTestEnv => AgentConfig
    aCfg = agentCfg {messageRetryInterval = fastMessageRetryInterval}
    aCfgVPrev = agentCfgVPrev {messageRetryInterval = fastMessageRetryInterval}

testBasicMatrix2 :: HasCallStack => (ASrvTransport, AStoreType) -> (AgentClient -> AgentClient -> AgentMsgId -> IO ()) -> Spec
testBasicMatrix2 ps runTest = do
  it "current" $ withSmpServer ps $ runTestCfg2 agentCfg agentCfg 1 runTest
  it "prev" $ withSmpServer ps $ runTestCfg2 agentCfgVPrevPQ agentCfgVPrevPQ 1 runTest
  it "prev to current" $ withSmpServer ps $ runTestCfg2 agentCfgVPrevPQ agentCfg 1 runTest
  it "current to prev" $ withSmpServer ps $ runTestCfg2 agentCfg agentCfgVPrevPQ 1 runTest

testRatchetMatrix2 :: HasCallStack => (ASrvTransport, AStoreType) -> (HasTestEnv => PQSupport -> SndQueueSecured -> Bool -> AgentClient -> AgentClient -> AgentMsgId -> IO ()) -> Spec
testRatchetMatrix2 ps runTest = do
  it "current, via proxy" $ withSmpServerProxy ps $ runTestCfgServers2 agentCfg agentCfg initAgentServersProxy 1 $ runTest PQSupportOn True True
  it "ratchet current" $ withSmpServer ps $ runTestCfg2 agentCfg agentCfg 1 $ runTest PQSupportOn True False
  it "ratchet prev" $ withSmpServer ps $ runTestCfg2 agentCfgRatchetVPrev agentCfgRatchetVPrev 1 $ runTest PQSupportOff True False
  it "ratchets prev to current" $ withSmpServer ps $ runTestCfg2 agentCfgRatchetVPrev agentCfg 1 $ runTest PQSupportOff True False
  it "ratchets current to prev" $ withSmpServer ps $ runTestCfg2 agentCfg agentCfgRatchetVPrev 1 $ runTest PQSupportOff True False

testServerMatrix2 :: HasCallStack => (ASrvTransport, AStoreType) -> (HasTestEnv => InitialAgentServers -> IO ()) -> Spec
testServerMatrix2 ps runTest = do
  it "1 server" $ withSmpServer ps $ runTest initAgentServers
  it "2 servers" $ withSmpServers2 ps $ runTest initAgentServers2

testProxyMatrix :: HasCallStack => (ASrvTransport, AStoreType) -> (HasTestEnv => Bool -> AgentClient -> AgentClient -> IO ()) -> Spec
testProxyMatrix ps runTest = do
  it "2 servers, directly" $ withSmpServers2 ps $ withAgentClientsServers2 (agentCfg, initAgentServers) (agentCfg, initAgentServers2) $ runTest False
  it "2 servers, via proxy" $ withSmpServersProxy2 ps $ withAgentClientsServers2 (agentCfg, initAgentServersProxy) (agentCfg, initAgentServersProxy2) $ runTest True

testPQMatrix2 :: HasCallStack => (ASrvTransport, AStoreType) -> ((HasCallStack, HasTestEnv) => (AgentClient, InitialKeys) -> (AgentClient, PQSupport) -> AgentMsgId -> IO ()) -> Spec
testPQMatrix2 = pqMatrix2_ True

testPQMatrix2NoInv :: HasCallStack => (ASrvTransport, AStoreType) -> ((HasCallStack, HasTestEnv) => (AgentClient, InitialKeys) -> (AgentClient, PQSupport) -> AgentMsgId -> IO ()) -> Spec
testPQMatrix2NoInv = pqMatrix2_ False

pqMatrix2_ :: HasCallStack => Bool -> (ASrvTransport, AStoreType) -> ((HasCallStack, HasTestEnv) => (AgentClient, InitialKeys) -> (AgentClient, PQSupport) -> AgentMsgId -> IO ()) -> Spec
pqMatrix2_ pqInv ps test = do
  it "dh/dh handshake" $ runTest $ \a b -> test (a, IKPQOff) (b, PQSupportOff)
  it "dh/pq handshake" $ runTest $ \a b -> test (a, IKPQOff) (b, PQSupportOn)
  it "pq/dh handshake" $ runTest $ \a b -> test (a, IKPQOn) (b, PQSupportOff)
  it "pq/pq handshake" $ runTest $ \a b -> test (a, IKPQOn) (b, PQSupportOn)
  when pqInv $ do
    it "pq-inv/dh handshake" $ runTest $ \a b -> test (a, IKUsePQ) (b, PQSupportOff)
    it "pq-inv/pq handshake" $ runTest $ \a b -> test (a, IKUsePQ) (b, PQSupportOn)
  where
    runTest :: HasTestEnv => (AgentClient -> AgentClient -> AgentMsgId -> IO ()) -> IO ()
    runTest = withSmpServerProxy ps . runTestCfgServers2 agentCfg agentCfg initAgentServersProxy 1

testPQMatrix3 ::
  HasCallStack =>
  (ASrvTransport, AStoreType) ->
  ((HasCallStack, HasTestEnv) => (AgentClient, InitialKeys) -> (AgentClient, PQSupport) -> (AgentClient, PQSupport) -> AgentMsgId -> IO ()) ->
  Spec
testPQMatrix3 ps test = do
  it "dh" $ runTest $ \a b c -> test (a, IKPQOff) (b, PQSupportOff) (c, PQSupportOff)
  it "dh/dh/pq" $ runTest $ \a b c -> test (a, IKPQOff) (b, PQSupportOff) (c, PQSupportOn)
  it "dh/pq/dh" $ runTest $ \a b c -> test (a, IKPQOff) (b, PQSupportOn) (c, PQSupportOff)
  it "dh/pq/pq" $ runTest $ \a b c -> test (a, IKPQOff) (b, PQSupportOn) (c, PQSupportOn)
  it "pq/dh/dh" $ runTest $ \a b c -> test (a, IKPQOn) (b, PQSupportOff) (c, PQSupportOff)
  it "pq/dh/pq" $ runTest $ \a b c -> test (a, IKPQOn) (b, PQSupportOff) (c, PQSupportOn)
  it "pq/pq/dh" $ runTest $ \a b c -> test (a, IKPQOn) (b, PQSupportOn) (c, PQSupportOff)
  it "pq" $ runTest $ \a b c -> test (a, IKPQOn) (b, PQSupportOn) (c, PQSupportOn)
  where
    runTest :: HasTestEnv => (AgentClient -> AgentClient -> AgentClient -> AgentMsgId -> IO ()) -> IO ()
    runTest test' =
      withSmpServerProxy ps $
        runTestCfgServers2 agentCfg agentCfg servers 1 $ \a b baseMsgId ->
          withAgent 3 agentCfg servers testDB3 $ \c -> test' a b c baseMsgId
    servers :: HasTestEnv => InitialAgentServers
    servers = initAgentServersProxy

runTestCfg2 :: (HasCallStack, HasTestEnv) => AgentConfig -> AgentConfig -> AgentMsgId -> (HasCallStack => AgentClient -> AgentClient -> AgentMsgId -> IO ()) -> IO ()
runTestCfg2 aCfg bCfg = runTestCfgServers2 aCfg bCfg initAgentServers
{-# INLINE runTestCfg2 #-}

runTestCfgServers2 :: (HasCallStack, HasTestEnv) => AgentConfig -> AgentConfig -> InitialAgentServers -> AgentMsgId -> (HasCallStack => AgentClient -> AgentClient -> AgentMsgId -> IO ()) -> IO ()
runTestCfgServers2 aCfg bCfg servers baseMsgId runTest =
  withAgentClientsCfgServers2 aCfg bCfg servers $ \a b -> runTest a b baseMsgId
{-# INLINE runTestCfgServers2 #-}

withAgentClientsCfgServers2 :: (HasCallStack, HasTestEnv) => AgentConfig -> AgentConfig -> InitialAgentServers -> (HasCallStack => AgentClient -> AgentClient -> IO a) -> IO a
withAgentClientsCfgServers2 aCfg bCfg servers runTest =
  withAgent 1 aCfg servers testDB $ \a ->
    withAgent 2 bCfg servers testDB2 $ \b ->
      runTest a b

withAgentClientsServers2 :: (HasCallStack, HasTestEnv) => (AgentConfig, InitialAgentServers) -> (AgentConfig, InitialAgentServers) -> (HasCallStack => AgentClient -> AgentClient -> IO a) -> IO a
withAgentClientsServers2 (aCfg, aServers) (bCfg, bServers) runTest =
  withAgent 1 aCfg aServers testDB $ \a ->
    withAgent 2 bCfg bServers testDB2 $ \b ->
      runTest a b

withAgentClientsCfg2 :: (HasCallStack, HasTestEnv) => AgentConfig -> AgentConfig -> (HasCallStack => AgentClient -> AgentClient -> IO a) -> IO a
withAgentClientsCfg2 aCfg bCfg = withAgentClientsCfgServers2 aCfg bCfg initAgentServers
{-# INLINE withAgentClientsCfg2 #-}

withAgentClients2 :: (HasCallStack, HasTestEnv) => (HasCallStack => AgentClient -> AgentClient -> IO a) -> IO a
withAgentClients2 = withAgentClientsCfg2 agentCfg agentCfg
{-# INLINE withAgentClients2 #-}

withAgentClients3 :: (HasCallStack, HasTestEnv) => (HasCallStack => AgentClient -> AgentClient -> AgentClient -> IO ()) -> IO ()
withAgentClients3 runTest =
  withAgentClients2 $ \a b ->
    withAgent 3 agentCfg initAgentServers testDB3 $ \c ->
      runTest a b c

runAgentClientTest :: (HasCallStack, HasTestEnv) => PQSupport -> SndQueueSecured -> Bool -> AgentClient -> AgentClient -> AgentMsgId -> IO ()
runAgentClientTest pqSupport _sqSecured viaProxy alice bob baseId =
  runAgentClientTestPQ viaProxy (alice, IKLinkPQ pqSupport) (bob, pqSupport) baseId

runAgentClientTestPQ :: (HasCallStack, HasTestEnv) => Bool -> (AgentClient, InitialKeys) -> (AgentClient, PQSupport) -> AgentMsgId -> IO ()
runAgentClientTestPQ viaProxy (alice, aPQ) (bob, bPQ) baseId =
  runRight_ $ do
    (bobId, CCLink qInfo Nothing) <- A.createConnection alice NRMInteractive 1 True True SCMInvitation Nothing Nothing aPQ False SMSubscribe
    (aliceId, _) <- A.prepareConnectionToJoin bob 1 True qInfo bPQ
    sqSecured' <- A.joinConnection bob NRMInteractive 1 aliceId True qInfo "bob's connInfo" bPQ SMSubscribe
    liftIO $ sqSecured' `shouldBe` True
    ("", _, A.CONF confId pqSup' _ "bob's connInfo") <- get alice
    liftIO $ pqSup' `shouldBe` CR.connPQEncryption aPQ
    allowConnection alice bobId confId "alice's connInfo"
    let pqEnc = PQEncryption $ pqConnectionMode aPQ bPQ
    get alice ##> ("", bobId, A.CON pqEnc)
    get bob ##> ("", aliceId, A.INFO bPQ "alice's connInfo")
    get bob ##> ("", aliceId, A.CON pqEnc)
    -- message IDs 1 to 3 (or 1 to 4 in v1) get assigned to control messages, so first MSG is assigned ID 4
    let proxySrv = if viaProxy then Just testSMPServer else Nothing
    1 <- msgId <$> A.sendMessage alice bobId pqEnc SMP.noMsgFlags "hello"
    get alice ##> ("", bobId, A.SENT (baseId + 1) proxySrv)
    2 <- msgId <$> A.sendMessage alice bobId pqEnc SMP.noMsgFlags "how are you?"
    get alice ##> ("", bobId, A.SENT (baseId + 2) proxySrv)
    get bob =##> \case ("", c, Msg' _ pq "hello") -> c == aliceId && pq == pqEnc; _ -> False
    ackGetNext bob aliceId (baseId + 1) $ \case ("", c, Msg' _ pq "how are you?") -> c == aliceId && pq == pqEnc; _ -> False
    ackMessage bob aliceId (baseId + 2) Nothing
    3 <- msgId <$> A.sendMessage bob aliceId pqEnc SMP.noMsgFlags "hello too"
    get bob ##> ("", aliceId, A.SENT (baseId + 3) proxySrv)
    4 <- msgId <$> A.sendMessage bob aliceId pqEnc SMP.noMsgFlags "message 1"
    get bob ##> ("", aliceId, A.SENT (baseId + 4) proxySrv)
    get alice =##> \case ("", c, Msg' _ pq "hello too") -> c == bobId && pq == pqEnc; _ -> False
    ackGetNext alice bobId (baseId + 3) $ \case ("", c, Msg' _ pq "message 1") -> c == bobId && pq == pqEnc; _ -> False
    ackMessage alice bobId (baseId + 4) Nothing
    deleteConnection alice bobId
    liftIO $ noMessages alice "nothing else should be delivered to alice"
  where
    msgId = subtract baseId . fst

pqConnectionMode :: InitialKeys -> PQSupport -> Bool
pqConnectionMode pqMode1 pqMode2 = supportPQ (CR.connPQEncryption pqMode1) && supportPQ pqMode2

runAgentClientStressTestOneWay :: (HasCallStack, HasTestEnv) => Int64 -> PQSupport -> Bool -> AgentClient -> AgentClient -> AgentMsgId -> IO ()
runAgentClientStressTestOneWay n pqSupport viaProxy alice bob baseId = runRight_ $ do
  let pqEnc = PQEncryption $ supportPQ pqSupport
  (aliceId, bobId) <- makeConnection_ pqSupport alice bob
  let proxySrv = if viaProxy then Just testSMPServer else Nothing
      message i = "message " <> bshow i
  concurrently_
    ( forM_ ([1 .. n] :: [Int64]) $ \i -> do
        mId <- msgId <$> A.sendMessage alice bobId pqEnc SMP.noMsgFlags (message i)
        liftIO $ do
          mId >= i `shouldBe` True
          let getEvent =
                get alice >>= \case
                  ("", c, A.SENT mId' srv) -> c == bobId && mId' >= baseId + i && srv == proxySrv `shouldBe` True
                  ("", c, QCONT) -> do
                    c == bobId `shouldBe` True
                    getEvent
                  r -> expectationFailure $ "wrong message: " <> show r
          getEvent
    )
    ( let receive i acks
            | i > n = replicateM_ acks $ get bob =##> \case ("", c, OK) -> c == aliceId; _ -> False
            | otherwise =
                get bob >>= \case
                  ("", c, Msg' mId pq msg) -> do
                    liftIO $ c == aliceId && mId >= baseId + i && pq == pqEnc && msg == message i `shouldBe` True
                    ackMessageAsync bob "" aliceId mId Nothing
                    receive (i + 1) (acks + 1)
                  ("", c, OK) | acks > 0 -> do
                    liftIO $ c `shouldBe` aliceId
                    receive i (acks - 1)
                  r -> liftIO $ expectationFailure $ "wrong message: " <> show r
       in receive 1 (0 :: Int)
    )
  liftIO $ noMessagesIngoreQCONT alice "nothing else should be delivered to alice"
  liftIO $ noMessagesIngoreQCONT bob "nothing else should be delivered to bob"
  where
    msgId = subtract baseId . fst

runAgentClientStressTestConc :: (HasCallStack, HasTestEnv) => Int64 -> PQSupport -> Bool -> AgentClient -> AgentClient -> AgentMsgId -> IO ()
runAgentClientStressTestConc n pqSupport viaProxy alice bob _baseId = runRight_ $ do
  (aliceId, bobId) <- makeConnection_ pqSupport alice bob
  amId <- newTVarIO 0
  bmId <- newTVarIO 0
  finished <- newTVarIO (0 :: Int)
  let n2 = n `div` 2
  mapConcurrently_ id
    ( [ send alice bobId [1 .. n2],
        send alice bobId [n2 + 1 .. n],
        send bob aliceId [1 .. n2],
        send bob aliceId [n2 + 1 .. n],
        receive alice bobId amId finished (n, n, n, 2 * n),
        receive bob aliceId bmId finished (n, n, n, 2 * n)
      ] :: [ExceptT AgentErrorType IO ()]
    )
  liftIO $ noMessagesIngoreQCONT alice "nothing else should be delivered to alice"
  liftIO $ noMessagesIngoreQCONT bob "nothing else should be delivered to bob"
  where
    pqEnc = PQEncryption $ supportPQ pqSupport
    proxySrv = if viaProxy then Just testSMPServer else Nothing
    message i = "message " <> bshow i
    send :: AgentClient -> ConnId -> [Int64] -> ExceptT AgentErrorType IO ()
    send a bId = mapM_ $ \i -> void $ A.sendMessage a bId pqEnc SMP.noMsgFlags (message i)
    receive :: AgentClient -> ConnId -> TVar AgentMsgId -> TVar Int -> (Int64, Int64, Int64, Int64) -> ExceptT AgentErrorType IO ()
    receive a bId mIdVar finished acc' = loop acc' >> atomically (modifyTVar' finished (+ 1)) >> liftIO drain
      where
        drain =
          timeout 100000 (get a) >>= \case
            Just ("", _, QCONT) -> drain
            Just r -> expectationFailure $ "unexpected: " <> show r
            Nothing -> do
              allFinished <- (== 2) <$> readTVarIO finished
              unless allFinished drain
        loop (0, 0, 0, 0) = pure ()
        loop acc@(s, !m, !r, !o) =
          timeout 10000000 (get a) >>= \case
            Nothing -> error $ "timeout " <> show acc
            Just evt -> case evt of
              ("", c, A.SENT _mId srv) -> do
                liftIO $ c == bId && srv == proxySrv `shouldBe` True
                unless (s > 0) $ error "unexpected SENT"
                loop (s - 1, m, r, o)
              ("", c, QCONT) -> do
                liftIO $ c == bId `shouldBe` True
                loop  (s, m, r, o)
              ("", c, Msg' mId pq msg) -> do
                -- tests that mId increases
                liftIO $ (mId >) <$> atomically (swapTVar mIdVar mId) `shouldReturn` True
                liftIO $ c == bId && pq == pqEnc && ("message " `B.isPrefixOf` msg) `shouldBe` True
                ackMessageAsync a "123" bId mId (Just "")
                unless (m > 0) $ error "unexpected MSG"
                loop (s, m - 1, r, o)
              ("", c, Rcvd' mId _rcvdMsgId) -> do
                liftIO $ (mId >) <$> atomically (swapTVar mIdVar mId) `shouldReturn` True
                liftIO $ c == bId `shouldBe` True
                ackMessageAsync a "123" bId mId Nothing
                unless (r > 0) $ error "unexpected RCVD"
                loop (s, m, r - 1, o)
              ("123", c, OK) -> do
                liftIO $ c == bId `shouldBe` True
                unless (o > 0) $ error "unexpected OK"
                loop (s, m, r, o - 1)
              _ -> liftIO $ expectationFailure $ "unexpected: " <> show r

testJoinUsedInvitation :: (HasCallStack, HasTestEnv) => IO ()
testJoinUsedInvitation =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    (bobId, CCLink qInfo Nothing) <- A.createConnection alice NRMInteractive 1 True True SCMInvitation Nothing Nothing (IKLinkPQ PQSupportOn) False SMSubscribe
    (aliceId, _) <- A.prepareConnectionToJoin bob 1 True qInfo PQSupportOn
    _ <- A.joinConnection bob NRMInteractive 1 aliceId True qInfo "bob's connInfo" PQSupportOn SMSubscribe
    ("", _, A.CONF confId _ _ "bob's connInfo") <- get alice
    allowConnection alice bobId confId "alice's connInfo"
    get alice ##> ("", bobId, A.CON PQEncOn)
    get bob ##> ("", aliceId, A.INFO PQSupportOn "alice's connInfo")
    get bob ##> ("", aliceId, A.CON PQEncOn)
    (aliceId', _) <- A.prepareConnectionToJoin bob 1 True qInfo PQSupportOn
    r <- liftIO . runExceptT $ A.joinConnection bob NRMInteractive 1 aliceId' True qInfo "bob's connInfo" PQSupportOn SMSubscribe
    liftIO $ r `shouldBe` Left (CONN DUPLICATE "")
    exchangeGreetings alice bobId bob aliceId

testConfClientVersionBelowAgentVersion :: (HasCallStack, HasTestEnv) => IO ()
testConfClientVersionBelowAgentVersion =
  withAgentClientsCfg2 agentCfg agentCfg {smpClientVRange = mkVersionRange 3 3} $ \alice bob -> runRight_ $ do
    (bobId, CCLink qInfo Nothing) <- A.createConnection alice NRMInteractive 1 True True SCMInvitation Nothing Nothing (IKLinkPQ PQSupportOn) False SMSubscribe
    (aliceId, _) <- A.prepareConnectionToJoin bob 1 True qInfo PQSupportOn
    _ <- A.joinConnection bob NRMInteractive 1 aliceId True qInfo "bob's connInfo" PQSupportOn SMSubscribe
    get alice =##> \case ("", c, ERR (AGENT A_VERSION)) -> c == bobId; _ -> False

testConfirmationWithSenderKey :: (HasCallStack, HasTestEnv) => IO ()
testConfirmationWithSenderKey = withAgent 1 agentCfg initAgentServers testDB $ \alice -> do
  (bobId, CRInvitationUri ConnReqUriData {crSmpQueues = SMPQueueUri _ SMPQueueAddress {senderId, dhPublicKey} :| _} _) <- runRight $ createConnection alice 1 True SCMInvitation Nothing SMSubscribe
  g <- C.newRandom
  (sndKey, _) <- atomically $ C.generateAuthKeyPair C.SEd25519 g
  (dhKey, dhPrivKey) <- atomically $ C.generateKeyPair g
  nonce <- atomically $ C.randomCbNonce g
  let conf = AgentConfirmation {agentVersion = currentSMPAgentVersion, e2eEncryption_ = Nothing, encConnInfo = ""}
  Right encBody <- pure $ C.cbEncrypt (C.dh' dhPublicKey dhPrivKey) nonce (smpEncode $ SMP.ClientMessage (SMP.PHConfirmation sndKey) $ smpEncode conf) SMP.e2eEncConfirmationLength
  let msg = smpEncode $ SMP.ClientMsgEnvelope (SMP.PubHeader SMP.currentSMPClientVersion (Just dhKey)) nonce encBody
  ts <- getCurrentTime
  smp <- either (fail . show) pure =<< getProtocolClient g NRMInteractive (1, testSMPServer, Nothing) defaultSMPClientConfig [] Nothing ts (\_ -> pure ())
  runRight_ $ sendSMPMessage smp NRMInteractive Nothing senderId SMP.noMsgFlags msg
  get alice ##> ("", bobId, ERR $ AGENT A_VERSION)

testEarlierHandshakeCommands :: (HasCallStack, HasTestEnv) => IO ()
testEarlierHandshakeCommands = do
  (aliceId, bobId) <- withAgentClients2 $ \alice bob -> runRight $ makeConnection alice bob
  g <- C.newRandom
  (sndKey, _) <- atomically $ C.generateAuthKeyPair C.SEd25519 g
  withAgentClients2 $ \alice bob -> do
    addCommand alice bobId $ ICAllowSecure (SMP.EntityId "1") (Just sndKey)
    addCommand bob aliceId $ ICDuplexSecure (SMP.EntityId "1") sndKey
    runRight_ $ do
      subscribeConnection alice bobId
      get alice =##> \case ("", c, ERR (AGENT A_VERSION)) -> c == bobId; _ -> False
      subscribeConnection bob aliceId
      get bob =##> \case ("", c, ERR (AGENT A_VERSION)) -> c == aliceId; _ -> False
      exchangeGreetings alice bobId bob aliceId
  where
    addCommand c connId cmd =
      withTransaction (store $ agentEnv c) (\db -> createCommand db "" connId (Just testSMPServer) $ AInternalCommand cmd) `shouldReturn` Right ()

testInvitationWithoutSenderSecure :: (HasCallStack, HasTestEnv) => IO ()
testInvitationWithoutSenderSecure =
  withAgentClients2 $ \alice bob -> do
    (_, cReq@(CRInvitationUri crData@ConnReqUriData {crSmpQueues = SMPQueueUri vr (SMPQueueAddress srv sId dhKey _) :| _} e2eParams)) <- runRight $ createConnection alice 1 True SCMInvitation Nothing SMSubscribe
    let cReq' = CRInvitationUri crData {crSmpQueues = [SMPQueueUri vr $ SMPQueueAddress srv sId dhKey Nothing]} e2eParams
    connRequestAgentVersion bob cReq' `shouldReturn` Nothing
    runLeft (A.prepareConnectionToJoin bob 1 True cReq' PQSupportOn) `shouldReturn` AGENT A_VERSION
    (aliceId, _) <- runRight $ A.prepareConnectionToJoin bob 1 True cReq PQSupportOn
    runLeft (A.joinConnection bob NRMInteractive 1 aliceId True cReq' "bob's connInfo" PQSupportOn SMSubscribe) `shouldReturn` AGENT A_VERSION
    runLeft (A.joinConnectionAsync bob "1" False aliceId True cReq' "bob's connInfo" PQSupportOn SMSubscribe) `shouldReturn` AGENT A_VERSION

testReplyQueueWithoutSenderSecure :: (HasCallStack, HasTestEnv) => IO ()
testReplyQueueWithoutSenderSecure =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    (bobId, cReq) <- createConnection alice 1 True SCMInvitation Nothing SMSubscribe
    void $ joinConnection bob 1 True cReq "bob's connInfo" SMSubscribe
    ("", _, CONF confId _ "bob's connInfo") <- get alice
    let st = store $ agentEnv alice
        withoutQueueMode (SMPQueueInfo v (SMPQueueAddress srv sId dhKey _)) = SMPQueueInfo v $ SMPQueueAddress srv sId dhKey Nothing
    [(qInfos, cId)] <- liftIO $ withTransaction st (`DB.query_` "SELECT smp_reply_queues, conn_id FROM conn_confirmations")
    liftIO $ cId `shouldBe` bobId
    liftIO $ withTransaction st $ \db -> DB.execute db "UPDATE conn_confirmations SET smp_reply_queues = ? WHERE conn_id = ?" (map withoutQueueMode qInfos, bobId)
    allowConnection alice bobId confId "alice's connInfo"
    get alice =##> \case ("", c, ERR (AGENT A_VERSION)) -> c == bobId; _ -> False
    Right (SomeConn _ RcvConnection {}) <- liftIO $ withTransaction st (`getConn` bobId)
    liftIO $ noMessages bob "nothing delivered to bob"

testJoinAddressOldClientVersion :: (HasCallStack, HasTestEnv) => IO ()
testJoinAddressOldClientVersion =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    (_, CRContactUri crData@ConnReqUriData {crSmpQueues = SMPQueueUri _ addr :| _} addrKeys) <- createConnection alice 1 True SCMContact Nothing SMSubscribe
    let cReq = CRContactUri crData {crSmpQueues = [SMPQueueUri (mkVersionRange 1 2) addr]} addrKeys
    (aliceId, _) <- A.prepareConnectionToJoin bob 1 True cReq PQSupportOn
    sqSecured <- A.joinConnection bob NRMInteractive 1 aliceId True cReq "bob's connInfo" PQSupportOn SMSubscribe
    liftIO $ sqSecured `shouldBe` False
    ("", _, A.REQ invId _ _ "bob's connInfo" _ _) <- get alice
    (bobId, _) <- A.prepareConnectionToAccept alice 1 True invId PQSupportOn
    _ <- acceptContact alice 1 bobId True invId "alice's connInfo" PQSupportOn SMSubscribe
    ("", _, A.CONF confId _ _ "alice's connInfo") <- get bob
    allowConnection bob aliceId confId "bob's connInfo"
    get alice ##> ("", bobId, INFO "bob's connInfo")
    get alice ##> ("", bobId, CON)
    get bob ##> ("", aliceId, CON)

testX25519SndKeys :: (HasCallStack, HasTestEnv) => IO ()
testX25519SndKeys =
  withAgentClients2 $ \alice bob -> do
    (aliceId, bobId) <- runRight $ makeConnection alice bob
    checkX25519SndKey alice bobId
    checkX25519SndKey bob aliceId

checkX25519SndKey :: AgentClient -> ConnId -> IO ()
checkX25519SndKey c connId = do
  Right (SomeConn _ (DuplexConnection _ _ (SndQueue {sndPrivateKey = C.APrivateAuthKey C.SX25519 _} :| _))) <- withTransaction (store $ agentEnv c) (`getConn` connId)
  pure ()

testEnablePQEncryption :: (HasCallStack, HasTestEnv) => IO ()
testEnablePQEncryption =
  withAgentClients2 $ \ca cb -> runRight_ $ do
    g <- liftIO C.newRandom
    (aId, bId) <- makeConnection_ PQSupportOff ca cb
    let a = (ca, aId)
        b = (cb, bId)
    (a, 2, "msg 1") \#>\ b
    (b, 3, "msg 2") \#>\ a
    -- 45 bytes is used by agent message envelope inside double ratchet message envelope
    let largeMsg g' pqEnc = atomically $ C.randomBytes (e2eEncAgentMsgLength pqEnc - 45) g'
    lrg <- largeMsg g PQSupportOff
    (a, 4, lrg) \#>\ b
    (b, 5, lrg) \#>\ a
    -- switched to smaller envelopes (before reporting PQ encryption enabled)
    sml <- largeMsg g PQSupportOn
    -- fail because of message size
    Left (A.CMD LARGE _) <- tryError $ A.sendMessage ca bId PQEncOn SMP.noMsgFlags lrg
    (7, PQEncOff) <- A.sendMessage ca bId PQEncOn SMP.noMsgFlags sml
    get ca =##> \case ("", connId, SENT 7) -> connId == bId; _ -> False
    get cb =##> \case ("", connId, MsgErr' 6 MsgSkipped {} PQEncOff msg') -> connId == aId && msg' == sml; _ -> False
    ackMessage cb aId 6 Nothing
    -- -- fail in reply to sync IDss
    Left (A.CMD LARGE _) <- tryError $ A.sendMessage cb aId PQEncOn SMP.noMsgFlags lrg
    (8, PQEncOff) <- A.sendMessage cb aId PQEncOn SMP.noMsgFlags sml
    get cb =##> \case ("", connId, SENT 8) -> connId == aId; _ -> False
    get ca =##> \case ("", connId, MsgErr' 8 MsgSkipped {} PQEncOff msg') -> connId == bId && msg' == sml; _ -> False
    ackMessage ca bId 8 Nothing
    (a, 9, sml) \#>! b
    -- PQ encryption now enabled
    (b, 10, sml) !#>! a
    (a, 11, sml) !#>! b
    (b, 12, sml) !#>! a
    -- disabling PQ encryption
    (a, 13, sml) !#>\ b
    (b, 14, sml) !#>\ a
    (a, 15, sml) \#>\ b
    (b, 16, sml) \#>\ a
    -- enabling PQ encryption again
    (a, 17, sml) \#>! b
    (b, 18, sml) \#>! a
    (a, 19, sml) \#>! b
    (b, 20, sml) !#>! a
    (a, 21, sml) !#>! b
    -- disabling PQ encryption again
    (b, 22, sml) !#>\ a
    (a, 23, sml) !#>\ b
    (b, 24, sml) \#>\ a
    (a, 25, sml) \#>\ b
    -- PQ encryption is now disabled, but support remained enabled, so we still cannot send larger messages
    Left (A.CMD LARGE _) <- tryError $ A.sendMessage ca bId PQEncOff SMP.noMsgFlags (sml <> "123456")
    Left (A.CMD LARGE _) <- tryError $ A.sendMessage cb aId PQEncOff SMP.noMsgFlags (sml <> "123456")
    pure ()
  where
    (\#>\) = PQEncOff `sndRcv` PQEncOff
    (\#>!) = PQEncOff `sndRcv` PQEncOn
    (!#>!) = PQEncOn `sndRcv` PQEncOn
    (!#>\) = PQEncOn `sndRcv` PQEncOff

sndRcv :: PQEncryption -> PQEncryption -> ((AgentClient, ConnId), AgentMsgId, MsgBody) -> (AgentClient, ConnId) -> ExceptT AgentErrorType IO ()
sndRcv pqEnc pqEnc' ((c1, id1), mId, msg) (c2, id2) = do
  r <- A.sendMessage c1 id2 pqEnc' SMP.noMsgFlags msg
  liftIO $ r `shouldBe` (mId, pqEnc)
  get c1 =##> \case ("", connId, SENT mId') -> connId == id2 && mId' == mId; _ -> False
  get c2 =##> \case ("", connId, Msg' mId' pq msg') -> connId == id1 && mId' == mId && msg' == msg && pq == pqEnc; _ -> False
  ackMessage c2 id1 mId Nothing

testAgentClient3 :: (HasCallStack, HasTestEnv) => IO ()
testAgentClient3 =
  withAgentClients3 $ \a b c -> runRight_ $ do
    (aIdForB, bId) <- makeConnection a b
    (aIdForC, cId) <- makeConnection a c

    2 <- sendMessage a bId SMP.noMsgFlags "b4"
    2 <- sendMessage a cId SMP.noMsgFlags "c4"
    3 <- sendMessage a bId SMP.noMsgFlags "b5"
    3 <- sendMessage a cId SMP.noMsgFlags "c5"
    liftIO $
      getInAnyOrder
        a
        [ \case ("", connId, AEvt SAEConn (SENT 2)) -> connId == bId; _ -> False,
          \case ("", connId, AEvt SAEConn (SENT 2)) -> connId == cId; _ -> False,
          \case ("", connId, AEvt SAEConn (SENT 3)) -> connId == bId; _ -> False,
          \case ("", connId, AEvt SAEConn (SENT 3)) -> connId == cId; _ -> False
        ]
    get b =##> \case ("", connId, Msg "b4") -> connId == aIdForB; _ -> False
    ackGetNext b aIdForB 2 $ \case ("", connId, Msg "b5") -> connId == aIdForB; _ -> False
    ackMessage b aIdForB 3 Nothing
    get c =##> \case ("", connId, Msg "c4") -> connId == aIdForC; _ -> False
    ackGetNext c aIdForC 2 $ \case ("", connId, Msg "c5") -> connId == aIdForC; _ -> False
    ackMessage c aIdForC 3 Nothing

runAgentClientContactTest :: (HasCallStack, HasTestEnv) => PQSupport -> SndQueueSecured -> Bool -> AgentClient -> AgentClient -> AgentMsgId -> IO ()
runAgentClientContactTest pqSupport sqSecured viaProxy alice bob baseId =
  runAgentClientContactTestPQ sqSecured viaProxy (alice, IKLinkPQ pqSupport) (bob, pqSupport) baseId

runAgentClientContactTestPQ :: (HasCallStack, HasTestEnv) => SndQueueSecured -> Bool -> (AgentClient, InitialKeys) -> (AgentClient, PQSupport) -> AgentMsgId -> IO ()
runAgentClientContactTestPQ sqSecured viaProxy (alice, aPQ) (bob, bPQ) baseId =
  runRight_ $ do
    (_, CCLink qInfo Nothing) <- A.createConnection alice NRMInteractive 1 True True SCMContact Nothing Nothing aPQ False SMSubscribe
    (aliceId, _) <- A.prepareConnectionToJoin bob 1 True qInfo bPQ
    sqSecuredJoin <- A.joinConnection bob NRMInteractive 1 aliceId True qInfo "bob's connInfo" bPQ SMSubscribe
    liftIO $ sqSecuredJoin `shouldBe` False -- joining via contact address connection
    ("", _, A.REQ invId pqSup' _ "bob's connInfo" _ _) <- get alice
    liftIO $ pqSup' `shouldBe` PQSupportOn
    (bobId, _) <- A.prepareConnectionToAccept alice 1 True invId (CR.connPQEncryption aPQ)
    sqSecured' <- acceptContact alice 1 bobId True invId "alice's connInfo" (CR.connPQEncryption aPQ) SMSubscribe
    liftIO $ sqSecured' `shouldBe` sqSecured
    ("", _, A.CONF confId pqSup'' _ "alice's connInfo") <- get bob
    liftIO $ pqSup'' `shouldBe` bPQ
    allowConnection bob aliceId confId "bob's connInfo"
    let pqEnc = PQEncryption $ pqConnectionMode aPQ bPQ
    get alice ##> ("", bobId, A.INFO (CR.connPQEncryption aPQ) "bob's connInfo")
    get alice ##> ("", bobId, A.CON pqEnc)
    get bob ##> ("", aliceId, A.CON pqEnc)
    -- message IDs 1 to 3 (or 1 to 4 in v1) get assigned to control messages, so first MSG is assigned ID 4
    let proxySrv = if viaProxy then Just testSMPServer else Nothing
    1 <- msgId <$> A.sendMessage alice bobId pqEnc SMP.noMsgFlags "hello"
    get alice ##> ("", bobId, A.SENT (baseId + 1) proxySrv)
    2 <- msgId <$> A.sendMessage alice bobId pqEnc SMP.noMsgFlags "how are you?"
    get alice ##> ("", bobId, A.SENT (baseId + 2) proxySrv)
    get bob =##> \case ("", c, Msg' _ pq "hello") -> c == aliceId && pq == pqEnc; _ -> False
    ackGetNext bob aliceId (baseId + 1) $ \case ("", c, Msg' _ pq "how are you?") -> c == aliceId && pq == pqEnc; _ -> False
    ackMessage bob aliceId (baseId + 2) Nothing
    3 <- msgId <$> A.sendMessage bob aliceId pqEnc SMP.noMsgFlags "hello too"
    get bob ##> ("", aliceId, A.SENT (baseId + 3) proxySrv)
    4 <- msgId <$> A.sendMessage bob aliceId pqEnc SMP.noMsgFlags "message 1"
    get bob ##> ("", aliceId, A.SENT (baseId + 4) proxySrv)
    get alice =##> \case ("", c, Msg' _ pq "hello too") -> c == bobId && pq == pqEnc; _ -> False
    ackGetNext alice bobId (baseId + 3) $ \case ("", c, Msg' _ pq "message 1") -> c == bobId && pq == pqEnc; _ -> False
    ackMessage alice bobId (baseId + 4) Nothing
    deleteConnection alice bobId
    liftIO $ noMessages alice "nothing else should be delivered to alice"
  where
    msgId = subtract baseId . fst

testContactRequestZeroSecret :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testContactRequestZeroSecret ps = withSmpServer ps $ withAgentClients2 $ \alice bob -> do
  (contactId, qInfo@(CRContactUri ConnReqUriData {crSmpQueues = SMPQueueUri _ SMPQueueAddress {senderId} :| _} _)) <- runRight $ createConnection alice 1 True SCMContact Nothing SMSubscribe
  (_, cReq) <- runRight $ createConnection bob 1 True SCMInvitation Nothing SMSubscribe
  g <- C.newRandom
  (_, pk) <- atomically $ C.generateKeyPair g
  nonce <- atomically $ C.randomCbNonce g
  let k = C.PublicKeyX25519 . throwCryptoError . X25519.publicKey $ B.replicate 32 '\0'
      inv = AgentInvitation {agentVersion = currentSMPAgentVersion, connReq = cReq, connInfo = "bob's connInfo"}
  Right encBody <- pure $ C.cbEncrypt (C.dh' k pk) nonce (smpEncode $ SMP.ClientMessage SMP.PHEmpty $ smpEncode inv) SMP.e2eEncConfirmationLength
  let msg = smpEncode $ SMP.ClientMsgEnvelope (SMP.PubHeader SMP.currentSMPClientVersion (Just k)) nonce encBody
  ts <- getCurrentTime
  smp <- either (fail . show) pure =<< getProtocolClient g NRMInteractive (1, testSMPServer, Nothing) defaultSMPClientConfig [] Nothing ts (\_ -> pure ())
  runRight_ $ sendSMPMessage smp NRMInteractive Nothing senderId SMP.noMsgFlags msg
  get alice ##> ("", contactId, ERR $ AGENT $ A_CRYPTO DECRYPT_CB)
  runRight_ $ do
    void $ joinConnection bob 1 True qInfo "bob's connInfo" SMSubscribe
    get alice =##> \case ("", c, REQ _ _ "bob's connInfo") -> c == contactId; _ -> False

testDeleteAcceptedContactRequest :: (HasCallStack, HasTestEnv) => Bool -> Bool -> IO ()
testDeleteAcceptedContactRequest useDR asyncAccept =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    (addrConnId, CCLink connReq Nothing) <- A.createConnection alice NRMInteractive 1 True True SCMContact Nothing Nothing IKPQOn useDR SMSubscribe
    (aliceId, _) <- A.prepareConnectionToJoin bob 1 True connReq PQSupportOn
    void $ A.joinConnection bob NRMInteractive 1 aliceId True connReq "bob's connInfo" PQSupportOn SMSubscribe
    ("", _, A.REQ invId _ _ "bob's connInfo" binding _) <- get alice
    liftIO $ isRatchet binding `shouldBe` useDR
    liftIO $ connInvitations alice `shouldReturn` [(invId, Just addrConnId)]
    (bobId, _) <- A.prepareConnectionToAccept alice 1 True invId PQSupportOn
    if asyncAccept
      then do
        liftIO $ setUserNetworkInfo alice $ UserNetworkInfo UNNone False
        acceptContactAsync alice "1" bobId True invId "alice's connInfo" PQSupportOn SMSubscribe
        liftIO $ connInvitations alice `shouldReturn` []
        liftIO $ setUserNetworkInfo alice $ UserNetworkInfo UNOther True
        get alice =##> \case ("1", c, A.JOINED _) -> c == bobId; _ -> False
      else do
        void $ acceptContact alice 1 bobId True invId "alice's connInfo" PQSupportOn SMSubscribe
        liftIO $ connInvitations alice `shouldReturn` []
    ("", _, A.CONF confId _ _ "alice's connInfo") <- get bob
    allowConfirmGreet alice bobId bob aliceId confId IKPQOn $ PQEncryption $ pqConnectionMode IKPQOn PQSupportOn
  where
    isRatchet = \case
      CRBRatchet _ -> True
      CRBRequest _ -> False

testAcceptContactAsyncRetry :: (HasCallStack, HasTestEnv) => Bool -> IO ()
testAcceptContactAsyncRetry useDR = withAgent 2 agentCfg initAgentServers testDB2 $ \bob -> do
  (addrConnId, invId, aliceId) <- withAgent 1 agentCfg initAgentServers testDB $ \alice -> runRight $ do
    (addrConnId, CCLink connReq Nothing) <- A.createConnection alice NRMInteractive 1 True True SCMContact Nothing Nothing IKPQOn useDR SMSubscribe
    (aliceId, _) <- A.prepareConnectionToJoin bob 1 True connReq PQSupportOn
    void $ A.joinConnection bob NRMInteractive 1 aliceId True connReq "bob's connInfo" PQSupportOn SMSubscribe
    ("", _, A.REQ invId _ _ "bob's connInfo" _ _) <- get alice
    pure (addrConnId, invId, aliceId)
  withAgent 3 agentCfg initAgentServers testDB $ \alice -> do
    (bobId, _) <- runRight $ A.prepareConnectionToAccept alice 1 True invId PQSupportOn
    withTransaction (store $ agentEnv alice) (`DB.execute_` "ALTER TABLE commands RENAME TO commands_")
    Left (A.INTERNAL e) <- runExceptT $ acceptContactAsync alice "1" bobId True invId "alice's connInfo" PQSupportOn SMSubscribe
    e `shouldContain` "commands"
    withTransaction (store $ agentEnv alice) (`DB.execute_` "ALTER TABLE commands_ RENAME TO commands")
    connInvitations alice `shouldReturn` [(invId, Just addrConnId)]
    runRight_ $ do
      acceptContactAsync alice "1" bobId True invId "alice's connInfo" PQSupportOn SMSubscribe
      liftIO $ connInvitations alice `shouldReturn` []
      get alice =##> \case ("1", c, A.JOINED _) -> c == bobId; _ -> False
      ("", _, A.CONF confId _ _ "alice's connInfo") <- get bob
      allowConfirmGreet alice bobId bob aliceId confId IKPQOn $ PQEncryption $ pqConnectionMode IKPQOn PQSupportOn

testDeleteRequestInvitation :: (HasCallStack, HasTestEnv) => IO ()
testDeleteRequestInvitation =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    (addrConnId, CCLink connReq Nothing) <- A.createConnection alice NRMInteractive 1 True True SCMContact Nothing Nothing IKPQOn True SMSubscribe
    (aliceId, _) <- A.prepareConnectionToJoin bob 1 True connReq PQSupportOn
    void $ A.joinConnection bob NRMInteractive 1 aliceId True connReq "bob's connInfo" PQSupportOn SMSubscribe
    ("", _, A.REQ invId _ _ "bob's connInfo" _ True) <- get alice
    liftIO $ connInvitations alice `shouldReturn` [(invId, Just addrConnId)]
    deleteRequestInvitation alice invId
    liftIO $ connInvitations alice `shouldReturn` []
    deleteRequestInvitation alice invId
    liftIO $ noMessages bob "nothing delivered to bob"

allowConfirmGreet :: HasCallStack => AgentClient -> ConnId -> AgentClient -> ConnId -> ConfirmationId -> InitialKeys -> PQEncryption -> ExceptT AgentErrorType IO ()
allowConfirmGreet alice bobId bob aliceId confId addrIK pqEnc = do
  allowConnection bob aliceId confId "bob's connInfo"
  get alice ##> ("", bobId, A.INFO (CR.connPQEncryption addrIK) "bob's connInfo")
  get alice ##> ("", bobId, A.CON pqEnc)
  get bob ##> ("", aliceId, A.CON pqEnc)
  exchangeGreetings_ pqEnc alice bobId bob aliceId

-- DR-advertising contact address, across accept/join modes, InitialKeys, and joiner PQ
runAgentClientContactDRTest_ :: (HasCallStack, HasTestEnv) => Bool -> Bool -> InitialKeys -> Bool -> PQSupport -> (ASrvTransport, AStoreType) -> IO ()
runAgentClientContactDRTest_ asyncAccept asyncJoin addrIK useDR bPQ ps = withSmpServer ps $ withAgentClients2 $ \alice bob -> do
  g <- C.newRandom
  rootKey <- atomically $ C.generateKeyPair g
  linkEntId <- atomically $ C.randomBytes 32 g
  let userCtData = UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData "test user data", ratchetKeys = Nothing}
      userLinkData = UserContactLinkData userCtData
      pqEnc = PQEncryption $ pqConnectionMode addrIK bPQ
  runRight_ $ do
    (ccLink@(CCLink _ (Just shortLink)), preparedParams) <- A.prepareConnectionLink alice 1 rootKey linkEntId True Nothing addrIK True Nothing
    _ <- A.createConnectionForLink alice NRMInteractive 1 True ccLink preparedParams userLinkData SMSubscribe
    (_, ContactLinkData _ userCtData', connReq') <- getConnShortLink bob 1 shortLink
    -- the advertised bundle carries a KEM only for IKUsePQ (PQ from message 1)
    liftIO $ case ratchetKeys userCtData' of
      Just (_, CR.E2ERatchetParamsUri _ _ _ kem_) ->
        isJust kem_ `shouldBe` supportPQ (CR.initialPQEncryption False addrIK)
      Nothing -> expectationFailure "address must advertise DR ratchet keys"
    -- classic (non-DR) join drops the address keys from the request
    let connReqJoin = if useDR then connReq' else case connReq' of CRContactUri d _ -> CRContactUri d Nothing
    (aliceId, _) <- A.prepareConnectionToJoin bob 1 True connReqJoin bPQ
    if asyncJoin
      then do
        A.joinConnectionAsync bob "join" False aliceId True connReqJoin "bob's connInfo" bPQ SMSubscribe
        get bob =##> \case ("join", c, A.JOINED sqSecured) -> c == aliceId && not sqSecured; _ -> False
      else do
        sqSecuredJoin <- A.joinConnection bob NRMInteractive 1 aliceId True connReqJoin "bob's connInfo" bPQ SMSubscribe
        liftIO $ sqSecuredJoin `shouldBe` False
    ("", _, A.REQ invId reqPQ _ "bob's connInfo" _ _) <- get alice
    liftIO $ reqPQ `shouldBe` PQSupportOn
    (bobId, _) <- A.prepareConnectionToAccept alice 1 True invId (CR.connPQEncryption addrIK)
    if asyncAccept
      then do
        acceptContactAsync alice "accept" bobId True invId "alice's connInfo" (CR.connPQEncryption addrIK) SMSubscribe
        get alice =##> \case ("accept", c, A.JOINED _) -> c == bobId; _ -> False
      else void $ acceptContact alice 1 bobId True invId "alice's connInfo" (CR.connPQEncryption addrIK) SMSubscribe
    ("", _, A.CONF confId confPQ _ "alice's connInfo") <- get bob
    liftIO $ confPQ `shouldBe` bPQ
    allowConfirmGreet alice bobId bob aliceId confId addrIK pqEnc

-- DR advertising via createConnection (sync) and createConnectionAsync (async NEW), reaching newRcvConnSrv
runCreateConnectionDRTest_ :: (HasCallStack, HasTestEnv) => Bool -> InitialKeys -> PQSupport -> (ASrvTransport, AStoreType) -> IO ()
runCreateConnectionDRTest_ asyncNew addrIK bPQ ps = withSmpServer ps $ withAgentClients2 $ \alice bob -> do
  let userLinkData = UserContactLinkData UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData "test user data", ratchetKeys = Nothing}
      pqEnc = PQEncryption $ pqConnectionMode addrIK bPQ
  runRight_ $ do
    connReq <-
      if asyncNew
        then do
          addrConnId <- prepareConnectionToCreate alice 1 True SCMContact (CR.connPQEncryption addrIK)
          createConnectionAsync alice "1" addrConnId True SCMContact addrIK True SMSubscribe
          ("1", _, INV (ACR SCMContact cReq)) <- get alice
          pure cReq
        else do
          (_, CCLink cReq _) <- A.createConnection alice NRMInteractive 1 True True SCMContact (Just userLinkData) Nothing addrIK True SMSubscribe
          pure cReq
    let CRContactUri _ addrKeys_ = connReq
    liftIO $ case addrKeys_ of
      Just (_, CR.E2ERatchetParamsUri _ _ _ kem_) -> isJust kem_ `shouldBe` supportPQ (CR.initialPQEncryption False addrIK)
      Nothing -> expectationFailure "createConnection must advertise DR ratchet keys"
    (aliceId, _) <- A.prepareConnectionToJoin bob 1 True connReq bPQ
    void $ A.joinConnection bob NRMInteractive 1 aliceId True connReq "bob's connInfo" bPQ SMSubscribe
    ("", _, A.REQ invId _ _ "bob's connInfo" _ _) <- get alice
    (bobId, _) <- A.prepareConnectionToAccept alice 1 True invId (CR.connPQEncryption addrIK)
    void $ acceptContact alice 1 bobId True invId "alice's connInfo" (CR.connPQEncryption addrIK) SMSubscribe
    ("", _, A.CONF confId _ _ "alice's connInfo") <- get bob
    allowConfirmGreet alice bobId bob aliceId confId addrIK pqEnc

testContactDRMatrix :: HasCallStack => (ASrvTransport, AStoreType) -> Spec
testContactDRMatrix ps = do
  describe "DR join (ratchet from the invitation)" $ drRows False True False
  describe "classic join, ratchet keys ignored" $ drRows False False False
  describe "DR join, async accept (JOIN command)" $ drRows True True False
  describe "DR join, async join (JOIN command)" $ drRows False True True
  where
    drRows asyncAccept useDR asyncJoin = do
      it "IKPQOff, dh join" $ runAgentClientContactDRTest_ asyncAccept asyncJoin IKPQOff useDR PQSupportOff ps
      it "IKPQOff, pq join" $ runAgentClientContactDRTest_ asyncAccept asyncJoin IKPQOff useDR PQSupportOn ps
      it "IKPQOn, dh join" $ runAgentClientContactDRTest_ asyncAccept asyncJoin IKPQOn useDR PQSupportOff ps
      it "IKPQOn, pq join" $ runAgentClientContactDRTest_ asyncAccept asyncJoin IKPQOn useDR PQSupportOn ps
      it "IKUsePQ, dh join" $ runAgentClientContactDRTest_ asyncAccept asyncJoin IKUsePQ useDR PQSupportOff ps
      it "IKUsePQ, pq join" $ runAgentClientContactDRTest_ asyncAccept asyncJoin IKUsePQ useDR PQSupportOn ps

joinContactDR :: HasCallStack => AgentClient -> AgentClient -> ConnectionRequestUri 'CMContact -> InitialKeys -> PQEncryption -> ExceptT AgentErrorType IO ()
joinContactDR alice requester connReq addrIK pqEnc = do
  (aliceId, _) <- A.prepareConnectionToJoin requester 1 True connReq PQSupportOn
  void $ A.joinConnection requester NRMInteractive 1 aliceId True connReq "bob's connInfo" PQSupportOn SMSubscribe
  ("", _, A.REQ invId _ _ "bob's connInfo" _ _) <- get alice
  (reqId, _) <- A.prepareConnectionToAccept alice 1 True invId (CR.connPQEncryption addrIK)
  void $ acceptContact alice 1 reqId True invId "alice's connInfo" (CR.connPQEncryption addrIK) SMSubscribe
  ("", _, A.CONF confId _ _ "alice's connInfo") <- get requester
  allowConfirmGreet alice reqId requester aliceId confId addrIK pqEnc

testAddressKeyRotation :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testAddressKeyRotation ps = withSmpServer ps $ withAgentClients3 $ \alice bob carol -> do
  g <- C.newRandom
  rootKey <- atomically $ C.generateKeyPair g
  linkEntId <- atomically $ C.randomBytes 32 g
  let addrIK = IKPQOn
      userLinkData = UserContactLinkData UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData "test user data", ratchetKeys = Nothing}
      connIK = IKLinkPQ (CR.connPQEncryption addrIK)
      pqEnc = PQEncryption $ pqConnectionMode addrIK PQSupportOn
  runRight_ $ do
    (ccLink@(CCLink _ (Just shortLink)), preparedParams) <- A.prepareConnectionLink alice 1 rootKey linkEntId True Nothing connIK True Nothing
    addrConnId <- A.createConnectionForLink alice NRMInteractive 1 True ccLink preparedParams userLinkData SMSubscribe
    (_, ContactLinkData _ ctData1, connReq1) <- getConnShortLink bob 1 shortLink
    let key1 = ratchetKeys ctData1
    liftIO $ key1 `shouldSatisfy` isJust
    void $ A.setConnShortLink alice NRMInteractive addrConnId SCMContact userLinkData Nothing True (Just addrIK)
    (_, ContactLinkData _ ctData2, connReq2) <- getConnShortLink carol 1 shortLink
    let key2 = ratchetKeys ctData2
    liftIO $ (key1 == key2) `shouldBe` False
    joinContactDR alice bob connReq1 addrIK pqEnc
    joinContactDR alice carol connReq2 addrIK pqEnc
    void $ A.setConnShortLink alice NRMInteractive addrConnId SCMContact userLinkData Nothing True (Just addrIK)
    void $ A.setConnShortLink alice NRMInteractive addrConnId SCMContact userLinkData Nothing True (Just addrIK)
    (aId, _) <- A.prepareConnectionToJoin bob 1 True connReq1 PQSupportOn
    void $ A.joinConnection bob NRMInteractive 1 aId True connReq1 "bob's connInfo" PQSupportOn SMSubscribe
    get alice =##> \case ("", _, A.ERR _) -> True; _ -> False

testAddDRViaSetConnShortLink :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testAddDRViaSetConnShortLink ps = withSmpServer ps $ withAgentClients2 $ \alice bob -> do
  g <- C.newRandom
  rootKey <- atomically $ C.generateKeyPair g
  linkEntId <- atomically $ C.randomBytes 32 g
  let addrIK = IKPQOn
      userLinkData = UserContactLinkData UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData "test user data", ratchetKeys = Nothing}
      connIK = IKLinkPQ (CR.connPQEncryption addrIK)
  runRight_ $ do
    (ccLink@(CCLink _ (Just shortLink)), preparedParams) <- A.prepareConnectionLink alice 1 rootKey linkEntId True Nothing connIK False Nothing
    addrConnId <- A.createConnectionForLink alice NRMInteractive 1 True ccLink preparedParams userLinkData SMSubscribe
    (_, ContactLinkData _ cd0, _) <- getConnShortLink bob 1 shortLink
    liftIO $ ratchetKeys cd0 `shouldBe` Nothing
    void $ A.setConnShortLink alice NRMInteractive addrConnId SCMContact userLinkData Nothing False (Just addrIK)
    (_, ContactLinkData _ cd1, _) <- getConnShortLink bob 1 shortLink
    liftIO $ ratchetKeys cd1 `shouldSatisfy` isJust

-- updating a DR address's link data must preserve the stored ratchet keys
testAddressUpdatePreservesDRKeys :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testAddressUpdatePreservesDRKeys ps = withSmpServer ps $ withAgentClients2 $ \alice bob -> do
  g <- C.newRandom
  rootKey <- atomically $ C.generateKeyPair g
  linkEntId <- atomically $ C.randomBytes 32 g
  let addrIK = IKPQOn
      userCtData = UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData "original", ratchetKeys = Nothing}
      connIK = IKLinkPQ (CR.connPQEncryption addrIK)
      bPQ = PQSupportOn
      pqEnc = PQEncryption $ pqConnectionMode addrIK bPQ
  runRight_ $ do
    (ccLink@(CCLink _ (Just shortLink)), preparedParams) <- A.prepareConnectionLink alice 1 rootKey linkEntId True Nothing connIK True Nothing
    addrConnId <- A.createConnectionForLink alice NRMInteractive 1 True ccLink preparedParams (UserContactLinkData userCtData) SMSubscribe
    (_, ContactLinkData _ published, _) <- getConnShortLink bob 1 shortLink
    liftIO $ ratchetKeys published `shouldSatisfy` isJust
    -- update passing ratchetKeys = Nothing; the stored keys must be preserved
    let updatedCtData = userCtData {userData = UserLinkData "updated", ratchetKeys = Nothing}
    shortLink' <- setConnShortLink alice addrConnId SCMContact (UserContactLinkData updatedCtData) Nothing
    liftIO $ shortLink' `shouldBe` shortLink
    (_, ContactLinkData _ updated, connReq') <- getConnShortLink bob 1 shortLink
    liftIO $ ratchetKeys updated `shouldBe` ratchetKeys published
    (aliceId, _) <- A.prepareConnectionToJoin bob 1 True connReq' bPQ
    sqSecuredJoin <- A.joinConnection bob NRMInteractive 1 aliceId True connReq' "bob's connInfo" bPQ SMSubscribe
    liftIO $ sqSecuredJoin `shouldBe` False
    ("", _, A.REQ invId _ _ "bob's connInfo" _ _) <- get alice
    (bobId, _) <- A.prepareConnectionToAccept alice 1 True invId (CR.connPQEncryption addrIK)
    _ <- acceptContact alice 1 bobId True invId "alice's connInfo" (CR.connPQEncryption addrIK) SMSubscribe
    ("", _, A.CONF confId _ _ "alice's connInfo") <- get bob
    allowConfirmGreet alice bobId bob aliceId confId addrIK pqEnc

-- a DR accept that fails at the network step after committing send queue + ratchet must resume on retry
testAcceptContactDRResumeAfterOffline :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testAcceptContactDRResumeAfterOffline ps = withAgentClients2 $ \alice bob -> do
  g <- C.newRandom
  rootKey <- atomically $ C.generateKeyPair g
  linkEntId <- atomically $ C.randomBytes 32 g
  let addrIK = IKPQOn
      userCtData = UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData "u", ratchetKeys = Nothing}
      connIK = IKLinkPQ (CR.connPQEncryption addrIK)
      pqEnc = PQEncryption $ pqConnectionMode addrIK PQSupportOn
  -- set up the DR address, bob joins, alice receives REQ and pre-creates the accept connection (server up)
  (bobId, invId, aliceId) <- withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
    (ccLink@(CCLink _ (Just shortLink)), preparedParams) <- A.prepareConnectionLink alice 1 rootKey linkEntId True Nothing connIK True Nothing
    _ <- A.createConnectionForLink alice NRMInteractive 1 True ccLink preparedParams (UserContactLinkData userCtData) SMSubscribe
    (_, _, connReq') <- getConnShortLink bob 1 shortLink
    (aId, _) <- A.prepareConnectionToJoin bob 1 True connReq' PQSupportOn
    _ <- A.joinConnection bob NRMInteractive 1 aId True connReq' "bob's connInfo" PQSupportOn SMSubscribe
    ("", _, A.REQ invId _ _ "bob's connInfo" _ _) <- get alice
    (bId, _) <- A.prepareConnectionToAccept alice 1 True invId (CR.connPQEncryption addrIK)
    pure (bId, invId, aId)
  ("", "", DOWN _ _) <- nGet alice
  ("", "", DOWN _ _) <- nGet bob
  -- server is down: the accept commits the send queue + ratchet (DB-local) then fails at the network step
  Left (BROKER _ (NETWORK _)) <- runExceptT $ acceptContact alice 1 bobId True invId "alice's connInfo" (CR.connPQEncryption addrIK) SMSubscribe
  -- server is back: retrying the same accept must reuse the committed state and complete the handshake
  withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
    ("", "", UP _ _) <- nGet alice
    ("", "", UP _ _) <- nGet bob
    liftIO $ threadDelay 250000
    _ <- acceptContact alice 1 bobId True invId "alice's connInfo" (CR.connPQEncryption addrIK) SMSubscribe
    ("", _, A.CONF confId _ _ "alice's connInfo") <- get bob
    allowConfirmGreet alice bobId bob aliceId confId addrIK pqEnc

testAcceptContactDRPrepared :: (HasCallStack, HasTestEnv) => Bool -> IO ()
testAcceptContactDRPrepared ratchetDeleted =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    let userLinkData = UserContactLinkData UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData "test user data", ratchetKeys = Nothing}
        pqEnc = PQEncryption $ pqConnectionMode IKPQOn PQSupportOn
    (_, CCLink connReq _) <- A.createConnection alice NRMInteractive 1 True True SCMContact (Just userLinkData) Nothing IKPQOn True SMSubscribe
    (aliceId, CRBRatchet codes) <- A.prepareConnectionToJoin bob 1 True connReq PQSupportOn
    void $ A.joinConnection bob NRMInteractive 1 aliceId True connReq "bob's connInfo" PQSupportOn SMSubscribe
    ("", _, A.REQ invId _ _ "bob's connInfo" (CRBRatchet reqCodes) _) <- get alice
    (bobId, CRBRatchet acceptCodes) <- A.prepareConnectionToAccept alice 1 True invId PQSupportOn
    liftIO $ do
      reqCodes `shouldBe` codes
      acceptCodes `shouldBe` codes
    if ratchetDeleted
      then do
        liftIO $ withTransaction (store $ agentEnv alice) (`DB.execute_` "DELETE FROM ratchets")
        Left (CONN NOT_FOUND _) <- tryError $ getConnectionVerifyCodes alice bobId
        pure ()
      else getConnectionVerifyCodes alice bobId >>= liftIO . (`shouldBe` codes) . verifyCodes
    void $ acceptContact alice 1 bobId True invId "alice's connInfo" PQSupportOn SMSubscribe
    ("", _, A.CONF confId _ _ "alice's connInfo") <- get bob
    allowConfirmGreet alice bobId bob aliceId confId IKPQOn pqEnc
    getConnectionVerifyCodes alice bobId >>= liftIO . (`shouldBe` codes) . verifyCodes

runAgentClientContactTestPQ3 :: (HasCallStack, HasTestEnv) => Bool -> (AgentClient, InitialKeys) -> (AgentClient, PQSupport) -> (AgentClient, PQSupport) -> AgentMsgId -> IO ()
runAgentClientContactTestPQ3 viaProxy (alice, aPQ) (bob, bPQ) (tom, tPQ) baseId = runRight_ $ do
  (_, CCLink qInfo Nothing) <- A.createConnection alice NRMInteractive 1 True True SCMContact Nothing Nothing aPQ False SMSubscribe
  (bAliceId, bobId, abPQEnc) <- connectViaContact bob bPQ qInfo
  sentMessages abPQEnc alice bobId bob bAliceId
  (tAliceId, tomId, atPQEnc) <- connectViaContact tom tPQ qInfo
  sentMessages atPQEnc alice tomId tom tAliceId
  where
    msgId = subtract baseId . fst
    connectViaContact b pq qInfo = do
      (aId, _) <- A.prepareConnectionToJoin b 1 True qInfo pq
      sqSecuredJoin <- A.joinConnection b NRMInteractive 1 aId True qInfo "bob's connInfo" pq SMSubscribe
      liftIO $ sqSecuredJoin `shouldBe` False -- joining via contact address connection
      ("", _, A.REQ invId pqSup' _ "bob's connInfo" _ _) <- get alice
      liftIO $ pqSup' `shouldBe` PQSupportOn
      (bId, _) <- A.prepareConnectionToAccept alice 1 True invId (CR.connPQEncryption aPQ)
      sqSecuredAccept <- acceptContact alice 1 bId True invId "alice's connInfo" (CR.connPQEncryption aPQ) SMSubscribe
      liftIO $ sqSecuredAccept `shouldBe` True
      ("", _, A.CONF confId pqSup'' _ "alice's connInfo") <- get b
      liftIO $ pqSup'' `shouldBe` pq
      allowConnection b aId confId "bob's connInfo"
      let pqEnc = PQEncryption $ pqConnectionMode aPQ pq
      get alice ##> ("", bId, A.INFO (CR.connPQEncryption aPQ) "bob's connInfo")
      get alice ##> ("", bId, A.CON pqEnc)
      get b ##> ("", aId, A.CON pqEnc)
      pure (aId, bId, pqEnc)
    sentMessages pqEnc a bId b aId = do
      let proxySrv = if viaProxy then Just testSMPServer else Nothing
      1 <- msgId <$> A.sendMessage a bId pqEnc SMP.noMsgFlags "hello"
      get a ##> ("", bId, A.SENT (baseId + 1) proxySrv)
      get b =##> \case ("", c, Msg' _ pq "hello") -> c == aId && pq == pqEnc; _ -> False
      ackMessage b aId (baseId + 1) Nothing
      2 <- msgId <$> A.sendMessage b aId pqEnc SMP.noMsgFlags "hello too"
      get b ##> ("", aId, A.SENT (baseId + 2) proxySrv)
      get a =##> \case ("", c, Msg' _ pq "hello too") -> c == bId && pq == pqEnc; _ -> False
      ackMessage a bId (baseId + 2) Nothing

noMessages :: HasCallStack => AgentClient -> String -> Expectation
noMessages = noMessages_ False

noMessagesIngoreQCONT :: AgentClient -> String -> Expectation
noMessagesIngoreQCONT = noMessages_ True

noMessages_ :: Bool -> HasCallStack => AgentClient -> String -> Expectation
noMessages_ ingoreQCONT c err = tryGet `shouldReturn` ()
  where
    tryGet =
      50000 `timeout` get c >>= \case
        Just (_, _, QCONT) | ingoreQCONT -> noMessages_ ingoreQCONT c err
        Just msg -> error $ err <> ": " <> show msg
        Nothing -> return ()

testRejectContactRequest :: (HasCallStack, HasTestEnv) => IO ()
testRejectContactRequest =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    (_addrConnId, CCLink qInfo Nothing) <- A.createConnection alice NRMInteractive 1 True True SCMContact Nothing Nothing IKPQOn False SMSubscribe
    (aliceId, _) <- A.prepareConnectionToJoin bob 1 True qInfo PQSupportOn
    sqSecured <- A.joinConnection bob NRMInteractive 1 aliceId True qInfo "bob's connInfo" PQSupportOn SMSubscribe
    liftIO $ sqSecured `shouldBe` False -- joining via contact address connection
    ("", _, A.REQ invId PQSupportOn _ "bob's connInfo" _ _) <- get alice
    Left (A.CMD PROHIBITED _) <- tryError $ rejectContact alice NRMInteractive 1 invId (Just "no rejection without double ratchet")
    rejectContact alice NRMInteractive 1 invId Nothing
    liftIO $ noMessages bob "nothing delivered to bob"

testRejectContactRequestDR :: (HasCallStack, HasTestEnv) => IO ()
testRejectContactRequestDR =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    let userLinkData = UserContactLinkData UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData "test user data", ratchetKeys = Nothing}
    (_addrConnId, CCLink connReq _) <- A.createConnection alice NRMInteractive 1 True True SCMContact (Just userLinkData) Nothing IKPQOn True SMSubscribe
    (aliceId, _) <- A.prepareConnectionToJoin bob 1 True connReq PQSupportOn
    void $ A.joinConnection bob NRMInteractive 1 aliceId True connReq "bob's connInfo" PQSupportOn SMSubscribe
    ("", _, A.REQ invId _ _ "bob's connInfo" _ _) <- get alice
    rejectContact alice NRMInteractive 1 invId (Just "not now")
    ("", _, A.RJCT "not now") <- get bob
    pure ()

testRejectContactRequestDRAsync :: (HasCallStack, HasTestEnv) => IO ()
testRejectContactRequestDRAsync =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    let userLinkData = UserContactLinkData UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData "test user data", ratchetKeys = Nothing}
    (_addrConnId, CCLink connReq _) <- A.createConnection alice NRMInteractive 1 True True SCMContact (Just userLinkData) Nothing IKPQOn True SMSubscribe
    (aliceId, _) <- A.prepareConnectionToJoin bob 1 True connReq PQSupportOn
    void $ A.joinConnection bob NRMInteractive 1 aliceId True connReq "bob's connInfo" PQSupportOn SMSubscribe
    ("", _, A.REQ invId _ _ "bob's connInfo" _ _) <- get alice
    rejectContactAsync alice "1" 1 invId (Just "not now")
    ("", _, A.RJCT "not now") <- get bob
    pure ()

serviceUserLinkData :: UserConnLinkData 'CMContact
serviceUserLinkData = UserContactLinkData UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData "test user data", ratchetKeys = Nothing}

testServiceRequestResponseAsync :: (HasCallStack, HasTestEnv) => IO ()
testServiceRequestResponseAsync =
  withAgentClients2 $ \service client -> runRight_ $ do
    (_addrConnId, CCLink connReq _) <- A.createConnection service NRMInteractive 1 True True SCMContact (Just serviceUserLinkData) Nothing IKPQOn True SMSubscribe
    resp <- liftIO $ fst <$> concurrently
      (runRight $ sendServiceRequestAsync client 1 connReq Nothing Nothing "service request")
      (runRight_ $ do
        ("", _, SREQ invId _ "service request") <- get service
        replyConnId <- sendServiceReplyAsync service "1" 1 invId "service response"
        ("", sentConnId, A.SSENT _ _) <- get service
        liftIO $ sentConnId `shouldBe` replyConnId)
    liftIO $ resp `shouldBe` "service response"
    liftIO $ threadDelay 250000 -- let the async teardown of the reply queues settle before dispose

testServiceRequestRejected :: (HasCallStack, HasTestEnv) => IO ()
testServiceRequestRejected =
  withAgentClients2 $ \service client -> runRight_ $ do
    (_addrConnId, CCLink connReq _) <- A.createConnection service NRMInteractive 1 True True SCMContact (Just serviceUserLinkData) Nothing IKPQOn True SMSubscribe
    resp <- liftIO $ fst <$> concurrently
      (runExceptT $ sendServiceRequestAsync client 1 connReq Nothing Nothing "service request")
      (runRight_ $ do
        ("", _, SREQ invId _ "service request") <- get service
        rejectServiceRequest service NRMInteractive 1 invId (Just "not allowed"))
    liftIO $ resp `shouldBe` Left (AGENT (A_SERVICE (ASERejected "not allowed")))
    liftIO $ threadDelay 250000 -- let the async teardown of the reply queues settle before dispose

testSignedServiceRequestAsync :: (HasCallStack, HasTestEnv) => IO ()
testSignedServiceRequestAsync =
  withAgentClients2 $ \service client -> runRight_ $ do
    (_addrConnId, CCLink connReq _) <- A.createConnection service NRMInteractive 1 True True SCMContact (Just serviceUserLinkData) Nothing IKPQOn True SMSubscribe
    g <- liftIO C.newRandom
    (signPub, signPriv) <- liftIO $ atomically $ C.generateKeyPair g
    resp <- liftIO $ fst <$> concurrently
      (runRight $ sendServiceRequestAsync client 1 connReq Nothing (Just signPriv) "signed request")
      (runRight_ $ do
        ("", _, SREQ invId sigKey_ "signed request") <- get service
        liftIO $ sigKey_ `shouldBe` Just signPub
        void $ sendServiceReplyAsync service "1" 1 invId "service response")
    liftIO $ resp `shouldBe` "service response"
    liftIO $ threadDelay 250000 -- let the async teardown of the reply queues settle before dispose

-- server down, send, up, receive, down, reply, up, receive response.
-- The request send retries the outage (bounded by serviceRequestTimeout) until the server is back; the reply is
-- queued while the server is down and delivered on reconnect (async reply via ICReplyDel); the blocking call receives it.
testServiceRequestResilient :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testServiceRequestResilient ps = withAgentClients2 $ \service client -> do
  -- server up: create the service address
  connReq <- withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
    (_, CCLink connReq _) <- A.createConnection service NRMInteractive 1 True True SCMContact (Just serviceUserLinkData) Nothing IKPQOn True SMSubscribe
    pure connReq
  ("", "", DOWN _ _) <- nGet service
  -- server down: the async send is enqueued as a retried JOIN command and blocks for the response
  reqAsync <- async $ runExceptT $ sendServiceRequestAsync client 1 connReq Nothing Nothing "resilient request"
  threadDelay 500000 -- let the enqueued send retry against the down server before bringing it up
  -- server up: the request is delivered and the service receives it
  invId <- withSmpServerStoreLogOn ps testPort $ \_ -> do
    let upOrReq =
          pGet service >>= \case
            ("", "", AEvt SAENone (UP _ _)) -> pure $ Left ()
            ("", _, AEvt SAEConn (SREQ i _ "resilient request")) -> pure $ Right i
            r -> error $ "unexpected event: " <> show r
    ([()], [i]) <- partitionEithers <$> replicateM 2 upOrReq
    pure i
  ("", "", DOWN _ _) <- nGet service
  -- server down: the service replies; the async reply is enqueued and retried until the server is back
  replyConnId <- runRight $ sendServiceReplyAsync service "1" 1 invId "resilient response"
  -- server up: the reply is delivered, the requester's blocking call returns the response, the service gets SENT
  resp <- withSmpServerStoreLogOn ps testPort $ \_ -> do
    getInAnyOrder
      service
      [ \case ("", "", AEvt SAENone (UP _ _)) -> True; _ -> False,
        \case ("", c, AEvt SAEConn (A.SSENT _ _)) -> c == replyConnId; _ -> False
      ]
    wait reqAsync
  resp `shouldBe` Right "resilient response"

testUpdateConnectionUserId :: (HasCallStack, HasTestEnv) => IO ()
testUpdateConnectionUserId =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    (connId, qInfo) <- createConnection alice 1 True SCMInvitation Nothing SMSubscribe
    newUserId <- createUser alice False [noAuthSrvCfg testSMPServer] [noAuthSrvCfg testXFTPServer]
    _ <- changeConnectionUser alice 1 connId newUserId
    (aliceId, _) <- A.prepareConnectionToJoin bob 1 True qInfo PQSupportOn
    sqSecured' <- A.joinConnection bob NRMInteractive 1 aliceId True qInfo "bob's connInfo" PQSupportOn SMSubscribe
    liftIO $ sqSecured' `shouldBe` True
    ("", _, A.CONF confId pqSup' _ "bob's connInfo") <- get alice
    liftIO $ pqSup' `shouldBe` PQSupportOn
    allowConnection alice connId confId "alice's connInfo"
    let pqEnc = CR.pqSupportToEnc PQSupportOn
    get alice ##> ("", connId, A.CON pqEnc)
    get bob ##> ("", aliceId, A.INFO PQSupportOn "alice's connInfo")
    get bob ##> ("", aliceId, A.CON pqEnc)

testAsyncInitiatingOffline :: (HasCallStack, HasTestEnv) => IO ()
testAsyncInitiatingOffline =
  withAgent 2 agentCfg initAgentServers testDB2 $ \bob -> runRight_ $ do
    alice <- liftIO $ getSMPAgentClient' 1 agentCfg initAgentServers testDB
    (bobId, cReq) <- createConnection alice 1 True SCMInvitation Nothing SMSubscribe
    liftIO $ disposeAgentClient alice

    (aliceId, sqSecured) <- joinConnection bob 1 True cReq "bob's connInfo" SMSubscribe
    liftIO $ sqSecured `shouldBe` True

    -- send messages
    msgId1 <- A.sendMessage bob aliceId PQEncOn SMP.noMsgFlags "can send 1"
    liftIO $ msgId1 `shouldBe` (2, PQEncOff)
    get bob ##> ("", aliceId, SENT 2)
    msgId2 <- A.sendMessage bob aliceId PQEncOn SMP.noMsgFlags "can send 2"
    liftIO $ msgId2 `shouldBe` (3, PQEncOff)
    get bob ##> ("", aliceId, SENT 3)

    alice' <- liftIO $ getSMPAgentClient' 3 agentCfg initAgentServers testDB
    subscribeAllConnections alice' False Nothing
    confId <- liftIO $ getInAnyOrderWith alice' [\case ("", "", AEvt SAENone (UP _ [c])) -> c == bobId; _ -> False] $ \case
      ("", c, AEvt SAEConn (CONF confId _ "bob's connInfo")) | c == bobId -> Just confId
      _ -> Nothing
    -- receive messages
    get alice' =##> \case ("", c, Msg' mId pq "can send 1") -> c == bobId && mId == 1 && pq == PQEncOff; _ -> False
    ackGetNext alice' bobId 1 $ \case ("", c, Msg' mId pq "can send 2") -> c == bobId && mId == 2 && pq == PQEncOff; _ -> False
    ackMessage alice' bobId 2 Nothing
    -- for alice msg id 3 is sent confirmation, then they're matched with bob at msg id 4

    -- allow connection
    allowConnection alice' bobId confId "alice's connInfo"
    get alice' ##> ("", bobId, CON)
    get bob ##> ("", aliceId, INFO "alice's connInfo")
    get bob ##> ("", aliceId, CON)
    exchangeGreetingsMsgId 4 alice' bobId bob aliceId
    liftIO $ disposeAgentClient alice'

testAsyncJoiningOfflineBeforeActivation :: (HasCallStack, HasTestEnv) => IO ()
testAsyncJoiningOfflineBeforeActivation =
  withAgent 1 agentCfg initAgentServers testDB $ \alice -> runRight_ $ do
    bob <- liftIO $ getSMPAgentClient' 2 agentCfg initAgentServers testDB2
    (bobId, qInfo) <- createConnection alice 1 True SCMInvitation Nothing SMSubscribe
    (aliceId, sqSecured) <- joinConnection bob 1 True qInfo "bob's connInfo" SMSubscribe
    liftIO $ sqSecured `shouldBe` True
    liftIO $ disposeAgentClient bob
    ("", _, CONF confId _ "bob's connInfo") <- get alice
    allowConnection alice bobId confId "alice's connInfo"
    bob' <- liftIO $ getSMPAgentClient' 3 agentCfg initAgentServers testDB2
    subscribeWithUP bob' [aliceId] [\case ("", c, AEvt SAEConn (INFO "alice's connInfo")) -> c == aliceId; _ -> False]
    get alice ##> ("", bobId, CON)
    get bob' ##> ("", aliceId, CON)
    exchangeGreetings alice bobId bob' aliceId
    liftIO $ disposeAgentClient bob'

testAsyncBothOffline :: (HasCallStack, HasTestEnv) => IO ()
testAsyncBothOffline = do
  alice <- getSMPAgentClient' 1 agentCfg initAgentServers testDB
  bob <- getSMPAgentClient' 2 agentCfg initAgentServers testDB2
  runRight_ $ do
    (bobId, cReq) <- createConnection alice 1 True SCMInvitation Nothing SMSubscribe
    liftIO $ disposeAgentClient alice
    (aliceId, sqSecured) <- joinConnection bob 1 True cReq "bob's connInfo" SMSubscribe
    liftIO $ sqSecured `shouldBe` True
    liftIO $ disposeAgentClient bob
    alice' <- liftIO $ getSMPAgentClient' 3 agentCfg initAgentServers testDB
    subscribeAllConnections alice' False Nothing
    confId <- liftIO $ getInAnyOrderWith alice' [\case ("", "", AEvt SAENone (UP _ [c])) -> c == bobId; _ -> False] $ \case
      ("", c, AEvt SAEConn (CONF confId _ "bob's connInfo")) | c == bobId -> Just confId
      _ -> Nothing
    allowConnection alice' bobId confId "alice's connInfo"
    bob' <- liftIO $ getSMPAgentClient' 4 agentCfg initAgentServers testDB2
    subscribeWithUP bob' [aliceId] [\case ("", c, AEvt SAEConn (INFO "alice's connInfo")) -> c == aliceId; _ -> False]
    get alice' ##> ("", bobId, CON)
    get bob' ##> ("", aliceId, CON)
    exchangeGreetings alice' bobId bob' aliceId
    liftIO $ disposeAgentClient alice'
    liftIO $ disposeAgentClient bob'

testAsyncServerOffline :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testAsyncServerOffline ps = withAgentClients2 $ \alice bob -> do
  -- create connection and shutdown the server
  (bobId, cReq) <- withSmpServerStoreLogOn ps testPort $ \_ ->
    runRight $ createConnection alice 1 True SCMInvitation Nothing SMSubscribe
  -- connection fails
  Left (BROKER _ (NETWORK _)) <- runExceptT $ joinConnection bob 1 True cReq "bob's connInfo" SMSubscribe
  ("", "", DOWN srv conns) <- nGet alice
  srv `shouldBe` testSMPServer
  conns `shouldBe` [bobId]
  -- connection succeeds after server start
  withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
    ("", "", UP srv1 conns1) <- nGet alice
    liftIO $ do
      srv1 `shouldBe` testSMPServer
      conns1 `shouldBe` [bobId]
    liftIO $ threadDelay 250000
    (aliceId, sqSecured) <- joinConnection bob 1 True cReq "bob's connInfo" SMSubscribe
    liftIO $ sqSecured `shouldBe` True
    ("", _, CONF confId _ "bob's connInfo") <- get alice
    allowConnection alice bobId confId "alice's connInfo"
    get alice ##> ("", bobId, CON)
    get bob ##> ("", aliceId, INFO "alice's connInfo")
    get bob ##> ("", aliceId, CON)
    exchangeGreetings alice bobId bob aliceId

testAllowConnectionClientRestart :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testAllowConnectionClientRestart ps@(t, ASType qsType _) = do
  let initAgentServersSrv2 = initAgentServers {smp = userServers [testSMPServer2]}
  alice <- getSMPAgentClient' 1 agentCfg initAgentServers testDB
  bob <- getSMPAgentClient' 2 agentCfg initAgentServersSrv2 testDB2
  withSmpServerStoreLogOn ps testPort $ \_ -> do
    (aliceId, bobId, confId) <-
      withSmpServerConfigOn t (cfgS2QS qsType) testPort2 $ \_ -> do
        runRight $ do
          (bobId, qInfo) <- createConnection alice 1 True SCMInvitation Nothing SMSubscribe
          (aliceId, sqSecured) <- joinConnection bob 1 True qInfo "bob's connInfo" SMSubscribe
          liftIO $ sqSecured `shouldBe` True
          ("", _, CONF confId _ "bob's connInfo") <- get alice
          pure (aliceId, bobId, confId)

    ("", "", DOWN _ _) <- nGet bob

    runRight_ $ do
      allowConnectionAsync alice "1" bobId confId "alice's connInfo"
      get alice ##> ("1", bobId, OK)
      pure ()

    threadDelay 100000 -- give time to enqueue confirmation (enqueueConfirmation)
    disposeAgentClient alice
    threadDelay 250000

    alice2 <- getSMPAgentClient' 3 agentCfg initAgentServers testDB
    runRight_ $ subscribeConnection alice2 bobId
    threadDelay 500000
    withSmpServerConfigOn t (cfgS2QS qsType) testPort2 $ \_ -> do
      runRight $ do
        liftIO $ getUpInfoCon bob [aliceId] aliceId "alice's connInfo"
        get alice2 ##> ("", bobId, CON)
        exchangeGreetings alice2 bobId bob aliceId
    disposeAgentClient alice2
    disposeAgentClient bob

testInvitationErrors :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> Bool -> IO ()
testInvitationErrors ps restart = do
  a <- getAgentA
  b <- getAgentB
  (bId, cReq) <- withServer1 ps $ runRight $ createConnection a 1 True SCMInvitation Nothing SMSubscribe
  ("", "", DOWN _ [_]) <- nGet a
  (aId, _) <- runRight $ A.prepareConnectionToJoin b 1 True cReq PQSupportOn
  -- fails to secure the queue on testPort
  BROKER srv (NETWORK _) <- runLeft $ A.joinConnection b NRMInteractive 1 aId True cReq "bob's connInfo" PQSupportOn SMSubscribe
  (testPort `isSuffixOf` srv) `shouldBe` True
  withServer1 ps $ do
    ("", "", UP _ [_]) <- nGet a
    let loopSecure = do
          -- secures the queue on testPort, but fails to create reply queue on testPort2
          BROKER srv2 (NETWORK _) <- runLeft $ A.joinConnection b NRMInteractive 1 aId True cReq "bob's connInfo" PQSupportOn SMSubscribe
          unless (testPort2 `isSuffixOf` srv2) $ putStrLn "retrying secure" >> threadDelay 200000 >> loopSecure
    loopSecure
  ("", "", DOWN _ [_]) <- nGet a
  b' <- withServer2 ps $ do
    threadDelay 200000
    let loopCreate = do
          -- creates the reply queue on testPort2, but fails to send it to testPort
          BROKER srv' (NETWORK _) <- runLeft $ A.joinConnection b NRMInteractive 1 aId True cReq "bob's connInfo" PQSupportOn SMSubscribe
          unless (testPort `isSuffixOf` srv') $ putStrLn "retrying create" >> threadDelay 200000 >> loopCreate
    loopCreate
    restartAgentB restart b [aId]
  ("", "", DOWN _ [_]) <- nGet b'
  n <- withServer1 ps $ do
    ("", "", UP _ [_]) <- nGet a
    threadDelay 200000
    let loopConfirm n =
          runExceptT (A.joinConnection b' NRMInteractive 1 aId True cReq "bob's connInfo" PQSupportOn SMSubscribe) >>= \case
            Right True -> pure n
            Right r -> error $ "unexpected result " <> show r
            Left _ -> putStrLn "retrying confirm" >> threadDelay 200000 >> loopConfirm (n + 1)
    n <- loopConfirm 1
    runRight $ do
      ("", _, CONF confId _ "bob's connInfo") <- get a
      allowConnectionAsync a "1" bId confId "alice's connInfo"
      get a ##> ("1", bId, OK)
    pure n
  ("", "", DOWN _ [_]) <- nGet a
  withServer2 ps $ do
    get a ##> ("", bId, CON) -- note that server 1 is down, CON event is sent when HELLO is sent to server 2
    getUpInfoCon b' [aId] aId "alice's connInfo"
    withServer1 ps $ do
      ("", "", UP _ [_]) <- nGet a
      runRight_ $ exchangeGreetingsViaProxyMsgId_ False PQEncOn 2 (2 + n) a bId b' aId
      disposeAgentClient a
      disposeAgentClient b'

restartAgentA :: HasTestEnv => Bool -> AgentClient -> [ConnId] -> IO AgentClient
restartAgentA = restartAgent_ getAgentA

restartAgentB :: HasTestEnv => Bool -> AgentClient -> [ConnId] -> IO AgentClient
restartAgentB = restartAgent_ getAgentB

restartAgent_ :: IO AgentClient -> Bool -> AgentClient -> [ConnId] -> IO AgentClient
restartAgent_ getAgent restart c cIds
  | restart = do
      disposeAgentClient c
      threadDelay 200000
      c' <- getAgent
      runRight_ $ subscribeWithUP c' cIds []
      pure c'
  | otherwise = pure c

getUpInfoCon :: HasCallStack => AgentClient -> [ConnId] -> ConnId -> ConnInfo -> Expectation
getUpInfoCon c upConnIds connId info =
  getInAnyOrder
    c
    [ \case ("", "", AEvt SAENone (UP _ cs)) -> S.fromList cs == S.fromList upConnIds; _ -> False,
      \case ("", cId, AEvt SAEConn (INFO info')) -> cId == connId && info' == info; _ -> False,
      \case ("", cId, AEvt SAEConn CON) -> cId == connId; _ -> False
    ]

waitAck :: AgentClient -> ConnId -> IO ()
waitAck c connId = do
  ServerQueueInfo {info = QueueInfo {qiSize}} <- runRight $ getConnectionQueueInfo c NRMInteractive connId
  when (qiSize > 0) $ threadDelay 20000 >> waitAck c connId

testContactErrors :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> Bool -> IO ()
testContactErrors ps restart = do
  a <- getAgentA
  b <- getAgentB
  (contactId, cReq) <- withServer1 ps $ runRight $ createConnection a 1 True SCMContact Nothing SMSubscribe
  ("", "", DOWN _ [_]) <- nGet a
  (aId, _) <- runRight $ A.prepareConnectionToJoin b 1 True cReq PQSupportOn
  -- fails to create queue on testPort2
  BROKER srv2 (NETWORK _) <- runLeft $ A.joinConnection b NRMInteractive 1 aId True cReq "bob's connInfo" PQSupportOn SMSubscribe
  (testPort2 `isSuffixOf` srv2) `shouldBe` True
  b' <- restartAgentB restart b [aId]
  let loopCreate2 = do
        -- creates the reply queue on testPort2, but fails to send invitation to testPort
        BROKER srv' (NETWORK _) <- runLeft $ A.joinConnection b' NRMInteractive 1 aId True cReq "bob's connInfo" PQSupportOn SMSubscribe
        unless (testPort `isSuffixOf` srv') $ putStrLn "retrying create 2" >> threadDelay 200000 >> loopCreate2
  b'' <- withServer2 ps $ do
    loopCreate2
    restartAgentB restart b' [aId]
  ("", "", DOWN _ [_]) <- nGet b''
  invId <- withServer1 ps $ do
    ("", "", UP _ [_]) <- nGet a
    let loopSend = do
          -- sends the invitation to testPort
          runExceptT (A.joinConnection b'' NRMInteractive 1 aId True cReq "bob's connInfo" PQSupportOn SMSubscribe) >>= \case
            Right False -> pure ()
            Right r -> error $ "unexpected result " <> show r
            Left _ -> putStrLn "retrying send" >> threadDelay 200000 >> loopSend
    loopSend
    ("", _, A.REQ invId PQSupportOn _ "bob's connInfo" _ _) <- get a
    waitAck a contactId
    pure invId
  ("", "", DOWN _ [_]) <- nGet a
  (bId, _) <- runRight $ A.prepareConnectionToAccept a 1 True invId PQSupportOn
  withServer2 ps $ do
    ("", "", UP _ [_]) <- nGet b''
    let loopSecure = do
          -- secures the queue on testPort2, but fails to create reply queue on testPort
          BROKER srv (NETWORK _) <- runLeft $ acceptContact a 1 bId True invId "alice's connInfo" PQSupportOn SMSubscribe
          unless (testPort `isSuffixOf` srv) $ putStrLn "retrying secure" >> threadDelay 200000 >> loopSecure
    loopSecure
  ("", "", DOWN _ [_]) <- nGet b''
  a' <- withServer1 ps $ do
    ("", "", UP _ [_]) <- nGet a
    let loopCreate = do
          -- creates the reply queue on testPort, but fails to send confirmation to testPort2
          BROKER srv2' (NETWORK _) <- runLeft $ acceptContact a 1 bId True invId "alice's connInfo" PQSupportOn SMSubscribe
          unless (testPort2 `isSuffixOf` srv2') $ putStrLn "retrying create" >> threadDelay 200000 >> loopCreate
    loopCreate
    restartAgentA restart a [contactId, bId]
  ("", "", DOWN _ [_, _]) <- nGet a' -- the second connection is from accept
  (n, confId) <- withServer2 ps $ do
    ("", "", UP _ [_]) <- nGet b''
    let loopConfirm n =
          runExceptT (acceptContact a' 1 bId True invId "alice's connInfo" PQSupportOn SMSubscribe) >>= \case
            Right True -> pure n
            Right r -> error $ "unexpected result " <> show r
            Left _ -> putStrLn "retrying accept confirm" >> threadDelay 200000 >> loopConfirm (n + 1)
    n <- loopConfirm 1
    ("", _, A.CONF confId PQSupportOn _ "alice's connInfo") <- get b''
    waitAck b'' aId
    pure (n, confId)
  ("", "", DOWN _ [_]) <- nGet b''
  runRight_ $ allowConnection b'' aId confId "bob's connInfo"
  withServer1 ps $ do
    getUpInfoCon a' [contactId, bId] bId "bob's connInfo"
    get b'' ##> ("", aId, A.CON PQEncOn) -- note that server 2 is down, this event is delivered when HELLO is sent to server 1
    a'' <- restartAgentA restart a' [contactId, bId]
    withServer2 ps $ do
      ("", "", UP _ [_]) <- nGet b''
      runRight_ $ exchangeGreetingsViaProxyMsgId_ False PQEncOn (2 + n) 2 a'' bId b'' aId
      disposeAgentClient a''
      disposeAgentClient b''

getAgentA :: HasTestEnv => IO AgentClient
getAgentA = getSMPAgentClient' 1 agentCfg initAgentServers testDB

getAgentB :: HasTestEnv => IO AgentClient
getAgentB = getSMPAgentClient' 2 agentCfg (initAgentServers {smp = userServers [testSMPServer2]}) testDB2

withServer1 :: HasTestEnv => (ASrvTransport, AStoreType) -> IO a -> IO a
withServer1 ps = withSmpServerStoreLogOn ps testPort . const

withServer2 :: HasTestEnv => (ASrvTransport, AStoreType) -> IO a -> IO a
withServer2 (t, ASType qsType _) = withSmpServerConfigOn t (cfgS2QS qsType) testPort2 . const

testInvitationShortLink :: (HasCallStack, HasTestEnv) => Bool -> AgentClient -> AgentClient -> IO ()
testInvitationShortLink viaProxy a b =
  withAgent 3 agentCfg initAgentServers testDB3 $ \c -> do
    let userData = UserLinkData "some user data"
        newLinkData = UserInvLinkData userData
    (bId, CCLink connReq (Just shortLink)) <- runRight $ A.createConnection a NRMInteractive 1 True True SCMInvitation (Just newLinkData) Nothing CR.IKUsePQ False SMSubscribe
    (_, connData', connReq') <- runRight $ getConnShortLink b 1 shortLink
    strDecode (strEncode shortLink) `shouldBe` Right shortLink
    connReq' `shouldBe` connReq
    linkUserData connData' `shouldBe` userData
    -- same user can get invitation link again
    (_, connData2, connReq2) <- runRight $ getConnShortLink b 1 shortLink
    connReq2 `shouldBe` connReq
    linkUserData connData2 `shouldBe` userData
    -- another user cannot get the same invitation link
    runExceptT (getConnShortLink c 1 shortLink) >>= \case
      Left (SMP _ AUTH) -> pure ()
      r -> liftIO $ expectationFailure ("unexpected result " <> show r)
    runRight $ testJoinConn_ viaProxy True a bId b connReq
    -- invitation link data is removed after the connection is established
    runExceptT (getConnShortLink b 1 shortLink) >>= \case
      Left (SMP _ AUTH) -> pure ()
      r -> liftIO $ expectationFailure ("unexpected result " <> show r)

testJoinConn_ :: Bool -> Bool -> AgentClient -> ConnId -> AgentClient -> ConnectionRequestUri c -> ExceptT AgentErrorType IO ()
testJoinConn_ viaProxy sndSecure a bId b connReq = do
  (aId, _) <- A.prepareConnectionToJoin b 1 True connReq PQSupportOn
  sndSecure' <- A.joinConnection b NRMInteractive 1 aId True connReq "bob's connInfo" PQSupportOn SMSubscribe
  liftIO $ sndSecure' `shouldBe` sndSecure
  ("", _, CONF confId _ "bob's connInfo") <- get a
  allowConnection a bId confId "alice's connInfo"
  get a ##> ("", bId, CON)
  get b ##> ("", aId, INFO "alice's connInfo")
  get b ##> ("", aId, CON)
  liftIO $ checkX25519SndKey b aId
  exchangeGreetingsViaProxy viaProxy a bId b aId

testInvitationShortLinkAsync :: HasCallStack => Bool -> AgentClient -> AgentClient -> IO ()
testInvitationShortLinkAsync viaProxy a b = do
  let userData = UserLinkData "some user data"
      newLinkData = UserInvLinkData userData
  (bId, CCLink connReq (Just shortLink)) <- runRight $ A.createConnection a NRMInteractive 1 True True SCMInvitation (Just newLinkData) Nothing CR.IKUsePQ False SMSubscribe
  (_, connData', connReq') <- runRight $ getConnShortLink b 1 shortLink
  strDecode (strEncode shortLink) `shouldBe` Right shortLink
  connReq' `shouldBe` connReq
  linkUserData connData' `shouldBe` userData
  runRight $ do
    (aId, _) <- A.prepareConnectionToJoin b 1 True connReq PQSupportOn
    A.joinConnectionAsync b "123" False aId True connReq "bob's connInfo" PQSupportOn SMSubscribe
    get b =##> \case ("123", c, JOINED sndSecure) -> c == aId && sndSecure; _ -> False
    ("", _, CONF confId _ "bob's connInfo") <- get a
    allowConnection a bId confId "alice's connInfo"
    get a ##> ("", bId, CON)
    get b ##> ("", aId, INFO "alice's connInfo")
    get b ##> ("", aId, CON)
    exchangeGreetingsViaProxy viaProxy a bId b aId

relayLink1 :: ConnShortLink 'CMContact
relayLink1 = either error id $ strDecode "https://localhost/a#4AkRDmhf64tdRlN406g8lJRg5OCmhD6ynIhi6glOcCM?p=7001&c=LcJUMfVhwD8yxjAiSaDzzGF3-kLG4Uh0Fl_ZIjrRwjI"

relayLink2 :: ConnShortLink 'CMContact
relayLink2 = either error id $ strDecode "https://localhost/a#4AkRDmhf64tdRlN406g8lJRg5OCmhD6ynIhi6glOcCM"

testContactShortLink :: (HasCallStack, HasTestEnv) => Bool -> AgentClient -> AgentClient -> IO ()
testContactShortLink viaProxy a b =
  withAgent 3 agentCfg initAgentServers testDB3 $ \c -> do
    let userData = UserLinkData "some user data"
        userCtData = UserContactData {direct = True, owners = [], relays = [], userData, ratchetKeys = Nothing}
        newLinkData = UserContactLinkData userCtData
    (contactId, CCLink connReq0 (Just shortLink)) <- runRight $ A.createConnection a NRMInteractive 1 True True SCMContact (Just newLinkData) Nothing CR.IKPQOn False SMSubscribe
    -- normalize through binary fixed-data encoding (queue mode patch); the extended type has no binary encoding
    Right connReqBin <- pure $ smpDecode (smpEncode (binaryConnReq connReq0))
    let connReq = connReqWithKeys connReqBin Nothing
    (_, ContactLinkData _ userCtData', connReq') <- runRight $ getConnShortLink b 1 shortLink
    strDecode (strEncode shortLink) `shouldBe` Right shortLink
    connReq' `shouldBe` connReq
    userCtData' `shouldBe` userCtData
    -- same user can get contact link again
    (_, ContactLinkData _ userCtData2, connReq2) <- runRight $ getConnShortLink b 1 shortLink
    connReq2 `shouldBe` connReq
    userCtData2 `shouldBe` userCtData
    -- another user can get the same contact link
    (_, ContactLinkData _ userCtData3, connReq3) <- runRight $ getConnShortLink c 1 shortLink
    connReq3 `shouldBe` connReq
    userCtData3 `shouldBe` userCtData
    runRight $ do
      (aId, sndSecure) <- joinConnection b 1 True connReq "bob's connInfo" SMSubscribe
      liftIO $ sndSecure `shouldBe` False
      ("", _, REQ invId _ "bob's connInfo") <- get a
      (bId, _) <- A.prepareConnectionToAccept a 1 True invId PQSupportOn
      sndSecure' <- acceptContact a 1 bId True invId "alice's connInfo" PQSupportOn SMSubscribe
      liftIO $ sndSecure' `shouldBe` True
      ("", _, CONF confId  _ "alice's connInfo") <- get b
      allowConnection b aId confId "bob's connInfo"
      get a ##> ("", bId, INFO "bob's connInfo")
      get a ##> ("", bId, CON)
      get b ##> ("", aId, CON)
      exchangeGreetingsViaProxy viaProxy a bId b aId
    -- update user data
    let updatedData = UserLinkData "updated user data"
        updatedCtData = UserContactData {direct = False, owners = [], relays = [relayLink1, relayLink2], userData = updatedData, ratchetKeys = Nothing}
        userLinkData' = UserContactLinkData updatedCtData
    shortLink' <- runRight $ setConnShortLink a contactId SCMContact userLinkData' Nothing
    shortLink' `shouldBe` shortLink
    (_, ContactLinkData _ updatedCtData', connReq4) <- runRight $ getConnShortLink c 1 shortLink
    connReq4 `shouldBe` connReq
    updatedCtData' `shouldBe` updatedCtData
    -- one more time
    shortLink2 <- runRight $ setConnShortLink a contactId SCMContact userLinkData' Nothing
    shortLink2 `shouldBe` shortLink

testAddContactShortLink :: (HasCallStack, HasTestEnv) => Bool -> AgentClient -> AgentClient -> IO ()
testAddContactShortLink viaProxy a b =
  withAgent 3 agentCfg initAgentServers testDB3 $ \c -> do
    (contactId, CCLink connReq0 Nothing) <- runRight $ A.createConnection a NRMInteractive 1 True True SCMContact Nothing Nothing CR.IKPQOn False SMSubscribe
    -- normalize through binary fixed-data encoding (queue mode patch); the extended type has no binary encoding
    Right connReqBin <- pure $ smpDecode (smpEncode (binaryConnReq connReq0))
    let connReq = connReqWithKeys connReqBin Nothing
    let userData = UserLinkData "some user data"
        userCtData = UserContactData {direct = True, owners = [], relays = [], userData, ratchetKeys = Nothing}
        newLinkData = UserContactLinkData userCtData
    shortLink <- runRight $ setConnShortLink a contactId SCMContact newLinkData Nothing
    (_, ContactLinkData _ userCtData', connReq') <- runRight $ getConnShortLink b 1 shortLink
    strDecode (strEncode shortLink) `shouldBe` Right shortLink
    connReq' `shouldBe` connReq
    userCtData' `shouldBe` userCtData
    -- same user can get contact link again
    (_, ContactLinkData _ userCtData2, connReq2) <- runRight $ getConnShortLink b 1 shortLink
    connReq2 `shouldBe` connReq
    userCtData2 `shouldBe` userCtData
    -- another user can get the same contact link
    (_, ContactLinkData _ userCtData3, connReq3) <- runRight $ getConnShortLink c 1 shortLink
    connReq3 `shouldBe` connReq
    userCtData3 `shouldBe` userCtData
    runRight $ do
      (aId, sndSecure) <- joinConnection b 1 True connReq "bob's connInfo" SMSubscribe
      liftIO $ sndSecure `shouldBe` False
      ("", _, REQ invId _ "bob's connInfo") <- get a
      (bId, _) <- A.prepareConnectionToAccept a 1 True invId PQSupportOn
      sndSecure' <- acceptContact a 1 bId True invId "alice's connInfo" PQSupportOn SMSubscribe
      liftIO $ sndSecure' `shouldBe` True
      ("", _, CONF confId  _ "alice's connInfo") <- get b
      allowConnection b aId confId "bob's connInfo"
      get a ##> ("", bId, INFO "bob's connInfo")
      get a ##> ("", bId, CON)
      get b ##> ("", aId, CON)
      exchangeGreetingsViaProxy viaProxy a bId b aId
    -- update user data
    let updatedData = UserLinkData "updated user data"
        updatedCtData = UserContactData {direct = False, owners = [], relays = [relayLink1, relayLink2], userData = updatedData, ratchetKeys = Nothing}
        userLinkData' = UserContactLinkData updatedCtData
    shortLink' <- runRight $ setConnShortLink a contactId SCMContact userLinkData' Nothing
    shortLink' `shouldBe` shortLink
    (_, ContactLinkData _ updatedCtData', connReq4) <- runRight $ getConnShortLink c 1 shortLink
    connReq4 `shouldBe` connReq
    updatedCtData' `shouldBe` updatedCtData

testInvitationShortLinkRestart :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testInvitationShortLinkRestart ps = withAgentClients2 $ \a b -> do
  let userData = UserLinkData "some user data"
      newLinkData = UserInvLinkData userData
  (bId, CCLink connReq (Just shortLink)) <- withSmpServer ps $
    runRight $ A.createConnection a NRMInteractive 1 True True SCMInvitation (Just newLinkData) Nothing CR.IKUsePQ False SMOnlyCreate
  waitDisconnected a
  withSmpServer ps $ do
    runRight_ $ subscribeConnection a bId
    (_, connData', connReq') <- runRight $ getConnShortLink b 1 shortLink
    strDecode (strEncode shortLink) `shouldBe` Right shortLink
    connReq' `shouldBe` connReq
    linkUserData connData' `shouldBe` userData

testContactShortLinkRestart :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testContactShortLinkRestart ps = withAgentClients2 $ \a b -> do
  let userData = UserLinkData "some user data"
      userCtData = UserContactData {direct = True, owners = [], relays = [], userData, ratchetKeys = Nothing}
      newLinkData = UserContactLinkData userCtData
  (contactId, CCLink connReq0 (Just shortLink)) <- withSmpServer ps $
    runRight $ A.createConnection a NRMInteractive 1 True True SCMContact (Just newLinkData) Nothing CR.IKPQOn False SMOnlyCreate
  waitDisconnected a
  Right connReq <- pure $ smpDecode (smpEncode (binaryConnReq connReq0))
  let updatedData = UserLinkData "updated user data"
      updatedCtData = UserContactData {direct = False, owners = [], relays = [relayLink1, relayLink2], userData = updatedData, ratchetKeys = Nothing}
      updatedLinkData = UserContactLinkData updatedCtData
  withSmpServer ps $ do
    (fd', ContactLinkData _ userCtData', _) <- runRight $ getConnShortLink b 1 shortLink
    strDecode (strEncode shortLink) `shouldBe` Right shortLink
    linkConnReq fd' `shouldBe` connReq
    userCtData' `shouldBe` userCtData
    -- update user data
    shortLink' <- runRight $ setConnShortLink a contactId SCMContact updatedLinkData Nothing
    shortLink' `shouldBe` shortLink
  waitDisconnected b
  withSmpServer ps $ do
    (fd4, ContactLinkData _ updatedCtData', _) <- runRight $ getConnShortLink b 1 shortLink
    linkConnReq fd4 `shouldBe` connReq
    updatedCtData' `shouldBe` updatedCtData

testContactShortLinkKeyHash :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testContactShortLinkKeyHash ps@(t, msType) = withAgentClients2 $ \a b -> do
  let linkData = UserContactLinkData UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData "some user data", ratchetKeys = Nothing}
  (_, CCLink _ (Just shortLink)) <- withSmpServer ps $
    runRight $ A.createConnection a NRMInteractive 1 True True SCMContact (Just linkData) Nothing CR.IKPQOn False SMOnlyCreate
  waitDisconnected a
  ca2 : _ <- XS.readCertificates "tests/fixtures/ca2.crt"
  let creds2 = ServerCredentials {caCertificateFile = Just "tests/fixtures/ca2.crt", privateKeyFile = "tests/fixtures/server2.key", certificateFile = "tests/fixtures/server2.crt"}
      shortLink' = case shortLink of
        CSLContact sch ct srv k -> CSLContact sch ct srv {keyHash = C.certificateFingerprint ca2} k
  withSmpServerConfigOn t (updateCfg (cfgMS msType) $ \cfg' -> cfg' {smpCredentials = creds2}) testPort $ \_ ->
    runExceptT (getConnShortLink b 1 shortLink') >>= \case
      Left (AGENT (A_LINK "different address")) -> pure ()
      r -> expectationFailure $ "unexpected result: " <> either show (const "link data") r

testAddContactShortLinkRestart :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testAddContactShortLinkRestart ps = withAgentClients2 $ \a b -> do
  let userData = UserLinkData "some user data"
      userCtData = UserContactData {direct = True, owners = [], relays = [], userData, ratchetKeys = Nothing}
      newLinkData = UserContactLinkData userCtData
  ((contactId, CCLink connReq0 Nothing), shortLink) <- withSmpServer ps $ runRight $ do
    r@(contactId, _) <- A.createConnection a NRMInteractive 1 True True SCMContact Nothing Nothing CR.IKPQOn False SMOnlyCreate
    (r,) <$> setConnShortLink a contactId SCMContact newLinkData Nothing
  waitDisconnected a
  Right connReq <- pure $ smpDecode (smpEncode (binaryConnReq connReq0))
  let updatedData = UserLinkData "updated user data"
      updatedCtData = UserContactData {direct = False, owners = [], relays = [relayLink1, relayLink2], userData = updatedData, ratchetKeys = Nothing}
      updatedLinkData = UserContactLinkData updatedCtData
  withSmpServer ps $ do
    (fd', ContactLinkData _  userCtData', _) <- runRight $ getConnShortLink b 1 shortLink
    strDecode (strEncode shortLink) `shouldBe` Right shortLink
    linkConnReq fd' `shouldBe` connReq
    userCtData' `shouldBe` userCtData
    -- update user data
    shortLink' <- runRight $ setConnShortLink a contactId SCMContact updatedLinkData Nothing
    shortLink' `shouldBe` shortLink
  waitDisconnected b
  withSmpServer ps $ do
    (fd4, ContactLinkData _ updatedCtData', _) <- runRight $ getConnShortLink b 1 shortLink
    linkConnReq fd4 `shouldBe` connReq
    updatedCtData' `shouldBe` updatedCtData

testOldContactQueueShortLink :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testOldContactQueueShortLink ps@(_, msType) = withAgentClients2 $ \a b -> do
  (contactId, CCLink connReq Nothing) <- withSmpServer ps $ runRight $
    A.createConnection a NRMInteractive 1 True True SCMContact Nothing Nothing CR.IKPQOn False SMOnlyCreate
  waitDisconnected a
  -- make it an "old" queue
  let updateStoreLog f = replaceSubstringInFile f " queue_mode=C" ""
#if defined(dbServerPostgres)
      updateDbStore :: PostgresQueueStore s -> IO ()
      updateDbStore st = do
        let AgentClient {agentEnv = Env {store}} = a
        Right (SomeConn _ (ContactConnection _ RcvQueue {rcvId})) <- withTransaction store (`getConn` contactId)
        Right 1 <- runExceptT $ withDB' "test" st $ \db -> PSQL.execute db "UPDATE msg_queues SET queue_mode = ? WHERE recipient_id = ?" (Nothing :: Maybe QueueMode, rcvId)
        pure ()
#endif
  () <- case testServerStoreConfig msType of
    ASSCfg _ _ (SSCMemory sp_) -> mapM_ (\StorePaths {storeLogFile} -> updateStoreLog storeLogFile) sp_
#if defined(dbServerPostgres)
    ASSCfg _ _ (SSCDatabase storeCfg) -> do
      st :: PostgresQueueStore PostgresQueue <- newQueueStore @PostgresQueue storeCfg
      updateDbStore st
      closeQueueStore @PostgresQueue st
#endif

  withSmpServer ps $ do
    let userData = UserLinkData "some user data"
        userCtData = UserContactData {direct = True, owners = [], relays = [], userData, ratchetKeys = Nothing}
        userLinkData = UserContactLinkData userCtData
    shortLink <- runRight $ setConnShortLink a contactId SCMContact userLinkData Nothing
    (FixedLinkData {linkConnReq = connReq'}, ContactLinkData _ userCtData', _) <- runRight $ getConnShortLink b 1 shortLink
    strDecode (strEncode shortLink) `shouldBe` Right shortLink
    connReq' `shouldBe` binaryConnReq connReq
    userCtData' `shouldBe` userCtData
    -- update user data
    let updatedData = UserLinkData "updated user data"
        updatedCtData = UserContactData {direct = False, owners = [], relays = [relayLink1, relayLink2], userData = updatedData, ratchetKeys = Nothing}
        userLinkData' = UserContactLinkData updatedCtData
    shortLink' <- runRight $ setConnShortLink a contactId SCMContact userLinkData' Nothing
    shortLink' `shouldBe` shortLink
    -- check updated
    (FixedLinkData {linkConnReq = connReq''}, ContactLinkData _ updatedCtData', _) <- runRight $ getConnShortLink b 1 shortLink
    connReq'' `shouldBe` binaryConnReq connReq
    updatedCtData' `shouldBe` updatedCtData

replaceSubstringInFile :: FilePath -> T.Text -> T.Text -> IO ()
replaceSubstringInFile filePath oldText newText = do
  content <- T.readFile filePath
  let newContent = T.replace oldText newText content
  T.writeFile filePath newContent

testPrepareCreateConnectionLink :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testPrepareCreateConnectionLink ps = withSmpServer ps $ withAgentClients2 $ \a b -> do
  let userData = UserLinkData "test user data"
      userCtData = UserContactData {direct = True, owners = [], relays = [], userData, ratchetKeys = Nothing}
      userLinkData = UserContactLinkData userCtData
  g <- C.newRandom
  rootKey <- atomically $ C.generateKeyPair g
  linkEntId <- atomically $ C.randomBytes 32 g
  runRight $ do
    (ccLink@(CCLink connReq (Just shortLink)), preparedParams) <-
      A.prepareConnectionLink a 1 rootKey linkEntId True Nothing CR.IKPQOn False Nothing
    liftIO $ strDecode (strEncode shortLink) `shouldBe` Right shortLink
    _ <- A.createConnectionForLink a NRMInteractive 1 True ccLink preparedParams userLinkData SMSubscribe
    (FixedLinkData {linkEntityId}, ContactLinkData _ userCtData', connReq') <- getConnShortLink b 1 shortLink
    liftIO $ Just linkEntId `shouldBe` linkEntityId
    Right connReqBin <- pure $ smpDecode (smpEncode (binaryConnReq connReq))
    let connReqDecoded = connReqWithKeys connReqBin Nothing
    liftIO $ connReq' `shouldBe` connReqDecoded
    liftIO $ userCtData' `shouldBe` userCtData
    (bId, sndSecure) <- joinConnection b 1 True connReq' "bob's connInfo" SMSubscribe
    liftIO $ sndSecure `shouldBe` False
    ("", _, REQ invId _ "bob's connInfo") <- get a
    (aId, _) <- A.prepareConnectionToAccept a 1 True invId PQSupportOn
    sndSecure' <- acceptContact a 1 aId True invId "alice's connInfo" PQSupportOn SMSubscribe
    liftIO $ sndSecure' `shouldBe` True
    ("", _, CONF confId _ "alice's connInfo") <- get b
    allowConnection b bId confId "bob's connInfo"
    get a ##> ("", aId, INFO "bob's connInfo")
    get a ##> ("", aId, CON)
    get b ##> ("", bId, CON)
    exchangeGreetings a aId b bId

testPrepareCreateInvitationLink :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testPrepareCreateInvitationLink ps = withSmpServer ps $ withAgentClients2 $ \a b -> do
  let userData = UserLinkData "test user data"
  runRight_ $ do
    (preparedReq, preparedParams@PreparedLinkParams {plpLinkKey}) <- A.prepareInvitationLink a 1 CR.IKPQOn Nothing
    (bId, CCLink connReq (Just shortLink@(CSLInvitation _ _ _ linkKey))) <- A.createInvitationForLink a NRMInteractive 1 True preparedReq preparedParams (UserInvLinkData userData) SMSubscribe
    liftIO $ linkKey `shouldBe` plpLinkKey
    (_, connData', connReq') <- getConnShortLink b 1 shortLink
    liftIO $ connReq' `shouldBe` preparedReq
    liftIO $ connReq `shouldNotBe` preparedReq
    liftIO $ linkUserData connData' `shouldBe` userData
    testJoinConn_ False True a bId b connReq

testPrepareInvitationLinkTooLarge :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testPrepareInvitationLinkTooLarge ps = withSmpServer ps $ withAgent 1 agentCfg initAgentServers testDB $ \a -> do
  runRight_ $ do
    (preparedReq, preparedParams) <- A.prepareInvitationLink a 1 CR.IKPQOn Nothing
    Left (A.CMD LARGE _) <- tryError $ A.createInvitationForLink a NRMInteractive 1 True preparedReq preparedParams (UserInvLinkData $ UserLinkData $ B.replicate 14000 'a') SMSubscribe
    pure ()
  withTransaction (store $ agentEnv a) getConnIds `shouldReturn` []

testPrepareContactLinkTooLarge :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testPrepareContactLinkTooLarge ps = withSmpServer ps $ withAgent 1 agentCfg initAgentServers testDB $ \a -> do
  let userCtData = UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData $ B.replicate 14000 'a', ratchetKeys = Nothing}
  g <- C.newRandom
  rootKey <- atomically $ C.generateKeyPair g
  linkEntId <- atomically $ C.randomBytes 32 g
  runRight_ $ do
    (ccLink, preparedParams) <- A.prepareConnectionLink a 1 rootKey linkEntId True Nothing CR.IKPQOn True Nothing
    Left (A.CMD LARGE _) <- tryError $ A.createConnectionForLink a NRMInteractive 1 True ccLink preparedParams (UserContactLinkData userCtData) SMSubscribe
    pure ()
  withTransaction (store $ agentEnv a) getConnIds `shouldReturn` []

testPrepareConnShortLink :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testPrepareConnShortLink ps = withSmpServer ps $ withAgentClients2 $ \a b -> do
  let userCtData = UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData "test user data", ratchetKeys = Nothing}
  runRight_ $ do
    (contactId, CCLink _ Nothing) <- A.createConnection a NRMInteractive 1 True True SCMContact Nothing Nothing CR.IKPQOn False SMSubscribe
    shortLink <- A.prepareConnShortLink a contactId Nothing
    shortLink' <- A.prepareConnShortLink a contactId Nothing
    liftIO $ shortLink' `shouldBe` shortLink
    shortLink'' <- A.setConnShortLink a NRMInteractive contactId SCMContact (UserContactLinkData userCtData) Nothing False Nothing
    liftIO $ shortLink'' `shouldBe` shortLink
    (_, ContactLinkData _ userCtData', connReq) <- getConnShortLink b 1 shortLink
    liftIO $ userCtData' `shouldBe` userCtData
    (aId, sndSecure) <- joinConnection b 1 True connReq "bob's connInfo" SMSubscribe
    liftIO $ sndSecure `shouldBe` False
    ("", _, REQ invId _ "bob's connInfo") <- get a
    (bId, _) <- A.prepareConnectionToAccept a 1 True invId PQSupportOn
    sndSecure' <- acceptContact a 1 bId True invId "alice's connInfo" PQSupportOn SMSubscribe
    liftIO $ sndSecure' `shouldBe` True
    ("", _, CONF confId _ "alice's connInfo") <- get b
    allowConnection b aId confId "bob's connInfo"
    get a ##> ("", bId, INFO "bob's connInfo")
    get a ##> ("", bId, CON)
    get b ##> ("", aId, CON)
    exchangeGreetings a bId b aId

connReqWithKeys :: BinaryConnectionRequestUri m -> Maybe AddressRatchetKeys -> ConnectionRequestUri m
connReqWithKeys cr rk = case cr of
  BCRInvitationUri crData e2eParams -> CRInvitationUri crData e2eParams
  BCRContactUri crData -> CRContactUri crData rk

testIncreaseConnAgentVersion :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testIncreaseConnAgentVersion ps = do
  alice <- getSMPAgentClient' 1 agentCfg {smpAgentVRange = mkVersionRange 6 7} initAgentServers testDB
  bob <- getSMPAgentClient' 2 agentCfg {smpAgentVRange = mkVersionRange 6 7} initAgentServers testDB2
  withSmpServerStoreMsgLogOn ps testPort $ \_ -> do
    (aliceId, bobId) <- runRight $ do
      (aliceId, bobId) <- makeConnection_ PQSupportOff alice bob
      exchangeGreetingsMsgId_ PQEncOff 2 alice bobId bob aliceId
      checkVersion alice bobId 7
      checkVersion bob aliceId 7
      pure (aliceId, bobId)

    -- version doesn't increase if incompatible

    disposeAgentClient alice
    threadDelay 250000
    alice2 <- getSMPAgentClient' 3 agentCfg {smpAgentVRange = mkVersionRange 6 8} initAgentServers testDB

    runRight_ $ do
      subscribeConnection alice2 bobId
      exchangeGreetingsMsgId_ PQEncOff 4 alice2 bobId bob aliceId
      checkVersion alice2 bobId 7
      checkVersion bob aliceId 7

    -- version increases if compatible

    disposeAgentClient bob
    threadDelay 250000
    bob2 <- getSMPAgentClient' 4 agentCfg {smpAgentVRange = mkVersionRange 6 8} initAgentServers testDB2

    runRight_ $ do
      subscribeConnection bob2 aliceId
      exchangeGreetingsMsgId_ PQEncOff 6 alice2 bobId bob2 aliceId
      checkVersion alice2 bobId 8
      checkVersion bob2 aliceId 8

    -- version doesn't decrease, even if incompatible

    disposeAgentClient alice2
    threadDelay 250000
    alice3 <- getSMPAgentClient' 5 agentCfg {smpAgentVRange = mkVersionRange 7 7} initAgentServers testDB

    runRight_ $ do
      subscribeConnection alice3 bobId
      exchangeGreetingsMsgId_ PQEncOff 8 alice3 bobId bob2 aliceId
      checkVersion alice3 bobId 8
      checkVersion bob2 aliceId 8

    disposeAgentClient bob2
    threadDelay 250000
    bob3 <- getSMPAgentClient' 6 agentCfg {smpAgentVRange = mkVersionRange 6 6} initAgentServers testDB2

    runRight_ $ do
      subscribeConnection bob3 aliceId
      exchangeGreetingsMsgId_ PQEncOff 10 alice3 bobId bob3 aliceId
      checkVersion alice3 bobId 8
      checkVersion bob3 aliceId 8
    disposeAgentClient alice3
    disposeAgentClient bob3

checkVersion :: HasCallStack => AgentClient -> ConnId -> Word16 -> ExceptT AgentErrorType IO ()
checkVersion c connId v = do
  ConnectionStats {connAgentVersion} <- getConnectionServers c connId
  liftIO $ connAgentVersion `shouldBe` VersionSMPA v

testIncreaseConnAgentVersionMaxCompatible :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testIncreaseConnAgentVersionMaxCompatible ps = do
  alice <- getSMPAgentClient' 1 agentCfg {smpAgentVRange = mkVersionRange 6 7} initAgentServers testDB
  bob <- getSMPAgentClient' 2 agentCfg {smpAgentVRange = mkVersionRange 6 7} initAgentServers testDB2
  withSmpServerStoreMsgLogOn ps testPort $ \_ -> do
    (aliceId, bobId) <- runRight $ do
      (aliceId, bobId) <- makeConnection_ PQSupportOff alice bob
      exchangeGreetingsMsgId_ PQEncOff 2 alice bobId bob aliceId
      checkVersion alice bobId 7
      checkVersion bob aliceId 7
      pure (aliceId, bobId)

    -- version increases to max compatible

    disposeAgentClient alice
    threadDelay 250000
    alice2 <- getSMPAgentClient' 3 agentCfg {smpAgentVRange = mkVersionRange 6 8} initAgentServers testDB
    disposeAgentClient bob
    threadDelay 250000
    bob2 <- getSMPAgentClient' 4 agentCfg {smpAgentVRange = supportedSMPAgentVRange} initAgentServers testDB2

    runRight_ $ do
      subscribeConnection alice2 bobId
      subscribeConnection bob2 aliceId
      exchangeGreetingsMsgId_ PQEncOff 4 alice2 bobId bob2 aliceId
      checkVersion alice2 bobId 8
      checkVersion bob2 aliceId 8
    disposeAgentClient alice2
    disposeAgentClient bob2

testIncreaseConnAgentVersionStartDifferentVersion :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testIncreaseConnAgentVersionStartDifferentVersion ps = do
  alice <- getSMPAgentClient' 1 agentCfg {smpAgentVRange = mkVersionRange 6 7} initAgentServers testDB
  bob <- getSMPAgentClient' 2 agentCfg {smpAgentVRange = mkVersionRange 6 8} initAgentServers testDB2
  withSmpServerStoreMsgLogOn ps testPort $ \_ -> do
    (aliceId, bobId) <- runRight $ do
      (aliceId, bobId) <- makeConnection_ PQSupportOff alice bob
      exchangeGreetingsMsgId_ PQEncOff 2 alice bobId bob aliceId
      checkVersion alice bobId 7
      checkVersion bob aliceId 7
      pure (aliceId, bobId)

    -- version increases to max compatible

    disposeAgentClient alice
    threadDelay 250000
    alice2 <- getSMPAgentClient' 3 agentCfg {smpAgentVRange = mkVersionRange 6 8} initAgentServers testDB

    runRight_ $ do
      subscribeConnection alice2 bobId
      exchangeGreetingsMsgId_ PQEncOff 4 alice2 bobId bob aliceId
      checkVersion alice2 bobId 8
      checkVersion bob aliceId 8
    disposeAgentClient alice2
    disposeAgentClient bob

testDeliverClientRestart :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testDeliverClientRestart ps = do
  alice <- getSMPAgentClient' 1 agentCfg initAgentServers testDB
  bob <- getSMPAgentClient' 2 agentCfg initAgentServers testDB2

  (aliceId, bobId) <- withSmpServerStoreMsgLogOn ps testPort $ \_ -> do
    runRight $ do
      (aliceId, bobId) <- makeConnection alice bob
      exchangeGreetings alice bobId bob aliceId
      pure (aliceId, bobId)

  ("", "", DOWN _ _) <- nGet alice
  ("", "", DOWN _ _) <- nGet bob

  4 <- runRight $ sendMessage bob aliceId SMP.noMsgFlags "hello"

  disposeAgentClient bob

  bob2 <- getSMPAgentClient' 3 agentCfg initAgentServers testDB2

  withSmpServerStoreMsgLogOn ps testPort $ \_ -> do
    runRight_ $ do
      ("", "", UP _ _) <- nGet alice

      subscribeWithUP bob2 [aliceId] [\case ("", c, AEvt SAEConn (SENT 4)) -> c == aliceId; _ -> False]

      get alice =##> \case ("", c, Msg "hello") -> c == bobId; _ -> False
  disposeAgentClient alice
  disposeAgentClient bob2

testDeliverBeforeSubscriptions :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testDeliverBeforeSubscriptions ps@(t, _) =
  withSmpServerConfigOn t cfgS2 testPort3 $ \_ ->
    withAgent 2 agentCfg initAgentServers testDB2 $ \b -> do
      (aId, bId) <- withAgent 1 agentCfg aServers testDB $ \a -> do
        ids@(_, bId) <- withSmpServerStoreLogOn ps testPort $ \_ -> withProxyOn testPort2 testPort3 $ runRight $ makeConnection a b
        nGet b =##> \case ("", "", DOWN {}) -> True; _ -> False
        void . runRight $ sendMessage a bId SMP.noMsgFlags "hello"
        pure ids
      withSmpServerStoreLogOn ps testPort $ \_ -> do
        nGet b =##> \case ("", "", UP {}) -> True; _ -> False
        withAgent 1 agentCfg aServers testDB $ \a ->
          withPausedProxyOn testPort2 testPort3 $ \accepted resume ->
            withAsync (runExceptT $ subscribeAllConnections a False Nothing) $ \subscribed -> do
              timeout 5_000000 (atomically $ takeTMVar accepted) `shouldReturn` Just ()
              get b =##> \case ("", c, Msg "hello") -> c == aId; _ -> False
              atomically $ putTMVar resume ()
              timeout 5_000000 (wait subscribed) `shouldReturn` Just (Right ())
              getInAnyOrder
                a
                [ \case ("", c, AEvt SAEConn (SENT _)) -> c == bId; _ -> False,
                  \case ("", "", AEvt SAENone (UP _ [c])) -> c == bId; _ -> False
                ]
  where
    aServers = initAgentServersLongConnect {smp = userServers [testSMPServer2]}

testDuplicateMessage :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testDuplicateMessage ps = do
  alice <- getSMPAgentClient' 1 agentCfg initAgentServers testDB
  bob <- getSMPAgentClient' 2 agentCfg initAgentServers testDB2
  (aliceId, bobId, bob1) <- withSmpServerStoreMsgLogOn ps testPort $ \_ -> do
    (aliceId, bobId) <- runRight $ makeConnection alice bob
    runRight_ $ do
      2 <- sendMessage alice bobId SMP.noMsgFlags "hello"
      get alice ##> ("", bobId, SENT 2)
      get bob =##> \case ("", c, Msg "hello") -> c == aliceId; _ -> False
    disposeAgentClient bob
    threadDelay 250000

    -- if the agent user did not send ACK, the message will be delivered again
    bob1 <- getSMPAgentClient' 3 agentCfg initAgentServers testDB2
    runRight_ $ do
      subscribeWithUP bob1 [aliceId] [\case ("", c, AEvt SAEConn (Msg "hello")) -> c == aliceId; _ -> False]
      ackMessage bob1 aliceId 2 Nothing
      3 <- sendMessage alice bobId SMP.noMsgFlags "hello 2"
      get alice ##> ("", bobId, SENT 3)
      get bob1 =##> \case ("", c, Msg "hello 2") -> c == aliceId; _ -> False

    pure (aliceId, bobId, bob1)

  nGet alice =##> \case ("", "", DOWN _ [c]) -> c == bobId; _ -> False
  nGet bob1 =##> \case ("", "", DOWN _ [c]) -> c == aliceId; _ -> False
  threadDelay 200000
  runRight_ $ ackMessageAsync bob1 "" aliceId 3 Nothing

  disposeAgentClient alice
  disposeAgentClient bob1
  threadDelay 250000

  alice2 <- getSMPAgentClient' 4 agentCfg initAgentServers testDB
  bob2 <- getSMPAgentClient' 5 agentCfg initAgentServers testDB2

  withSmpServerStoreMsgLogOn ps testPort $ \_ -> do
    runRight_ $ do
      subscribeWithUP bob2 [aliceId] [\case ("", c, AEvt SAEConn OK) -> c == aliceId; _ -> False]
      subscribeConnection alice2 bobId
      -- message 2 is not delivered again, even though it was delivered to the agent
      4 <- sendMessage alice2 bobId SMP.noMsgFlags "hello 3"
      get alice2 ##> ("", bobId, SENT 4)
      get bob2 =##> \case ("", c, Msg "hello 3") -> c == aliceId; _ -> False
  disposeAgentClient alice2
  disposeAgentClient bob2

testDuplicateMessageAfterSent :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testDuplicateMessageAfterSent ps = do
  alice <- getSMPAgentClient' 1 agentCfg initAgentServers testDB
  bob <- getSMPAgentClient' 2 agentCfg initAgentServers testDB2
  withSmpServerStoreMsgLogOn ps testPort $ \_ -> do
    (aliceId, bobId) <- runRight $ makeConnection alice bob
    runRight_ $ do
      2 <- sendMessage alice bobId SMP.noMsgFlags "hello"
      get alice ##> ("", bobId, SENT 2)
      get bob =##> \case ("", c, MSG MsgMeta {integrity = MsgOk, recipient = (2, _), pqEncryption = PQEncOn, redelivered = False} _ "hello") -> c == aliceId; _ -> False
      3 <- sendMessage bob aliceId SMP.noMsgFlags "hello too"
      get bob ##> ("", aliceId, SENT 3)
      liftIO $ waitDeleted (sndDeliveries bob) (aliceId, 3)
    disposeAgentClient bob
    threadDelay 250000
    bob1 <- getSMPAgentClient' 3 agentCfg initAgentServers testDB2
    runRight_ $ do
      subscribeWithUP bob1 [aliceId] [\case ("", c, AEvt SAEConn (MSG MsgMeta {integrity = MsgOk, recipient = (2, _), pqEncryption = PQEncOn, redelivered = True} _ "hello")) -> c == aliceId; _ -> False]
      ackMessage bob1 aliceId 2 Nothing
    disposeAgentClient bob1
  disposeAgentClient alice

testAckDeletedMessage :: (HasCallStack, HasTestEnv) => IO ()
testAckDeletedMessage =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    (aliceId, bobId) <- makeConnection alice bob
    2 <- sendMessage alice bobId SMP.noMsgFlags "hello"
    get alice ##> ("", bobId, SENT 2)
    get bob =##> \case ("", c, Msg "hello") -> c == aliceId; _ -> False
    ackMessage bob aliceId 2 Nothing
    ackMessageAsync bob "1" aliceId 2 Nothing
    liftIO $ noMessages bob "nothing else should be delivered to bob"

testSkippedMessages :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testSkippedMessages (t, msType) = do
  alice <- getSMPAgentClient' 1 agentCfg initAgentServers testDB
  bob <- getSMPAgentClient' 2 agentCfg initAgentServers testDB2
  (aliceId, bobId) <- withSmpServerConfigOn t cfg' testPort $ \_ -> do
    (aliceId, bobId) <- runRight $ makeConnection alice bob
    runRight_ $ do
      2 <- sendMessage alice bobId SMP.noMsgFlags "hello"
      get alice ##> ("", bobId, SENT 2)
      get bob =##> \case ("", c, Msg "hello") -> c == aliceId; _ -> False
      ackMessage bob aliceId 2 Nothing

    disposeAgentClient bob

    runRight_ $ do
      3 <- sendMessage alice bobId SMP.noMsgFlags "hello 2"
      get alice ##> ("", bobId, SENT 3)
      4 <- sendMessage alice bobId SMP.noMsgFlags "hello 3"
      get alice ##> ("", bobId, SENT 4)
      5 <- sendMessage alice bobId SMP.noMsgFlags "hello 4"
      get alice ##> ("", bobId, SENT 5)

    pure (aliceId, bobId)

  nGet alice =##> \case ("", "", DOWN _ [c]) -> c == bobId; _ -> False
  threadDelay 200000

  disposeAgentClient alice

  alice2 <- getSMPAgentClient' 3 agentCfg initAgentServers testDB
  bob2 <- getSMPAgentClient' 4 agentCfg initAgentServers testDB2

  withSmpServerConfigOn t cfg' testPort $ \_ -> do
    runRight_ $ do
      subscribeConnection bob2 aliceId
      subscribeConnection alice2 bobId

      6 <- sendMessage alice2 bobId SMP.noMsgFlags "hello 5"
      get alice2 ##> ("", bobId, SENT 6)
      get bob2 =##> \case ("", c, MSG MsgMeta {integrity = MsgError {errorInfo = MsgSkipped {fromMsgId = 3, toMsgId = 5}}} _ "hello 5") -> c == aliceId; _ -> False
      ackMessage bob2 aliceId 3 Nothing

      7 <- sendMessage alice2 bobId SMP.noMsgFlags "hello 6"
      get alice2 ##> ("", bobId, SENT 7)
      get bob2 =##> \case ("", c, Msg "hello 6") -> c == aliceId; _ -> False
      ackMessage bob2 aliceId 4 Nothing
  disposeAgentClient alice2
  disposeAgentClient bob2
  where
    cfg' = withServerCfg (cfgMS msType) $ \cfg_ -> ASrvCfg SQSMemory SMSMemory cfg_ {serverStoreCfg = SSCMemory $ Just $ StorePaths testStoreLogFile Nothing}

testDeliveryAfterSubscriptionError :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testDeliveryAfterSubscriptionError ps = do
  (aId, bId) <- withAgentClients2 $ \a b -> do
    (aId, bId) <- withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ makeConnection a b
    nGet a =##> \case ("", "", DOWN _ [c]) -> c == bId; _ -> False
    nGet b =##> \case ("", "", DOWN _ [c]) -> c == aId; _ -> False
    2 <- runRight $ sendMessage a bId SMP.noMsgFlags "hello"
    liftIO $ noMessages b "not delivered"
    pure (aId, bId)

  withAgentClients2 $ \a b -> do
    runRight_ $ subscribeAllConnections a False Nothing
    runRight_ $ subscribeAllConnections b False Nothing
    withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
      withUP a bId $ \case ("", c, SENT 2) -> c == bId; _ -> False
      withUP b aId $ \case ("", c, Msg "hello") -> c == aId; _ -> False
      ackMessage b aId 2 Nothing

testMsgDeliveryQuotaExceeded :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testMsgDeliveryQuotaExceeded ps =
  withAgentClients2 $ \a b -> withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
    (aId, bId) <- makeConnection a b
    (aId', bId') <- makeConnection a b
    forM_ ([1 .. 4] :: [Int]) $ \i -> do
      mId <- sendMessage a bId SMP.noMsgFlags $ "message " <> bshow i
      get a =##> \case ("", c, SENT mId') -> bId == c && mId == mId'; _ -> False
    6 <- sendMessage a bId SMP.noMsgFlags "over quota"
    pGet' a False =##> \case ("", c, AEvt _ (MWARN 6 (SMP _ QUOTA))) -> bId == c; _ -> False
    2 <- sendMessage a bId' SMP.noMsgFlags "hello"
    get a =##> \case ("", c, SENT 2) -> bId' == c; _ -> False
    get b =##> \case ("", c, Msg "message 1") -> aId == c; _ -> False
    get b =##> \case ("", c, Msg "hello") -> aId' == c; _ -> False
    ackMessage b aId' 2 Nothing
    ackGetNext b aId 2 $ \case ("", c, Msg "message 2") -> aId == c; _ -> False
    ackGetNext b aId 3 $ \case ("", c, Msg "message 3") -> aId == c; _ -> False
    ackGetNext b aId 4 $ \case ("", c, Msg "message 4") -> aId == c; _ -> False
    ackMessage b aId 5 Nothing
    get a =##> \case ("", c, QCONT) -> bId == c; _ -> False
    get b =##> \case ("", c, Msg "over quota") -> aId == c; _ -> False
    ackMessage b aId 7 Nothing -- msg 8 was QCONT
    get a =##> \case ("", c, SENT 6) -> bId == c; _ -> False
    liftIO $ concurrently_ (noMessages a "no more events") (noMessages b "no more events")

testExpireMessage :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testExpireMessage ps =
  withAgent 1 agentCfg {messageTimeout = 1.5, messageRetryInterval = fastMessageRetryInterval} initAgentServers testDB $ \a ->
    withAgent 2 agentCfg initAgentServers testDB2 $ \b -> do
      (aId, bId) <- withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ makeConnection a b
      nGet a =##> \case ("", "", DOWN _ [c]) -> c == bId; _ -> False
      nGet b =##> \case ("", "", DOWN _ [c]) -> c == aId; _ -> False
      2 <- runRight $ sendMessage a bId SMP.noMsgFlags "1"
      threadDelay 1500000
      3 <- runRight $ sendMessage a bId SMP.noMsgFlags "2" -- this won't expire
      get a =##> \case ("", c, MERR 2 (BROKER _ e)) -> bId == c && networkOrTimeoutError e; _ -> False
      withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
        withUP a bId $ \case ("", _, SENT 3) -> True; _ -> False
        withUP b aId $ \case ("", _, MsgErr 2 (MsgSkipped 2 2) "2") -> True; _ -> False
        ackMessage b aId 2 Nothing

testExpireManyMessages :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testExpireManyMessages ps =
  withAgent 1 agentCfg {messageTimeout = 2, messageRetryInterval = fastMessageRetryInterval} initAgentServers testDB $ \a ->
    withAgent 2 agentCfg initAgentServers testDB2 $ \b -> do
      (aId, bId) <- withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ makeConnection a b
      runRight_ $ do
        nGet a =##> \case ("", "", DOWN _ [c]) -> c == bId; _ -> False
        nGet b =##> \case ("", "", DOWN _ [c]) -> c == aId; _ -> False
        2 <- sendMessage a bId SMP.noMsgFlags "1"
        3 <- sendMessage a bId SMP.noMsgFlags "2"
        4 <- sendMessage a bId SMP.noMsgFlags "3"
        liftIO $ threadDelay 2000000
        5 <- sendMessage a bId SMP.noMsgFlags "4" -- this won't expire
        get a =##> \case ("", c, MERR 2 (BROKER _ e)) -> bId == c && networkOrTimeoutError e; _ -> False
        let expected c e = bId == c && networkOrTimeoutError e
        get a >>= \case
          ("", c, MERR 3 (BROKER _ e)) -> do
            liftIO $ expected c e `shouldBe` True
            get a =##> \case ("", c', MERR 4 (BROKER _ e')) -> expected c' e'; ("", c', MERRS [4] (BROKER _ e')) -> expected c' e'; _ -> False
          ("", c, MERRS [3] (BROKER _ e)) -> do
            liftIO $ expected c e `shouldBe` True
            get a =##> \case ("", c', MERR 4 (BROKER _ e')) -> expected c' e'; _ -> False
          ("", c, MERRS [3, 4] (BROKER _ e)) ->
            liftIO $ expected c e `shouldBe` True
          r -> error $ show r
      withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
        withUP a bId $ \case ("", _, SENT 5) -> True; _ -> False
        withUP b aId $ \case ("", _, MsgErr 2 (MsgSkipped 2 4) "4") -> True; _ -> False
        ackMessage b aId 2 Nothing

withUP :: HasCallStack => AgentClient -> ConnId -> (AEntityTransmission 'AEConn -> Bool) -> ExceptT AgentErrorType IO ()
withUP a bId p =
  liftIO $
    getInAnyOrder
      a
      [ \case ("", "", AEvt SAENone (UP _ [c])) -> c == bId; _ -> False,
        \case (corrId, c, AEvt SAEConn cmd) -> c == bId && p (corrId, c, cmd); _ -> False
      ]

ackGetNext :: HasCallStack => AgentClient -> ConnId -> AgentMsgId -> (AEntityTransmission 'AEConn -> Bool) -> ExceptT AgentErrorType IO ()
ackGetNext a bId msgId p = do
  ackMessageAsync a "" bId msgId Nothing
  liftIO $
    getInAnyOrder
      a
      [ \case ("", c, AEvt SAEConn OK) -> c == bId; _ -> False,
        \case (corrId, c, AEvt SAEConn cmd) -> c == bId && p (corrId, c, cmd); _ -> False
      ]

testExpireMessageQuota :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testExpireMessageQuota (t, msType) = withSmpServerConfigOn t cfg' testPort $ \_ -> do
  a <- getSMPAgentClient' 1 agentCfg {quotaExceededTimeout = 1, messageRetryInterval = fastMessageRetryInterval} initAgentServers testDB
  b <- getSMPAgentClient' 2 agentCfg initAgentServers testDB2
  (aId, bId) <- runRight $ do
    (aId, bId) <- makeConnection a b
    liftIO $ threadDelay 500000 >> disposeAgentClient b
    2 <- sendMessage a bId SMP.noMsgFlags "1"
    get a ##> ("", bId, SENT 2)
    3 <- sendMessage a bId SMP.noMsgFlags "2"
    liftIO $ threadDelay 1000000
    4 <- sendMessage a bId SMP.noMsgFlags "3" -- this won't expire
    get a =##> \case ("", c, MERR 3 (SMP _ QUOTA)) -> bId == c; _ -> False
    pure (aId, bId)
  withAgent 3 agentCfg initAgentServers testDB2 $ \b' -> runRight_ $ do
    subscribeWithUP b' [aId] [\case ("", c, AEvt SAEConn (Msg "1")) -> c == aId; _ -> False]
    ackMessage b' aId 2 Nothing
    liftIO . getInAnyOrder a $
      [ \case ("", c, AEvt SAEConn (SENT 4)) -> c == bId; _ -> False,
        \case ("", c, AEvt SAEConn QCONT) -> c == bId; _ -> False
      ]
    get b' =##> \case ("", c, MsgErr 4 (MsgSkipped 3 3) "3") -> c == aId; _ -> False
    ackMessage b' aId 4 Nothing
  disposeAgentClient a
  where
    cfg' = updateCfg (cfgMS msType) $ \cfg_ -> cfg_ {msgQueueQuota = 1}

testExpireManyMessagesQuota :: HasTestEnv => (ASrvTransport, AStoreType) -> IO ()
testExpireManyMessagesQuota (t, msType) = withSmpServerConfigOn t cfg' testPort $ \_ -> do
  a <- getSMPAgentClient' 1 agentCfg {quotaExceededTimeout = 2, messageRetryInterval = fastMessageRetryInterval} initAgentServers testDB
  b <- getSMPAgentClient' 2 agentCfg initAgentServers testDB2
  (aId, bId) <- runRight $ do
    (aId, bId) <- makeConnection a b
    liftIO $ threadDelay 500000 >> disposeAgentClient b
    2 <- sendMessage a bId SMP.noMsgFlags "1"
    get a ##> ("", bId, SENT 2)
    3 <- sendMessage a bId SMP.noMsgFlags "2"
    4 <- sendMessage a bId SMP.noMsgFlags "3"
    5 <- sendMessage a bId SMP.noMsgFlags "4"
    liftIO $ threadDelay 2000000
    6 <- sendMessage a bId SMP.noMsgFlags "5" -- this won't expire
    get a =##> \case ("", c, MERR 3 (SMP _ QUOTA)) -> bId == c; _ -> False
    get a >>= \case
      ("", c, MERR 4 (SMP _ QUOTA)) -> do
        liftIO $ bId `shouldBe` c
        get a =##> \case ("", c', MERR 5 (SMP _ QUOTA)) -> bId == c'; ("", c', MERRS [5] (SMP _ QUOTA)) -> bId == c'; _ -> False
      ("", c, MERRS [4] (SMP _ QUOTA)) -> do
        liftIO $ bId `shouldBe` c
        get a =##> \case ("", c', MERR 5 (SMP _ QUOTA)) -> bId == c'; _ -> False
      ("", c, MERRS [4, 5] (SMP _ QUOTA)) -> liftIO $ bId `shouldBe` c
      r -> error $ show r
    pure (aId, bId)
  withAgent 3 agentCfg initAgentServers testDB2 $ \b' -> runRight_ $ do
    subscribeWithUP b' [aId] [\case ("", c, AEvt SAEConn (Msg "1")) -> c == aId; _ -> False]
    ackMessage b' aId 2 Nothing
    liftIO . getInAnyOrder a $
      [ \case ("", c, AEvt SAEConn (SENT 6)) -> c == bId; _ -> False,
        \case ("", c, AEvt SAEConn QCONT) -> c == bId; _ -> False
      ]
    get b' =##> \case ("", c, MsgErr 4 (MsgSkipped 3 5) "5") -> c == aId; _ -> False
    ackMessage b' aId 4 Nothing
  disposeAgentClient a
  where
    cfg' = updateCfg (cfgMS msType) $ \cfg_ -> cfg_ {msgQueueQuota = 1}

testExpireMessageBeforeQCONT :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testExpireMessageBeforeQCONT (t, msType) = withSmpServerConfigOn t cfg' testPort $ \_ -> do
  a <- getSMPAgentClient' 1 agentCfg {quotaExceededTimeout = 1, messageRetryInterval = fastMessageRetryInterval} initAgentServers testDB
  b <- getSMPAgentClient' 2 agentCfg initAgentServers testDB2
  (aId, bId) <- runRight $ do
    (aId, bId) <- makeConnection a b
    liftIO $ threadDelay 500000 >> disposeAgentClient b
    2 <- sendMessage a bId SMP.noMsgFlags "1"
    get a ##> ("", bId, SENT 2)
    3 <- sendMessage a bId SMP.noMsgFlags "2"
    get a =##> \case ("", c, MERR 3 (SMP _ QUOTA)) -> bId == c; _ -> False
    pure (aId, bId)
  withAgent 3 agentCfg {messageRetryInterval = fastMessageRetryInterval} initAgentServers testDB2 $ \b' -> runRight_ $ do
    subscribeWithUP b' [aId] [\case ("", c, AEvt SAEConn (Msg "1")) -> c == aId; _ -> False]
    3 <- sendMessage b' aId SMP.noMsgFlags "hello"
    get b' ##> ("", aId, SENT 3)
    get a =##> \case ("", c, Msg "hello") -> c == bId; _ -> False
    4 <- sendMessage b' aId SMP.noMsgFlags "hello 2"
    pGet' b' False =##> \case ("", c, AEvt _ (MWARN 4 (SMP _ QUOTA))) -> aId == c; _ -> False
    ackMessage b' aId 2 Nothing
    ackMessage a bId 4 Nothing
    liftIO . getInAnyOrder b' $
      [ \case ("", c, AEvt SAEConn (MSGERR MsgMeta {integrity = MsgError (MsgSkipped 3 3)})) -> c == aId; _ -> False,
        \case ("", c, AEvt SAEConn QCONT) -> c == aId; _ -> False,
        \case ("", c, AEvt SAEConn (SENT 4)) -> c == aId; _ -> False
      ]
    get a =##> \case ("", c, Msg "hello 2") -> c == bId; _ -> False
    ackGetNext a bId 6 $ \case ("", c, QCONT) -> c == bId; _ -> False
  disposeAgentClient a
  where
    cfg' = updateCfg (cfgMS msType) $ \cfg_ -> cfg_ {msgQueueQuota = 1}

testJoinFullContactAsync :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testJoinFullContactAsync (t, msType) = withSmpServerConfigOn t cfg' testPort $ \_ -> do
  (contactId, qInfo) <- fillContactAddress
  withAgent 2 agentCfg {commandQuotaRetryInterval = fastRetryInterval} initAgentServers testDB2 $ \bob -> do
    aliceId <- runRight $ do
      (aliceId, _) <- A.prepareConnectionToJoin bob 1 True qInfo PQSupportOn
      A.joinConnectionAsync bob "2" False aliceId True qInfo "bob's connInfo" PQSupportOn SMSubscribe
      pure aliceId
    threadDelay 500000
    noMessages bob "joining should be retried while the address is full"
    withAgent 1 agentCfg initAgentServers testDB $ \alice -> runRight_ $ do
      subscribeWithUP alice [contactId] [\case ("", c, AEvt SAEConn (A.REQ _ _ _ "carol's connInfo" _ _)) -> c == contactId; _ -> False]
      get bob =##> \case ("2", c, JOINED False) -> c == aliceId; _ -> False
      ("", _, A.REQ _ _ _ "bob's connInfo" _ _) <- get alice
      pure ()
  where
    cfg' = updateCfg (cfgMS msType) $ \cfg_ -> cfg_ {msgQueueQuota = 1}

testJoinFullContactAsyncExpire :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testJoinFullContactAsyncExpire (t, msType) = withSmpServerConfigOn t cfg' testPort $ \_ -> do
  (_, qInfo) <- fillContactAddress
  withAgent 2 agentCfg {quotaExceededTimeout = 2, commandQuotaRetryInterval = fastRetryInterval} initAgentServers testDB2 $ \bob -> do
    aliceId <- runRight $ do
      (aliceId, _) <- A.prepareConnectionToJoin bob 1 True qInfo PQSupportOn
      A.joinConnectionAsync bob "2" False aliceId True qInfo "bob's connInfo" PQSupportOn SMSubscribe
      pure aliceId
    threadDelay 500000
    noMessages bob "joining should be retried until quota exceeded timeout"
    get bob =##> \case ("2", c, ERR (SMP _ QUOTA)) -> c == aliceId; _ -> False
  where
    cfg' = updateCfg (cfgMS msType) $ \cfg_ -> cfg_ {msgQueueQuota = 1}

fillContactAddress :: (HasCallStack, HasTestEnv) => IO (ConnId, ConnectionRequestUri 'CMContact)
fillContactAddress = do
  (contactId, qInfo) <- withAgent 1 agentCfg initAgentServers testDB $ \alice -> runRight $ do
    (contactId, CCLink qInfo Nothing) <- A.createConnection alice NRMInteractive 1 True True SCMContact Nothing Nothing IKPQOn False SMSubscribe
    pure (contactId, qInfo)
  withAgent 3 agentCfg initAgentServers testDB3 $ \carol -> runRight_ $ do
    (aliceId, _) <- A.prepareConnectionToJoin carol 1 True qInfo PQSupportOn
    void $ A.joinConnection carol NRMInteractive 1 aliceId True qInfo "carol's connInfo" PQSupportOn SMSubscribe
  pure (contactId, qInfo)

testDropMsgAfterRcvAttempts :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testDropMsgAfterRcvAttempts ps =
  withSmpServerStoreLogOn ps testPort $ \_ -> do
    let rcvCfg = agentCfg {rcvExpireCount = 2, rcvExpireInterval = 1}
    alice <- getSMPAgentClient' 1 agentCfg initAgentServers testDB
    bob <- getSMPAgentClient' 2 rcvCfg initAgentServers testDB2
    (aliceId, bobId) <- runRight $ makeConnection alice bob
    -- alice sends, bob receives but does NOT ack
    runRight_ $ do
      2 <- sendMessage alice bobId SMP.noMsgFlags "hello"
      get alice ##> ("", bobId, SENT 2)
      get bob =##> \case ("", c, Msg "hello") -> c == aliceId; _ -> False
    -- bob disconnects without acking
    disposeAgentClient bob
    threadDelay 500000
    -- bob reconnects, agent sees duplicate, counter=1
    bob2 <- getSMPAgentClient' 3 rcvCfg initAgentServers testDB2
    runRight_ $ subscribeWithUP bob2 [aliceId] [\case ("", c, AEvt SAEConn (Msg "hello")) -> c == aliceId; _ -> False]
    -- bob disconnects again without acking
    disposeAgentClient bob2
    -- wait for rcvExpireInterval (1 second)
    threadDelay 500000
    -- bob reconnects, agent sees duplicate, counter=2, interval exceeded -> drops
    bob3 <- getSMPAgentClient' 4 rcvCfg initAgentServers testDB2
    runRight_ $ subscribeWithUP bob3 [aliceId] [\case ("", c, AEvt SAEConn (ERR (AGENT (A_DUPLICATE (Just DroppedMsg {}))))) -> c == aliceId; _ -> False]
    disposeAgentClient bob3
    disposeAgentClient alice

testRatchetSync :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testRatchetSync ps = withAgentClients2 $ \alice bob ->
  withSmpServerStoreMsgLogOn ps testPort $ \_ -> do
    (aliceId, bobId, bob2) <- setupDesynchronizedRatchet alice bob
    runRight $ do
      ConnectionStats {ratchetSyncState} <- synchronizeRatchet bob2 aliceId PQSupportOn False
      liftIO $ ratchetSyncState `shouldBe` RSStarted
      get alice =##> ratchetSyncP bobId RSAgreed
      get bob2 =##> ratchetSyncP aliceId RSAgreed
      get alice =##> ratchetSyncP bobId RSOk
      get bob2 =##> ratchetSyncP aliceId RSOk
      exchangeGreetingsMsgIds alice bobId 10 bob2 aliceId 7
    disposeAgentClient bob2

setupDesynchronizedRatchet :: (HasCallStack, HasTestEnv) => AgentClient -> AgentClient -> IO (ConnId, ConnId, AgentClient)
setupDesynchronizedRatchet alice bob = do
  (aliceId, bobId) <- runRight $ makeConnection alice bob
  runRight_ $ do
    2 <- sendMessage alice bobId SMP.noMsgFlags "hello"
    get alice ##> ("", bobId, SENT 2)
    get bob =##> \case ("", c, Msg "hello") -> c == aliceId; _ -> False
    ackMessage bob aliceId 2 Nothing

    3 <- sendMessage bob aliceId SMP.noMsgFlags "hello 2"
    get bob ##> ("", aliceId, SENT 3)
    get alice =##> \case ("", c, Msg "hello 2") -> c == bobId; _ -> False
    ackMessage alice bobId 3 Nothing

    liftIO $ copyFile testDB2 (testDB2 <> ".bak")

    4 <- sendMessage alice bobId SMP.noMsgFlags "hello 3"
    get alice ##> ("", bobId, SENT 4)
    get bob =##> \case ("", c, Msg "hello 3") -> c == aliceId; _ -> False
    ackMessage bob aliceId 4 Nothing

    5 <- sendMessage bob aliceId SMP.noMsgFlags "hello 4"
    get bob ##> ("", aliceId, SENT 5)
    get alice =##> \case ("", c, Msg "hello 4") -> c == bobId; _ -> False
    ackMessage alice bobId 5 Nothing

  disposeAgentClient bob
  threadDelay 250000

  -- importing database backup after progressing ratchet de-synchronizes ratchet
  liftIO $ renameFile (testDB2 <> ".bak") testDB2

  bob2 <- getSMPAgentClient' 3 agentCfg initAgentServers testDB2

  runRight_ $ do
    subscribeConnection bob2 aliceId

    Left A.CMD {cmdErr = PROHIBITED} <- liftIO . runExceptT $ synchronizeRatchet bob2 aliceId PQSupportOn False

    6 <- sendMessage alice bobId SMP.noMsgFlags "hello 5"
    get alice ##> ("", bobId, SENT 6)
    get bob2 =##> ratchetSyncP aliceId RSRequired

    Left A.CMD {cmdErr = PROHIBITED} <- liftIO . runExceptT $ sendMessage bob2 aliceId SMP.noMsgFlags "hello 6"
    pure ()

  pure (aliceId, bobId, bob2)

ratchetSyncP :: ConnId -> RatchetSyncState -> AEntityTransmission 'AEConn -> Bool
ratchetSyncP cId rss = \case
  (_, cId', RSYNC rss' _ ConnectionStats {ratchetSyncState}) ->
    cId' == cId && rss' == rss && ratchetSyncState == rss
  _ -> False

ratchetSyncP' :: ConnId -> RatchetSyncState -> ATransmission -> Bool
ratchetSyncP' cId rss = \case
  (_, cId', AEvt SAEConn (RSYNC rss' _ ConnectionStats {ratchetSyncState})) ->
    cId' == cId && rss' == rss && ratchetSyncState == rss
  _ -> False

testRatchetSyncServerOffline :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testRatchetSyncServerOffline ps = withAgentClients2 $ \alice bob -> do
  (aliceId, bobId, bob2) <- withSmpServerStoreMsgLogOn ps testPort $ \_ ->
    setupDesynchronizedRatchet alice bob

  ("", "", DOWN _ _) <- nGet alice
  ("", "", DOWN _ _) <- nGet bob2

  ConnectionStats {ratchetSyncState} <- runRight $ synchronizeRatchet bob2 aliceId PQSupportOn False
  liftIO $ ratchetSyncState `shouldBe` RSStarted

  withSmpServerStoreMsgLogOn ps testPort $ \_ -> do
    concurrently_
      (getInAnyOrder alice [ratchetSyncP' bobId RSAgreed, serverUpP])
      (getInAnyOrder bob2 [ratchetSyncP' aliceId RSAgreed, serverUpP])
    runRight_ $ do
      get alice =##> ratchetSyncP bobId RSOk
      get bob2 =##> ratchetSyncP aliceId RSOk
      exchangeGreetingsMsgIds alice bobId 10 bob2 aliceId 7
  disposeAgentClient bob2

serverUpP :: ATransmission -> Bool
serverUpP = \case
  ("", "", AEvt SAENone (UP _ _)) -> True
  _ -> False

testRatchetSyncClientRestart :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testRatchetSyncClientRestart ps = do
  alice <- getSMPAgentClient' 1 agentCfg initAgentServers testDB
  bob <- getSMPAgentClient' 2 agentCfg initAgentServers testDB2
  (aliceId, bobId, bob2) <- withSmpServerStoreMsgLogOn ps testPort $ \_ ->
    setupDesynchronizedRatchet alice bob
  ("", "", DOWN _ _) <- nGet alice
  ("", "", DOWN _ _) <- nGet bob2
  ConnectionStats {ratchetSyncState} <- runRight $ synchronizeRatchet bob2 aliceId PQSupportOn False
  ratchetSyncState `shouldBe` RSStarted
  disposeAgentClient bob2
  bob3 <- getSMPAgentClient' 3 agentCfg initAgentServers testDB2
  withSmpServerStoreMsgLogOn ps testPort $ \_ -> do
    runRight_ $ do
      ("", "", UP _ _) <- nGet alice
      subscribeWithUP bob3 [aliceId] [ratchetSyncP' aliceId RSAgreed]
      get alice =##> ratchetSyncP bobId RSAgreed
      get alice =##> ratchetSyncP bobId RSOk
      get bob3 =##> ratchetSyncP aliceId RSOk
      exchangeGreetingsMsgIds alice bobId 10 bob3 aliceId 7
  disposeAgentClient alice
  disposeAgentClient bob
  disposeAgentClient bob3

testRatchetSyncSuspendForeground :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testRatchetSyncSuspendForeground ps = do
  alice <- getSMPAgentClient' 1 agentCfg initAgentServers testDB
  bob <- getSMPAgentClient' 2 agentCfg initAgentServers testDB2
  (aliceId, bobId, bob2) <- withSmpServerStoreMsgLogOn ps testPort $ \_ ->
    setupDesynchronizedRatchet alice bob

  ("", "", DOWN _ _) <- nGet alice
  ("", "", DOWN _ _) <- nGet bob2

  ConnectionStats {ratchetSyncState} <- runRight $ synchronizeRatchet bob2 aliceId PQSupportOn False
  liftIO $ ratchetSyncState `shouldBe` RSStarted

  suspendAgent bob2 0
  threadDelay 100000
  foregroundAgent bob2

  withSmpServerStoreMsgLogOn ps testPort $ \_ -> do
    concurrently_
      (getInAnyOrder alice [ratchetSyncP' bobId RSAgreed, serverUpP])
      (getInAnyOrder bob2 [ratchetSyncP' aliceId RSAgreed, serverUpP])
    runRight_ $ do
      get alice =##> ratchetSyncP bobId RSOk
      get bob2 =##> ratchetSyncP aliceId RSOk
      exchangeGreetingsMsgIds alice bobId 10 bob2 aliceId 7
  disposeAgentClient alice
  disposeAgentClient bob
  disposeAgentClient bob2

testRatchetSyncSimultaneous :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testRatchetSyncSimultaneous ps = do
  alice <- getSMPAgentClient' 1 agentCfg initAgentServers testDB
  bob <- getSMPAgentClient' 2 agentCfg initAgentServers testDB2
  (aliceId, bobId, bob2) <- withSmpServerStoreMsgLogOn ps testPort $ \_ ->
    setupDesynchronizedRatchet alice bob

  ("", "", DOWN _ _) <- nGet alice
  ("", "", DOWN _ _) <- nGet bob2

  ConnectionStats {ratchetSyncState = bRSS} <- runRight $ synchronizeRatchet bob2 aliceId PQSupportOn False
  liftIO $ bRSS `shouldBe` RSStarted

  ConnectionStats {ratchetSyncState = aRSS} <- runRight $ synchronizeRatchet alice bobId PQSupportOn True
  liftIO $ aRSS `shouldBe` RSStarted

  withSmpServerStoreMsgLogOn ps testPort $ \_ -> do
    concurrently_
      (getInAnyOrder alice [ratchetSyncP' bobId RSAgreed, serverUpP])
      (getInAnyOrder bob2 [ratchetSyncP' aliceId RSAgreed, serverUpP])
    runRight_ $ do
      get alice =##> ratchetSyncP bobId RSOk
      get bob2 =##> ratchetSyncP aliceId RSOk
      exchangeGreetingsMsgIds alice bobId 10 bob2 aliceId 7
  disposeAgentClient alice
  disposeAgentClient bob
  disposeAgentClient bob2

testRatchetSyncReplayedKey :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testRatchetSyncReplayedKey ps = withAgentClients2 $ \alice bob -> do
  (aliceId, bobId, bob2) <- withSmpServerStoreMsgLogOn ps testPort $ \_ ->
    setupDesynchronizedRatchet alice bob
  ("", "", DOWN _ _) <- nGet alice
  ("", "", DOWN _ _) <- nGet bob2
  _ <- runRight $ synchronizeRatchet bob2 aliceId PQSupportOn False
  Right (pks, _) <- withTransaction (store $ agentEnv bob2) (`getRatchetX3dhKeys` aliceId)
  Right (SomeConn _ (DuplexConnection _ _ (sq :| _))) <- withTransaction (store $ agentEnv bob2) (`getConn` aliceId)
  withSmpServerStoreMsgLogOn ps testPort $ \_ -> do
    concurrently_
      (getInAnyOrder alice [ratchetSyncP' bobId RSAgreed, serverUpP])
      (getInAnyOrder bob2 [ratchetSyncP' aliceId RSAgreed, serverUpP])
    get alice =##> ratchetSyncP bobId RSOk
    get bob2 =##> ratchetSyncP aliceId RSOk
    withTransaction (store $ agentEnv alice) $ \db -> deleteRatchetKeyHashesExpired db 0 100
    let keyMsg = AgentRatchetKey {agentVersion = currentSMPAgentVersion, e2eEncryption = CR.mkRcvE2ERatchetParams CR.pqRatchetE2EEncryptVersion pks, info = ""}
    Right _ <- runReaderT (runExceptT $ sendAgentMessage bob2 sq SMP.noMsgFlags $ smpEncode keyMsg) (agentEnv bob2)
    runRight_ $ exchangeGreetingsMsgIds alice bobId 10 bob2 aliceId 7
  disposeAgentClient bob2

testRatchetSyncRepeated :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testRatchetSyncRepeated ps = withAgentClients2 $ \alice bob -> do
  (aliceId, bobId, bob2) <- startRatchetSyncOffline ps alice bob
  ConnectionStats {ratchetSyncState = rss2} <- runRight $ synchronizeRatchet bob2 aliceId PQSupportOn True
  rss2 `shouldBe` RSStarted

  withSmpServerStoreMsgLogOn ps testPort $ \_ -> do
    concurrently_
      (getInAnyOrder alice [ratchetSyncP' bobId RSAgreed, serverUpP])
      (getInAnyOrder bob2 [ratchetSyncP' aliceId RSAgreed, serverUpP])
    runRight_ $ do
      get alice =##> ratchetSyncP bobId RSAgreed
      get alice =##> ratchetSyncP bobId RSOk
      get bob2 =##> ratchetSyncP aliceId RSOk
      msgId <- sendMessage alice bobId SMP.noMsgFlags "hello"
      get alice ##> ("", bobId, SENT msgId)
      get bob2 =##> \case ("", c, Msg "hello") -> c == aliceId; _ -> False
      ackMessage bob2 aliceId 8 Nothing
  map fst <$> processedRatchetKeyHashes bob2 `shouldReturn` [aliceId, aliceId]
  disposeAgentClient bob2

testRatchetSyncFailedKeyNotProcessed :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testRatchetSyncFailedKeyNotProcessed ps = withAgentClients2 $ \alice bob -> do
  (aliceId, bobId, bob2) <- startRatchetSyncOffline ps alice bob
  withTransaction (store $ agentEnv bob2) $ \db ->
    DB.execute_ db "UPDATE ratchets SET x3dh_priv_key_1 = NULL"

  withSmpServerStoreMsgLogOn ps testPort $ \_ ->
    concurrently_
      (getInAnyOrder alice [ratchetSyncP' bobId RSAgreed, serverUpP])
      (getInAnyOrder bob2 [x3dhKeysNotFoundP aliceId, serverUpP])
  map fst <$> processedRatchetKeyHashes alice `shouldReturn` [bobId]
  processedRatchetKeyHashes bob2 `shouldReturn` []
  disposeAgentClient bob2
  where
    x3dhKeysNotFoundP :: ConnId -> ATransmission -> Bool
    x3dhKeysNotFoundP cId = \case
      (_, cId', AEvt SAEConn (ERR (A.INTERNAL e))) -> cId' == cId && "SEX3dhKeysNotFound" `isPrefixOf` e
      _ -> False

testRatchetSyncFailedRecreationNoReply :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testRatchetSyncFailedRecreationNoReply ps = withAgentClients2 $ \alice bob -> do
  (_, bobId, bob2) <- startRatchetSyncOffline ps alice bob
  aliceSndMsgs <- sndMessages alice
  withTransaction (store $ agentEnv alice) $ \db ->
    DB.execute_ db "CREATE TRIGGER fail_ratchet_insert BEFORE INSERT ON ratchets BEGIN SELECT RAISE(ABORT, 'ratchet insert failed'); END"
  withSmpServerStoreMsgLogOn ps testPort $ \_ ->
    concurrently_
      (getInAnyOrder alice [ratchetInsertFailedP bobId, serverUpP])
      (getInAnyOrder bob2 [serverUpP])
  processedRatchetKeyHashes alice `shouldReturn` []
  sndMessages alice `shouldReturn` aliceSndMsgs
  disposeAgentClient bob2
  where
    ratchetInsertFailedP :: ConnId -> ATransmission -> Bool
    ratchetInsertFailedP cId = \case
      (_, cId', AEvt SAEConn (ERR (A.INTERNAL e))) -> cId' == cId && "ratchet insert failed" `isInfixOf` e
      _ -> False

testRatchetSyncStartFailedNoKey :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testRatchetSyncStartFailedNoKey ps = withAgentClients2 $ \alice bob -> do
  (aliceId, _, bob2) <- withSmpServerStoreMsgLogOn ps testPort $ \_ ->
    setupDesynchronizedRatchet alice bob
  bobSndMsgs <- sndMessages bob2
  withTransaction (store $ agentEnv bob2) $ \db ->
    DB.execute_ db "CREATE TRIGGER fail_ratchet_update BEFORE UPDATE ON ratchets BEGIN SELECT RAISE(ABORT, 'ratchet update failed'); END"
  Left (A.INTERNAL e) <- runExceptT $ synchronizeRatchet bob2 aliceId PQSupportOff False
  e `shouldContain` "ratchet update failed"
  ConnectionStats {ratchetSyncState} <- runRight $ getConnectionServers bob2 aliceId
  ratchetSyncState `shouldBe` RSRequired
  withTransaction (store $ agentEnv bob2) (`DB.query_` "SELECT conn_id, pq_support FROM connections") `shouldReturn` [(aliceId, PQSupportOn)]
  sndMessages bob2 `shouldReturn` bobSndMsgs
  disposeAgentClient bob2

startRatchetSyncOffline :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> AgentClient -> AgentClient -> IO (ConnId, ConnId, AgentClient)
startRatchetSyncOffline ps alice bob = do
  (aliceId, bobId, bob2) <- withSmpServerStoreMsgLogOn ps testPort $ \_ ->
    setupDesynchronizedRatchet alice bob
  ("", "", DOWN _ _) <- nGet alice
  ("", "", DOWN _ _) <- nGet bob2
  ConnectionStats {ratchetSyncState} <- runRight $ synchronizeRatchet bob2 aliceId PQSupportOn False
  ratchetSyncState `shouldBe` RSStarted
  pure (aliceId, bobId, bob2)

processedRatchetKeyHashes :: AgentClient -> IO [(ConnId, ByteString)]
processedRatchetKeyHashes c = withTransaction (store $ agentEnv c) (`DB.query_` "SELECT conn_id, hash FROM processed_ratchet_key_hashes")

sndMessages :: AgentClient -> IO [(ConnId, Int64)]
sndMessages c = withTransaction (store $ agentEnv c) (`DB.query_` "SELECT conn_id, internal_id FROM snd_messages ORDER BY conn_id, internal_id")

rcvMessages :: AgentClient -> IO [(ConnId, Int64)]
rcvMessages c = withTransaction (store $ agentEnv c) (`DB.query_` "SELECT conn_id, internal_id FROM rcv_messages ORDER BY conn_id, internal_id")

sndDeliveries :: AgentClient -> IO [(ConnId, Int64)]
sndDeliveries c = withTransaction (store $ agentEnv c) (`DB.query_` "SELECT conn_id, internal_id FROM snd_message_deliveries ORDER BY conn_id, internal_id")

waitDeleted :: HasCallStack => IO [(ConnId, Int64)] -> (ConnId, Int64) -> IO ()
waitDeleted getMsgs msg = go (100 :: Int)
  where
    go n = do
      msgs <- getMsgs
      when (msg `elem` msgs) $
        if n > 0
          then threadDelay 100000 >> go (n - 1)
          else expectationFailure $ "message was not deleted: " <> show msg

connInvitations :: AgentClient -> IO [(InvitationId, Maybe ConnId)]
connInvitations c = withTransaction (store $ agentEnv c) (`DB.query_` "SELECT invitation_id, contact_conn_id FROM conn_invitations")

getMsg :: AgentClient -> ConnId -> ExceptT AgentErrorType IO a -> ExceptT AgentErrorType IO a
getMsg c cId action = do
  liftIO $ noMessages c "nothing should be delivered before GET"
  [Right (Just _)] <- lift $ getConnectionMessages c [ConnMsgReq cId 1 Nothing]
  action

getMSGNTF :: AgentClient -> ConnId -> ExceptT AgentErrorType IO ()
getMSGNTF c cId =
  get c =##> \case ("", c', MSGNTF {}) -> c' == cId; _ -> False

testOnlyCreatePull :: HasTestEnv => IO ()
testOnlyCreatePull = withAgentClients2 $ \alice bob -> runRight_ $ do
  (bobId, qInfo) <- createConnection alice 1 True SCMInvitation Nothing SMOnlyCreate
  (aliceId, sqSecured) <- joinConnection bob 1 True qInfo "bob's connInfo" SMOnlyCreate
  liftIO $ sqSecured `shouldBe` True
  Just ("", _, CONF confId _ "bob's connInfo") <- getMsg alice bobId $ timeout 5_000000 $ get alice
  getMSGNTF alice bobId
  allowConnection alice bobId confId "alice's connInfo"
  liftIO $ threadDelay 1_000000
  getMsg bob aliceId $ do
    get bob ##> ("", aliceId, INFO "alice's connInfo")
    get bob ##> ("", aliceId, CON)
  getMSGNTF bob aliceId
  liftIO $ threadDelay 1_000000
  get alice ##> ("", bobId, CON) -- sent to initiating party after sending confirmation
  -- exchange messages
  2 <- sendMessage alice bobId SMP.noMsgFlags "hello"
  get alice ##> ("", bobId, SENT 2)
  getMsg bob aliceId $
    get bob =##> \case ("", c, Msg "hello") -> c == aliceId; _ -> False
  ackMessageAsync bob "" aliceId 2 Nothing
  getMSGNTF bob aliceId
  get bob ##> ("", aliceId, OK)
  3 <- sendMessage bob aliceId SMP.noMsgFlags "hello too"
  get bob ##> ("", aliceId, SENT 3)
  getMsg alice bobId $
    get alice =##> \case ("", c, Msg "hello too") -> c == bobId; _ -> False
  ackMessageAsync alice "" bobId 3 Nothing
  getMSGNTF alice bobId
  get alice ##> ("", bobId, OK)

makeConnection :: AgentClient -> AgentClient -> ExceptT AgentErrorType IO (ConnId, ConnId)
makeConnection = makeConnection_ PQSupportOn

makeConnection_ :: PQSupport -> AgentClient -> AgentClient -> ExceptT AgentErrorType IO (ConnId, ConnId)
makeConnection_ pqEnc alice bob = makeConnectionForUsers_ pqEnc alice 1 bob 1

makeConnectionForUsers :: HasCallStack => AgentClient -> UserId -> AgentClient -> UserId -> ExceptT AgentErrorType IO (ConnId, ConnId)
makeConnectionForUsers = makeConnectionForUsers_ PQSupportOn

makeConnectionForUsers_ :: HasCallStack => PQSupport -> AgentClient -> UserId -> AgentClient -> UserId -> ExceptT AgentErrorType IO (ConnId, ConnId)
makeConnectionForUsers_ pqSupport alice aliceUserId bob bobUserId = do
  (bobId, CCLink qInfo Nothing) <- A.createConnection alice NRMInteractive aliceUserId True True SCMInvitation Nothing Nothing (IKLinkPQ pqSupport) False SMSubscribe
  (aliceId, _) <- A.prepareConnectionToJoin bob bobUserId True qInfo pqSupport
  sqSecured' <- A.joinConnection bob NRMInteractive bobUserId aliceId True qInfo "bob's connInfo" pqSupport SMSubscribe
  liftIO $ sqSecured' `shouldBe` True
  ("", _, A.CONF confId pqSup' _ "bob's connInfo") <- get alice
  liftIO $ pqSup' `shouldBe` pqSupport
  allowConnection alice bobId confId "alice's connInfo"
  let pqEnc = CR.pqSupportToEnc pqSupport
  get alice ##> ("", bobId, A.CON pqEnc)
  get bob ##> ("", aliceId, A.INFO pqSupport "alice's connInfo")
  get bob ##> ("", aliceId, A.CON pqEnc)
  pure (aliceId, bobId)

testInactiveNoSubs :: HasTestEnv => (ASrvTransport, AStoreType) -> IO ()
testInactiveNoSubs (t, msType) = do
  let cfg' = updateCfg (cfgMS msType) $ \cfg_ -> cfg_ {inactiveClientExpiration = Just ExpirationConfig {ttl = 1, checkInterval = 1}}
  withSmpServerConfigOn t cfg' testPort $ \_ ->
    withAgent 1 agentCfg initAgentServers testDB $ \alice -> do
      runRight_ . void $ createConnection alice 1 True SCMInvitation Nothing SMOnlyCreate -- do not subscribe to pass noSubscriptions check
      Just (_, _, AEvt SAENone (CONNECT _ _)) <- timeout 2000000 $ atomically (readTBQueue $ subQ alice)
      Just (_, _, AEvt SAENone (DISCONNECT _ _)) <- timeout 5000000 $ atomically (readTBQueue $ subQ alice)
      pure ()

testInactiveWithSubs :: HasTestEnv => (ASrvTransport, AStoreType) -> IO ()
testInactiveWithSubs (t, msType) = do
  let cfg' = updateCfg (cfgMS msType) $ \cfg_ -> cfg_ {inactiveClientExpiration = Just ExpirationConfig {ttl = 1, checkInterval = 1}}
  withSmpServerConfigOn t cfg' testPort $ \_ ->
    withAgent 1 agentCfg initAgentServers testDB $ \alice -> do
      runRight_ . void $ createConnection alice 1 True SCMInvitation Nothing SMSubscribe
      Nothing <- 800000 `timeout` get alice
      liftIO $ threadDelay 1200000
      -- and after 2 sec of inactivity no DOWN is sent as we have a live subscription
      liftIO $ timeout 1200000 (get alice) `shouldReturn` Nothing

testActiveClientNotDisconnected :: HasTestEnv => (ASrvTransport, AStoreType) -> IO ()
testActiveClientNotDisconnected (t, msType) = do
  let cfg' = updateCfg (cfgMS msType) $ \cfg_ -> cfg_ {inactiveClientExpiration = Just ExpirationConfig {ttl = 1, checkInterval = 1}}
  withSmpServerConfigOn t cfg' testPort $ \_ ->
    withAgent 1 agentCfg initAgentServers testDB $ \alice -> do
      ts <- getSystemTime
      runRight_ $ do
        _ <- createConnection alice 1 True SCMInvitation Nothing SMSubscribe
        keepSubscribing alice ts
  where
    keepSubscribing :: AgentClient -> SystemTime -> ExceptT AgentErrorType IO ()
    keepSubscribing alice ts = do
      ts' <- liftIO getSystemTime
      if milliseconds ts' - milliseconds ts < 2200
        then do
          -- keep sending SUB for 2.2 seconds
          liftIO $ threadDelay 200000
          subscribeAllConnections alice False Nothing
          keepSubscribing alice ts
        else do
          -- check that nothing is sent from agent
          Nothing <- 800000 `timeout` get alice
          liftIO $ threadDelay 1200000
          -- and after 2 sec of inactivity no DOWN is sent as we have a live subscription
          liftIO $ timeout 1200000 (get alice) `shouldReturn` Nothing
    milliseconds ts = systemSeconds ts * 1000 + fromIntegral (systemNanoseconds ts `div` 1000000)

testAgentStartTimeout :: HasTestEnv => IO ()
testAgentStartTimeout = do
  Right st <- createStore testDB
  locked <- newEmptyTMVarIO
  unlock <- newEmptyTMVarIO
  locker <- async $ withTransaction st $ \db -> do
    lockClientNotices db
    atomically $ putTMVar locked ()
    atomically $ readTMVar unlock
  atomically $ readTMVar locked
  r <- timeout 100000 $ runExceptT $ getSMPAgentClient_ 1 agentCfg initAgentServers st False
  atomically $ putTMVar unlock ()
  wait locker
  case r of
    Nothing -> closeDBStore st
    Just c -> mapM_ disposeAgentClient c >> expectationFailure "agent started after timeout"

testSuspendingAgent :: HasTestEnv => IO ()
testSuspendingAgent =
  withAgentClients2 $ \a b -> runRight_ $ do
    (aId, bId) <- makeConnection a b
    2 <- sendMessage a bId SMP.noMsgFlags "hello"
    get a ##> ("", bId, SENT 2)
    get b =##> \case ("", c, Msg "hello") -> c == aId; _ -> False
    ackMessage b aId 2 Nothing
    liftIO $ suspendAgent b 1000000
    get' b ##> ("", "", SUSPENDED)
    3 <- sendMessage a bId SMP.noMsgFlags "hello 2"
    get a ##> ("", bId, SENT 3)
    Nothing <- 100000 `timeout` get b
    liftIO $ foregroundAgent b
    get b =##> \case ("", c, Msg "hello 2") -> c == aId; _ -> False

testSuspendingAgentCompleteSending :: HasTestEnv => (ASrvTransport, AStoreType) -> IO ()
testSuspendingAgentCompleteSending ps = withAgentClients2 $ \a b -> do
  (aId, bId) <- withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
    (aId, bId) <- makeConnection a b
    2 <- sendMessage a bId SMP.noMsgFlags "hello"
    get a ##> ("", bId, SENT 2)
    get b =##> \case ("", c, Msg "hello") -> c == aId; _ -> False
    ackMessage b aId 2 Nothing
    pure (aId, bId)
  runRight_ $ do
    ("", "", DOWN {}) <- nGet a
    ("", "", DOWN {}) <- nGet b
    3 <- sendMessage b aId SMP.noMsgFlags "hello too"
    4 <- sendMessage b aId SMP.noMsgFlags "how are you?"
    liftIO $ threadDelay 100000
    liftIO $ suspendAgent b 5000000
  withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ @AgentErrorType $ do
    -- there will be no UP event for b, because re-subscriptions are suspended until the agent is in foreground
    get b =##> \case ("", c, SENT 3) -> c == aId; _ -> False
    get b =##> \case ("", c, SENT 4) -> c == aId; _ -> False
    nGet b ##> ("", "", SUSPENDED)
    liftIO $
      getInAnyOrder
        a
        [ \case ("", c, AEvt _ (Msg "hello too")) -> c == bId; _ -> False,
          \case ("", "", AEvt _ UP {}) -> True; _ -> False
        ]
    ackGetNext a bId 3 $ \case ("", c, Msg "how are you?") -> c == bId; _ -> False
    ackMessage a bId 4 Nothing

testSuspendingAgentTimeout :: HasTestEnv => (ASrvTransport, AStoreType) -> IO ()
testSuspendingAgentTimeout ps = withAgentClients2 $ \a b -> do
  (aId, _) <- withSmpServer ps . runRight $ do
    (aId, bId) <- makeConnection a b
    2 <- sendMessage a bId SMP.noMsgFlags "hello"
    get a ##> ("", bId, SENT 2)
    get b =##> \case ("", c, Msg "hello") -> c == aId; _ -> False
    ackMessage b aId 2 Nothing
    pure (aId, bId)

  runRight_ $ do
    ("", "", DOWN {}) <- nGet a
    ("", "", DOWN {}) <- nGet b
    3 <- sendMessage b aId SMP.noMsgFlags "hello too"
    4 <- sendMessage b aId SMP.noMsgFlags "how are you?"
    liftIO $ suspendAgent b 100000
    ("", "", SUSPENDED) <- nGet b
    pure ()

testSuspendingAgentCompleteSendingFile :: HasTestEnv => (ASrvTransport, AStoreType) -> IO ()
testSuspendingAgentCompleteSendingFile ps =
  withSmpServer ps $ withXFTPServerThreadOn $ \_ -> withAgentClients2 $ \a b -> runRight_ $ do
    (aId, bId) <- makeConnection a b
    let filePath = senderFiles </> "testfile"
    liftIO $ B.writeFile filePath "file content"
    xftpStartWorkers b (Just senderFiles)
    sfId <- xftpSendFile b 1 (CryptoFile filePath Nothing) 1 Nothing
    liftIO $ do
      suspendAgent b 60000000
      timeout 5000000 (waitSuspendedOp b sndFilesOp) `shouldReturn` Just ()
      suspendedOps b `shouldReturn` [True, True, False]
    ("", _, SFPROG _ _) <- sfGet b
    ("", sfId', SFDONE {}) <- sfGet b
    liftIO $ sfId' `shouldBe` sfId
    msgId <- sendMessage b aId SMP.noMsgFlags "file description"
    liftIO $ do
      xftpDeleteSndFileInternal b sfId
      suspendedOps b `shouldReturn` [True, True, True]
    get b ##> ("", aId, SENT msgId)
    liftIO $ timeout 5000000 (nGet b) `shouldReturn` Just ("", "", SUSPENDED)
    get a =##> \case ("", c, Msg "file description") -> c == bId; _ -> False
  where
    waitSuspendedOp :: AgentClient -> (AgentClient -> TVar AgentOpState) -> IO ()
    waitSuspendedOp c op = atomically $ readTVar (op c) >>= checkSTM . opSuspended
    suspendedOps :: AgentClient -> IO [Bool]
    suspendedOps c = mapM (\op -> opSuspended <$> readTVarIO (op c)) [rcvNetworkOp, sndFilesOp, msgDeliveryOp]

testBatchedSubscriptions :: HasTestEnv => Int -> Int -> (ASrvTransport, AStoreType) -> IO ()
testBatchedSubscriptions nCreate nDel ps@(t, ASType qsType _) = do
  (_, conns') <- withAgentClientsCfgServers2 agentCfg agentCfg initAgentServers2 $ \a b -> do
    conns <- runServers $ do
      conns <- replicateM nCreate $ makeConnection_ PQSupportOff a b
      forM_ conns $ \(aId, bId) -> exchangeGreetings_ PQEncOff a bId b aId
      let (aIds', bIds') = unzip $ take nDel conns
      delete a bIds'
      delete b aIds'
      liftIO $ threadDelay 1000000
      pure conns
    let conns' = drop nDel conns
        (aIds', bIds') = unzip conns'
    down a bIds'
    down b aIds'
    runServers $ do
      up a bIds'
      up b aIds'
    down a bIds'
    down b aIds'
    pure (conns, conns')
  withAgentClientsCfgServers2 agentCfg agentCfg initAgentServers2 $ \a b -> do
    runServers $ do
      liftIO $ threadDelay 1000000
      let (aIds', bIds') = unzip conns'
      subscribe a bIds'
      subscribe b aIds'
      forM_ conns' $ \(aId, bId) -> exchangeGreetingsMsgId_ PQEncOff 4 a bId b aId
      subscribeAllConnections a False Nothing
      subscribeAllConnections b False Nothing
      forM_ conns' $ \(aId, bId) -> exchangeGreetingsMsgId_ PQEncOff 6 a bId b aId
      delete a bIds'
      delete b aIds'
  where
    down c = receivedFor $ do
      ("", "", DOWN _ cs') <- nGet c
      pure cs'
    up c = receivedFor $ do
      ("", "", UP _ cs') <- nGet c
      pure cs'
    receivedFor getConns cs = go S.empty
      where
        go received
          | received == S.fromList cs = pure ()
          | otherwise = do
              cs' <- getConns
              liftIO $ S.fromList cs' `S.isSubsetOf` S.fromList cs `shouldBe` True
              go $ received <> S.fromList cs'
    subscribe :: AgentClient -> [ConnId] -> ExceptT AgentErrorType IO ()
    subscribe c cs = do
      subscribeAllConnections c False Nothing
      liftIO $ up c cs
    delete :: AgentClient -> [ConnId] -> ExceptT AgentErrorType IO ()
    delete c cs = do
      deleteConnectionsAsync c False cs
      get c =##> \case ("", "", DEL_RCVQS rs) -> length rs == length cs && all (\(cId, _, _, e) -> cId `elem` cs && isNothing e) rs; _ -> False
      get c =##> \case ("", "", DEL_CONNS cs') -> length cs' == length cs && all (`elem` cs) cs'; _ -> False
    runServers :: ExceptT AgentErrorType IO a -> IO a
    runServers a = do
      withSmpServerStoreLogOn ps testPort $ \t1 -> do
        res <- withSmpServerConfigOn t (cfgS2QS qsType) testPort2 $ \t2 ->
          runRight a `finally` killThread t2
        killThread t1
        pure res

testBatchedPendingMessages :: HasTestEnv => Int -> Int -> IO ()
testBatchedPendingMessages nCreate nMsgs =
  withA $ \a -> do
    conns <- withB $ \b -> runRight $ do
      replicateM nCreate $ makeConnection a b
    let msgConns = take nMsgs conns
    runRight_ $ forM_ msgConns $ \(_, bId) -> sendMessage a bId SMP.noMsgFlags "hello"
    replicateM_ nMsgs $ get a =##> \case ("", cId, SENT _) -> isJust $ find ((cId ==) . snd) msgConns; _ -> False
    withB $ \b -> runRight_ $ do
      let aIds = map fst conns
      subscribeAllConnections b False Nothing
      (ups, msgs) <- partitionEithers <$> replicateM (nMsgs + 1) (upOrMsg b)
      liftIO $ map S.fromList ups `shouldBe` [S.fromList aIds]
      forM_ msgs $ \(cId, msgId) -> do
        liftIO $ isJust (find ((cId ==) . fst) msgConns) `shouldBe` True
        ackMessage b cId msgId Nothing
  where
    withA = withAgent 1 agentCfg initAgentServers testDB
    withB = withAgent 2 agentCfg initAgentServers testDB2
    upOrMsg :: AgentClient -> ExceptT AgentErrorType IO (Either [ConnId] (ConnId, AgentMsgId))
    upOrMsg b =
      pGet b >>= \case
        ("", "", AEvt SAENone (UP _ aIds')) -> pure $ Left aIds'
        ("", cId, AEvt SAEConn (Msg' msgId _ "hello")) -> pure $ Right (cId, msgId)
        r -> error $ "unexpected event: " <> show r

testSendMessagesB :: HasTestEnv => IO ()
testSendMessagesB = withAgentClients2 $ \a b -> runRight_ $ do
  (aId, bId) <- makeConnection a b
  let msg cId body = Right (cId, PQEncOn, SMP.noMsgFlags, vrValue body)
  [SentB 2, SentB 3, SentB 4] <- sendMessagesB a ([msg bId "msg 1", msg "" "msg 2", msg "" "msg 3"] :: [Either AgentErrorType MsgReq])
  get a ##> ("", bId, SENT 2)
  get a ##> ("", bId, SENT 3)
  get a ##> ("", bId, SENT 4)
  receiveMsgs b aId [(2, "msg 1"), (3, "msg 2"), (4, "msg 3")]

testSendMessagesB2 :: HasTestEnv => IO ()
testSendMessagesB2 = withAgentClients3 $ \a b c -> runRight_ $ do
  (abId, bId) <- makeConnection a b
  (acId, cId) <- makeConnection a c
  let msg connId body = msgVR connId $ vrValue body
  [SentB 2, SentB 3, SentB 4, SentB 2, SentB 3] <-
    sendMessagesB a ([msg bId "msg 1", msg "" "msg 2", msg "" "msg 3", msg cId "msg 4", msg "" "msg 5"] :: [Either AgentErrorType MsgReq])
  liftIO $
    getInAnyOrder
      a
      [ \case ("", cId', AEvt SAEConn (SENT 2)) -> cId' == bId; _ -> False,
        \case ("", cId', AEvt SAEConn (SENT 3)) -> cId' == bId; _ -> False,
        \case ("", cId', AEvt SAEConn (SENT 4)) -> cId' == bId; _ -> False,
        \case ("", cId', AEvt SAEConn (SENT 2)) -> cId' == cId; _ -> False,
        \case ("", cId', AEvt SAEConn (SENT 3)) -> cId' == cId; _ -> False
      ]
  receiveMsgs b abId [(2, "msg 1"), (3, "msg 2"), (4, "msg 3")]
  receiveMsgs c acId [(2, "msg 4"), (3, "msg 5")]
  let msg' connId i body = msgVR connId $ VRValue (Just i) body
  [SentB 5, SentB 6, SentB 4, SentB 5] <-
    sendMessagesB a ([msg' bId 0 "msg 5", msg' "" 1 "msg 6", msgVR cId (VRRef 0), msgVR "" (VRRef 1)] :: [Either AgentErrorType MsgReq])
  liftIO $
    getInAnyOrder
      a
      [ \case ("", cId', AEvt SAEConn (SENT 5)) -> cId' == bId; _ -> False,
        \case ("", cId', AEvt SAEConn (SENT 6)) -> cId' == bId; _ -> False,
        \case ("", cId', AEvt SAEConn (SENT 4)) -> cId' == cId; _ -> False,
        \case ("", cId', AEvt SAEConn (SENT 5)) -> cId' == cId; _ -> False
      ]
  receiveMsgs b abId [(5, "msg 5"), (6, "msg 6")]
  receiveMsgs c acId [(4, "msg 5"), (5, "msg 6")]
  where
    msgVR connId mbr = Right (connId, PQEncOn, SMP.noMsgFlags, mbr)

pattern SentB :: AgentMsgId -> Either AgentErrorType (AgentMsgId, PQEncryption)
pattern SentB msgId <- Right (msgId, PQEncOn)

receiveMsgs :: AgentClient -> ConnId -> [(AgentMsgId, MsgBody)] -> ExceptT AgentErrorType IO ()
receiveMsgs c cId = \case
  [] -> pure ()
  (msgId, msg) : msgs -> do
    get c =##> received msgId msg
    ackNext msgId msgs
  where
    ackNext msgId = \case
      [] -> ackMessage c cId msgId Nothing
      (msgId', msg') : msgs -> do
        ackGetNext c cId msgId $ received msgId' msg'
        ackNext msgId' msgs
    received msgId msg = \case ("", cId', Msg' mId' PQEncOn msg') -> cId' == cId && mId' == msgId && msg' == msg; _ -> False

testAsyncCommands :: AgentClient -> AgentClient -> AgentMsgId -> IO ()
testAsyncCommands alice bob baseId =
  runRight_ $ do
    bobId <- prepareConnectionToCreate alice 1 True SCMInvitation PQSupportOn
    createConnectionAsync alice "1" bobId True SCMInvitation IKPQOn False SMSubscribe
    ("1", bobId', INV (ACR _ qInfo)) <- get alice
    liftIO $ bobId' `shouldBe` bobId
    (aliceId, _) <- prepareConnectionToJoin bob 1 True qInfo PQSupportOn
    joinConnectionAsync bob "2" False aliceId True qInfo "bob's connInfo" PQSupportOn SMSubscribe
    ("2", aliceId', JOINED sqSecured') <- get bob
    liftIO $ do
      aliceId' `shouldBe` aliceId
      sqSecured' `shouldBe` True
    ("", _, CONF confId _ "bob's connInfo") <- get alice
    allowConnectionAsync alice "3" bobId confId "alice's connInfo"
    get alice =##> \case ("3", _, OK) -> True; _ -> False
    get alice ##> ("", bobId, CON)
    get bob ##> ("", aliceId, INFO "alice's connInfo")
    get bob ##> ("", aliceId, CON)
    -- message IDs 1 to 3 get assigned to control messages, so first MSG is assigned ID 4
    1 <- msgId <$> sendMessage alice bobId SMP.noMsgFlags "hello"
    get alice ##> ("", bobId, SENT $ baseId + 1)
    2 <- msgId <$> sendMessage alice bobId SMP.noMsgFlags "how are you?"
    get alice ##> ("", bobId, SENT $ baseId + 2)
    get bob =##> \case ("", c, Msg "hello") -> c == aliceId; _ -> False
    ackMessageAsync bob "4" aliceId (baseId + 1) Nothing
    inAnyOrder
      (get bob)
      [ \case ("4", _, OK) -> True; _ -> False,
        \case ("", c, Msg "how are you?") -> c == aliceId; _ -> False
      ]
    ackMessageAsync bob "5" aliceId (baseId + 2) Nothing
    get bob =##> \case ("5", _, OK) -> True; _ -> False
    3 <- msgId <$> sendMessage bob aliceId SMP.noMsgFlags "hello too"
    get bob ##> ("", aliceId, SENT $ baseId + 3)
    4 <- msgId <$> sendMessage bob aliceId SMP.noMsgFlags "message 1"
    get bob ##> ("", aliceId, SENT $ baseId + 4)
    get alice =##> \case ("", c, Msg "hello too") -> c == bobId; _ -> False
    ackMessageAsync alice "6" bobId (baseId + 3) Nothing
    inAnyOrder
      (get alice)
      [ \case ("6", _, OK) -> True; _ -> False,
        \case ("", c, Msg "message 1") -> c == bobId; _ -> False
      ]
    ackMessageAsync alice "7" bobId (baseId + 4) Nothing
    get alice =##> \case ("7", _, OK) -> True; _ -> False
    deleteConnectionAsync alice False bobId
    get alice =##> \case ("", "", DEL_RCVQS [(c, _, _, Nothing)]) -> c == bobId; _ -> False
    get alice =##> \case ("", "", DEL_CONNS [c]) -> c == bobId; _ -> False
    liftIO $ noMessages alice "nothing else should be delivered to alice"
  where
    msgId = subtract baseId

testSetConnShortLinkAsync :: HasTestEnv => (ASrvTransport, AStoreType) -> IO ()
testSetConnShortLinkAsync ps = withAgentClients2 $ \alice bob ->
  withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
    let userData = UserLinkData "test user data"
        userCtData = UserContactData {direct = True, owners = [], relays = [], userData, ratchetKeys = Nothing}
        newLinkData = UserContactLinkData userCtData
    (cId, CCLink qInfo (Just shortLink)) <- A.createConnection alice NRMInteractive 1 True True SCMContact (Just newLinkData) Nothing IKPQOn False SMSubscribe
    -- verify initial link data
    (_, ContactLinkData _ userCtData', _) <- getConnShortLink bob 1 shortLink
    liftIO $ userCtData' `shouldBe` userCtData
    -- update link data async
    let updatedData = UserLinkData "updated user data"
        updatedCtData = UserContactData {direct = False, owners = [], relays = [], userData = updatedData, ratchetKeys = Nothing}
    setConnShortLinkAsync alice "1" cId (UserContactLinkData updatedCtData) Nothing
    ("1", cId', LINK shortLink' (UserContactLinkData updatedCtData')) <- get alice
    liftIO $ cId' `shouldBe` cId
    liftIO $ shortLink' `shouldBe` shortLink
    liftIO $ updatedCtData' `shouldBe` updatedCtData
    -- verify updated link data
    (_, ContactLinkData _ updatedCtData'', _) <- getConnShortLink bob 1 shortLink'
    liftIO $ updatedCtData'' `shouldBe` updatedCtData
    -- complete connection via contact address
    (aliceId, _) <- joinConnection bob 1 True qInfo "bob's connInfo" SMSubscribe
    ("", _, REQ invId _ "bob's connInfo") <- get alice
    (bobId, _) <- A.prepareConnectionToAccept alice 1 True invId PQSupportOn
    _ <- acceptContact alice 1 bobId True invId "alice's connInfo" PQSupportOn SMSubscribe
    ("", _, CONF confId _ "alice's connInfo") <- get bob
    allowConnection bob aliceId confId "bob's connInfo"
    get alice ##> ("", bobId, INFO "bob's connInfo")
    get alice ##> ("", bobId, CON)
    get bob ##> ("", aliceId, CON)

testGetConnShortLinkAsync :: HasTestEnv => (ASrvTransport, AStoreType) -> IO ()
testGetConnShortLinkAsync ps = withAgentClients2 $ \alice bob ->
  withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
    let userData = UserLinkData "test user data"
        userCtData = UserContactData {direct = True, owners = [], relays = [], userData, ratchetKeys = Nothing}
        newLinkData = UserContactLinkData userCtData
    (_, CCLink qInfo (Just shortLink)) <- A.createConnection alice NRMInteractive 1 True True SCMContact (Just newLinkData) Nothing IKPQOn False SMSubscribe
    -- get link data async - creates new connection for bob
    newId <- getConnShortLinkAsync bob 1 "1" Nothing shortLink
    ("1", newId', LDATA FixedLinkData {linkConnReq = qInfo'} (ContactLinkData _ userCtData') connReq') <- get bob
    liftIO $ newId' `shouldBe` newId
    liftIO $ qInfo' `shouldBe` binaryConnReq qInfo
    liftIO $ userCtData' `shouldBe` userCtData
    -- join connection async using connId from getConnShortLinkAsync and the merged connReq from LDATA
    joinConnectionAsync bob "2" True newId True connReq' "bob's connInfo" PQSupportOn SMSubscribe
    let aliceId = newId
    ("2", aliceId', JOINED False) <- get bob
    liftIO $ aliceId' `shouldBe` aliceId
    -- complete connection
    ("", _, REQ invId _ "bob's connInfo") <- get alice
    (bobId, _) <- A.prepareConnectionToAccept alice 1 True invId PQSupportOn
    _ <- acceptContact alice 1 bobId True invId "alice's connInfo" PQSupportOn SMSubscribe
    ("", _, CONF confId _ "alice's connInfo") <- get bob
    allowConnection bob aliceId confId "bob's connInfo"
    get alice ##> ("", bobId, INFO "bob's connInfo")
    get alice ##> ("", bobId, CON)
    get bob ##> ("", aliceId, CON)

testAsyncCommandsRestore :: HasTestEnv => (ASrvTransport, AStoreType) -> IO ()
testAsyncCommandsRestore ps = do
  alice <- getSMPAgentClient' 1 agentCfg initAgentServers testDB
  bobId <- runRight $ do
    connId <- prepareConnectionToCreate alice 1 True SCMInvitation PQSupportOn
    createConnectionAsync alice "1" connId True SCMInvitation IKPQOn False SMSubscribe
    pure connId
  liftIO $ noMessages alice "alice doesn't receive INV because server is down"
  disposeAgentClient alice
  withAgent 2 agentCfg initAgentServers testDB $ \alice' ->
    withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
      subscribeConnection alice' bobId
      get alice' =##> \case ("1", _, INV _) -> True; _ -> False
      pure ()

testAsyncCommandsOrder :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testAsyncCommandsOrder ps = do
  shortLink <- withSmpServer ps $
    withAgent 1 agentCfg initAgentServers testDB $ \alice -> runRight $ do
      (_, CCLink _ (Just shortLink)) <- A.createConnection alice NRMInteractive 1 True True SCMContact (Just linkData) Nothing IKPQOn False SMOnlyCreate
      pure shortLink
  connId <- withAgent 2 agentCfg initAgentServers testDB2 $ \bob -> do
    connId <- runRight $ getConnShortLinkAsync bob 1 "1" Nothing shortLink
    void . runRight $ getConnShortLinkAsync bob 1 "2" (Just connId) shortLink
    withTransaction (store $ agentEnv bob) (`DB.execute_` "UPDATE commands SET created_at = '2100-01-01 00:00:00' WHERE command_id = (SELECT MIN(command_id) FROM commands)")
    pure connId
  withSmpServer ps $
    withAgent 2 agentCfg initAgentServers testDB2 $ \bob -> runRight_ $ do
      subscribeAllConnections bob False Nothing
      get bob =##> \case ("1", c, LDATA {}) -> c == connId; _ -> False
      get bob =##> \case ("2", c, LDATA {}) -> c == connId; _ -> False
  where
    linkData = UserContactLinkData UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData "link data", ratchetKeys = Nothing}

testAsyncCommandsAfterServerSubscriptions :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testAsyncCommandsAfterServerSubscriptions ps@(t, _) =
  withSmpServerConfigOn t cfgS2 testPort3 $ \_ -> do
    cId <- withAgent 1 agentCfg initAgentServersLongConnect testDB $ \a -> do
      cId <- withSmpServer ps $ withProxyOn testPort2 testPort3 $ runRight $ do
        (cId, CCLink _ (Just _)) <- A.createConnection a NRMInteractive 1 True True SCMContact (Just $ linkData "data 1") Nothing IKPQOn False SMSubscribe
        liftIO $ setProtocolServers a 1 [noAuthSrvCfg testSMPServer2]
        void $ A.createConnection a NRMInteractive 1 True True SCMContact Nothing Nothing IKPQOn False SMSubscribe
        pure cId
      runRight_ $ setConnShortLinkAsync a "1" cId (linkData "data 2") Nothing
      pure cId
    withSmpServer ps $
      withAgent 1 agentCfg initAgentServersLongConnect testDB $ \a ->
        withPausedProxyOn testPort2 testPort3 $ \accepted resume ->
          withAsync (runExceptT $ subscribeAllConnections a False Nothing) $ \subscribed -> do
            timeout 5_000000 (atomically $ takeTMVar accepted) `shouldReturn` Just ()
            getInAnyOrder
              a
              [ \case ("", "", AEvt SAENone (UP _ [c])) -> c == cId; _ -> False,
                \case ("1", c, AEvt SAEConn (LINK _ (UserContactLinkData UserContactData {userData = UserLinkData "data 2"}))) -> c == cId; _ -> False
              ]
            atomically $ putTMVar resume ()
            timeout 5_000000 (wait subscribed) `shouldReturn` Just (Right ())
  where
    linkData d = UserContactLinkData UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData d, ratchetKeys = Nothing}

testAcceptContactAsync :: AgentClient -> AgentClient -> AgentMsgId -> IO ()
testAcceptContactAsync alice bob baseId =
  runRight_ $ do
    (_, qInfo) <- createConnection alice 1 True SCMContact Nothing SMSubscribe
    (aliceId, sqSecuredJoin) <- joinConnection bob 1 True qInfo "bob's connInfo" SMSubscribe
    liftIO $ sqSecuredJoin `shouldBe` False -- joining via contact address connection
    ("", _, REQ invId _ "bob's connInfo") <- get alice
    (bobId, _) <- prepareConnectionToAccept alice 1 True invId PQSupportOn
    acceptContactAsync alice "1" bobId True invId "alice's connInfo" PQSupportOn SMSubscribe
    get alice =##> \case ("1", c, JOINED sqSecured') -> c == bobId && sqSecured' == True; _ -> False
    ("", _, CONF confId _ "alice's connInfo") <- get bob
    allowConnection bob aliceId confId "bob's connInfo"
    get alice ##> ("", bobId, INFO "bob's connInfo")
    get alice ##> ("", bobId, CON)
    get bob ##> ("", aliceId, CON)
    -- message IDs 1 to 3 (or 1 to 4 in v1) get assigned to control messages, so first MSG is assigned ID 4
    1 <- msgId <$> sendMessage alice bobId SMP.noMsgFlags "hello"
    get alice ##> ("", bobId, SENT $ baseId + 1)
    2 <- msgId <$> sendMessage alice bobId SMP.noMsgFlags "how are you?"
    get alice ##> ("", bobId, SENT $ baseId + 2)
    get bob =##> \case ("", c, Msg "hello") -> c == aliceId; _ -> False
    ackGetNext bob aliceId (baseId + 1) $ \case ("", c, Msg "how are you?") -> c == aliceId; _ -> False
    ackMessage bob aliceId (baseId + 2) Nothing
    3 <- msgId <$> sendMessage bob aliceId SMP.noMsgFlags "hello too"
    get bob ##> ("", aliceId, SENT $ baseId + 3)
    4 <- msgId <$> sendMessage bob aliceId SMP.noMsgFlags "message 1"
    get bob ##> ("", aliceId, SENT $ baseId + 4)
    get alice =##> \case ("", c, Msg "hello too") -> c == bobId; _ -> False
    ackGetNext alice bobId (baseId + 3) $ \case ("", c, Msg "message 1") -> c == bobId; _ -> False
    ackMessage alice bobId (baseId + 4) Nothing
    deleteConnection alice bobId
    liftIO $ noMessages alice "nothing else should be delivered to alice"
  where
    msgId = subtract baseId

testDeleteConnectionAsync :: HasTestEnv => (ASrvTransport, AStoreType) -> IO ()
testDeleteConnectionAsync ps =
  withAgent 1 agentCfg {initialCleanupDelay = 10000, cleanupInterval = 10000, deleteErrorCount = 3} initAgentServers testDB $ \a -> do
    connIds <- withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
      (bId1, _inv) <- createConnection a 1 True SCMInvitation Nothing SMSubscribe
      (bId2, _inv) <- createConnection a 1 True SCMInvitation Nothing SMSubscribe
      (bId3, _inv) <- createConnection a 1 True SCMInvitation Nothing SMSubscribe
      pure ([bId1, bId2, bId3] :: [ConnId])
    runRight_ $ do
      nGet a =##> \case ("", "", DOWN {}) -> True; _ -> False
      deleteConnectionsAsync a False connIds
      let delOk = \case (c, _, _, Just (BROKER _ e)) -> c `elem` connIds && networkOrTimeoutError e; _ -> False
      get a =##> \case ("", "", DEL_RCVQS rs) -> length rs == 3 && all delOk rs; _ -> False
      get a =##> \case ("", "", DEL_CONNS cs) -> length cs == 3 && all (`elem` connIds) cs; _ -> False
      liftIO $ noMessages a "nothing else should be delivered to alice"

testWaitDeliveryNoPending :: HasTestEnv => (ASrvTransport, AStoreType) -> IO ()
testWaitDeliveryNoPending ps = withAgentClients2 $ \alice bob ->
  withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
    (aliceId, bobId) <- makeConnection alice bob

    1 <- msgId <$> sendMessage alice bobId SMP.noMsgFlags "hello"
    get alice ##> ("", bobId, SENT $ baseId + 1)
    get bob =##> \case ("", c, Msg "hello") -> c == aliceId; _ -> False
    ackMessage bob aliceId (baseId + 1) Nothing

    2 <- msgId <$> sendMessage bob aliceId SMP.noMsgFlags "hello too"
    get bob ##> ("", aliceId, SENT $ baseId + 2)
    get alice =##> \case ("", c, Msg "hello too") -> c == bobId; _ -> False
    ackMessage alice bobId (baseId + 2) Nothing

    deleteConnectionsAsync alice True [bobId]
    get alice =##> \case ("", "", DEL_RCVQS [(cId, _, _, Nothing)]) -> cId == bobId; _ -> False
    get alice =##> \case ("", "", DEL_CONNS [cId]) -> cId == bobId; _ -> False

    3 <- msgId <$> sendMessage bob aliceId SMP.noMsgFlags "message 2"
    get bob =##> \case ("", cId, MERR mId (SMP _ AUTH)) -> cId == aliceId && mId == (baseId + 3); _ -> False

    liftIO $ noMessages alice "nothing else should be delivered to alice"
    liftIO $ noMessages bob "nothing else should be delivered to bob"
  where
    baseId = 1
    msgId = subtract baseId

testWaitDelivery :: HasTestEnv => (ASrvTransport, AStoreType) -> IO ()
testWaitDelivery ps =
  withAgent 1 agentCfg {initialCleanupDelay = 10000, cleanupInterval = 10000, deleteErrorCount = 3} initAgentServers testDB $ \alice ->
    withAgent 2 agentCfg initAgentServers testDB2 $ \bob -> do
      (aliceId, bobId) <- withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
        (aliceId, bobId) <- makeConnection alice bob

        1 <- msgId <$> sendMessage alice bobId SMP.noMsgFlags "hello"
        get alice ##> ("", bobId, SENT $ baseId + 1)
        get bob =##> \case ("", c, Msg "hello") -> c == aliceId; _ -> False
        ackMessage bob aliceId (baseId + 1) Nothing

        2 <- msgId <$> sendMessage bob aliceId SMP.noMsgFlags "hello too"
        get bob ##> ("", aliceId, SENT $ baseId + 2)
        get alice =##> \case ("", c, Msg "hello too") -> c == bobId; _ -> False
        ackMessage alice bobId (baseId + 2) Nothing

        pure (aliceId, bobId)

      runRight_ $ do
        ("", "", DOWN _ _) <- nGet alice
        ("", "", DOWN _ _) <- nGet bob
        3 <- msgId <$> sendMessage alice bobId SMP.noMsgFlags "how are you?"
        4 <- msgId <$> sendMessage alice bobId SMP.noMsgFlags "message 1"
        deleteConnectionsAsync alice True [bobId]
        get alice =##> \case ("", "", DEL_RCVQS [(cId, _, _, Just (BROKER _ e))]) -> cId == bobId && networkOrTimeoutError e; _ -> False
        liftIO $ noMessages alice "nothing else should be delivered to alice"
        liftIO $ noMessages bob "nothing else should be delivered to bob"

      withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
        get alice ##> ("", bobId, SENT $ baseId + 3)
        get alice ##> ("", bobId, SENT $ baseId + 4)
        get alice =##> \case ("", "", DEL_CONNS [cId]) -> cId == bobId; _ -> False

        liftIO $
          getInAnyOrder
            bob
            [ \case ("", "", AEvt SAENone (UP _ [cId])) -> cId == aliceId; _ -> False,
              \case ("", cId, AEvt SAEConn (Msg "how are you?")) -> cId == aliceId; _ -> False
            ]
        ackGetNext bob aliceId (baseId + 3) $ \case ("", c, Msg "message 1") -> c == aliceId; _ -> False
        ackMessage bob aliceId (baseId + 4) Nothing

        -- queue wasn't deleted (DEL never reached server, see DEL_RCVQ with error), so bob can send message
        5 <- msgId <$> sendMessage bob aliceId SMP.noMsgFlags "message 2"
        get bob ##> ("", aliceId, SENT $ baseId + 5)

        liftIO $ noMessages alice "nothing else should be delivered to alice"
        liftIO $ noMessages bob "nothing else should be delivered to bob"
  where
    baseId = 1
    msgId = subtract baseId

testWaitDeliveryAUTHErr :: HasTestEnv => (ASrvTransport, AStoreType) -> IO ()
testWaitDeliveryAUTHErr ps =
  withAgent 1 agentCfg {initialCleanupDelay = 10000, cleanupInterval = 10000, deleteErrorCount = 3} initAgentServers testDB $ \alice ->
    withAgent 2 agentCfg initAgentServers testDB2 $ \bob -> do
      (_aliceId, bobId) <- withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
        (aliceId, bobId) <- makeConnection alice bob

        1 <- msgId <$> sendMessage alice bobId SMP.noMsgFlags "hello"
        get alice ##> ("", bobId, SENT $ baseId + 1)
        get bob =##> \case ("", c, Msg "hello") -> c == aliceId; _ -> False
        ackMessage bob aliceId (baseId + 1) Nothing

        2 <- msgId <$> sendMessage bob aliceId SMP.noMsgFlags "hello too"
        get bob ##> ("", aliceId, SENT $ baseId + 2)
        get alice =##> \case ("", c, Msg "hello too") -> c == bobId; _ -> False
        ackMessage alice bobId (baseId + 2) Nothing

        deleteConnectionsAsync bob False [aliceId]
        get bob =##> \case ("", "", DEL_RCVQS [(cId, _, _, Nothing)]) -> cId == aliceId; _ -> False
        get bob =##> \case ("", "", DEL_CONNS [cId]) -> cId == aliceId; _ -> False

        pure (aliceId, bobId)

      runRight_ $ do
        ("", "", DOWN _ _) <- nGet alice
        3 <- msgId <$> sendMessage alice bobId SMP.noMsgFlags "how are you?"
        4 <- msgId <$> sendMessage alice bobId SMP.noMsgFlags "message 1"
        deleteConnectionsAsync alice True [bobId]
        get alice =##> \case ("", "", DEL_RCVQS [(cId, _, _, Just (BROKER _ e))]) -> cId == bobId && networkOrTimeoutError e; _ -> False
        liftIO $ noMessages alice "nothing else should be delivered to alice"
        liftIO $ noMessages bob "nothing else should be delivered to bob"

      withSmpServerStoreLogOn ps testPort $ \_ -> do
        get alice =##> \case ("", cId, MERR mId (SMP _ AUTH)) -> cId == bobId && mId == (baseId + 3); _ -> False
        get alice =##> \case ("", cId, MERR mId (SMP _ AUTH)) -> cId == bobId && mId == (baseId + 4); _ -> False
        get alice =##> \case ("", "", DEL_CONNS [cId]) -> cId == bobId; _ -> False

        liftIO $ noMessages alice "nothing else should be delivered to alice"
        liftIO $ noMessages bob "nothing else should be delivered to bob"
  where
    baseId = 1
    msgId = subtract baseId

testWaitDeliveryTimeout :: HasTestEnv => (ASrvTransport, AStoreType) -> IO ()
testWaitDeliveryTimeout ps = do
  aliceId <- withAgent 1 agentCfg {connDeleteDeliveryTimeout = 1, initialCleanupDelay = 10000, cleanupInterval = 10000, deleteErrorCount = 3} initAgentServers testDB $ \alice ->
    withAgent 2 agentCfg initAgentServers testDB2 $ \bob -> do
      (aliceId, bobId) <- withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
        (aliceId, bobId) <- makeConnection alice bob

        1 <- msgId <$> sendMessage alice bobId SMP.noMsgFlags "hello"
        get alice ##> ("", bobId, SENT $ baseId + 1)
        get bob =##> \case ("", c, Msg "hello") -> c == aliceId; _ -> False
        ackMessage bob aliceId (baseId + 1) Nothing

        2 <- msgId <$> sendMessage bob aliceId SMP.noMsgFlags "hello too"
        get bob ##> ("", aliceId, SENT $ baseId + 2)
        get alice =##> \case ("", c, Msg "hello too") -> c == bobId; _ -> False
        ackMessage alice bobId (baseId + 2) Nothing

        pure (aliceId, bobId)

      runRight_ $ do
        ("", "", DOWN _ _) <- nGet alice
        ("", "", DOWN _ _) <- nGet bob
        3 <- msgId <$> sendMessage alice bobId SMP.noMsgFlags "how are you?"
        4 <- msgId <$> sendMessage alice bobId SMP.noMsgFlags "message 1"
        deleteConnectionsAsync alice True [bobId]
        get alice =##> \case ("", "", DEL_RCVQS [(cId, _, _, Just (BROKER _ e))]) -> cId == bobId && networkOrTimeoutError e; _ -> False
        get alice =##> \case ("", "", DEL_CONNS [cId]) -> cId == bobId; _ -> False
        liftIO $ noMessages alice "nothing else should be delivered to alice"
        liftIO $ noMessages bob "nothing else should be delivered to bob"

      liftIO $ threadDelay 100000
      pure aliceId

  withAgent 1 agentCfg {connDeleteDeliveryTimeout = 1, initialCleanupDelay = 10000, cleanupInterval = 10000, deleteErrorCount = 3} initAgentServers testDB $ \alice ->
    withAgent 2 agentCfg initAgentServers testDB2 $ \bob -> do
      withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
        subscribeAllConnections alice False Nothing
        subscribeAllConnections bob False Nothing
        nGet bob =##> \case ("", "", UP _ [cId]) -> cId == aliceId; _ -> False
        liftIO $ noMessages alice "nothing else should be delivered to alice"
        liftIO $ noMessages bob "nothing else should be delivered to bob"
  where
    baseId = 1
    msgId = subtract baseId

testWaitDeliveryTimeout2 :: HasTestEnv => (ASrvTransport, AStoreType) -> IO ()
testWaitDeliveryTimeout2 ps =
  withAgent 1 agentCfg {connDeleteDeliveryTimeout = 2, messageRetryInterval = fastMessageRetryInterval, initialCleanupDelay = 10000, cleanupInterval = 10000, deleteErrorCount = 3} initAgentServers testDB $ \alice ->
    withAgent 2 agentCfg initAgentServers testDB2 $ \bob -> do
      (aliceId, bobId) <- withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
        (aliceId, bobId) <- makeConnection alice bob

        1 <- msgId <$> sendMessage alice bobId SMP.noMsgFlags "hello"
        get alice ##> ("", bobId, SENT $ baseId + 1)
        get bob =##> \case ("", c, Msg "hello") -> c == aliceId; _ -> False
        ackMessage bob aliceId (baseId + 1) Nothing

        2 <- msgId <$> sendMessage bob aliceId SMP.noMsgFlags "hello too"
        get bob ##> ("", aliceId, SENT $ baseId + 2)
        get alice =##> \case ("", c, Msg "hello too") -> c == bobId; _ -> False
        ackMessage alice bobId (baseId + 2) Nothing

        pure (aliceId, bobId)

      runRight_ $ do
        ("", "", DOWN _ _) <- nGet alice
        ("", "", DOWN _ _) <- nGet bob
        3 <- msgId <$> sendMessage alice bobId SMP.noMsgFlags "how are you?"
        4 <- msgId <$> sendMessage alice bobId SMP.noMsgFlags "message 1"
        deleteConnectionsAsync alice True [bobId]
        get alice =##> \case ("", "", DEL_RCVQS [(cId, _, _, Just (BROKER _ e))]) -> cId == bobId && networkOrTimeoutError e; _ -> False
        get alice =##> \case ("", "", DEL_CONNS [cId]) -> cId == bobId; _ -> False
        liftIO $ noMessages alice "nothing else should be delivered to alice"
        liftIO $ noMessages bob "nothing else should be delivered to bob"

      withSmpServerStoreLogOn ps testPort $ \_ -> do
        get alice ##> ("", bobId, SENT $ baseId + 3)
        -- "message 1" not delivered

        liftIO $
          getInAnyOrder
            bob
            [ \case ("", "", AEvt SAENone (UP _ [cId])) -> cId == aliceId; _ -> False,
              \case ("", cId, AEvt SAEConn (Msg "how are you?")) -> cId == aliceId; _ -> False
            ]
        liftIO $ noMessages alice "nothing else should be delivered to alice"
        liftIO $ noMessages bob "nothing else should be delivered to bob"
  where
    baseId = 1
    msgId = subtract baseId

networkOrTimeoutError :: BrokerErrorType -> Bool
networkOrTimeoutError = \case
  TIMEOUT -> True
  NETWORK _ -> True
  _ -> False

testJoinConnectionAsyncReplyError :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testJoinConnectionAsyncReplyError ps@(t, ASType qsType _) = do
  let initAgentServersSrv2 = initAgentServers {smp = userServers [testSMPServer2]}
  withAgent 1 agentCfg initAgentServers testDB $ \a ->
    withAgent 2 agentCfg initAgentServersSrv2 testDB2 $ \b -> do
      (aId, bId) <- withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
        bId <- prepareConnectionToCreate a 1 True SCMInvitation PQSupportOn
        createConnectionAsync a "1" bId True SCMInvitation IKPQOn False SMSubscribe
        ("1", bId', INV (ACR _ qInfo)) <- get a
        liftIO $ bId' `shouldBe` bId
        (aId, _) <- prepareConnectionToJoin b 1 True qInfo PQSupportOn
        joinConnectionAsync b "2" False aId True qInfo "bob's connInfo" PQSupportOn SMSubscribe
        liftIO $ threadDelay 500000
        ConnectionStats {rcvQueuesInfo = [], sndQueuesInfo = [SndQueueInfo {}]} <- getConnectionServers b aId
        pure (aId, bId)
      nGet a =##> \case ("", "", DOWN _ [c]) -> c == bId; _ -> False
      withSmpServerConfigOn t (cfgS2QS qsType) testPort2 $ \_ -> do
        confId <- withSmpServerStoreLogOn ps testPort $ \_ -> do
          -- both servers need to be online for connection to progress because of SKEY
          get b =##> \case ("2", c, JOINED sqSecured) -> c == aId && sqSecured; _ -> False
          confId <- pGet a >>= \case
            ("", "", AEvt _ (UP _ [_])) -> do
              ("", _, CONF confId _ "bob's connInfo") <- get a
              pure confId
            ("", _, AEvt _ (CONF confId _ "bob's connInfo")) -> do
              ("", "", UP _ [_]) <- nGet a
              pure confId
            r -> error $ "unexpected response " <> show r
          waitAck a bId
          pure confId
        nGet a =##> \case ("", "", DOWN _ [c]) -> c == bId; _ -> False
        runRight_ $ do
          allowConnectionAsync a "3" bId confId "alice's connInfo"
          get a ##> ("3", bId, OK)
          get a ##> ("", bId, CON)
          liftIO $ threadDelay 500000
          ConnectionStats {rcvQueuesInfo = [RcvQueueInfo {}], sndQueuesInfo = [SndQueueInfo {}]} <- getConnectionServers b aId
          pure ()
        withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
          nGet a =##> \case ("", "", UP _ [c]) -> c == bId; _ -> False
          get b ##> ("", aId, INFO "alice's connInfo")
          get b ##> ("", aId, CON)
          exchangeGreetings a bId b aId

testUsers :: HasTestEnv => IO ()
testUsers =
  withAgentClients2 $ \a b -> runRight_ $ do
    (aId, bId) <- makeConnection a b
    exchangeGreetings a bId b aId
    auId <- createUser a False [noAuthSrvCfg testSMPServer] [noAuthSrvCfg testXFTPServer]
    (aId', bId') <- makeConnectionForUsers a auId b 1
    exchangeGreetings a bId' b aId'
    deleteUser a auId True
    get a =##> \case ("", "", DEL_RCVQS [(c, _, _, Nothing)]) -> c == bId'; _ -> False
    get a =##> \case ("", "", DEL_CONNS [c]) -> c == bId'; _ -> False
    nGet a =##> \case ("", "", DEL_USER u) -> u == auId; _ -> False
    exchangeGreetingsMsgId 4 a bId b aId
    liftIO $ noMessages a "nothing else should be delivered to alice"

testDeleteUserQuietly :: HasTestEnv => IO ()
testDeleteUserQuietly =
  withAgentClients2 $ \a b -> runRight_ $ do
    (aId, bId) <- makeConnection a b
    exchangeGreetings a bId b aId
    auId <- createUser a False [noAuthSrvCfg testSMPServer] [noAuthSrvCfg testXFTPServer]
    (aId', bId') <- makeConnectionForUsers a auId b 1
    exchangeGreetings a bId' b aId'
    deleteUser a auId False
    exchangeGreetingsMsgId 4 a bId b aId
    liftIO $ noMessages a "nothing else should be delivered to alice"

testUsersNoServer :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testUsersNoServer ps = withAgentClientsCfg2 aCfg agentCfg $ \a b -> do
  (aId, bId, auId, _aId', bId') <- withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
    (aId, bId) <- makeConnection a b
    exchangeGreetings a bId b aId
    auId <- createUser a False [noAuthSrvCfg testSMPServer] [noAuthSrvCfg testXFTPServer]
    (aId', bId') <- makeConnectionForUsers a auId b 1
    exchangeGreetings a bId' b aId'
    pure (aId, bId, auId, aId', bId')
  nGet a =##> \case ("", "", DOWN _ [c]) -> c == bId || c == bId'; _ -> False
  nGet a =##> \case ("", "", DOWN _ [c]) -> c == bId || c == bId'; _ -> False
  nGet b =##> \case ("", "", DOWN _ cs) -> length cs == 2; _ -> False
  runRight_ $ do
    deleteUser a auId True
    get a =##> \case ("", "", DEL_RCVQS [(c, _, _, Just (BROKER _ e))]) -> c == bId' && networkOrTimeoutError e;; _ -> False
    get a =##> \case ("", "", DEL_CONNS [c]) -> c == bId'; _ -> False
    nGet a =##> \case ("", "", DEL_USER u) -> u == auId; _ -> False
    liftIO $ noMessages a "nothing else should be delivered to alice"
  withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
    nGet a =##> \case ("", "", UP _ [c]) -> c == bId; _ -> False
    nGet b =##> \case ("", "", UP _ cs) -> length cs == 2; _ -> False
    exchangeGreetingsMsgId 4 a bId b aId
  where
    aCfg = agentCfg {initialCleanupDelay = 10000, cleanupInterval = 10000, deleteErrorCount = 3}

-- fast rotation runs at agent version 8+; these tests pin to v7 to exercise the QKEY/QUSE slow path and switch abort
agentCfgV7 :: HasTestEnv => AgentConfig
agentCfgV7 = agentCfg {smpAgentVRange = mkVersionRange 6 7}

testSwitchConnection :: HasTestEnv => InitialAgentServers -> IO ()
testSwitchConnection servers =
  withAgentClientsCfgServers2 agentCfgV7 agentCfgV7 servers $ \a b -> runRight_ $ do
    (aId, bId) <- makeConnection a b
    exchangeGreetings a bId b aId
    testFullSwitch a bId b aId 8
    testFullSwitch a bId b aId 14

testFullSwitch :: AgentClient -> ConnId -> AgentClient -> ConnId -> Int64 -> ExceptT AgentErrorType IO ()
testFullSwitch a bId b aId msgId = do
  stats <- switchConnectionAsync a "" bId
  liftIO $ rcvSwchStatuses' stats `shouldMatchList` [Just RSSwitchStarted]
  switchComplete a bId b aId
  exchangeGreetingsMsgId msgId a bId b aId

switchComplete :: AgentClient -> ConnId -> AgentClient -> ConnId -> ExceptT AgentErrorType IO ()
switchComplete a bId b aId = do
  phaseRcv a bId SPStarted [Just RSSendingQADD, Nothing]
  phaseSnd b aId SPStarted [Just SSSendingQKEY, Nothing]
  phaseSnd b aId SPConfirmed [Just SSSendingQKEY, Nothing]
  phaseRcv a bId SPConfirmed [Just RSSendingQADD, Nothing]
  phaseRcv a bId SPSecured [Just RSSendingQUSE, Nothing]
  phaseSnd b aId SPSecured [Just SSSendingQTEST, Nothing]
  phaseSnd b aId SPCompleted [Nothing]
  phaseRcv a bId SPCompleted [Nothing]

testFastSwitchConnection :: HasTestEnv => InitialAgentServers -> IO ()
testFastSwitchConnection servers =
  withAgentClientsCfgServers2 agentCfg agentCfg servers $ \a b -> runRight_ $ do
    (aId, bId) <- makeConnection a b
    exchangeGreetings a bId b aId
    stats <- switchConnectionAsync a "" bId
    liftIO $ rcvSwchStatuses' stats `shouldMatchList` [Just RSSwitchStarted]
    fastSwitchComplete a bId b aId
    exchangeGreetingsMsgId 6 a bId b aId

fastSwitchComplete :: AgentClient -> ConnId -> AgentClient -> ConnId -> ExceptT AgentErrorType IO ()
fastSwitchComplete a bId b aId = do
  phaseRcv a bId SPStarted [Just RSSendingQADD, Nothing]
  phaseSnd b aId SPStarted [Just SSSecuringQueue, Nothing]
  phaseSnd b aId SPSecured [Just SSSendingQEND, Nothing]
  get a >>= \case
    ("", c, SWITCH QDRcv SPConfirmed stats) | c == bId -> do
      liftIO $ rcvSwchStatuses' stats `shouldMatchList` [Just RSSendingQADD, Nothing]
      phaseRcv a bId SPCompleted [Nothing]
    ("", c, SWITCH QDRcv SPCompleted stats) | c == bId -> do
      liftIO $ rcvSwchStatuses' stats `shouldMatchList` [Nothing]
      phaseRcv a bId SPConfirmed [Nothing]
    r -> error $ "unexpected event: " <> show r
  phaseSnd b aId SPCompleted [Nothing]

-- A's old receive queue is on server1 (stopped after the connection is set up); B's queue and the new queue are on server2.
-- Fast rotation completes over the live server: B secures the new queue and sends the confirmation and QEND on it,
-- so the recipient moves to it and removes the old queue without the old server.
testFastSwitchDeadOldServer :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testFastSwitchDeadOldServer ps@(t, ASType qsType _) = do
  let bServers = initAgentServers {smp = userServers [testSMPServer2]}
  withSmpServerConfigOn t (cfgS2QS qsType) testPort2 $ \_ ->
    withAgent 1 aCfg initAgentServers testDB $ \a ->
      withAgent 2 agentCfg bServers testDB2 $ \b -> do
        (aId, bId) <- withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
          (aId, bId) <- makeConnection a b
          exchangeGreetings a bId b aId
          -- create the rotated queue on the live server
          liftIO $ setProtocolServers a 1 [noAuthSrvCfg testSMPServer2]
          pure (aId, bId)
        nGet a =##> \case ("", "", DOWN _ cs) -> bId `elem` cs; _ -> False
        runRight_ $ do
          -- a message queued while the old server is down must survive the rotation and arrive on the new queue
          _ <- sendMessage b aId SMP.noMsgFlags "queued while down"
          _ <- switchConnectionAsync a "" bId
          queuedReceived <- drainSwitchCompletedRcvMsg a bId "queued while down"
          liftIO $ queuedReceived `shouldBe` True
          drainSwitchCompleted b aId QDSnd
          waitOneRcvQueue a bId
          exchangeGreetingsMsgId 7 a bId b aId
  where
    aCfg = agentCfg {initialCleanupDelay = 10000, cleanupInterval = 10000, deleteErrorCount = 3}

-- drains switch and network events until the connection reports SPCompleted in the given direction,
-- tolerating DOWN/UP and intermediate phases (the old server is stopped mid-rotation)
drainSwitchCompleted :: AgentClient -> ConnId -> QueueDirection -> ExceptT AgentErrorType IO ()
drainSwitchCompleted c connId d =
  pGet c >>= \case
    (_, connId', AEvt SAEConn (SWITCH d' SPCompleted _)) | connId' == connId && d' == d -> pure ()
    _ -> drainSwitchCompleted c connId d

-- like drainSwitchCompleted for QDRcv, additionally acking and reporting a message matching the body seen while draining
drainSwitchCompletedRcvMsg :: AgentClient -> ConnId -> MsgBody -> ExceptT AgentErrorType IO Bool
drainSwitchCompletedRcvMsg c connId body = go False False False
  where
    go completed seen acking
      | completed && not acking = pure seen
      | otherwise =
          pGet c >>= \case
            (_, connId', AEvt SAEConn (SWITCH QDRcv SPCompleted _)) | connId' == connId -> go True seen acking
            (_, connId', AEvt SAEConn (Msg' mId _ body')) | connId' == connId && body' == body -> ackMessageAsync c "" connId' mId Nothing >> go completed True True
            ("", connId', AEvt SAEConn OK) | connId' == connId && acking -> go completed seen False
            _ -> go completed seen acking

testFastSwitchDrainOldQueue :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testFastSwitchDrainOldQueue ps =
  withSmpServers2 ps $ withAgentClients2 $ \a b -> runRight_ $ do
    (aId, bId, aM1Id) <- endSwitchOnNewQueue a b
    ackMessageAsync a "" bId aM1Id Nothing
    aM2Id <- liftIO $ getInAnyOrderWith a [\case ("", c, AEvt SAEConn OK) -> c == bId; _ -> False] $ m2MsgId bId
    drainOldQueue a bId b aId aM2Id

testFastSwitchDrainOldQueueRestart :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testFastSwitchDrainOldQueueRestart ps =
  withSmpServers2 ps $
    withAgent 2 agentCfg initAgentServers testDB2 $ \b -> do
      (aId, bId, _) <- withAgent 1 agentCfg initAgentServers testDB $ \a -> runRight $ endSwitchOnNewQueue a b
      withAgent 1 agentCfg initAgentServers testDB $ \a -> runRight_ $ do
        subscribeAllConnections a False Nothing
        aM2Id <- liftIO $ getInAnyOrderWith a (replicate 2 $ \case ("", "", AEvt SAENone (UP _ [c])) -> c == bId; _ -> False) $ m2MsgId bId
        drainOldQueue a bId b aId aM2Id

m2MsgId :: ConnId -> ATransmission -> Maybe AgentMsgId
m2MsgId bId = \case
  ("", c, AEvt SAEConn (MSG MsgMeta {recipient = (aM2Id, _)} _ "m2")) | c == bId -> Just aM2Id
  _ -> Nothing

endSwitchOnNewQueue :: (HasCallStack, HasTestEnv) => AgentClient -> AgentClient -> ExceptT AgentErrorType IO (ConnId, ConnId, AgentMsgId)
endSwitchOnNewQueue a b = do
  (aId, bId) <- makeConnection a b
  exchangeGreetings a bId b aId
  liftIO $ setProtocolServers a 1 [noAuthSrvCfg testSMPServer2]
  m1Id <- sendMessage b aId SMP.noMsgFlags "m1"
  get b ##> ("", aId, SENT m1Id)
  ("", c, Msg' aM1Id _ "m1") <- get a
  liftIO $ c `shouldBe` bId
  m2Id <- sendMessage b aId SMP.noMsgFlags "m2"
  get b ##> ("", aId, SENT m2Id)
  _ <- switchConnectionAsync a "" bId
  fastSwitchComplete a bId b aId
  stats <- getConnectionServers a bId
  liftIO $ rcvSwchStatuses' stats `shouldMatchList` [Nothing, Just RSReceivedQEND]
  pure (aId, bId, aM1Id)

drainOldQueue :: HasCallStack => AgentClient -> ConnId -> AgentClient -> ConnId -> AgentMsgId -> ExceptT AgentErrorType IO ()
drainOldQueue a bId b aId aM2Id = do
  ackMessage a bId aM2Id Nothing
  waitOneRcvQueue a bId
  bMsgId <- sendMessage b aId SMP.noMsgFlags "hello"
  get b ##> ("", aId, SENT bMsgId)
  ("", c', MSG MsgMeta {recipient = (aMsgId, _)} _ "hello") <- get a
  liftIO $ c' `shouldBe` bId
  ackMessage a bId aMsgId Nothing
  aMsgId' <- sendMessage a bId SMP.noMsgFlags "hello too"
  get a ##> ("", bId, SENT aMsgId')
  ("", c'', MSG MsgMeta {recipient = (bMsgId', _)} _ "hello too") <- get b
  liftIO $ c'' `shouldBe` aId
  ackMessage b aId bMsgId' Nothing
  liftIO $ noMessages a "nothing else should be delivered to alice"
  liftIO $ noMessages b "nothing else should be delivered to bob"

waitOneRcvQueue :: HasCallStack => AgentClient -> ConnId -> ExceptT AgentErrorType IO ()
waitOneRcvQueue c connId = go (300 :: Int)
  where
    go n = do
      stats <- getConnectionServers c connId
      case rcvSwchStatuses' stats of
        [Nothing] -> pure ()
        statuses
          | n > 0 -> liftIO (threadDelay 100000) >> go (n - 1)
          | otherwise -> liftIO $ expectationFailure $ "old receive queue was not deleted: " <> show statuses

phaseRcv :: AgentClient -> ConnId -> SwitchPhase -> [Maybe RcvSwitchStatus] -> ExceptT AgentErrorType IO ()
phaseRcv c connId p swchStatuses = phase c connId QDRcv p (\stats -> rcvSwchStatuses' stats `shouldMatchList` swchStatuses)

rcvSwchStatuses' :: ConnectionStats -> [Maybe RcvSwitchStatus]
rcvSwchStatuses' ConnectionStats {rcvQueuesInfo} = map (\RcvQueueInfo {rcvSwitchStatus} -> rcvSwitchStatus) rcvQueuesInfo

phaseSnd :: AgentClient -> ConnId -> SwitchPhase -> [Maybe SndSwitchStatus] -> ExceptT AgentErrorType IO ()
phaseSnd c connId p swchStatuses = phase c connId QDSnd p (\stats -> sndSwchStatuses' stats `shouldMatchList` swchStatuses)

sndSwchStatuses' :: ConnectionStats -> [Maybe SndSwitchStatus]
sndSwchStatuses' ConnectionStats {sndQueuesInfo} = map (\SndQueueInfo {sndSwitchStatus} -> sndSwitchStatus) sndQueuesInfo

phase :: AgentClient -> ConnId -> QueueDirection -> SwitchPhase -> (ConnectionStats -> Expectation) -> ExceptT AgentErrorType IO ()
phase c connId d p statsExpectation =
  get c >>= \(_, connId', msg) -> do
    liftIO $ connId `shouldBe` connId'
    case msg of
      SWITCH d' p' stats -> liftIO $ do
        d `shouldBe` d'
        p `shouldBe` p'
        statsExpectation stats
      ERR (AGENT A_DUPLICATE {}) -> phase c connId d p statsExpectation
      r -> do
        liftIO . putStrLn $ "expected: " <> show p <> ", received: " <> show r
        SWITCH {} <- pure r
        pure ()

testSwitchAsync :: (HasCallStack, HasTestEnv) => InitialAgentServers -> IO ()
testSwitchAsync servers = do
  (aId, bId) <- withA $ \a -> withB $ \b -> runRight $ do
    (aId, bId) <- makeConnection a b
    exchangeGreetings a bId b aId
    pure (aId, bId)
  let withA' = sessionSubscribe withA [bId]
      withB' = sessionSubscribe withB [aId]
  withA' [] $ \a -> do
    stats <- switchConnectionAsync a "" bId
    liftIO $ rcvSwchStatuses' stats `shouldMatchList` [Just RSSwitchStarted]
    phaseRcv a bId SPStarted [Just RSSendingQADD, Nothing]
  withB' [switchPhaseSndP aId SPStarted [Just SSSendingQKEY, Nothing]] $ \b ->
    phaseSnd b aId SPConfirmed [Just SSSendingQKEY, Nothing]
  withA' [switchPhaseRcvP bId SPConfirmed [Just RSSendingQADD, Nothing]] $ \a ->
    phaseRcv a bId SPSecured [Just RSSendingQUSE, Nothing]
  withB' [switchPhaseSndP aId SPSecured [Just SSSendingQTEST, Nothing]] $ \b ->
    phaseSnd b aId SPCompleted [Nothing]
  withA' [switchPhaseRcvP bId SPCompleted [Nothing]] $ \_ -> pure ()
  withA $ \a -> withB $ \b -> runRight_ $ do
    subscribeConnection a bId
    subscribeConnection b aId
    exchangeGreetingsMsgId 8 a bId b aId
    testFullSwitch a bId b aId 14
  where
    withA :: (AgentClient -> IO a) -> IO a
    withA = withAgent 1 agentCfgV7 servers testDB
    withB :: (AgentClient -> IO a) -> IO a
    withB = withAgent 2 agentCfgV7 servers testDB2

withAgent :: HasCallStack => Int -> AgentConfig -> InitialAgentServers -> String -> (HasCallStack => AgentClient -> IO a) -> IO a
withAgent clientId cfg' servers dbPath = bracket (getSMPAgentClient' clientId cfg' servers dbPath) (\a -> disposeAgentClient a >> threadDelay 100000)

sessionSubscribe :: (forall a. (AgentClient -> IO a) -> IO a) -> [ConnId] -> [ATransmission -> Bool] -> (AgentClient -> ExceptT AgentErrorType IO ()) -> IO ()
sessionSubscribe withC connIds ps a =
  withC $ \c -> runRight_ $ do
    subscribeWithUP c connIds ps
    r <- a c
    liftIO $ threadDelay 500000
    liftIO $ noMessages c "nothing else should be delivered"
    pure r

testSwitchDelete :: HasTestEnv => InitialAgentServers -> IO ()
testSwitchDelete servers =
  withAgentClientsCfgServers2 agentCfgV7 agentCfgV7 servers $ \a b -> runRight_ $ do
    (aId, bId) <- makeConnection a b
    exchangeGreetings a bId b aId
    liftIO $ disposeAgentClient b
    stats <- switchConnectionAsync a "" bId
    liftIO $ rcvSwchStatuses' stats `shouldMatchList` [Just RSSwitchStarted]
    phaseRcv a bId SPStarted [Just RSSendingQADD, Nothing]
    deleteConnectionAsync a False bId
    get a =##> \case ("", "", DEL_RCVQS [(c, _, _, Nothing), (c', _, _, Nothing)]) -> c == bId && c' == bId; _ -> False
    get a =##> \case ("", "", DEL_CONNS [c]) -> c == bId; _ -> False
    liftIO $ noMessages a "nothing else should be delivered to alice"

testAbortSwitchStarted :: (HasCallStack, HasTestEnv) => InitialAgentServers -> IO ()
testAbortSwitchStarted servers = do
  (aId, bId) <- withA $ \a -> withB $ \b -> runRight $ do
    (aId, bId) <- makeConnection a b
    exchangeGreetings a bId b aId
    pure (aId, bId)
  let withA' = sessionSubscribe withA [bId]
      withB' = sessionSubscribe withB [aId]
  withA' [] $ \a -> do
    stats <- switchConnectionAsync a "" bId
    liftIO $ rcvSwchStatuses' stats `shouldMatchList` [Just RSSwitchStarted]
    phaseRcv a bId SPStarted [Just RSSendingQADD, Nothing]
    -- repeat switch is prohibited
    Left A.CMD {cmdErr = PROHIBITED} <- liftIO . runExceptT $ switchConnectionAsync a "" bId
    -- abort current switch
    stats' <- abortConnectionSwitch a bId
    liftIO $ rcvSwchStatuses' stats' `shouldMatchList` [Nothing]
  withB' [switchPhaseSndP aId SPStarted [Just SSSendingQKEY, Nothing]] $ \b ->
    phaseSnd b aId SPConfirmed [Just SSSendingQKEY, Nothing]
  withA' [errQueueNotFoundP bId] $ \a -> do
    -- repeat switch
    stats <- switchConnectionAsync a "" bId
    liftIO $ rcvSwchStatuses' stats `shouldMatchList` [Just RSSwitchStarted]
    phaseRcv a bId SPStarted [Just RSSendingQADD, Nothing]
  withA $ \a -> withB $ \b -> runRight_ $ do
    subscribeConnection a bId
    subscribeWithUP b [aId] [switchPhaseSndP aId SPStarted [Just SSSendingQKEY, Nothing]]

    phaseSnd b aId SPConfirmed [Just SSSendingQKEY, Nothing]

    phaseRcv a bId SPConfirmed [Just RSSendingQADD, Nothing]
    phaseRcv a bId SPSecured [Just RSSendingQUSE, Nothing]

    phaseSnd b aId SPSecured [Just SSSendingQTEST, Nothing]
    phaseSnd b aId SPCompleted [Nothing]

    phaseRcv a bId SPCompleted [Nothing]

    exchangeGreetingsMsgId 10 a bId b aId

    testFullSwitch a bId b aId 16
  where
    withA :: (AgentClient -> IO a) -> IO a
    withA = withAgent 1 agentCfgV7 servers testDB
    withB :: (AgentClient -> IO a) -> IO a
    withB = withAgent 2 agentCfgV7 servers testDB2

testAbortSwitchStartedReinitiate :: (HasCallStack, HasTestEnv) => InitialAgentServers -> IO ()
testAbortSwitchStartedReinitiate servers = do
  (aId, bId) <- withA $ \a -> withB $ \b -> runRight $ do
    (aId, bId) <- makeConnection a b
    exchangeGreetings a bId b aId
    pure (aId, bId)
  let withA' = sessionSubscribe withA [bId]
      withB' = sessionSubscribe withB [aId]
  withA' [] $ \a -> do
    stats <- switchConnectionAsync a "" bId
    liftIO $ rcvSwchStatuses' stats `shouldMatchList` [Just RSSwitchStarted]
    phaseRcv a bId SPStarted [Just RSSendingQADD, Nothing]
    -- abort current switch
    stats' <- abortConnectionSwitch a bId
    liftIO $ rcvSwchStatuses' stats' `shouldMatchList` [Nothing]
    -- repeat switch
    stats'' <- switchConnectionAsync a "" bId
    liftIO $ rcvSwchStatuses' stats'' `shouldMatchList` [Just RSSwitchStarted]
    phaseRcv a bId SPStarted [Just RSSendingQADD, Nothing]
  withB' [switchPhaseSndP aId SPStarted [Just SSSendingQKEY, Nothing]] $ \b -> do
    liftIO . getInAnyOrder b $
      [ switchPhaseSndP aId SPStarted [Just SSSendingQKEY, Nothing],
        switchPhaseSndP aId SPConfirmed [Just SSSendingQKEY, Nothing]
      ]
    phaseSnd b aId SPConfirmed [Just SSSendingQKEY, Nothing]
  withA $ \a -> withB $ \b -> runRight_ $ do
    subscribeConnection b aId
    subscribeWithUP a [bId] [errQueueNotFoundP bId, switchPhaseRcvP bId SPConfirmed [Just RSSendingQADD, Nothing]]

    phaseRcv a bId SPSecured [Just RSSendingQUSE, Nothing]

    phaseSnd b aId SPSecured [Just SSSendingQTEST, Nothing]
    phaseSnd b aId SPCompleted [Nothing]

    phaseRcv a bId SPCompleted [Nothing]

    exchangeGreetingsMsgId 10 a bId b aId

    testFullSwitch a bId b aId 16
  where
    withA :: (AgentClient -> IO a) -> IO a
    withA = withAgent 1 agentCfgV7 servers testDB
    withB :: (AgentClient -> IO a) -> IO a
    withB = withAgent 2 agentCfgV7 servers testDB2

switchPhaseRcvP :: ConnId -> SwitchPhase -> [Maybe RcvSwitchStatus] -> ATransmission -> Bool
switchPhaseRcvP cId sphase swchStatuses = switchPhaseP cId QDRcv sphase (\stats -> rcvSwchStatuses' stats == swchStatuses)

switchPhaseSndP :: ConnId -> SwitchPhase -> [Maybe SndSwitchStatus] -> ATransmission -> Bool
switchPhaseSndP cId sphase swchStatuses = switchPhaseP cId QDSnd sphase (\stats -> sndSwchStatuses' stats == swchStatuses)

switchPhaseP :: ConnId -> QueueDirection -> SwitchPhase -> (ConnectionStats -> Bool) -> ATransmission -> Bool
switchPhaseP cId qd sphase statsP = \case
  (_, cId', AEvt SAEConn (SWITCH qd' sphase' stats)) -> cId' == cId && qd' == qd && sphase' == sphase && statsP stats
  _ -> False

errQueueNotFoundP :: ConnId -> ATransmission -> Bool
errQueueNotFoundP cId = \case
  (_, cId', AEvt SAEConn (ERR AGENT {agentErr = A_QUEUE {queueErr = "QKEY: queue address not found in connection"}})) -> cId' == cId
  _ -> False

testCannotAbortSwitchSecured :: (HasCallStack, HasTestEnv) => InitialAgentServers -> IO ()
testCannotAbortSwitchSecured servers = do
  (aId, bId) <- withA $ \a -> withB $ \b -> runRight $ do
    (aId, bId) <- makeConnection a b
    exchangeGreetings a bId b aId
    pure (aId, bId)
  let withA' = sessionSubscribe withA [bId]
      withB' = sessionSubscribe withB [aId]
  withA' [] $ \a -> do
    stats <- switchConnectionAsync a "" bId
    liftIO $ rcvSwchStatuses' stats `shouldMatchList` [Just RSSwitchStarted]
    phaseRcv a bId SPStarted [Just RSSendingQADD, Nothing]
  withB' [switchPhaseSndP aId SPStarted [Just SSSendingQKEY, Nothing]] $ \b ->
    phaseSnd b aId SPConfirmed [Just SSSendingQKEY, Nothing]
  withA' [switchPhaseRcvP bId SPConfirmed [Just RSSendingQADD, Nothing]] $ \a -> do
    phaseRcv a bId SPSecured [Just RSSendingQUSE, Nothing]
    Left A.CMD {cmdErr = PROHIBITED} <- liftIO . runExceptT $ abortConnectionSwitch a bId
    pure ()
  withA $ \a -> withB $ \b -> runRight_ $ do
    subscribeConnection a bId
    subscribeWithUP b [aId] [switchPhaseSndP aId SPSecured [Just SSSendingQTEST, Nothing]]

    phaseSnd b aId SPCompleted [Nothing]

    phaseRcv a bId SPCompleted [Nothing]

    exchangeGreetingsMsgId 8 a bId b aId

    testFullSwitch a bId b aId 14
  where
    withA :: (AgentClient -> IO a) -> IO a
    withA = withAgent 1 agentCfgV7 servers testDB
    withB :: (AgentClient -> IO a) -> IO a
    withB = withAgent 2 agentCfgV7 servers testDB2

testSwitch2Connections :: (HasCallStack, HasTestEnv) => InitialAgentServers -> IO ()
testSwitch2Connections servers = do
  (aId1, bId1, aId2, bId2) <- withA $ \a -> withB $ \b -> runRight $ do
    (aId1, bId1) <- makeConnection a b
    exchangeGreetings a bId1 b aId1
    (aId2, bId2) <- makeConnection a b
    exchangeGreetings a bId2 b aId2
    pure (aId1, bId1, aId2, bId2)
  let withA' = sessionSubscribe withA [bId1, bId2]
      withB' = sessionSubscribe withB [aId1, aId2]
  withA' [] $ \a -> do
    stats1 <- switchConnectionAsync a "" bId1
    liftIO $ rcvSwchStatuses' stats1 `shouldMatchList` [Just RSSwitchStarted]
    phaseRcv a bId1 SPStarted [Just RSSendingQADD, Nothing]
    stats2 <- switchConnectionAsync a "" bId2
    liftIO $ rcvSwchStatuses' stats2 `shouldMatchList` [Just RSSwitchStarted]
    phaseRcv a bId2 SPStarted [Just RSSendingQADD, Nothing]
  withB'
    [ switchPhaseSndP aId1 SPStarted [Just SSSendingQKEY, Nothing],
      switchPhaseSndP aId1 SPConfirmed [Just SSSendingQKEY, Nothing],
      switchPhaseSndP aId2 SPStarted [Just SSSendingQKEY, Nothing],
      switchPhaseSndP aId2 SPConfirmed [Just SSSendingQKEY, Nothing]
    ]
    $ \_ -> pure ()
  withA'
    [ switchPhaseRcvP bId1 SPConfirmed [Just RSSendingQADD, Nothing],
      switchPhaseRcvP bId1 SPSecured [Just RSSendingQUSE, Nothing],
      switchPhaseRcvP bId2 SPConfirmed [Just RSSendingQADD, Nothing],
      switchPhaseRcvP bId2 SPSecured [Just RSSendingQUSE, Nothing]
    ]
    $ \_ -> pure ()
  withB'
    [ switchPhaseSndP aId1 SPSecured [Just SSSendingQTEST, Nothing],
      switchPhaseSndP aId1 SPCompleted [Nothing],
      switchPhaseSndP aId2 SPSecured [Just SSSendingQTEST, Nothing],
      switchPhaseSndP aId2 SPCompleted [Nothing]
    ]
    $ \_ -> pure ()
  withA'
    [ switchPhaseRcvP bId1 SPCompleted [Nothing],
      switchPhaseRcvP bId2 SPCompleted [Nothing]
    ]
    $ \_ -> pure ()
  withA $ \a -> withB $ \b -> runRight_ $ do
    subscribeWithUP a [bId1, bId2] []
    subscribeWithUP b [aId1, aId2] []

    exchangeGreetingsMsgId 8 a bId1 b aId1
    exchangeGreetingsMsgId 8 a bId2 b aId2

    testFullSwitch a bId1 b aId1 14
    testFullSwitch a bId2 b aId2 14
  where
    withA :: (AgentClient -> IO a) -> IO a
    withA = withAgent 1 agentCfgV7 servers testDB
    withB :: (AgentClient -> IO a) -> IO a
    withB = withAgent 2 agentCfgV7 servers testDB2

testSwitch2ConnectionsAbort1 :: (HasCallStack, HasTestEnv) => InitialAgentServers -> IO ()
testSwitch2ConnectionsAbort1 servers = do
  (aId1, bId1, aId2, bId2) <- withA $ \a -> withB $ \b -> runRight $ do
    (aId1, bId1) <- makeConnection a b
    exchangeGreetings a bId1 b aId1
    (aId2, bId2) <- makeConnection a b
    exchangeGreetings a bId2 b aId2
    pure (aId1, bId1, aId2, bId2)
  let withA' = sessionSubscribe withA [bId1, bId2]
      withB' = sessionSubscribe withB [aId1, aId2]
  withA' [] $ \a -> do
    stats1 <- switchConnectionAsync a "" bId1
    liftIO $ rcvSwchStatuses' stats1 `shouldMatchList` [Just RSSwitchStarted]
    phaseRcv a bId1 SPStarted [Just RSSendingQADD, Nothing]
    stats2 <- switchConnectionAsync a "" bId2
    liftIO $ rcvSwchStatuses' stats2 `shouldMatchList` [Just RSSwitchStarted]
    phaseRcv a bId2 SPStarted [Just RSSendingQADD, Nothing]
    -- abort switch of second connection
    stats2' <- abortConnectionSwitch a bId2
    liftIO $ rcvSwchStatuses' stats2' `shouldMatchList` [Nothing]
  withB'
    [ switchPhaseSndP aId1 SPStarted [Just SSSendingQKEY, Nothing],
      switchPhaseSndP aId1 SPConfirmed [Just SSSendingQKEY, Nothing],
      switchPhaseSndP aId2 SPStarted [Just SSSendingQKEY, Nothing],
      switchPhaseSndP aId2 SPConfirmed [Just SSSendingQKEY, Nothing]
    ]
    $ \_ -> pure ()
  withA'
    [ switchPhaseRcvP bId1 SPConfirmed [Just RSSendingQADD, Nothing],
      switchPhaseRcvP bId1 SPSecured [Just RSSendingQUSE, Nothing],
      errQueueNotFoundP bId2
    ]
    $ \_ -> pure ()
  withA $ \a -> withB $ \b -> runRight_ $ do
    subscribeWithUP a [bId1, bId2] []
    subscribeWithUP b [aId1, aId2] [switchPhaseSndP aId1 SPSecured [Just SSSendingQTEST, Nothing]]

    phaseSnd b aId1 SPCompleted [Nothing]

    phaseRcv a bId1 SPCompleted [Nothing]

    exchangeGreetingsMsgId 8 a bId1 b aId1
    exchangeGreetingsMsgId 6 a bId2 b aId2

    testFullSwitch a bId1 b aId1 14
    testFullSwitch a bId2 b aId2 12
  where
    withA :: (AgentClient -> IO a) -> IO a
    withA = withAgent 1 agentCfgV7 servers testDB
    withB :: (AgentClient -> IO a) -> IO a
    withB = withAgent 2 agentCfgV7 servers testDB2

testCreateQueueAuth :: (HasCallStack, HasTestEnv) => (Maybe BasicAuth, VersionSMP) -> (Maybe BasicAuth, VersionSMP) -> SndQueueSecured -> AgentMsgId -> IO Int
testCreateQueueAuth clnt1 clnt2 sqSecured baseId = do
  a <- getClient 1 clnt1 testDB
  b <- getClient 2 clnt2 testDB2
  r <- runRight $ do
    tryError (createConnection a 1 True SCMInvitation Nothing SMSubscribe) >>= \case
      Left (SMP _ AUTH) -> pure 0
      Left e -> throwError e
      Right (bId, qInfo) ->
        tryError (joinConnection b 1 True qInfo "bob's connInfo" SMSubscribe) >>= \case
          Left (SMP _ AUTH) -> pure 1
          Left e -> throwError e
          Right (aId, sqSecured') -> do
            liftIO $ sqSecured' `shouldBe` sqSecured
            ("", _, CONF confId _ "bob's connInfo") <- get a
            allowConnection a bId confId "alice's connInfo"
            get a ##> ("", bId, CON)
            get b ##> ("", aId, INFO "alice's connInfo")
            get b ##> ("", aId, CON)
            exchangeGreetingsMsgId (baseId + 1) a bId b aId
            pure 2
  disposeAgentClient a
  disposeAgentClient b
  pure r
  where
    getClient clientId (clntAuth, clntVersion) db =
      let servers = initAgentServers {smp = userServers' [ProtoServerWithAuth testSMPServer clntAuth]}
          alpn_ = Just alpnSupportedSMPHandshakes
          smpCfg = defaultClientConfig alpn_ False $ V.mkVersionRange minClientSMPRelayVersion clntVersion
          sndAuthAlg = C.AuthAlg C.SX25519
       in getSMPAgentClient' clientId agentCfg {smpCfg, sndAuthAlg} servers db

testSMPServerConnectionTest :: HasTestEnv => (ASrvTransport, AStoreType) -> Maybe BasicAuth -> SMPServerWithAuth -> IO (Either ProtocolTestFailure (Maybe (Either String ServerPublicInfo)))
testSMPServerConnectionTest (t, msType) newQueueBasicAuth srv =
  withSmpServerConfigOn t cfg' testPort2 $ \_ -> do
    -- initially passed server is not running
    withAgent 1 agentCfg initAgentServers testDB $ \a ->
      testProtocolServer a NRMInteractive 1 srv
  where
    cfg' = updateCfg (cfgMS msType) $ \cfg_ -> cfg_ {newQueueBasicAuth, information = Just testServerInformation}

testServerInformation :: ServerPublicInfo
testServerInformation =
  ServerPublicInfo
    { sourceCode = "https://github.com/simplex-chat/simplexmq",
      usageConditions = Nothing,
      operator = Nothing,
      website = Nothing,
      adminContacts = Nothing,
      complaintsContacts = Nothing,
      hosting = Nothing,
      hostingType = Nothing,
      serverCountry = Nothing
    }

testE2EVersionMatrix :: (ASrvTransport, AStoreType) -> (AgentClient -> AgentClient -> ExceptT AgentErrorType IO (ConnId, ConnId)) -> Spec
testE2EVersionMatrix ps connect = do
  it "both off: version 3" $ withSmpServer ps $ testE2EVersion agentCfg agentCfg connect (version4 False) (version4 False) False
  it "first on, second off: version 3" $ withSmpServer ps $ testE2EVersion agentCfg agentCfg connect (version4 True) (version4 False) False
  it "first off, second on: version 3" $ withSmpServer ps $ testE2EVersion agentCfg agentCfg connect (version4 False) (version4 True) False
  it "both on: version 4" $ withSmpServer ps $ testE2EVersion agentCfg agentCfg connect (version4 True) (version4 True) True
  it "first with the refusal, second on: version 4" $ withSmpServer ps $ testE2EVersion agentCfg agentCfg connect refusal (version4 True) True
  it "first on, second with the refusal: version 4" $ withSmpServer ps $ testE2EVersion agentCfg agentCfg connect (version4 True) refusal True

version4 :: Bool -> E2EVersionSwitches
version4 v4On = E2EVersionSwitches {version4On = v4On, refuseVersion3 = False}

refusal :: E2EVersionSwitches
refusal = E2EVersionSwitches {version4On = True, refuseVersion3 = True}

testE2EVersion :: (HasCallStack, HasTestEnv) => AgentConfig -> AgentConfig -> (AgentClient -> AgentClient -> ExceptT AgentErrorType IO (ConnId, ConnId)) -> E2EVersionSwitches -> E2EVersionSwitches -> Bool -> IO ()
testE2EVersion aCfg bCfg connect aSwitches bSwitches v4 =
  withAgentClientsCfg2 aCfg bCfg $ \a b -> runRight_ $ do
    liftIO $ setE2EVersionSwitches a aSwitches
    liftIO $ setE2EVersionSwitches b bSwitches
    (aId, bId) <- connect a b
    exchangeGreetings a bId b aId
    codesA <- getConnectionVerifyCodes a bId
    codesB <- getConnectionVerifyCodes b aId
    liftIO $ do
      codesA `shouldBe` codesB
      isJust (codeTranscript $ verifyCodes codesA) `shouldBe` v4

makeContactConnection :: HasCallStack => AgentClient -> AgentClient -> ExceptT AgentErrorType IO (ConnId, ConnId)
makeContactConnection = makeContactConnection_ $ pure ()

makeContactConnection_ :: HasCallStack => IO () -> AgentClient -> AgentClient -> ExceptT AgentErrorType IO (ConnId, ConnId)
makeContactConnection_ afterPrepare alice bob = do
  (_, CCLink qInfo Nothing) <- A.createConnection alice NRMInteractive 1 True True SCMContact Nothing Nothing IKPQOn False SMSubscribe
  (aliceId, _) <- A.prepareConnectionToJoin bob 1 True qInfo PQSupportOn
  liftIO afterPrepare
  _ <- A.joinConnection bob NRMInteractive 1 aliceId True qInfo "bob's connInfo" PQSupportOn SMSubscribe
  ("", _, A.REQ invId _ _ "bob's connInfo" _ _) <- get alice
  (bobId, _) <- A.prepareConnectionToAccept alice 1 True invId PQSupportOn
  _ <- acceptContact alice 1 bobId True invId "alice's connInfo" PQSupportOn SMSubscribe
  ("", _, A.CONF confId _ _ "alice's connInfo") <- get bob
  allowConnection bob aliceId confId "bob's connInfo"
  get alice ##> ("", bobId, A.INFO PQSupportOn "bob's connInfo")
  get alice ##> ("", bobId, A.CON PQEncOn)
  get bob ##> ("", aliceId, A.CON PQEncOn)
  pure (aliceId, bobId)

keySetLinkData :: UserConnLinkData 'CMContact
keySetLinkData = UserContactLinkData UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData "test user data", ratchetKeys = Nothing}

createKeySetAddress :: AgentClient -> ExceptT AgentErrorType IO (ConnId, ConnShortLink 'CMContact, ConnectionRequestUri 'CMContact)
createKeySetAddress a = do
  g <- liftIO C.newRandom
  rootKey <- atomically $ C.generateKeyPair g
  linkEntId <- atomically $ C.randomBytes 32 g
  (ccLink@(CCLink connReq (Just shortLink)), preparedParams) <- A.prepareConnectionLink a 1 rootKey linkEntId True Nothing IKPQOn True Nothing
  addrConnId <- A.createConnectionForLink a NRMInteractive 1 True ccLink preparedParams keySetLinkData SMSubscribe
  pure (addrConnId, shortLink, connReq)

makeKeySetConnection :: HasCallStack => Bool -> AgentClient -> AgentClient -> ExceptT AgentErrorType IO (ConnId, ConnId)
makeKeySetConnection viaShortLink = makeKeySetConnection_ viaShortLink $ pure ()

makeKeySetConnection_ :: HasCallStack => Bool -> IO () -> AgentClient -> AgentClient -> ExceptT AgentErrorType IO (ConnId, ConnId)
makeKeySetConnection_ viaShortLink afterPrepare alice bob = do
  (_, shortLink, fullLink) <- createKeySetAddress alice
  connReq <- if viaShortLink then (\(_, _, cReq) -> cReq) <$> getConnShortLink bob 1 shortLink else pure fullLink
  (aliceId, _) <- A.prepareConnectionToJoin bob 1 True connReq PQSupportOn
  liftIO afterPrepare
  void $ A.joinConnection bob NRMInteractive 1 aliceId True connReq "bob's connInfo" PQSupportOn SMSubscribe
  ("", _, A.REQ invId _ _ "bob's connInfo" _ _) <- get alice
  (bobId, _) <- A.prepareConnectionToAccept alice 1 True invId PQSupportOn
  void $ acceptContact alice 1 bobId True invId "alice's connInfo" PQSupportOn SMSubscribe
  ("", _, A.CONF confId _ _ "alice's connInfo") <- get bob
  allowConnection bob aliceId confId "bob's connInfo"
  get alice ##> ("", bobId, A.INFO PQSupportOn "bob's connInfo")
  get alice ##> ("", bobId, A.CON PQEncOn)
  get bob ##> ("", aliceId, A.CON PQEncOn)
  pure (aliceId, bobId)

keySetInLink :: AgentClient -> ConnShortLink 'CMContact -> ExceptT AgentErrorType IO (Maybe AddressRatchetKeys)
keySetInLink c shortLink = (\(_, ContactLinkData _ UserContactData {ratchetKeys}, _) -> ratchetKeys) <$> getConnShortLink c 1 shortLink

testKeySetRange :: (HasCallStack, HasTestEnv) => IO ()
testKeySetRange =
  withAgentClients2 $ \a b -> runRight_ $ do
    liftIO $ setE2EVersionSwitches a $ version4 True
    (addrConnId, shortLink, _) <- createKeySetAddress a
    keySetRange b shortLink >>= liftIO . (`shouldBe` Just (mkVersionRange 3 4))
    addressKeySetOutdated a addrConnId >>= liftIO . (`shouldBe` False)
    liftIO $ setE2EVersionSwitches a $ version4 False
    addressKeySetOutdated a addrConnId >>= liftIO . (`shouldBe` True)
    void $ A.setConnShortLink a NRMInteractive addrConnId SCMContact keySetLinkData Nothing False Nothing
    keySetRange b shortLink >>= liftIO . (`shouldBe` Just (mkVersionRange 3 3))
    addressKeySetOutdated a addrConnId >>= liftIO . (`shouldBe` False)
  where
    keySetRange c shortLink = fmap (V.versionRange . snd) <$> keySetInLink c shortLink

testKeySetPublication :: (HasCallStack, HasTestEnv) => IO ()
testKeySetPublication =
  withAgentClients2 $ \a b -> runRight_ $ do
    (addrConnId, shortLink, _) <- createKeySetAddress a
    keyId <- fmap fst <$> keySetInLink b shortLink
    liftIO $ withTransaction (store $ agentEnv a) (`DB.execute_` "UPDATE address_ratchet_keys SET published_at = NULL")
    addressKeySetOutdated a addrConnId >>= liftIO . (`shouldBe` True)
    void $ A.setConnShortLink a NRMInteractive addrConnId SCMContact keySetLinkData Nothing False Nothing
    addressKeySetOutdated a addrConnId >>= liftIO . (`shouldBe` False)
    keyId' <- fmap fst <$> keySetInLink b shortLink
    liftIO $ keyId' `shouldBe` keyId

testKeySetRemoval :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testKeySetRemoval ps = withAgentClients2 $ \a b -> do
  (addrConnId, connReq1) <- withSmpServer ps $ runRight $ do
    (addrConnId, _, connReq1) <- createKeySetAddress a
    pure (addrConnId, connReq1)
  ("", "", DOWN _ _) <- nGet a
  Left _ <- runExceptT $ rotateKeySet a addrConnId
  withSmpServer ps $ runRight_ $ do
    ("", "", UP _ _) <- nGet a
    replicateM_ 2 $ rotateKeySet a addrConnId
    requestVia b connReq1
    ("", _, A.REQ {}) <- get a
    rotateKeySet a addrConnId
    requestVia b connReq1
    get a =##> \case ("", c, ERR _) -> c == addrConnId; _ -> False
  where
    rotateKeySet c connId = void $ A.setConnShortLink c NRMInteractive connId SCMContact keySetLinkData Nothing True (Just IKPQOn)
    requestVia c connReq = do
      (connId, _) <- A.prepareConnectionToJoin c 1 True connReq PQSupportOn
      void $ A.joinConnection c NRMInteractive 1 connId True connReq "bob's connInfo" PQSupportOn SMSubscribe

testNoKeySets :: (HasCallStack, HasTestEnv) => IO ()
testNoKeySets =
  withAgentClients2 $ \a b -> runRight_ $ do
    liftIO $ setE2EVersionSwitches a $ version4 True
    (addrConnId, CCLink _ (Just shortLink)) <- A.createConnection a NRMInteractive 1 True True SCMContact (Just keySetLinkData) Nothing IKPQOn False SMSubscribe
    addressKeySetOutdated a addrConnId >>= liftIO . (`shouldBe` False)
    void $ A.setConnShortLink a NRMInteractive addrConnId SCMContact keySetLinkData Nothing False Nothing
    keySetInLink b shortLink >>= liftIO . (`shouldBe` Nothing)

testEarlierKeySetVersion :: (HasCallStack, HasTestEnv) => IO ()
testEarlierKeySetVersion =
  withAgentClients2 $ \a b -> runRight_ $ do
    (addrConnId, _, connReq1) <- createKeySetAddress a
    liftIO $ mapM_ @[] (`setE2EVersionSwitches` version4 True) [a, b]
    void $ A.setConnShortLink a NRMInteractive addrConnId SCMContact keySetLinkData Nothing False Nothing
    (aliceId, _) <- A.prepareConnectionToJoin b 1 True connReq1 PQSupportOn
    void $ A.joinConnection b NRMInteractive 1 aliceId True connReq1 "bob's connInfo" PQSupportOn SMSubscribe
    get a =##> \case ("", c, ERR (AGENT A_VERSION)) -> c == addrConnId; _ -> False

testEarlierKeySetKEM :: (HasCallStack, HasTestEnv) => IO ()
testEarlierKeySetKEM =
  withAgentClients2 $ \a b -> runRight_ $ do
    (addrConnId, _, connReq1) <- createKeySetAddress a
    void $ A.setConnShortLink a NRMInteractive addrConnId SCMContact keySetLinkData Nothing True (Just CR.IKUsePQ)
    (aliceId, _) <- A.prepareConnectionToJoin b 1 True connReq1 PQSupportOn
    void $ A.joinConnection b NRMInteractive 1 aliceId True connReq1 "bob's connInfo" PQSupportOn SMSubscribe
    get a =##> \case ("", c, ERR (AGENT A_VERSION)) -> c == addrConnId; _ -> False

testUpgradeVersion4 :: (HasCallStack, HasTestEnv) => IO ()
testUpgradeVersion4 =
  withAgentClients2 $ \a b -> runRight_ $ do
    (aId, bId) <- makeConnection a b
    liftIO $ mapM_ @[] (`setE2EVersionSwitches` version4 True) [a, b]
    exchangeGreetings a bId b aId
    codesA <- getConnectionVerifyCodes a bId
    codesB <- getConnectionVerifyCodes b aId
    liftIO $ do
      (codeTranscript $ verifyCodes codesA, upgradeVersion4 codesA) `shouldBe` (Nothing, True)
      codesB `shouldBe` codesA

testVersion4AfterTurnedOff :: (HasCallStack, HasTestEnv) => IO ()
testVersion4AfterTurnedOff =
  withAgentClients2 $ \a b -> runRight_ $ do
    liftIO $ mapM_ @[] (`setE2EVersionSwitches` version4 True) [a, b]
    (aId, bId) <- makeConnection a b
    liftIO $ mapM_ @[] (`setE2EVersionSwitches` version4 False) [a, b]
    exchangeGreetings a bId b aId
    codesA <- getConnectionVerifyCodes a bId
    codesB <- getConnectionVerifyCodes b aId
    liftIO $ do
      isJust (codeTranscript $ verifyCodes codesA) `shouldBe` True
      codesB `shouldBe` codesA

testPreparedContactJoinVersion :: (HasCallStack, HasTestEnv) => Bool -> Bool -> IO ()
testPreparedContactJoinVersion bOnPrepared v4 =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    liftIO $ setE2EVersionSwitches alice $ version4 True
    liftIO $ setE2EVersionSwitches bob $ version4 bOnPrepared
    (aliceId, bobId) <- makeContactConnection_ (setE2EVersionSwitches bob $ version4 $ not bOnPrepared) alice bob
    exchangeGreetings alice bobId bob aliceId
    codes <- getConnectionVerifyCodes alice bobId
    liftIO $ isJust (codeTranscript $ verifyCodes codes) `shouldBe` v4

testPreparedJoinVersion :: (HasCallStack, HasTestEnv) => Bool -> Bool -> IO ()
testPreparedJoinVersion bOnPrepared v4 =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    liftIO $ setE2EVersionSwitches alice $ version4 True
    liftIO $ setE2EVersionSwitches bob $ version4 bOnPrepared
    (aliceId, bobId) <- makeInvitationConnection_ (setE2EVersionSwitches bob $ version4 $ not bOnPrepared) alice bob
    exchangeGreetings alice bobId bob aliceId
    codes <- getConnectionVerifyCodes alice bobId
    liftIO $ isJust (codeTranscript $ verifyCodes codes) `shouldBe` v4

makeInvitationConnection_ :: HasCallStack => IO () -> AgentClient -> AgentClient -> ExceptT AgentErrorType IO (ConnId, ConnId)
makeInvitationConnection_ afterPrepare alice bob = do
  (bobId, CCLink qInfo Nothing) <- A.createConnection alice NRMInteractive 1 True True SCMInvitation Nothing Nothing (IKLinkPQ PQSupportOn) False SMSubscribe
  (aliceId, _) <- A.prepareConnectionToJoin bob 1 True qInfo PQSupportOn
  liftIO afterPrepare
  _ <- A.joinConnection bob NRMInteractive 1 aliceId True qInfo "bob's connInfo" PQSupportOn SMSubscribe
  ("", _, A.CONF confId _ _ "bob's connInfo") <- get alice
  allowConnection alice bobId confId "alice's connInfo"
  get alice ##> ("", bobId, A.CON PQEncOn)
  get bob ##> ("", aliceId, A.INFO PQSupportOn "alice's connInfo")
  get bob ##> ("", aliceId, A.CON PQEncOn)
  pure (aliceId, bobId)

testPreparedBeforeRefusal :: (HasCallStack, HasTestEnv) => (IO () -> AgentClient -> AgentClient -> ExceptT AgentErrorType IO (ConnId, ConnId)) -> IO ()
testPreparedBeforeRefusal connect_ =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    (aliceId, bobId) <- connect_ (setE2EVersionSwitches bob refusal) alice bob
    exchangeGreetings alice bobId bob aliceId
    codes <- getConnectionVerifyCodes alice bobId
    liftIO $ codeTranscript (verifyCodes codes) `shouldBe` Nothing

testRefusalOffers :: (HasCallStack, HasTestEnv) => IO ()
testRefusalOffers =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    liftIO $ setE2EVersionSwitches alice refusal
    (_, CCLink (CRInvitationUri _ (CR.E2ERatchetParamsUri vr _ _ _)) Nothing) <- A.createConnection alice NRMInteractive 1 True True SCMInvitation Nothing Nothing (IKLinkPQ PQSupportOn) False SMSubscribe
    liftIO $ vr `shouldBe` mkVersionRange 4 4
    (_, shortLink, _) <- createKeySetAddress alice
    keySet_ <- keySetInLink bob shortLink
    liftIO $ (V.versionRange . snd <$> keySet_) `shouldBe` Just (mkVersionRange 4 4)

testRefusedVersion3Offer :: (HasCallStack, HasTestEnv) => IO ()
testRefusedVersion3Offer =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    liftIO $ setE2EVersionSwitches bob refusal
    (_, CCLink inv Nothing) <- A.createConnection alice NRMInteractive 1 True True SCMInvitation Nothing Nothing (IKLinkPQ PQSupportOn) False SMSubscribe
    Left (AGENT A_VERSION) <- liftIO . runExceptT $ A.prepareConnectionToJoin bob 1 True inv PQSupportOn
    (_, shortLink, _) <- createKeySetAddress alice
    (_, _, addr) <- getConnShortLink bob 1 shortLink
    Left (AGENT A_VERSION) <- liftIO . runExceptT $ A.prepareConnectionToJoin bob 1 True addr PQSupportOn
    (_, CCLink bobAddr Nothing) <- A.createConnection bob NRMInteractive 1 True True SCMContact Nothing Nothing IKPQOn False SMSubscribe
    (bobId, _) <- A.prepareConnectionToJoin alice 1 True bobAddr PQSupportOn
    _ <- A.joinConnection alice NRMInteractive 1 bobId True bobAddr "alice's connInfo" PQSupportOn SMSubscribe
    ("", _, A.REQ invId _ _ "alice's connInfo" _ _) <- get bob
    Left (AGENT A_VERSION) <- liftIO . runExceptT $ A.prepareConnectionToAccept bob 1 True invId PQSupportOn
    pure ()

testLoweredVersionRange :: (HasCallStack, HasTestEnv) => IO ()
testLoweredVersionRange =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    liftIO $ mapM_ @[] (`setE2EVersionSwitches` version4 True) [alice, bob]
    (bobId, CCLink qInfo Nothing) <- A.createConnection alice NRMInteractive 1 True True SCMInvitation Nothing Nothing (IKLinkPQ PQSupportOn) False SMSubscribe
    let qInfo' = case qInfo of
          CRInvitationUri crData (CR.E2ERatchetParamsUri _ k1 k2 kem_) -> CRInvitationUri crData $ CR.E2ERatchetParamsUri (mkVersionRange 3 3) k1 k2 kem_
    (aliceId, _) <- A.prepareConnectionToJoin bob 1 True qInfo' PQSupportOn
    _ <- A.joinConnection bob NRMInteractive 1 aliceId True qInfo' "bob's connInfo" PQSupportOn SMSubscribe
    get alice =##> \case ("", c, ERR (AGENT A_VERSION)) -> c == bobId; _ -> False

testLoweredContactInvitationRange :: (HasCallStack, HasTestEnv) => IO ()
testLoweredContactInvitationRange =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    liftIO $ setE2EVersionSwitches alice $ version4 True
    (_, CCLink qInfo Nothing) <- A.createConnection alice NRMInteractive 1 True True SCMContact Nothing Nothing IKPQOn False SMSubscribe
    (aliceId, _) <- A.prepareConnectionToJoin bob 1 True qInfo PQSupportOn
    _ <- A.joinConnection bob NRMInteractive 1 aliceId True qInfo "bob's connInfo" PQSupportOn SMSubscribe
    ("", _, A.REQ invId _ _ "bob's connInfo" _ _) <- get alice
    liftIO $ withTransaction (store $ agentEnv bob) $ \db -> do
      Right (_, Just (KOInvitation (CRInvitationUri crData (CR.E2ERatchetParamsUri _ k1 k2 kem_)))) <- getRatchetX3dhKeys db aliceId
      setKeptOffer db aliceId $ KOInvitation $ CRInvitationUri crData $ CR.E2ERatchetParamsUri (mkVersionRange 3 4) k1 k2 kem_
    (bobId, _) <- A.prepareConnectionToAccept alice 1 True invId PQSupportOn
    _ <- acceptContact alice 1 bobId True invId "alice's connInfo" PQSupportOn SMSubscribe
    get bob =##> \case ("", c, ERR (AGENT A_VERSION)) -> c == aliceId; _ -> False

testRetriedContactJoinVersion :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testRetriedContactJoinVersion ps = do
  a <- getAgentA
  b <- getSMPAgentClient' 2 agentCfg {persistErrorInterval = 0} (initAgentServers {smp = userServers [testSMPServer2]}) testDB2
  mapM_ @[] (`setE2EVersionSwitches` version4 True) [a, b]
  withServer2 ps $ do
    (qInfo, aliceId) <- withServer1 ps $ runRight $ do
      (_, CCLink qInfo Nothing) <- A.createConnection a NRMInteractive 1 True True SCMContact Nothing Nothing IKPQOn False SMSubscribe
      (aliceId, _) <- A.prepareConnectionToJoin b 1 True qInfo PQSupportOn
      pure (qInfo, aliceId)
    ("", "", DOWN _ _) <- nGet a
    Left _ <- runExceptT $ A.joinConnection b NRMInteractive 1 aliceId True qInfo "bob's connInfo" PQSupportOn SMSubscribe
    setE2EVersionSwitches b $ version4 False
    withServer1 ps $ runRight_ $ do
      ("", "", UP _ _) <- nGet a
      _ <- A.joinConnection b NRMInteractive 1 aliceId True qInfo "bob's connInfo" PQSupportOn SMSubscribe
      ("", _, A.REQ invId _ _ "bob's connInfo" _ _) <- get a
      (bobId, _) <- A.prepareConnectionToAccept a 1 True invId PQSupportOn
      _ <- acceptContact a 1 bobId True invId "alice's connInfo" PQSupportOn SMSubscribe
      ("", _, A.CONF confId _ _ "alice's connInfo") <- get b
      allowConnection b aliceId confId "bob's connInfo"
      get a ##> ("", bobId, A.INFO PQSupportOn "bob's connInfo")
      get a ##> ("", bobId, A.CON PQEncOn)
      get b ##> ("", aliceId, A.CON PQEncOn)
      codes <- getConnectionVerifyCodes a bobId
      liftIO $ isJust (codeTranscript $ verifyCodes codes) `shouldBe` True
  disposeAgentClient a
  disposeAgentClient b

testChangedOffer :: (HasCallStack, HasTestEnv) => IO ()
testChangedOffer =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    liftIO $ mapM_ @[] (`setE2EVersionSwitches` version4 True) [alice, bob]
    (bobId, CCLink qInfo Nothing) <- A.createConnection alice NRMInteractive 1 True True SCMInvitation Nothing Nothing (IKLinkPQ PQSupportOn) False SMSubscribe
    let qInfo' = case qInfo of
          CRInvitationUri crData e2eParams -> CRInvitationUri crData {crClientData = Just "changed"} e2eParams
    (aliceId, _) <- A.prepareConnectionToJoin bob 1 True qInfo' PQSupportOn
    _ <- A.joinConnection bob NRMInteractive 1 aliceId True qInfo' "bob's connInfo" PQSupportOn SMSubscribe
    get alice =##> \case ("", c, ERR (AGENT (A_CRYPTO RATCHET_HEADER))) -> c == bobId; _ -> False

testFullLinkKemKey :: (HasCallStack, HasTestEnv) => Bool -> Bool -> IO ()
testFullLinkKemKey v4On hasKem =
  withAgentClients2 $ \a _ -> runRight_ $ do
    liftIO $ setE2EVersionSwitches a $ version4 v4On
    (_, CCLink (CRInvitationUri _ (CR.E2ERatchetParamsUri _ _ _ kem_)) (Just _)) <-
      A.createConnection a NRMInteractive 1 True True SCMInvitation (Just $ UserInvLinkData $ UserLinkData "link data") Nothing CR.IKPQOn False SMSubscribe
    liftIO $ isJust kem_ `shouldBe` hasKem

testRenegotiationVersion :: (HasCallStack, HasTestEnv) => E2EVersionSwitches -> E2EVersionSwitches -> Bool -> IO ()
testRenegotiationVersion aSwitches bSwitches v4 =
  withAgentClients2 $ \a b -> runRight_ $ do
    (aId, bId) <- makeConnection a b
    liftIO $ setE2EVersionSwitches a aSwitches
    liftIO $ setE2EVersionSwitches b bSwitches
    renegotiate a bId b aId
    exchangeMessages a bId b aId
    codesA <- getConnectionVerifyCodes a bId
    codesB <- getConnectionVerifyCodes b aId
    liftIO $ do
      codesA `shouldBe` codesB
      isJust (codeTranscript $ verifyCodes codesA) `shouldBe` v4

testRenegotiatedVersion4TurnedOff :: (HasCallStack, HasTestEnv) => IO ()
testRenegotiatedVersion4TurnedOff =
  withAgentClients2 $ \a b -> runRight_ $ do
    (aId, bId) <- makeConnection a b
    liftIO $ mapM_ @[] (`setE2EVersionSwitches` version4 True) [a, b]
    renegotiate a bId b aId
    liftIO $ mapM_ @[] (`setE2EVersionSwitches` version4 False) [a, b]
    exchangeMessages a bId b aId
    codes <- getConnectionVerifyCodes a bId
    liftIO $ isJust (codeTranscript $ verifyCodes codes) `shouldBe` True

renegotiate :: HasCallStack => AgentClient -> ConnId -> AgentClient -> ConnId -> ExceptT AgentErrorType IO ()
renegotiate a bId b aId = do
  ConnectionStats {ratchetSyncState} <- synchronizeRatchet a bId PQSupportOn True
  liftIO $ ratchetSyncState `shouldBe` RSStarted
  get a =##> ratchetSyncP bId RSAgreed
  get b =##> ratchetSyncP aId RSAgreed
  get a =##> ratchetSyncP bId RSOk
  get b =##> ratchetSyncP aId RSOk

testRenegotiationKeptMax :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testRenegotiationKeptMax ps = withAgentClients2 $ \a b -> do
  (aId, bId) <- withSmpServerStoreMsgLogOn ps testPort $ \_ -> runRight $ makeConnection a b
  ("", "", DOWN _ _) <- nGet a
  ("", "", DOWN _ _) <- nGet b
  _ <- runRight $ synchronizeRatchet a bId PQSupportOn True
  mapM_ @[] (`setE2EVersionSwitches` version4 True) [a, b]
  withSmpServerStoreMsgLogOn ps testPort $ \_ -> do
    concurrently_
      (getInAnyOrder a [ratchetSyncP' bId RSAgreed, serverUpP])
      (getInAnyOrder b [ratchetSyncP' aId RSAgreed, serverUpP])
    runRight_ $ do
      get a =##> ratchetSyncP bId RSOk
      get b =##> ratchetSyncP aId RSOk
      exchangeMessages a bId b aId
      codes <- getConnectionVerifyCodes a bId
      liftIO $ codeTranscript (verifyCodes codes) `shouldBe` Nothing

testRenegotiationLoweredVersions :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testRenegotiationLoweredVersions ps = withAgentClients2 $ \a b -> do
  (aId, bId) <- withSmpServerStoreMsgLogOn ps testPort $ \_ -> runRight $ makeConnection a b
  ("", "", DOWN _ _) <- nGet a
  ("", "", DOWN _ _) <- nGet b
  _ <- runRight $ synchronizeRatchet a bId PQSupportOn True
  _ <- runRight $ synchronizeRatchet b aId PQSupportOn True
  raiseKeptMax a bId
  raiseKeptMax b aId
  mapM_ @[] (`setE2EVersionSwitches` version4 True) [a, b]
  withSmpServerStoreMsgLogOn ps testPort $ \_ -> do
    concurrently_
      (getInAnyOrder a [ratchetSyncP' bId RSAgreed, serverUpP])
      (getInAnyOrder b [ratchetSyncP' aId RSAgreed, serverUpP])
    (x, yId, y, xId) <-
      race (get a) (get b) >>= \case
        Left r -> (a, bId, b, aId) <$ (r `shouldSatisfy` refusedP bId)
        Right r -> (b, aId, a, bId) <$ (r `shouldSatisfy` refusedP aId)
    runRight_ $ do
      ConnectionStats {ratchetSyncState = rssX} <- getConnectionServers x yId
      ConnectionStats {ratchetSyncState = rssY} <- getConnectionServers y xId
      liftIO $ (rssX, rssY) `shouldBe` (RSRequired, RSAgreed)
      Left A.CMD {cmdErr = PROHIBITED} <- liftIO . runExceptT $ sendMessage x yId SMP.noMsgFlags "hello"
      _ <- synchronizeRatchet x yId PQSupportOn False
      get x =##> ratchetSyncP yId RSAgreed
      get y =##> ratchetSyncP xId RSAgreed
      get x =##> ratchetSyncP yId RSOk
      get y =##> ratchetSyncP xId RSOk
      exchangeMessages x yId y xId
      codes <- getConnectionVerifyCodes x yId
      liftIO $ isJust (codeTranscript $ verifyCodes codes) `shouldBe` True
  where
    raiseKeptMax :: AgentClient -> ConnId -> IO ()
    raiseKeptMax c connId = withTransaction (store $ agentEnv c) $ \db -> do
      Right (_, Just (KOKeyMessage (RatchetKeyMessage e2eParams _))) <- getRatchetX3dhKeys db connId
      setKeptOffer db connId $ KOKeyMessage $ RatchetKeyMessage e2eParams $ CR.VersionE2E 4
    refusedP :: ConnId -> AEntityTransmission 'AEConn -> Bool
    refusedP cId = \case
      (_, cId', RSYNC RSRequired (Just RATCHET_SYNC) _) -> cId' == cId
      _ -> False

testConnectionVerifyCodes :: (HasCallStack, HasTestEnv) => IO ()
testConnectionVerifyCodes =
  withAgentClients2 $ \a b -> runRight_ $ do
    (aId, bId) <- makeConnection a b
    codes1 <- getConnectionVerifyCodes a bId
    codes2 <- getConnectionVerifyCodes b aId
    liftIO $ do
      codes1 `shouldBe` codes2
      codePQ (verifyCodes codes1) `shouldNotBe` Nothing
    liftIO $ withTransaction (store $ agentEnv a) $ \db ->
      DB.execute_ db "UPDATE ratchets SET rc_verify_code_ad = NULL, rc_verify_code_pq = NULL"
    codes1' <- getConnectionVerifyCodes a bId
    liftIO $ codes1' `shouldBe` codes1
    liftIO $ withTransaction (store $ agentEnv a) $ \db ->
      DB.execute_ db "UPDATE ratchets SET ratchet_state = NULL"
    codes1'' <- getConnectionVerifyCodes a bId
    liftIO $ codes1'' `shouldBe` codes1

testDeliveryReceipts :: (HasCallStack, HasTestEnv) => IO ()
testDeliveryReceipts =
  withAgentClients2 $ \a b -> runRight_ $ do
    (aId, bId) <- makeConnection a b
    -- a sends, b receives and sends delivery receipt
    2 <- sendMessage a bId SMP.noMsgFlags "hello"
    get a ##> ("", bId, SENT 2)
    get b =##> \case ("", c, Msg "hello") -> c == aId; _ -> False
    ackMessage b aId 2 $ Just ""
    get a =##> \case ("", c, Rcvd 2) -> c == bId; _ -> False
    ackMessage a bId 3 Nothing
    -- b sends, a receives and sends delivery receipt
    4 <- sendMessage b aId SMP.noMsgFlags "hello too"
    get b ##> ("", aId, SENT 4)
    get a =##> \case ("", c, Msg "hello too") -> c == bId; _ -> False
    ackMessage a bId 4 $ Just ""
    get b =##> \case ("", c, Rcvd 4) -> c == aId; _ -> False
    ackMessage b aId 5 (Just "") `catchError` \case (A.CMD PROHIBITED _) -> pure (); e -> liftIO $ expectationFailure ("unexpected error " <> show e)
    ackMessage b aId 5 Nothing

testDuplicateReceipt :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> Bool -> Bool -> IO ()
testDuplicateReceipt ps statusLost sentAfter = do
  alice <- getSMPAgentClient' 1 agentCfg initAgentServers testDB
  bob <- getSMPAgentClient' 2 agentCfg initAgentServers testDB2
  withSmpServerStoreMsgLogOn ps testPort $ \_ -> do
    (aliceId, bobId) <- runRight $ makeConnection alice bob
    runRight_ $ do
      2 <- sendMessage alice bobId SMP.noMsgFlags "hello"
      get alice ##> ("", bobId, SENT 2)
      liftIO $ waitDeleted (sndDeliveries alice) (bobId, 2)
      get bob =##> \case ("", c, Msg "hello") -> c == aliceId; _ -> False
      ackMessage bob aliceId 2 $ Just ""
      get alice =##> \case ("", c, RCVD MsgMeta {integrity = MsgOk, redelivered = False} [MsgReceipt {agentMsgId = 2, msgRcptStatus = MROk}]) -> c == bobId; _ -> False
      when sentAfter $ do
        4 <- sendMessage alice bobId SMP.noMsgFlags "hello 2"
        get alice ##> ("", bobId, SENT 4)
        liftIO $ waitDeleted (sndDeliveries alice) (bobId, 4)
    when statusLost $
      withTransaction (store $ agentEnv alice) (`DB.execute_` "UPDATE snd_messages SET rcpt_internal_id = NULL, rcpt_status = NULL")
    disposeAgentClient alice
    threadDelay 250000
    alice1 <- getSMPAgentClient' 3 agentCfg initAgentServers testDB
    runRight_ $ do
      subscribeWithUP alice1 [bobId] [\case ("", c, AEvt SAEConn (RCVD MsgMeta {integrity = MsgOk, redelivered = True} [MsgReceipt {agentMsgId = 2, msgRcptStatus = MROk}])) -> c == bobId; _ -> False]
      ackMessage alice1 bobId 3 Nothing
    disposeAgentClient alice1
  disposeAgentClient bob

testReceiptDeletesSentMessage :: (HasCallStack, HasTestEnv) => IO ()
testReceiptDeletesSentMessage =
  withAgentClients2 $ \a b -> runRight_ $ do
    (aId, bId) <- makeConnection a b
    2 <- sendMessage a bId SMP.noMsgFlags "hello"
    get a ##> ("", bId, SENT 2)
    liftIO $ waitDeleted (sndDeliveries a) (bId, 2)
    get b =##> \case ("", c, Msg "hello") -> c == aId; _ -> False
    ackMessage b aId 2 $ Just ""
    get a =##> \case ("", c, Rcvd 2) -> c == bId; _ -> False
    ackMessage a bId 3 Nothing
    liftIO $ sndMessages a >>= (`shouldNotContain` [(bId, 2)])

testReceiptForDeletedSentMessage :: (HasCallStack, HasTestEnv) => IO ()
testReceiptForDeletedSentMessage =
  withAgentClients2 $ \a b -> runRight_ $ do
    (aId, bId) <- makeConnection a b
    2 <- sendMessage a bId SMP.noMsgFlags "hello"
    get a ##> ("", bId, SENT 2)
    liftIO $ waitDeleted (sndDeliveries a) (bId, 2)
    get b =##> \case ("", c, Msg "hello") -> c == aId; _ -> False
    liftIO $ withTransaction (store $ agentEnv a) $ \db -> deleteSndMsgsExpired db 0 100
    ackMessage b aId 2 $ Just ""
    mId <- sendMessage b aId SMP.noMsgFlags "hi"
    get b ##> ("", aId, SENT mId)
    get a =##> \case ("", c, Msg' 4 PQEncOn "hi") -> c == bId; _ -> False
    liftIO $ rcvMessages a >>= (`shouldNotContain` [(bId, 3)])

testDeliveryReceiptsConcurrent :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testDeliveryReceiptsConcurrent (t, msType) =
  withSmpServerConfigOn t cfg' testPort $ \_ -> do
    withAgentClients2 $ \a b -> do
      (aId, bId) <- runRight $ makeConnection a b
      t1 <- liftIO getCurrentTime
      concurrently_ (runClient "a" a bId) (runClient "b" b aId)
      t2 <- liftIO getCurrentTime
      diffUTCTime t2 t1 `shouldSatisfy` (< 60)
      liftIO $ noMessages a "nothing else should be delivered to alice"
      liftIO $ noMessages b "nothing else should be delivered to bob"
  where
    cfg' = updateCfg (cfgMS msType) $ \cfg_ -> cfg_ {msgQueueQuota = 256}
    runClient :: String -> AgentClient -> ConnId -> IO ()
    runClient _cName client connId = do
      concurrently_ send receive
      where
        numMsgs = 100
        send = runRight_ $
          replicateM_ numMsgs $ do
            void $ sendMessage client connId SMP.noMsgFlags "hello"
        receive =
          runRight_ $
            -- for each sent message: 1 SENT, 1 RCVD, 1 OK for acknowledging RCVD
            -- for each received message: 1 MSG, 1 OK for acknowledging MSG
            receiveLoop (numMsgs * 5)
        receiveLoop :: Int -> ExceptT AgentErrorType IO ()
        receiveLoop 0 = pure ()
        receiveLoop n = do
          r <- getWithTimeout
          case r of
            (_, _, SENT _) -> do
              -- liftIO $ print $ cName <> ": SENT"
              pure ()
            (_, _, MSG MsgMeta {recipient = (msgId, _), integrity = MsgOk} _ _) -> do
              -- liftIO $ print $ cName <> ": MSG " <> show msgId
              ackMessageAsync client (fromString . show $ n) connId msgId (Just "")
            (_, _, RCVD MsgMeta {recipient = (msgId, _), integrity = MsgOk} _) -> do
              -- liftIO $ print $ cName <> ": RCVD " <> show msgId
              ackMessageAsync client (fromString . show $ n) connId msgId Nothing
            (_, _, OK) -> do
              -- liftIO $ print $ cName <> ": OK"
              pure ()
            r' -> error $ "unexpected event: " <> show r'
          receiveLoop (n - 1)
        getWithTimeout :: ExceptT AgentErrorType IO (AEntityTransmission 'AEConn)
        getWithTimeout = do
          3000000 `timeout` get client >>= \case
            Just r -> pure r
            _ -> error "timeout"

appVersionsCfg :: HasTestEnv => (Word16, Word16) -> (Word16, Word16) -> (Word16, Word16) -> AgentConfig
appVersionsCfg (a1, a2) (c1, c2) (e1, e2) =
  agentCfg
    { sndAuthAlg = C.AuthAlg C.SEd25519,
      smpAgentVRange = mkVersionRange a1 a2,
      smpClientVRange = mkVersionRange c1 c2,
      e2eEncryptVRange = mkVersionRange e1 e2
    }

appVersionTests :: (ASrvTransport, AStoreType) -> Word16 -> (HasTestEnv => AgentConfig) -> Spec
appVersionTests ps agreedVersion appCfg' = do
  it "connects via invitation link of the app" $
    testAppConnection ps agreedVersion appCfg' connectViaInvitation noAction
  it "connects via invitation link of the current agent" $
    testAppConnection ps agreedVersion appCfg' (\app current -> swap <$> connectViaInvitation current app) noAction
  it "connects via contact address of the app" $
    testAppConnection ps agreedVersion appCfg' (connectViaAddress (usesAddressRatchetKeys appCfg') id) noAction
  it "connects via contact address of the current agent" $
    testAppConnection ps agreedVersion appCfg' (\app current -> swap <$> connectViaAddress False id current app) noAction
  it "connects via contact address with ratchet keys of the current agent" $
    testAppConnection ps agreedVersion appCfg' (\app current -> swap <$> connectViaAddress True (addressAsReadBy appCfg') current app) noAction
  it "switches the receiving queue of the app" $
    testAppConnection ps agreedVersion appCfg' connectViaInvitation (switchQueue agreedVersion)
  it "switches the receiving queue of the current agent" $
    testAppConnection ps agreedVersion appCfg' connectViaInvitation $ \app currentId current appId ->
      switchQueue agreedVersion current appId app currentId
  it "switches queues of a connection made before both apps are upgraded" $
    testSwitchAfterUpgrade ps appCfg' agentCfg 8
  it "switches queues of a connection made before one app is upgraded" $
    testSwitchAfterUpgrade ps appCfg' appCfg' agreedVersion
  it "connects when the app is upgraded during the join" $
    testJoinCompletedAfterUpgrade ps appCfg'

testAppConnection ::
  (HasCallStack, HasTestEnv) =>
  (ASrvTransport, AStoreType) ->
  Word16 ->
  AgentConfig ->
  (AgentClient -> AgentClient -> ExceptT AgentErrorType IO (ConnId, ConnId)) ->
  (AgentClient -> ConnId -> AgentClient -> ConnId -> ExceptT AgentErrorType IO ()) ->
  IO ()
testAppConnection ps agreedVersion appCfg' connect continue =
  withSmpServer ps $ withAgentClientsCfg2 appCfg' agentCfg $ \app current -> runRight_ $ do
    (appId, currentId) <- connect app current
    checkVersion app currentId agreedVersion
    checkVersion current appId agreedVersion
    exchangeMessages app currentId current appId
    continue app currentId current appId

noAction :: AgentClient -> ConnId -> AgentClient -> ConnId -> ExceptT AgentErrorType IO ()
noAction _ _ _ _ = pure ()

testSwitchAfterUpgrade :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> AgentConfig -> AgentConfig -> Word16 -> IO ()
testSwitchAfterUpgrade ps appCfg' aCfgAfter agreedVersion =
  withSmpServer ps $ do
    (aId, bId) <- withAgentClientsCfg2 appCfg' appCfg' $ \a b -> runRight $ do
      ids@(aId, bId) <- connectViaInvitation a b
      exchangeMessages a bId b aId
      pure ids
    withAgentClientsCfg2 aCfgAfter agentCfg $ \a b -> runRight_ $ do
      subscribeConnection a bId
      subscribeConnection b aId
      exchangeMessages a bId b aId
      checkVersion a bId agreedVersion
      checkVersion b aId agreedVersion
      switchQueue agreedVersion a bId b aId
      switchQueue agreedVersion b aId a bId

testJoinCompletedAfterUpgrade :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> AgentConfig -> IO ()
testJoinCompletedAfterUpgrade ps appCfg' =
  withAgent 1 agentCfg initAgentServers testDB $ \alice -> do
    (bobId, aliceId, cReq) <- withAgent 2 appCfg' initAgentServers testDB2 $ \bob -> do
      (bobId, cReq) <- withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ createConnection alice 1 True SCMInvitation Nothing SMSubscribe
      ("", "", DOWN _ _) <- nGet alice
      (aliceId, _) <- runRight $ A.prepareConnectionToJoin bob 1 True cReq PQSupportOn
      Left (BROKER _ (NETWORK _)) <- runExceptT $ A.joinConnection bob NRMInteractive 1 aliceId True cReq "bob's connInfo" PQSupportOn SMSubscribe
      pure (bobId, aliceId, cReq)
    withAgent 2 agentCfg initAgentServers testDB2 $ \bob ->
      withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
        ("", "", UP _ _) <- nGet alice
        void $ A.joinConnection bob NRMInteractive 1 aliceId True cReq "bob's connInfo" PQSupportOn SMSubscribe
        confId <- getConfirmation alice bobId "bob's connInfo"
        allowConnection alice bobId confId "alice's connInfo"
        get alice ##> ("", bobId, CON)
        get bob ##> ("", aliceId, INFO "alice's connInfo")
        get bob ##> ("", aliceId, CON)
        exchangeMessages alice bobId bob aliceId

connectViaInvitation :: HasCallStack => AgentClient -> AgentClient -> ExceptT AgentErrorType IO (ConnId, ConnId)
connectViaInvitation alice bob = do
  (bobId, cReq) <- createConnection alice 1 True SCMInvitation Nothing SMSubscribe
  (aliceId, _) <- joinConnection bob 1 True cReq "bob's connInfo" SMSubscribe
  confId <- getConfirmation alice bobId "bob's connInfo"
  allowConnection alice bobId confId "alice's connInfo"
  get alice ##> ("", bobId, CON)
  get bob ##> ("", aliceId, INFO "alice's connInfo")
  get bob ##> ("", aliceId, CON)
  pure (aliceId, bobId)

connectViaAddress ::
  HasCallStack =>
  UseRatchetKeys ->
  (ConnectionRequestUri 'CMContact -> ConnectionRequestUri 'CMContact) ->
  AgentClient ->
  AgentClient ->
  ExceptT AgentErrorType IO (ConnId, ConnId)
connectViaAddress useDR readAddress alice bob = do
  (_, CCLink cReq Nothing) <- A.createConnection alice NRMInteractive 1 True True SCMContact Nothing Nothing IKPQOn useDR SMSubscribe
  (aliceId, _) <- joinConnection bob 1 True (readAddress cReq) "bob's connInfo" SMSubscribe
  invId <-
    get alice >>= \case
      ("", _, REQ invId _ "bob's connInfo") -> pure invId
      r -> error $ "unexpected event: " <> show r
  (bobId, _) <- A.prepareConnectionToAccept alice 1 True invId PQSupportOn
  void $ acceptContact alice 1 bobId True invId "alice's connInfo" PQSupportOn SMSubscribe
  confId <- getConfirmation bob aliceId "alice's connInfo"
  allowConnection bob aliceId confId "bob's connInfo"
  get alice ##> ("", bobId, INFO "bob's connInfo")
  get alice ##> ("", bobId, CON)
  get bob ##> ("", aliceId, CON)
  pure (aliceId, bobId)

usesAddressRatchetKeys :: AgentConfig -> Bool
usesAddressRatchetKeys AgentConfig {smpAgentVRange} = maxVersion smpAgentVRange >= rpcAddressSMPAgentVersion

addressAsReadBy :: AgentConfig -> ConnectionRequestUri 'CMContact -> ConnectionRequestUri 'CMContact
addressAsReadBy cfg cReq@(CRContactUri crData _)
  | usesAddressRatchetKeys cfg = cReq
  | otherwise = CRContactUri crData Nothing

getConfirmation :: HasCallStack => AgentClient -> ConnId -> ConnInfo -> ExceptT AgentErrorType IO ConfirmationId
getConfirmation c connId connInfo =
  get c >>= \case
    ("", connId', CONF confId _ connInfo') | connId' == connId && connInfo' == connInfo -> pure confId
    r -> error $ "unexpected event: " <> show r

switchQueue :: HasCallStack => Word16 -> AgentClient -> ConnId -> AgentClient -> ConnId -> ExceptT AgentErrorType IO ()
switchQueue agreedVersion a bId b aId = do
  void $ switchConnectionAsync a "" bId
  if VersionSMPA agreedVersion >= rpcAddressSMPAgentVersion
    then fastSwitchComplete a bId b aId
    else switchComplete a bId b aId
  exchangeMessages a bId b aId

exchangeMessages :: HasCallStack => AgentClient -> ConnId -> AgentClient -> ConnId -> ExceptT AgentErrorType IO ()
exchangeMessages alice bobId bob aliceId = do
  deliverMessage alice bobId bob aliceId "hello"
  deliverMessage bob aliceId alice bobId "hello too"

deliverMessage :: HasCallStack => AgentClient -> ConnId -> AgentClient -> ConnId -> MsgBody -> ExceptT AgentErrorType IO ()
deliverMessage a bId b aId msg = do
  msgId <- sendMessage a bId SMP.noMsgFlags msg
  get a ##> ("", bId, SENT msgId)
  get b >>= \case
    ("", aId', Msg' rcvMsgId _ msg') | aId' == aId && msg' == msg -> ackMessage b aId rcvMsgId Nothing
    r -> error $ "unexpected event: " <> show r

testTwoUsers :: (HasCallStack, HasTestEnv) => IO ()
testTwoUsers = withAgentClients2 $ \a b -> do
  let nc = netCfg initAgentServers
  sessionMode nc `shouldBe` TSMSession
  runRight_ $ do
    (aId1, bId1) <- makeConnectionForUsers a 1 b 1
    exchangeGreetings a bId1 b aId1
    (aId1', bId1') <- makeConnectionForUsers a 1 b 1
    exchangeGreetings a bId1' b aId1'
    a `hasClients` 1
    b `hasClients` 1
    setNetworkConfig a nc {sessionMode = TSMEntity}
    liftIO $ threadDelay 250000
    ("", "", DOWN _ _) <- nGet a
    ("", "", UP _ _) <- nGet a
    ("", "", UP _ _) <- nGet a
    a `hasClients` 2

    exchangeGreetingsMsgId 4 a bId1 b aId1
    exchangeGreetingsMsgId 4 a bId1' b aId1'
    liftIO $ threadDelay 250000
    setNetworkConfig a nc {sessionMode = TSMUser}
    liftIO $ threadDelay 250000
    reconnected a [[bId1], [bId1']] [bId1, bId1']
    a `hasClients` 1

    aUserId2 <- createUser a False [noAuthSrvCfg testSMPServer] [noAuthSrvCfg testXFTPServer]
    (aId2, bId2) <- makeConnectionForUsers a aUserId2 b 1
    exchangeGreetings a bId2 b aId2
    (aId2', bId2') <- makeConnectionForUsers a aUserId2 b 1
    exchangeGreetings a bId2' b aId2'
    a `hasClients` 2
    b `hasClients` 1
    setNetworkConfig a nc {sessionMode = TSMEntity}
    liftIO $ threadDelay 250000
    reconnected a [[bId1, bId1'], [bId2, bId2']] [bId1, bId1', bId2, bId2']
    a `hasClients` 4
    exchangeGreetingsMsgId 6 a bId1 b aId1
    exchangeGreetingsMsgId 6 a bId1' b aId1'
    exchangeGreetingsMsgId 4 a bId2 b aId2
    exchangeGreetingsMsgId 4 a bId2' b aId2'
    liftIO $ threadDelay 250000
    setNetworkConfig a nc {sessionMode = TSMUser}
    liftIO $ threadDelay 250000
    reconnected a [[bId1], [bId1'], [bId2], [bId2']] [bId1, bId1', bId2, bId2']
    a `hasClients` 2
    exchangeGreetingsMsgId 8 a bId1 b aId1
    exchangeGreetingsMsgId 8 a bId1' b aId1'
    exchangeGreetingsMsgId 6 a bId2 b aId2
    exchangeGreetingsMsgId 6 a bId2' b aId2'
  where
    hasClients :: HasCallStack => AgentClient -> Int -> ExceptT AgentErrorType IO ()
    hasClients c n = liftIO $ M.size <$> readTVarIO (smpClients c) `shouldReturn` n
    reconnected :: HasCallStack => AgentClient -> [[ConnId]] -> [ConnId] -> ExceptT AgentErrorType IO ()
    reconnected c downs ups = liftIO $ getInAnyOrder c $ map down downs <> map up ups
      where
        down :: [ConnId] -> ATransmission -> Bool
        down cs = \case ("", "", AEvt SAENone (DOWN _ cs')) -> S.fromList cs' == S.fromList cs; _ -> False
        up :: ConnId -> ATransmission -> Bool
        up cId = \case ("", "", AEvt SAENone (UP _ [cId'])) -> cId' == cId; _ -> False

#if defined(dbPostgres)
workItemReadTests :: Spec
workItemReadTests = do
  it "should read a command deleted after its ID query" $
    readWhileDeleting createCmd (lockTable "connections") "JOIN connections cs USING (conn_id)" "DELETE FROM commands" readCommand
      `shouldReturn` True
  it "should read a ntf subscription whose connection is deleted after its ID query" $
    readWhileDeleting (createNtfSub $ NSANtf NSACreate) (lockTable "servers") "JOIN servers s ON s.host = ns.smp_host" "DELETE FROM connections" (readNtfActions testNtfServer)
      `shouldReturn` True
  it "should read a ntf SMP action whose connection is deleted after its ID query" $
    readWhileDeleting (createNtfSub $ NSASMP NSASmpKey) (lockTable "ntf_servers") "JOIN ntf_servers s USING (ntf_host, ntf_port)" "DELETE FROM connections" (readSMPActions testSMPServer)
      `shouldReturn` True
  it "should retry the read when a file is deleted while its lock is awaited" $
    readWhileDeleting createSndFile' (lockRows "snd_files") "redirect_size, redirect_digest, storage_time" "DELETE FROM snd_files" readSndFile
      `shouldReturn` False
  it "should retry the read when a ntf subscription is deleted while its update waits" $
    readWhileDeleting (createNtfSub $ NSANtf NSACreate) (lockRows "ntf_subscriptions") "SET updated_by_supervisor = 0" "DELETE FROM ntf_subscriptions" (readNtfActions testNtfServer)
      `shouldReturn` False
  it "should retry the read aborted by deadlock with ntf subscription deletion" $
    readWhileDeleting (createNtfSub $ NSANtf NSACreate) (lockTable "servers") "JOIN servers s ON s.host = ns.smp_host" "DELETE FROM ntf_subscriptions" (readNtfActions testNtfServer)
      `shouldReturn` False
  it "should mark a command failed when its read fails" $
    withAgent 1 agentCfg initAgentServers testDB $ \a -> do
      let st = store $ agentEnv a
      withTransaction st $ \db -> createCmd db >> DB.execute_ db "UPDATE commands SET command = 'bad'::bytea"
      doWork <- newTMVarIO ()
      runReaderT (runExceptT $ readCommand a doWork $ \_ -> pure ()) (agentEnv a) `shouldReturn` Right ()
      events <- atomically $ flushTBQueue $ subQ a
      length (filter workerError events) `shouldBe` 1
      withTransaction st (`DB.query_` "SELECT failed FROM commands") `shouldReturn` [Only (1 :: Int)]
  it "should retry the read 3 times on the same connection after serialization failures" $ do
    (r, pids) <- readWithErrors 3 "40001"
    r `shouldBe` Right ()
    attemptsOn pids `shouldBe` (4, 1)
  it "should retry the read after deadlocks" $ do
    (r, pids) <- readWithErrors 2 "40P01"
    r `shouldBe` Right ()
    attemptsOn pids `shouldBe` (3, 1)
  it "should report INTERNAL when serialization failures continue after 3 retries" $ do
    (Left (A.INTERNAL e), pids) <- readWithErrors 4 "40001"
    e `shouldContain` "sqlState = \\\"40001\\\""
    attemptsOn pids `shouldBe` (4, 1)
  it "should not retry the read after other database errors" $ do
    (Left (A.INTERNAL e), pids) <- readWithErrors 1 "23505"
    e `shouldContain` "sqlState = \\\"23505\\\""
    attemptsOn pids `shouldBe` (1, 1)
  where
    attemptsOn :: [Int] -> (Int, Int)
    attemptsOn pids = (length pids, S.size $ S.fromList pids)
    createCmd :: DB.Connection -> IO ()
    createCmd db = do
      createConn db
      createCommand db "1" "conn1" Nothing (AClientCommand $ NEW True (ACM SCMInvitation) IKPQOn SMSubscribe False) `shouldReturn` Right ()
    readCommand a doWork = withWork a doWork $ \db -> getPendingServerCommand db "conn1" Nothing
    createNtfSub :: HasTestEnv => NtfSubAction -> DB.Connection -> IO ()
    createNtfSub action db = do
      let ProtocolServer {host = ntfHost, port = ntfPort, keyHash = ntfKeyHash} = testNtfServer
      createConn db
      void $ createServer db testSMPServer
      DB.execute db "INSERT INTO ntf_servers (ntf_host, ntf_port, ntf_key_hash) VALUES (?,?,?)" (ntfHost, ntfPort, ntfKeyHash)
      createNtfSubscription db (newNtfSubscription 1 "conn1" testSMPServer Nothing testNtfServer NASNew) action `shouldReturn` Right ()
    readNtfActions srv a doWork = withWorkItems a doWork $ withStoreIsolation' a RepeatableRead $ \db -> getNextNtfSubNTFActions db srv 10
    readSMPActions srv a doWork = withWorkItems a doWork $ withStoreIsolation' a RepeatableRead $ \db -> getNextNtfSubSMPActions db srv 10
    createSndFile' :: DB.Connection -> IO ()
    createSndFile' db = do
      g <- C.newRandom
      key <- atomically $ C.randomSbKey g
      nonce <- atomically $ C.randomCbNonce g
      Right sfId <- createSndFile db g 1 (CryptoFile "testfile" Nothing) 1 "test.xftp" key nonce Nothing Nothing
      startPreparedSndFile db sfId `shouldReturn` Right ()
    readSndFile a doWork = withWork a doWork (`getNextSndFileToPrepare` 86400)
    createConn :: DB.Connection -> IO ()
    createConn db = DB.execute db "INSERT INTO connections (user_id, conn_id, conn_mode) VALUES (?,?,?)" (1 :: Int64, "conn1" :: ConnId, SCMInvitation)
    lockTable :: Query -> DB.Connection -> IO ()
    lockTable table db = DB.execute_ db $ "LOCK TABLE " <> table <> " IN ACCESS EXCLUSIVE MODE"
    lockRows :: Query -> DB.Connection -> IO ()
    lockRows table db = void (DB.query_ db ("SELECT 1 FROM " <> table <> " FOR UPDATE") :: IO [Only Int])

readWhileDeleting :: HasTestEnv => (DB.Connection -> IO ()) -> (DB.Connection -> IO ()) -> String -> Query -> (AgentClient -> TMVar () -> (a -> AM ()) -> AM ()) -> IO Bool
readWhileDeleting createItem lockItem waitingQuery deleteItem readItem = withAgent 1 agentCfg initAgentServers testDB $ \a -> do
  let st = store $ agentEnv a
  withTransaction st createItem
  doWork <- newTMVarIO ()
  itemRead <- newTVarIO False
  reading <- withTransaction st $ \db -> do
    lockItem db
    [Only holder] <- DB.query_ db "SELECT pg_backend_pid()"
    r <- async $ runReaderT (runExceptT $ readItem a doWork $ \_ -> atomically $ writeTVar itemRead True) (agentEnv a)
    waitForLock st holder waitingQuery
    DB.execute_ db deleteItem
    pure r
  wait reading `shouldReturn` Right ()
  events <- atomically $ flushTBQueue $ subQ a
  filter workerError events `shouldBe` []
  readTVarIO itemRead

workerError :: ATransmission -> Bool
workerError (_, _, AEvt _ e) = case e of
  ERR _ -> True
  ERRS _ -> True
  _ -> False

readWithErrors :: HasTestEnv => Int -> Query -> IO (Either AgentErrorType (), [Int])
readWithErrors failures errCode = withAgent 1 agentCfg initAgentServers testDB $ \a -> do
  pids <- newIORef []
  r <- runReaderT (runExceptT $ withStoreIsolation' a RepeatableRead $ readItem pids) (agentEnv a)
  (r,) <$> readIORef pids
  where
    readItem pids db = do
      [Only pid] <- DB.query_ db "SELECT pg_backend_pid()"
      n <- atomicModifyIORef' pids $ \ps -> (pid : ps, length ps)
      when (n < failures) $ DB.execute_ db $ "DO $$ BEGIN RAISE EXCEPTION 'test' USING ERRCODE = '" <> errCode <> "'; END $$"

waitForLock :: DBStore -> Int -> String -> IO ()
waitForLock st holder waitingQuery = timeout 5000000 waitLoop `shouldReturn` Just ()
  where
    waitLoop = do
      [Only waiting] <-
        withTransaction st $ \db ->
          DB.query db "SELECT EXISTS (SELECT 1 FROM pg_stat_activity WHERE ? = ANY (pg_blocking_pids(pid)) AND position(? IN query) > 0)" (holder, waitingQuery)
      unless waiting $ threadDelay 10000 >> waitLoop

connectionDeletionTests :: Spec
connectionDeletionTests =
  it "should delete a connection while the delivery of its sent message is deleted" $
    withAgent 1 agentCfg initAgentServers testDB $ \a -> do
      let st = store $ agentEnv a
          connId = "conn1"
      g <- C.newRandom
      sndPrivateKey <- atomically $ C.generatePrivateAuthKey C.SEd25519 g
      (dhPubKey, dhPrivKey) <- atomically $ C.generateKeyPair g
      let sq =
            SndQueue
              { userId = 1,
                connId,
                server = testSMPServer,
                sndId = SMP.EntityId "1",
                queueMode = Nothing,
                sndPrivateKey,
                e2ePubKey = Nothing,
                e2eDhSecret = C.dh' dhPubKey dhPrivKey,
                status = Active,
                dbQueueId = DBEntityId 1,
                primary = True,
                dbReplaceQueueId = Nothing,
                sndSwchStatus = Nothing,
                smpClientVersion = Version 1
              }
      withTransaction st $ \db -> do
        DB.execute db "INSERT INTO connections (user_id, conn_id, conn_mode) VALUES (1,?,?)" (connId, SCMInvitation)
        DB.execute db "INSERT INTO messages (conn_id, internal_id, internal_ts, internal_snd_id, msg_type) VALUES (?,1,now(),1,'')" (Only connId)
        DB.execute db "INSERT INTO snd_messages (conn_id, internal_snd_id, internal_id, internal_hash) VALUES (?,1,1,'')" (Only connId)
        DB.execute db "INSERT INTO snd_message_deliveries (conn_id, snd_queue_id, internal_id) VALUES (?,1,1)" (Only connId)
      (delivery, deletion) <- withTransaction st $ \db -> do
        _ :: [Only Int] <- DB.query_ db "SELECT 1 FROM snd_messages FOR UPDATE"
        [Only holder] <- DB.query_ db "SELECT pg_backend_pid()"
        deliveryPid <- newEmptyMVar
        delivery <- async $ withTransaction st $ \db' -> do
          [Only pid] <- DB.query_ db' "SELECT pg_backend_pid()"
          putMVar deliveryPid pid
          deleteSndMsgDelivery db' connId sq (InternalId 1) False
        waitForLock st holder "FROM snd_messages"
        deletion <- async $ withTransaction st $ \db' -> deleteConn db' Nothing connId
        readMVar deliveryPid >>= \pid -> waitForLock st pid "DELETE FROM connections"
        pure (delivery, deletion)
      wait delivery `shouldReturn` ()
      wait deletion `shouldReturn` Just connId
#endif

testClientServiceConnection :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testClientServiceConnection ps = do
  ((sId, uId), qIdHash) <- withSmpServerStoreLogOn ps testPort $ \_ -> do
    conns@(sId, uId) <- withAgentClientsServers2 (agentCfg, initAgentServersClientService) (agentCfg, initAgentServers) $ \service user -> runRight $ do
      conns@(sId, uId) <- makeConnection service user
      exchangeGreetings service uId user sId
      pure conns
    withAgentClientsServers2 (agentCfg, initAgentServersClientService) (agentCfg, initAgentServers) $ \service user -> runRight $ do
      liftIO $ threadDelay 250000
      subscribeAllConnections service False Nothing
      qIdHash <- liftIO $ getInAnyOrderWith service [\case ("", "", AEvt SAENone (SERVICE_ALL _)) -> True; _ -> False] $ \case
        ("", "", AEvt SAENone (SERVICE_UP _ (SMP.ServiceSubResult Nothing (SMP.ServiceSub _ 1 qIdHash)))) -> Just qIdHash
        _ -> Nothing
      subscribeConnection user sId
      exchangeGreetingsMsgId 4 service uId user sId
      pure (conns, qIdHash)
  (uId', sId') <- withAgentClientsServers2 (agentCfg, initAgentServersClientService) (agentCfg, initAgentServers) $ \service user -> do
    withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
      liftIO $ threadDelay 250000
      subscribeAllConnections service False Nothing
      liftIO $ getInAnyOrder service
        [ \case ("", "", AEvt SAENone (SERVICE_UP _ (SMP.ServiceSubResult Nothing (SMP.ServiceSub _ 1 qIdHash')))) -> qIdHash' == qIdHash; _ -> False,
          \case ("", "", AEvt SAENone (SERVICE_ALL _)) -> True; _ -> False
        ]
      subscribeConnection user sId
      exchangeGreetingsMsgId 6 service uId user sId
    ("", "", DOWN _ [_]) <- nGet user
    ("", "", SERVICE_DOWN _ (SMP.ServiceSub _ 1 qIdHash')) <- nGet service
    qIdHash' `shouldBe` qIdHash
    withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
      ("", "", UP _ [_]) <- nGet user
      -- Nothing in ServiceSubResult confirms that both counts and IDs hash match
      -- SERVICE_ALL may be deliverd before SERVICE_UP event in case there are no messages to deliver
      liftIO $ getInAnyOrder service
        [ \case ("", "", AEvt SAENone (SERVICE_UP _ (SMP.ServiceSubResult Nothing (SMP.ServiceSub _ 1 qIdHash'')))) -> qIdHash'' == qIdHash; _ -> False,
          \case ("", "", AEvt SAENone (SERVICE_ALL _)) -> True; _ -> False
        ]
      exchangeGreetingsMsgId 8 service uId user sId
      conns'@(uId', sId') <- makeConnection user service -- opposite direction
      exchangeGreetings user sId' service uId'
      pure conns'
  withAgentClientsServers2 (agentCfg, initAgentServersClientService) (agentCfg, initAgentServers) $ \service user -> do
    withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
      liftIO $ threadDelay 250000
      subscribeAllConnections service False Nothing
      liftIO $ getInAnyOrder service
        [ \case ("", "", AEvt SAENone (SERVICE_UP _ (SMP.ServiceSubResult Nothing (SMP.ServiceSub _ 2 _)))) -> True; _ -> False,
          \case ("", "", AEvt SAENone (SERVICE_ALL _)) -> True; _ -> False
        ]
      -- TODO [certs rcv] test message delivery during subscription
      subscribeAllConnections user False Nothing
      ("", "", UP _ [_, _]) <- nGet user
      exchangeGreetingsMsgId 4 user sId' service uId'
      exchangeGreetingsMsgId 10 service uId user sId

testClientServiceIDChange :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testClientServiceIDChange ps@(_, ASType qs _) = do
  (sId, uId) <- withAgentClientsServers2 (agentCfg, initAgentServersClientService) (agentCfg, initAgentServers) $ \service user -> do
    conns <- withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
      conns@(sId, uId) <- makeConnection service user
      exchangeGreetings service uId user sId
      pure conns
    ("", "", SERVICE_DOWN _ (SMP.ServiceSub _ 1 _)) <- nGet service
    ("", "", DOWN _ [_]) <- nGet user
    withSmpServerStoreLogOn ps testPort $ \_ -> do
      getInAnyOrder service
        [ \case ("", "", AEvt SAENone (SERVICE_UP _ (SMP.ServiceSubResult Nothing (SMP.ServiceSub _ 1 _)))) -> True; _ -> False,
          \case ("", "", AEvt SAENone (SERVICE_ALL _)) -> True; _ -> False
        ]
      ("", "", UP _ [_]) <- nGet user
      pure ()
    ("", "", SERVICE_DOWN _ (SMP.ServiceSub _ 1 _)) <- nGet service
    ("", "", DOWN _ [_]) <- nGet user
    pure conns
  _ :: () <- case qs of
    SQSPostgres -> do
#if defined(dbServerPostgres)
      st <- either (error . show) pure =<< Postgres.createDBStore testStoreDBOpts serverMigrations (MigrationConfig MCError Nothing)
      void $ Postgres.withTransaction st (`PSQL.execute_` "DELETE FROM services")
#else
      pure ()
#endif
    SQSMemory -> do
      s <- readFile testStoreLogFile
      removeFile testStoreLogFile
      writeFile testStoreLogFile $ unlines $ filter (not . ("NEW_SERVICE" `isPrefixOf`)) $ lines s
  withAgentClientsServers2 (agentCfg, initAgentServersClientService) (agentCfg, initAgentServers) $ \service user -> do
    withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
      liftIO $ threadDelay 250000
      subscribeAllConnections service False Nothing
      liftIO $ getInAnyOrder service
        [ \case ("", "", AEvt SAENone (SERVICE_UP _ (SMP.ServiceSubResult (Just (SMP.SSErrorQueueCount 1 0)) (SMP.ServiceSub _ 0 _)))) -> True; _ -> False,
          \case ("", "", AEvt SAENone (SERVICE_ALL _)) -> True; _ -> False,
          \case ("", "", AEvt SAENone (UP _ [_])) -> True; _ -> False
        ]
      subscribeAllConnections user False Nothing
      ("", "", UP _ [_]) <- nGet user
      exchangeGreetingsMsgId 4 service uId user sId
    ("", "", SERVICE_DOWN _ (SMP.ServiceSub _ 1 _)) <- nGet service
    ("", "", DOWN _ [_]) <- nGet user
    pure ()
  -- disable service in the client
  withAgentClientsServers2 (agentCfg, initAgentServers) (agentCfg, initAgentServers) $ \notService user -> do
    withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
      subscribeAllConnections notService False Nothing
      ("", "", UP _ [_]) <- nGet notService
      subscribeAllConnections user False Nothing
      ("", "", UP _ [_]) <- nGet user
      exchangeGreetingsMsgId 6 notService uId user sId

-- | Test that service subscription is correctly cleared and re-established
-- when server temporarily stops supporting services (askClientCert = False).
testServiceUnavailableClearsPending :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testServiceUnavailableClearsPending (t, msType) = do
  -- Same agent across all phases to test pendingServiceSub persistence
  withAgentClientsServers2 (agentCfg, initAgentServersClientService) (agentCfg, initAgentServers) $ \service user -> do
    -- Phase 1: Establish connection with active service subscription on normal server
    (_sId, _uId) <- withSmpServerStoreLogOn (t, msType) testPort $ \_ -> runRight $ do
      conns@(sId, uId) <- makeConnection service user
      exchangeGreetings service uId user sId
      pure conns
    ("", "", SERVICE_DOWN _ _) <- nGet service
    ("", "", DOWN _ [_]) <- nGet user
    -- Phase 2: Server without service support: agent gets NO_SERVICE, queue resubscribed without service
    let cfgNoService = updateCfg (cfgMS msType) $ \(cfg' :: ServerConfig s) ->
          let ServerConfig {transportConfig} = cfg'
           in cfg' {transportConfig = transportConfig {askClientCert = False}} :: ServerConfig s
    withSmpServerConfigOn t cfgNoService testPort $ \_ -> do
      ("", "", ERR (BROKER _ NO_SERVICE)) <- get service
      ("", "", UP _ [_]) <- nGet service
      ("", "", UP _ [_]) <- nGet user
      pure ()
    ("", "", DOWN _ [_]) <- nGet service
    ("", "", DOWN _ [_]) <- nGet user
    -- Phase 3: Server with service support restored: only queue subscription, no service subscription
    withSmpServerStoreLogOn (t, msType) testPort $ \_ -> do
      e1 <- nGet service
      case e1 of
        ("", "", UP _ [_]) -> pure () -- Fixed: only queue subscription, no service subscription
        ("", "", SERVICE_UP _ _) ->
          expectationFailure "pendingServiceSub not cleared, service subscription attempted again"
        ("", "", SERVICE_ALL _) ->
          expectationFailure "pendingServiceSub not cleared, service subscription attempted again"
        other -> expectationFailure $ "Unexpected first event: " <> show other
      ("", "", UP _ [_]) <- nGet user
      pure ()
    -- Phase 4: After another reconnect cycle, service subscription is re-established
    ("", "", SERVICE_DOWN _ _) <- nGet service
    ("", "", DOWN _ [_]) <- nGet user
    withSmpServerStoreLogOn (t, msType) testPort $ \_ -> do
      liftIO $ getInAnyOrder service
        [ \case ("", "", AEvt SAENone (SERVICE_UP _ _)) -> True; _ -> False,
          \case ("", "", AEvt SAENone (SERVICE_ALL _)) -> True; _ -> False
        ]
      ("", "", UP _ [_]) <- nGet user
      pure ()

-- | Test that service subscription recovers when service ID changes on reconnect.
-- Server restart with deleted service causes new service ID, triggering SSErrorServiceId.
-- Queues should be unassociated, resubscribed, and re-associated with new service.
testServiceIdChangeOnReconnect :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testServiceIdChangeOnReconnect ps@(_, ASType qs _) = do
  withAgentClientsServers2 (agentCfg, initAgentServersClientService) (agentCfg, initAgentServers) $ \service user -> do
    -- Phase 1: Establish connection with active service subscription
    (_sId, _uId) <- withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
      conns@(sId, uId) <- makeConnection service user
      exchangeGreetings service uId user sId
      pure conns
    ("", "", SERVICE_DOWN _ _) <- nGet service
    ("", "", DOWN _ [_]) <- nGet user
    -- Delete service from server storage, keeping queues
    _ :: () <- case qs of
      SQSPostgres -> do
#if defined(dbServerPostgres)
        st <- either (error . show) pure =<< Postgres.createDBStore testStoreDBOpts serverMigrations (MigrationConfig MCError Nothing)
        void $ Postgres.withTransaction st (`PSQL.execute_` "DELETE FROM services")
#else
        pure ()
#endif
      SQSMemory -> do
        s <- readFile testStoreLogFile
        removeFile testStoreLogFile
        writeFile testStoreLogFile $ unlines $ filter (not . ("NEW_SERVICE" `isPrefixOf`)) $ lines s
    -- Phase 2: Server restart with deleted service - new service ID, SSErrorServiceId
    withSmpServerStoreLogOn ps testPort $ \_ -> do
      ("", "", SERVICE_UP _ _) <- nGet service
      ("", "", UP _ [_]) <- nGet user
      pure ()
    -- Phase 3: Normal reconnect - service should subscribe normally
    ("", "", SERVICE_DOWN _ _) <- nGet service
    ("", "", DOWN _ [_]) <- nGet user
    withSmpServerStoreLogOn ps testPort $ \_ -> do
      liftIO $ getInAnyOrder service
        [ \case ("", "", AEvt SAENone (SERVICE_UP _ _)) -> True; _ -> False,
          \case ("", "", AEvt SAENone (SERVICE_ALL _)) -> True; _ -> False
        ]
      ("", "", UP _ [_]) <- nGet user
      pure ()

-- | Test that subscribeAllConnections handles service unavailable on startup.
-- Agent has service credentials but server doesn't support services (askClientCert = False).
testServiceUnavailableOnStartup :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testServiceUnavailableOnStartup (t, msType) = do
  let srv = initAgentServersClientService
      noSrv = initAgentServers
  -- Phase 1: Establish connection with service
  (sId, uId) <- withAgentClientsServers2 (agentCfg, srv) (agentCfg, noSrv) $ \service user ->
    withSmpServerStoreLogOn (t, msType) testPort $ \_ -> runRight $ do
      conns@(sId, uId) <- makeConnection service user
      exchangeGreetings service uId user sId
      pure conns
  -- Phase 2: Server without service support, new service agent
  let cfgNoService = updateCfg (cfgMS msType) $ \(cfg' :: ServerConfig s) ->
        let ServerConfig {transportConfig} = cfg'
         in cfg' {transportConfig = transportConfig {askClientCert = False}} :: ServerConfig s
  -- Phase 2: Server without service support, service agent gets NO_SERVICE
  withAgentClientsServers2 (agentCfg, srv) (agentCfg, noSrv) $ \service user ->
    withSmpServerConfigOn t cfgNoService testPort $ \_ -> runRight $ do
      subscribeAllConnections service False Nothing
      ("", "", ERR (BROKER _ NO_SERVICE)) <- get service
      ("", "", UP _ [_]) <- nGet service
      subscribeAllConnections user False Nothing
      ("", "", UP _ [_]) <- nGet user
      exchangeGreetingsMsgId 4 service uId user sId
  -- Phase 3: Normal server - cert was deleted, new cert generated,
  -- no service sub in DB yet, queues subscribed individually
  withAgentClientsServers2 (agentCfg, srv) (agentCfg, noSrv) $ \service user ->
    withSmpServerStoreLogOn (t, msType) testPort $ \_ -> runRight $ do
      liftIO $ threadDelay 250000
      subscribeAllConnections service False Nothing
      ("", "", UP _ [_]) <- nGet service
      subscribeAllConnections user False Nothing
      ("", "", UP _ [_]) <- nGet user
      exchangeGreetingsMsgId 6 service uId user sId

testMigrateConnectionsToService :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testMigrateConnectionsToService ps = do
  (((sId1, uId1), (uId2, sId2)), ((sId3, uId3), (uId4, sId4)), ((sId5, uId5), (uId6, sId6))) <-
    withSmpServerStoreLogOn ps testPort $ \_ -> do
      -- starting without service
      cs12@((sId1, uId1), (uId2, sId2)) <-
        withAgentClientsServers2 (agentCfg, initAgentServers) (agentCfg, initAgentServers) $ \notService user ->
          runRight $ (,) <$> makeConnection notService user <*> makeConnection user notService
      -- migrating to service
      cs34@((sId3, uId3), (uId4, sId4)) <-
        withAgentClientsServers2 (agentCfg, initAgentServersClientService) (agentCfg, initAgentServers) $ \service user -> runRight $ do
          subscribeAllConnections service False Nothing
          service `up` 2
          subscribeAllConnections user False Nothing
          user `up` 2
          exchangeGreetingsMsgId 2 service uId1 user sId1
          exchangeGreetingsMsgId 2 service uId2 user sId2
          (,) <$> makeConnection service user <*> makeConnection user service
      -- starting as service
      cs56 <-
        withAgentClientsServers2 (agentCfg, initAgentServersClientService) (agentCfg, initAgentServers) $ \service user -> runRight $ do
          subscribeAllConnections service False Nothing
          liftIO $ getInAnyOrder service
            [ \case ("", "", AEvt SAENone (SERVICE_UP _ (SMP.ServiceSubResult Nothing (SMP.ServiceSub _ 4 _)))) -> True; _ -> False,
              \case ("", "", AEvt SAENone (SERVICE_ALL _)) -> True; _ -> False
            ]
          subscribeAllConnections user False Nothing
          user `up` 4
          exchangeGreetingsMsgId 4 service uId1 user sId1
          exchangeGreetingsMsgId 4 service uId2 user sId2
          exchangeGreetingsMsgId 2 service uId3 user sId3
          exchangeGreetingsMsgId 2 service uId4 user sId4
          (,) <$> makeConnection service user <*> makeConnection user service
      pure (cs12, cs34, cs56)
  -- server reconnecting resubscribes service
  let testSendMessages6 s u n = do
        exchangeGreetingsMsgId (n + 4) s uId1 u sId1
        exchangeGreetingsMsgId (n + 4) s uId2 u sId2
        exchangeGreetingsMsgId (n + 2) s uId3 u sId3
        exchangeGreetingsMsgId (n + 2) s uId4 u sId4
        exchangeGreetingsMsgId n s uId5 u sId5
        exchangeGreetingsMsgId n s uId6 u sId6
  withAgentClientsServers2 (agentCfg, initAgentServersClientService) (agentCfg, initAgentServers) $ \service user -> do
    withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
      subscribeAllConnections service False Nothing
      liftIO $ getInAnyOrder service
        [ \case ("", "", AEvt SAENone (SERVICE_UP _ (SMP.ServiceSubResult Nothing (SMP.ServiceSub _ 6 _)))) -> True; _ -> False,
          \case ("", "", AEvt SAENone (SERVICE_ALL _)) -> True; _ -> False
        ]
      subscribeAllConnections user False Nothing
      user `up` 6
      testSendMessages6 service user 2
    ("", "", SERVICE_DOWN _ (SMP.ServiceSub _ 6 _)) <- nGet service
    user `down` 6
    withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
      liftIO $ getInAnyOrder service
        [ \case ("", "", AEvt SAENone (SERVICE_UP _ (SMP.ServiceSubResult Nothing (SMP.ServiceSub _ 6 _)))) -> True; _ -> False,
          \case ("", "", AEvt SAENone (SERVICE_ALL _)) -> True; _ -> False
        ]
      user `up` 6
      testSendMessages6 service user 4
    ("", "", SERVICE_DOWN _ (SMP.ServiceSub _ 6 _)) <- nGet service
    user `down` 6
  -- disabling service and adding connections
  ((sId7, uId7), (uId8, sId8)) <-
    withAgentClientsServers2 (agentCfg, initAgentServers) (agentCfg, initAgentServers) $ \notService user -> do
      cs78@((sId7, uId7), (uId8, sId8)) <-
        withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
          subscribeAllConnections notService False Nothing
          notService `up` 6
          subscribeAllConnections user False Nothing
          user `up` 6
          testSendMessages6 notService user 6
          (,) <$> makeConnection notService user <*> makeConnection user notService
      notService `down` 8
      user `down` 8
      withSmpServerStoreLogOn ps testPort $ \_ -> runRight $ do
        notService `up` 8
        user `up` 8
        testSendMessages6 notService user 8
        exchangeGreetingsMsgId 2 notService uId7 user sId7
        exchangeGreetingsMsgId 2 notService uId8 user sId8
      notService `down` 8
      user `down` 8
      pure cs78
  let testSendMessages8 s u n = do
        testSendMessages6 s u (n + 8)
        exchangeGreetingsMsgId (n + 2) s uId7 u sId7
        exchangeGreetingsMsgId (n + 2) s uId8 u sId8
  -- re-enabling service and adding connections
  withAgentClientsServers2 (agentCfg, initAgentServersClientService) (agentCfg, initAgentServers) $ \service user -> do
    withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
      subscribeAllConnections service False Nothing
      service `up` 8
      subscribeAllConnections user False Nothing
      user `up` 8
      testSendMessages8 service user 2
    ("", "", SERVICE_DOWN _ (SMP.ServiceSub _ 8 _)) <- nGet service
    user `down` 8
    -- re-connect to server
    withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
      liftIO $ getInAnyOrder service
        [ \case ("", "", AEvt SAENone (SERVICE_UP _ (SMP.ServiceSubResult Nothing (SMP.ServiceSub _ 8 _)))) -> True; _ -> False,
          \case ("", "", AEvt SAENone (SERVICE_ALL _)) -> True; _ -> False
        ]
      user `up` 8
      testSendMessages8 service user 4
    ("", "", SERVICE_DOWN _ (SMP.ServiceSub _ _ _)) <- nGet service -- should be 8 here
    user `down` 8
  -- restart agents
  withAgentClientsServers2 (agentCfg, initAgentServersClientService) (agentCfg, initAgentServers) $ \service user -> do
    withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
      subscribeAllConnections service False Nothing
      liftIO $ getInAnyOrder service
        [ \case ("", "", AEvt SAENone (SERVICE_UP _ (SMP.ServiceSubResult Nothing (SMP.ServiceSub _ 8 _)))) -> True; _ -> False,
          \case ("", "", AEvt SAENone (SERVICE_ALL _)) -> True; _ -> False
        ]
      subscribeAllConnections user False Nothing
      user `up` 8
      testSendMessages8 service user 6
    ("", "", SERVICE_DOWN _ (SMP.ServiceSub _ 8 _)) <- nGet service
    user `down` 8
    runRight_ $ do
      void $ sendMessage user sId7 SMP.noMsgFlags "hello 1"
      void $ sendMessage user sId8 SMP.noMsgFlags "hello 2"
    -- re-connect to server
    withSmpServerStoreLogOn ps testPort $ \_ -> runRight_ $ do
      liftIO $ getInAnyOrder service
        [ \case ("", "", AEvt SAENone (SERVICE_UP _ (SMP.ServiceSubResult Nothing (SMP.ServiceSub _ 8 _)))) -> True; _ -> False,
          \case ("", c, AEvt SAEConn (Msg "hello 1")) -> c == uId7; _ -> False,
          \case ("", c, AEvt SAEConn (Msg "hello 2")) -> c == uId8; _ -> False,
          \case ("", "", AEvt SAENone (SERVICE_ALL _)) -> True; _ -> False
        ]
      liftIO $ getInAnyOrder user
        [ \case ("", "", AEvt SAENone (UP _ [_, _, _, _, _, _, _, _])) -> True; _ -> False,
          \case ("", c, AEvt SAEConn (SENT 10)) -> c == sId7; _ -> False,
          \case ("", c, AEvt SAEConn (SENT 10)) -> c == sId8; _ -> False
        ]
      testSendMessages6 service user 16
  where
    up c n = do
      ("", "", UP _ conns) <- nGet c
      liftIO $ length conns `shouldBe` n
    down c n = do
      ("", "", DOWN _ conns) <- nGet c
      liftIO $ length conns `shouldBe` n

getSMPAgentClient' :: Int -> AgentConfig -> InitialAgentServers -> String -> IO AgentClient
getSMPAgentClient' clientId cfg' initServers dbPath = do
  Right st <- liftIO $ createStore dbPath
  Right c <- runExceptT $ getSMPAgentClient_ clientId cfg' initServers st False
  when (dbNew st) $ insertUser st
  pure c

#if defined(dbPostgres)
createStore :: String -> IO (Either MigrationError DBStore)
createStore schema = createAgentStore dbOpts $ MigrationConfig MCError Nothing
  where
    dbOpts =
      DBOpts
        { connstr = testDBConnstr,
          schema = B.pack schema,
          poolSize = 10,
          createSchema = True
        }

insertUser :: DBStore -> IO ()
insertUser st = withTransaction st (`DB.execute_` "INSERT INTO users DEFAULT VALUES")

lockClientNotices :: DB.Connection -> IO ()
lockClientNotices db = DB.execute_ db "LOCK TABLE client_notices"
#else
createStore :: String -> IO (Either MigrationError DBStore)
createStore dbPath = createAgentStore (DBOpts dbPath [] "" False True DB.TQOff) (MigrationConfig MCError Nothing)

insertUser :: DBStore -> IO ()
insertUser st = withTransaction st (`DB.execute_` "INSERT INTO users (user_id) VALUES (1)")

lockClientNotices :: DB.Connection -> IO ()
lockClientNotices _ = pure ()
#endif

testServerMultipleIdentities :: (HasCallStack, HasTestEnv) => IO ()
testServerMultipleIdentities =
  withAgentClients2 $ \alice bob -> runRight_ $ do
    (bobId, cReq) <- createConnection alice 1 True SCMInvitation Nothing SMSubscribe
    (aliceId, sqSecured) <- joinConnection bob 1 True cReq "bob's connInfo" SMSubscribe
    liftIO $ sqSecured `shouldBe` True
    ("", _, CONF confId _ "bob's connInfo") <- get alice
    allowConnection alice bobId confId "alice's connInfo"
    get alice ##> ("", bobId, CON)
    get bob ##> ("", aliceId, INFO "alice's connInfo")
    get bob ##> ("", aliceId, CON)
    exchangeGreetings alice bobId bob aliceId
    -- this saves queue with second server identity
    bob' <- liftIO $ do
      Left (BROKER _ (NETWORK _)) <- runExceptT $ joinConnection bob 1 True secondIdentityCReq "bob's connInfo" SMSubscribe
      disposeAgentClient bob
      threadDelay 250000
      getSMPAgentClient' 3 agentCfg initAgentServers testDB2
    subscribeConnection bob' aliceId
    exchangeGreetingsMsgId 4 alice bobId bob' aliceId
    liftIO $ disposeAgentClient bob'
  where
    secondIdentityCReq :: ConnectionRequestUri 'CMInvitation
    secondIdentityCReq =
      CRInvitationUri
        connReqData
          { crSmpQueues =
              [ SMPQueueUri
                  supportedSMPClientVRange
                  queueAddr
                    { smpServer = SMPServer "localhost" testPort (C.KeyHash "\215m\248\251")
                    }
              ]
          }
        testE2ERatchetParams12

testWaitForUserNetwork :: HasTestEnv => IO ()
testWaitForUserNetwork = withAgent 1 aCfg initAgentServers testDB $ \a -> do
  noNetworkDelay a
  setUserNetworkInfo a $ UserNetworkInfo UNNone False
  networkDelay a 100000
  networkDelay a 100000
  setUserNetworkInfo a $ UserNetworkInfo UNCellular True
  noNetworkDelay a
  setUserNetworkInfo a $ UserNetworkInfo UNCellular False
  networkDelay a 100000
  concurrently_
    (threadDelay 50000 >> setUserNetworkInfo a (UserNetworkInfo UNCellular True))
    (networkDelay a 50000)
  noNetworkDelay a
  where
    aCfg = agentCfg {userNetworkInterval = 100000, userOfflineDelay = 0}

testDoNotResetOnlineToOffline :: HasTestEnv => IO ()
testDoNotResetOnlineToOffline = withAgent 1 aCfg initAgentServers testDB $ \a -> do
  noNetworkDelay a
  setUserNetworkInfo a $ UserNetworkInfo UNWifi False
  networkDelay a 100000
  setUserNetworkInfo a $ UserNetworkInfo UNWifi False
  setUserNetworkInfo a $ UserNetworkInfo UNWifi True
  noNetworkDelay a
  setUserNetworkInfo a $ UserNetworkInfo UNWifi False -- ingnored
  noNetworkDelay a
  threadDelay 100000
  setUserNetworkInfo a $ UserNetworkInfo UNWifi False
  networkDelay a 100000
  setUserNetworkInfo a $ UserNetworkInfo UNNone False
  networkDelay a 100000
  setUserNetworkInfo a $ UserNetworkInfo UNWifi True
  setUserNetworkInfo a $ UserNetworkInfo UNNone False -- ingnored
  noNetworkDelay a
  where
    aCfg = agentCfg {userNetworkInterval = 100000, userOfflineDelay = 0.1}

testResumeMultipleThreads :: HasTestEnv => IO ()
testResumeMultipleThreads = withAgent 1 aCfg initAgentServers testDB $ \a -> do
  noNetworkDelay a
  setUserNetworkInfo a $ UserNetworkInfo UNNone False
  vs <-
    replicateM 50000 $ do
      v <- newEmptyTMVarIO
      void . forkIO $ waitNetwork a >>= atomically . putTMVar v
      pure v
  threadDelay 1000000
  setUserNetworkInfo a $ UserNetworkInfo UNCellular True
  ts <- mapM (atomically . readTMVar) vs
  -- print $ minimum ts
  -- print $ maximum ts
  -- print $ sum ts `div` fromIntegral (length ts)
  let average = sum ts `div` fromIntegral (length ts)
  average < 3000000 `shouldBe` True
  maximum ts < 4000000 `shouldBe` True
  where
    aCfg = agentCfg {userOfflineDelay = 0}

testServerQueueInfo :: HasTestEnv => IO ()
testServerQueueInfo = do
  withAgentClients2 $ \alice bob -> runRight_ $ do
    (bobId, cReq) <- createConnection alice 1 True SCMInvitation Nothing SMSubscribe
    liftIO $ threadDelay 200000
    checkEmptyQ alice bobId False
    (aliceId, sqSecured) <- joinConnection bob 1 True cReq "bob's connInfo" SMSubscribe
    liftIO $ sqSecured `shouldBe` True
    ("", _, CONF confId _ "bob's connInfo") <- get alice
    liftIO $ threadDelay 200000
    checkEmptyQ alice bobId True -- secured by sender
    allowConnection alice bobId confId "alice's connInfo"
    get alice ##> ("", bobId, CON)
    get bob ##> ("", aliceId, INFO "alice's connInfo")
    get bob ##> ("", aliceId, CON)
    liftIO $ threadDelay 200000
    checkEmptyQ alice bobId True
    checkEmptyQ bob aliceId True
    let msgId = 2
    (msgId', PQEncOn) <- A.sendMessage alice bobId PQEncOn SMP.noMsgFlags "hello"
    liftIO $ msgId' `shouldBe` msgId
    get alice ##> ("", bobId, SENT msgId)
    liftIO $ threadDelay 200000
    Just srvMsgId <- checkMsgQ bob aliceId 1
    get bob =##> \case
      ("", c, MSG MsgMeta {integrity = MsgOk, broker = (smId, _), recipient = (mId, _), pqEncryption = PQEncOn} _ "hello") ->
        c == aliceId && decodeLatin1 (B64.encode $ SB.fromShort $ SMP.unMsgId smId) == srvMsgId && mId == msgId
      _ -> False
    ackMessage bob aliceId msgId Nothing
    liftIO $ threadDelay 200000
    checkEmptyQ bob aliceId True
    (msgId1, PQEncOn) <- A.sendMessage alice bobId PQEncOn SMP.noMsgFlags "hello 1"
    get alice ##> ("", bobId, SENT msgId1)
    Just _ <- checkMsgQ bob aliceId 1
    (msgId2, PQEncOn) <- A.sendMessage alice bobId PQEncOn SMP.noMsgFlags "hello 2"
    get alice ##> ("", bobId, SENT msgId2)
    (msgId3, PQEncOn) <- A.sendMessage alice bobId PQEncOn SMP.noMsgFlags "hello 3"
    get alice ##> ("", bobId, SENT msgId3)
    (msgId4, PQEncOn) <- A.sendMessage alice bobId PQEncOn SMP.noMsgFlags "hello 4"
    get alice ##> ("", bobId, SENT msgId4)
    Just _ <- checkMsgQ bob aliceId 4
    (msgId5, PQEncOn) <- A.sendMessage alice bobId PQEncOn SMP.noMsgFlags "hello: quota exceeded"
    liftIO $ threadDelay 200000
    Just _ <- checkMsgQ bob aliceId 5
    get bob =##> \case ("", c, Msg' mId PQEncOn "hello 1") -> c == aliceId && mId == msgId1; _ -> False
    ackGetNext bob aliceId msgId1 $ \case ("", c, Msg' mId PQEncOn "hello 2") -> c == aliceId && mId == msgId2; _ -> False
    liftIO $ threadDelay 200000
    Just _ <- checkMsgQ bob aliceId 4
    ackGetNext bob aliceId msgId2 $ \case ("", c, Msg' mId PQEncOn "hello 3") -> c == aliceId && mId == msgId3; _ -> False
    ackGetNext bob aliceId msgId3 $ \case ("", c, Msg' mId PQEncOn "hello 4") -> c == aliceId && mId == msgId4; _ -> False
    liftIO $ threadDelay 200000
    Just _ <- checkMsgQ bob aliceId 2
    ackMessage bob aliceId msgId4 Nothing
    liftIO $ threadDelay 200000
    get alice ##> ("", bobId, QCONT)
    get alice ##> ("", bobId, SENT msgId5)
    Just _ <- checkMsgQ bob aliceId 1 -- the one that did not fit now accepted
    liftIO $ threadDelay 200000
    Just _srvMsgId <- checkQ bob aliceId True (Just QNoSub) 1 (Just MTMessage)
    get bob =##> \case ("", c, Msg' mId PQEncOn "hello: quota exceeded") -> c == aliceId && mId == msgId5 + 1; _ -> False
    ackMessage bob aliceId (msgId5 + 1) Nothing
    liftIO $ threadDelay 200000
    checkEmptyQ bob aliceId True
    pure ()
  where
    checkEmptyQ c cId qiSnd' = do
      r <- checkQ c cId qiSnd' (Just QNoSub) 0 Nothing
      liftIO $ r `shouldBe` Nothing
    checkMsgQ c cId qiSize' = do
      r <- checkQ c cId True (Just QNoSub) qiSize' (Just MTMessage)
      liftIO $ isJust r `shouldBe` True
      pure r
    checkQ c cId qiSnd' qiSubThread_ qiSize' msgType_ = do
      ServerQueueInfo {info = QueueInfo {qiSnd, qiNtf, qiSub, qiSize, qiMsg}} <- getConnectionQueueInfo c NRMInteractive cId
      liftIO $ do
        qiSnd `shouldBe` qiSnd'
        qiNtf `shouldBe` False
        qSubThread <$> qiSub `shouldBe` qiSubThread_
        qiSize `shouldBe` qiSize'
        msgId_ <- forM qiMsg $ \MsgInfo {msgId, msgType} -> msgId <$ (Just msgType `shouldBe` msgType_)
        qDelivered <$> qiSub `shouldBe` Just msgId_
        pure msgId_

testClientNotice :: (HasCallStack, HasTestEnv) => (ASrvTransport, AStoreType) -> IO ()
testClientNotice ps = do
  withAgent 1 agentCfg initAgentServers testDB $ \c -> do
    (cId, _) <- withSmpServerStoreLogOn ps testPort $ \_ -> runRight $
      A.createConnection c NRMInteractive 1 True True SCMContact Nothing Nothing IKPQOn False SMSubscribe
    ("", "", DOWN _ [_]) <- nGet c

    addNotice c cId $ Just 1

    (cId', _) <- withSmpServerStoreLogOn ps testPort $ \_ -> do
      subscribedWithErrors c 1
      testNotice c True
      threadDelay 1000000
      runRight $ A.createConnection c NRMInteractive 1 True True SCMContact Nothing Nothing IKPQOn False SMSubscribe
    ("", "", DOWN _ [_]) <- nGet c

    addNotice c cId' $ Just 1

    (cId'', _) <- withSmpServerStoreLogOn ps testPort $ \_ -> do
      subscribedWithErrors c 1
      testNotice c True
      threadDelay 1000000
      testNotice c True
      threadDelay 1000000
      runRight $ A.createConnection c NRMInteractive 1 True True SCMContact Nothing Nothing IKPQOn False SMSubscribe

    addNotice c cId'' $ Just 1

  withAgent 1 agentCfg initAgentServers testDB $ \c -> do
    (cId3, _) <- withSmpServerStoreLogOn ps testPort $ \_ -> do
      runRight_ $ subscribeAllConnections c False Nothing
      subscribedWithErrors c 3
      testNotice c True
      threadDelay 2000000
      testNotice c True
      threadDelay 1000000
      runRight $ A.createConnection c NRMInteractive 1 True True SCMContact Nothing Nothing IKPQOn False SMSubscribe
    ("", "", DOWN _ [_]) <- nGet c

    addNotice c cId3 Nothing

    withSmpServerStoreLogOn ps testPort $ \_ -> do
      subscribedWithErrors c 1
      testNotice c False

    removeNotice c cId3

  withAgent 1 agentCfg initAgentServers testDB $ \c -> do
    withSmpServerStoreLogOn ps testPort $ \_ -> do
      runRight_ $ subscribeAllConnections c False Nothing
      subscribedWithErrors c 4
      void $ runRight $ A.createConnection c NRMInteractive 1 True True SCMContact Nothing Nothing IKPQOn False SMSubscribe
  where
    addNotice c cId ttl = logNotice c cId $ Just ClientNotice {ttl}
    removeNotice c cId = logNotice c cId Nothing
    logNotice :: AgentClient -> ConnId -> Maybe ClientNotice -> IO ()
    logNotice c cId notice = do
      Right (SomeConn _ (ContactConnection _ RcvQueue {rcvId})) <- withTransaction (store $ agentEnv c) (`getConn` cId)
      withFile testStoreLogFile AppendMode $ \h -> B.hPutStrLn h $ strEncode $ BlockQueue rcvId $ SMP.BlockingInfo SMP.BRContent notice
    subscribedWithErrors c n = do
      ("", "", ERRS errs) <- nGet c
      length errs `shouldBe` n
      forM_ errs $ \case
        (_, SMP _  (BLOCKED _)) -> pure ()
        r -> expectationFailure $ "unexpected event: " <> show r
    testNotice :: HasCallStack => AgentClient -> Bool -> IO ()
    testNotice c willExpire = do
      NOTICE "localhost" False expiresAt_ <- runLeft $ A.createConnection c NRMInteractive 1 True True SCMContact Nothing Nothing IKPQOn False SMSubscribe
      isJust expiresAt_ `shouldBe` willExpire

noNetworkDelay :: AgentClient -> IO ()
noNetworkDelay a = do
  d <- waitNetwork a
  unless (d < 10000) $ expectationFailure $ "expected no delay, d = " <> show d

networkDelay :: AgentClient -> Int64 -> IO ()
networkDelay a d' = do
  d <- waitNetwork a
  unless (d' - 1000 < d && d < d' + 15000) $ expectationFailure $ "expected delay " <> show d' <> ", d = " <> show d

waitNetwork :: AgentClient -> IO Int64
waitNetwork a = do
  t <- getCurrentTime
  waitForUserNetwork a
  t' <- getCurrentTime
  pure $ diffToMicroseconds $ diffUTCTime t' t

exchangeGreetings :: HasCallStack => AgentClient -> ConnId -> AgentClient -> ConnId -> ExceptT AgentErrorType IO ()
exchangeGreetings = exchangeGreetings_ PQEncOn

exchangeGreetings_ :: HasCallStack => PQEncryption -> AgentClient -> ConnId -> AgentClient -> ConnId -> ExceptT AgentErrorType IO ()
exchangeGreetings_ pqEnc = exchangeGreetingsMsgId_ pqEnc 2

exchangeGreetingsMsgId :: HasCallStack => Int64 -> AgentClient -> ConnId -> AgentClient -> ConnId -> ExceptT AgentErrorType IO ()
exchangeGreetingsMsgId = exchangeGreetingsMsgId_ PQEncOn

exchangeGreetingsMsgId_ :: HasCallStack => PQEncryption -> Int64 -> AgentClient -> ConnId -> AgentClient -> ConnId -> ExceptT AgentErrorType IO ()
exchangeGreetingsMsgId_ pqEnc msgId = exchangeGreetingsViaProxyMsgId_ False pqEnc msgId msgId

exchangeGreetingsViaProxy :: HasCallStack => Bool -> AgentClient -> ConnId -> AgentClient -> ConnId -> ExceptT AgentErrorType IO ()
exchangeGreetingsViaProxy viaProxy = exchangeGreetingsViaProxyMsgId_ viaProxy PQEncOn 2 2

exchangeGreetingsViaProxyMsgId_ :: HasCallStack => Bool -> PQEncryption -> Int64 -> Int64 -> AgentClient -> ConnId -> AgentClient -> ConnId -> ExceptT AgentErrorType IO ()
exchangeGreetingsViaProxyMsgId_ viaProxy pqEnc aMsgId bMsgId alice bobId bob aliceId = do
  msgId1 <- A.sendMessage alice bobId pqEnc SMP.noMsgFlags "hello"
  liftIO $ msgId1 `shouldBe` (aMsgId, pqEnc)
  get alice =##> \case ("", c, A.SENT mId srv_) -> c == bobId && mId == aMsgId && viaProxy == isJust srv_; _ -> False
  if aMsgId <= bMsgId
    then get bob =##> \case ("", c, Msg' mId pq "hello") -> c == aliceId && mId == bMsgId && pq == pqEnc; _ -> False
    else get bob =##> \case ("", c, MsgErr' mId (MsgSkipped 2 _) pq "hello") -> c == aliceId && mId == bMsgId && pq == pqEnc; _ -> False
  ackMessage bob aliceId bMsgId Nothing
  msgId2 <- A.sendMessage bob aliceId pqEnc SMP.noMsgFlags "hello too"
  let aMsgId' = aMsgId + 1
      bMsgId' = bMsgId + 1
  liftIO $ msgId2 `shouldBe` (bMsgId', pqEnc)
  get bob =##> \case ("", c, A.SENT mId srv_) -> c == aliceId && mId == bMsgId' && viaProxy == isJust srv_; _ -> False
  if aMsgId >= bMsgId
    then get alice =##> \case ("", c, Msg' mId pq "hello too") -> c == bobId && mId == aMsgId' && pq == pqEnc; _ -> False
    else get alice =##> \case ("", c, MsgErr' mId (MsgSkipped 2 _) pq "hello too") -> c == bobId && mId == aMsgId' && pq == pqEnc; _ -> False
  ackMessage alice bobId aMsgId' Nothing

exchangeGreetingsMsgIds :: HasCallStack => AgentClient -> ConnId -> Int64 -> AgentClient -> ConnId -> Int64 -> ExceptT AgentErrorType IO ()
exchangeGreetingsMsgIds alice bobId aliceMsgId bob aliceId bobMsgId = do
  msgId1 <- sendMessage alice bobId SMP.noMsgFlags "hello"
  liftIO $ msgId1 `shouldBe` aliceMsgId
  get alice ##> ("", bobId, SENT aliceMsgId)
  get bob =##> \case ("", c, Msg "hello") -> c == aliceId; _ -> False
  ackMessage bob aliceId bobMsgId Nothing
  msgId2 <- sendMessage bob aliceId SMP.noMsgFlags "hello too"
  let aliceMsgId' = aliceMsgId + 1
      bobMsgId' = bobMsgId + 1
  liftIO $ msgId2 `shouldBe` bobMsgId'
  get bob ##> ("", aliceId, SENT bobMsgId')
  get alice =##> \case ("", c, Msg "hello too") -> c == bobId; _ -> False
  ackMessage alice bobId aliceMsgId' Nothing

newtype InternalException e = InternalException {unInternalException :: e}
  deriving (Eq, Show)

instance Exception e => Exception (InternalException e)

instance Exception e => MonadUnliftIO (ExceptT e IO) where
  {-# INLINE withRunInIO #-}
  withRunInIO :: ((forall a. ExceptT e IO a -> IO a) -> IO b) -> ExceptT e IO b
  withRunInIO inner =
    ExceptT . fmap (first unInternalException) . try $
      withRunInIO $ \run ->
        inner $ run . (either (throwIO . InternalException) pure <=< runExceptT)
