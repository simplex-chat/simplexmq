{-# LANGUAGE DataKinds #-}
{-# LANGUAGE OverloadedStrings #-}

module CoreTests.ClientTests (clientTests) where

import Control.Concurrent (forkIO, killThread, threadDelay)
import Control.Concurrent.Async (mapConcurrently)
import Control.Concurrent.STM
import Control.Monad
import Control.Monad.Trans.Except (ExceptT, runExceptT)
import qualified Data.ByteString.Char8 as B
import Simplex.Messaging.Client
import qualified Simplex.Messaging.Crypto as C
import Simplex.Messaging.Protocol
import Simplex.Messaging.Transport (TransportError (..), currentClientSMPRelayVersion)
import System.Timeout (timeout)
import Test.Hspec hiding (fit, it)
import Util

clientTests :: Spec
clientTests = do
  it "should remove requests that timed out before they were sent" testUnsentRequestsRemoved
  it "should remove requests that failed the size or authorization check" testRejectedRequestsRemoved
  it "should remove requests whose caller was killed before they were sent" testKilledCallerRequestsRemoved

testUnsentRequestsRemoved :: IO ()
testUnsentRequestsRemoved = do
  c <- newStubClient
  rs <- mapConcurrently (\_ -> runExceptT $ ping c) [1 .. queueSize + 20]
  rs `shouldBe` replicate (queueSize + 20) (Left PCEResponseTimeout)
  c `hasSentCommands` queueSize

testRejectedRequestsRemoved :: IO ()
testRejectedRequestsRemoved = do
  c <- newStubClient
  g <- C.newRandom
  (_, dhKey) <- atomically $ C.generateAuthKeyPair C.SX25519 g
  runExceptT (sendProtocolCommand c NRMInteractive (Just dhKey) (EntityId "1") (Cmd SRecipient SUB))
    `shouldReturn` Left (PCETransportError TENoServerAuth)
  runExceptT (sendProtocolCommand c NRMInteractive Nothing (EntityId "1") (Cmd SSender $ SEND noMsgFlags $ B.replicate 17000 'a'))
    `shouldReturn` Left (PCETransportError TELargeMsg)
  c `hasSentCommands` 0

testKilledCallerRequestsRemoved :: IO ()
testKilledCallerRequestsRemoved = do
  c <- newStubClient
  callers <- replicateM (queueSize + 20) $ forkIO $ void $ runExceptT $ ping c
  c `hasSentCommands` (queueSize + 20)
  mapM_ killThread callers
  c `hasSentCommands` queueSize

newStubClient :: IO SMPClient
newStubClient = do
  g <- C.newRandom
  sessId <- atomically $ C.randomBytes 32 g
  smpClientStub g sessId currentClientSMPRelayVersion Nothing

ping :: SMPClient -> ExceptT SMPClientError IO BrokerMsg
ping c = sendProtocolCommand c NRMInteractive Nothing NoEntity (Cmd SIdleClient PING)

hasSentCommands :: SMPClient -> Int -> Expectation
hasSentCommands c n = timeout 5000000 waitCount `shouldReturn` Just ()
  where
    waitCount = getSentCommandsCount c >>= \n' -> unless (n' == n) $ threadDelay 10000 >> waitCount

queueSize :: Int
queueSize = 100
