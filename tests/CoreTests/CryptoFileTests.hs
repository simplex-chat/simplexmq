{-# LANGUAGE OverloadedStrings #-}

module CoreTests.CryptoFileTests (cryptoFileTests) where

import AgentTests.FunctionalAPITests (runRight, runRight_)
import Control.Concurrent.STM
import Control.Monad
import Control.Monad.Except
import Control.Monad.IO.Class
import Crypto.Random (ChaChaDRG)
import Data.Bits (complement)
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as LB
import GHC.IO.IOMode (IOMode (..))
import qualified Simplex.Messaging.Crypto as C
import Simplex.Messaging.Crypto.File (CryptoFile (..), FTCryptoError (..))
import qualified Simplex.Messaging.Crypto.File as CF
import System.Directory (getFileSize)
import Test.Hspec hiding (fit, it)
import Util

cryptoFileTests :: Spec
cryptoFileTests = do
  it "should write/read file" testWriteReadFile
  it "should put/get file" testPutGetFile
  it "should write/get file" testWriteGetFile
  it "should put/read file" testPutReadFile
  it "should fail reading empty or small file" testSmallFile
  it "should read file again from saved positions" testFilePositions
  it "should fail auth tag after altered byte from every position before it" testAlteredFilePositions
  it "should return to positions in file without encryption" testPlainFilePositions

testFilePath :: HasTestEnv => FilePath
testFilePath = testPath "testcryptofile"

testWriteReadFile :: HasTestEnv => IO ()
testWriteReadFile = do
  g <- C.newRandom
  s <- atomically $ LB.fromStrict <$> C.randomBytes 100000 g
  file <- atomically $ mkCryptoFile g
  runRight_ $ do
    CF.writeFile file s
    liftIO $ CF.getFileContentsSize file `shouldReturn` 100000
    liftIO $ getFileSize testFilePath `shouldReturn` 100000 + fromIntegral C.authTagSize
    s' <- CF.readFile file
    liftIO $ s `shouldBe` s'

testPutGetFile :: HasTestEnv => IO ()
testPutGetFile = do
  g <- C.newRandom
  s <- atomically $ LB.fromStrict <$> C.randomBytes 50000 g
  s' <- atomically $ LB.fromStrict <$> C.randomBytes 50000 g
  file <- atomically $ mkCryptoFile g
  runRight_ $ do
    CF.withFile file WriteMode $ \h -> liftIO $ do
      CF.hPut h s
      CF.hPut h s'
      CF.hPutTag h
    liftIO $ CF.getFileContentsSize file `shouldReturn` 100000
    liftIO $ getFileSize testFilePath `shouldReturn` 100000 + fromIntegral C.authTagSize
    CF.withFile file ReadMode $ \h -> do
      s1 <- liftIO $ CF.hGet h 30000
      s2 <- liftIO $ CF.hGet h 40000
      s3 <- liftIO $ CF.hGet h 30000
      CF.hGetTag h
      liftIO $ (s <> s') `shouldBe` LB.fromStrict (s1 <> s2 <> s3)

testWriteGetFile :: HasTestEnv => IO ()
testWriteGetFile = do
  g <- C.newRandom
  s <- atomically $ LB.fromStrict <$> C.randomBytes 100000 g
  file <- atomically $ mkCryptoFile g
  runRight_ $ do
    CF.writeFile file s
    CF.withFile file ReadMode $ \h -> do
      s' <- liftIO $ CF.hGet h 50000
      s'' <- liftIO $ CF.hGet h 50000
      CF.hGetTag h
      liftIO $ runExceptT (CF.hGetTag h) `shouldReturn` Left FTCEInvalidAuthTag
      liftIO $ s `shouldBe` LB.fromStrict (s' <> s'')

testPutReadFile :: HasTestEnv => IO ()
testPutReadFile = do
  g <- C.newRandom
  s <- atomically $ LB.fromStrict <$> C.randomBytes 50000 g
  s' <- atomically $ LB.fromStrict <$> C.randomBytes 50000 g
  file <- atomically $ mkCryptoFile g
  runRight_ $ do
    CF.withFile file WriteMode $ \h -> liftIO $ do
      CF.hPut h s
      CF.hPut h s'
  runExceptT (CF.readFile file) `shouldReturn` Left FTCEInvalidAuthTag
  runRight_ $ do
    CF.withFile file WriteMode $ \h -> liftIO $ do
      CF.hPut h s
      CF.hPut h s'
      CF.hPutTag h
    s'' <- CF.readFile file
    liftIO $ (s <> s') `shouldBe` s''

testSmallFile :: HasTestEnv => IO ()
testSmallFile = do
  g <- C.newRandom
  file <- atomically $ mkCryptoFile g
  LB.writeFile testFilePath ""
  runExceptT (CF.readFile file) `shouldReturn` Left FTCEInvalidFileSize
  LB.writeFile testFilePath "123"
  runExceptT (CF.readFile file) `shouldReturn` Left FTCEInvalidFileSize

testFilePositions :: HasTestEnv => IO ()
testFilePositions = do
  g <- C.newRandom
  s <- atomically $ C.randomBytes 100000 g
  file <- atomically $ mkCryptoFile g
  runRight_ $ CF.writeFile file $ LB.fromStrict s
  h <- runRight $ CF.openFile file ReadMode
  start <- CF.hGetPosn h
  CF.hGet h 30000 `shouldReturn` B.take 30000 s
  p1 <- CF.hGetPosn h
  CF.hGet h 40000 `shouldReturn` B.take 40000 (B.drop 30000 s)
  p2 <- CF.hGetPosn h
  CF.hGet h 30000 `shouldReturn` B.drop 70000 s
  runRight_ $ CF.hGetTag h
  CF.hSetPosn p2
  CF.hGet h 30000 `shouldReturn` B.drop 70000 s
  runRight_ $ CF.hGetTag h
  CF.hSetPosn p1
  CF.hGet h 10000 `shouldReturn` B.take 10000 (B.drop 30000 s)
  CF.hSetPosn p1
  CF.hGet h 70000 `shouldReturn` B.drop 30000 s
  runRight_ $ CF.hGetTag h
  CF.hSetPosn start
  CF.hGet h 100000 `shouldReturn` s
  runRight_ $ CF.hGetTag h
  CF.hSetPosn p1
  CF.hGet h 40000 `shouldReturn` B.take 40000 (B.drop 30000 s)
  runExceptT (CF.hGetTag h) `shouldReturn` Left FTCEInvalidAuthTag
  CF.closeFile h
  CF.hSetPosn p1 `shouldThrow` anyIOException

testAlteredFilePositions :: HasTestEnv => IO ()
testAlteredFilePositions = do
  g <- C.newRandom
  s <- atomically $ C.randomBytes 100000 g
  file <- atomically $ mkCryptoFile g
  runRight_ $ CF.writeFile file $ LB.fromStrict s
  encrypted <- B.readFile testFilePath
  B.writeFile testFilePath $ B.take 50000 encrypted <> B.singleton (complement $ B.index encrypted 50000) <> B.drop 50001 encrypted
  h <- runRight $ CF.openFile file ReadMode
  start <- CF.hGetPosn h
  _ <- CF.hGet h 20000
  p1 <- CF.hGetPosn h
  forM_ [(start, 100000), (p1, 80000)] $ \(p, n) -> do
    CF.hSetPosn p
    _ <- CF.hGet h n
    runExceptT (CF.hGetTag h) `shouldReturn` Left FTCEInvalidAuthTag
  CF.closeFile h

testPlainFilePositions :: HasTestEnv => IO ()
testPlainFilePositions = do
  g <- C.newRandom
  s <- atomically $ C.randomBytes 100000 g
  B.writeFile testFilePath s
  h <- runRight $ CF.openFile (CF.plain testFilePath) ReadMode
  _ <- CF.hGet h 30000
  p <- CF.hGetPosn h
  CF.hGet h 70000 `shouldReturn` B.drop 30000 s
  CF.hSetPosn p
  CF.hGet h 70000 `shouldReturn` B.drop 30000 s
  CF.closeFile h

mkCryptoFile :: HasTestEnv => TVar ChaChaDRG -> STM CryptoFile
mkCryptoFile g = CryptoFile testFilePath . Just <$> CF.randomArgs g
