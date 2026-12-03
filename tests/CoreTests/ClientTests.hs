{-# LANGUAGE DataKinds #-}
{-# LANGUAGE OverloadedStrings #-}

module CoreTests.ClientTests (clientTests) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (mapConcurrently)
import Control.Concurrent.STM
import Control.Monad.Trans.Except (runExceptT)
import Simplex.Messaging.Client
import qualified Simplex.Messaging.Crypto as C
import Simplex.Messaging.Protocol
import Simplex.Messaging.Transport (currentClientSMPRelayVersion)
import Test.Hspec hiding (fit, it)
import Util

clientTests :: Spec
clientTests =
  it "should remove requests that timed out before they were sent" testUnsentRequestsRemoved

testUnsentRequestsRemoved :: IO ()
testUnsentRequestsRemoved = do
  g <- C.newRandom
  sessId <- atomically $ C.randomBytes 32 g
  c <- smpClientStub g sessId currentClientSMPRelayVersion Nothing
  rs <- mapConcurrently (\_ -> runExceptT $ sendProtocolCommand c NRMInteractive Nothing NoEntity (Cmd SIdleClient PING)) [1 .. queued + unqueued]
  rs `shouldBe` replicate (queued + unqueued) (Left PCEResponseTimeout)
  threadDelay 200000
  getSentCommandsCount c `shouldReturn` queued
  where
    queued = 100
    unqueued = 20 :: Int
