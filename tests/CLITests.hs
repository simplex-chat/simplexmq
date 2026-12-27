{-# LANGUAGE CPP #-}
{-# LANGUAGE DataKinds #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE NamedFieldPuns #-}

module CLITests where

import AgentTests.FunctionalAPITests (runRight_)
import Control.Logger.Simple
import Control.Monad
import CoreTests.MsgStoreTests (testNewQueueRecData)
import CoreTests.StoreLogTests (testContactLink)
import qualified Crypto.PubKey.RSA as RSA
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy as BL
import qualified Data.HashMap.Strict as HM
import Data.Ini (Ini (..), lookupValue, readIniFile, writeIniFile)
import Data.List (isInfixOf, isPrefixOf)
import Data.Maybe (mapMaybe)
import qualified Data.Text as T
import qualified Data.X509 as X
import qualified Data.X509.File as XF
import qualified Network.HTTP.Client as H1
import qualified Network.HTTP.Types as N
import qualified Network.HTTP2.Client as H2
import Network.Socket (ServiceName)
import qualified Network.TLS as TLS
import Network.Wai (Application, responseLBS)
import ReportsTests (linkJson, nextCall, reportJson, webhookCall, webhookReceiver, withReceiver, withReceiverSocket)
import SMPClient (copyWebCredential, fixtureFile, testCredentialCheckInterval, testWebCredentialReload, testWebCredentialReplaced, testWebCredentials, webServerCfg, withServerCfg)
import Simplex.FileTransfer.Server.Main (xftpServerCLI)
import qualified Simplex.Messaging.Crypto as C
import Simplex.Messaging.Protocol (QueueMode (..))
import Simplex.Messaging.Server.CLI (simplexmqVersionCommit)
import Simplex.Messaging.Server.Env.STM (ServerConfig (serverStoreCfg), ServerStoreCfg (SSCMemory), checkHTTPSCredentials, newEnv)
import Simplex.Messaging.Server.Main (smpServerCLI, smpServerCLI_)
import Simplex.Messaging.Server.QueueStore (QueueReport (..), ReportStatus (..), newReportedQueue)
import Simplex.Messaging.Server.StoreLog (StoreLogRecord (..), closeStoreLog, openWriteStoreLog, writeStoreLogRecord)
import Simplex.Messaging.SystemTime (RoundedSystemTime (..))
import Simplex.Messaging.Transport (TLS (..), Transport (cGet, cPut, getLn), TransportPeer (..), defaultSupportedParams, defaultSupportedParamsHTTPS, supportedClientSMPRelayVRange)
import Simplex.Messaging.Transport.Client (TransportClientConfig (..), defaultTransportClientConfig, runTLSTransportClient, smpClientHandshake)
import qualified Simplex.Messaging.Transport.HTTP2.Client as HC
import Simplex.Messaging.Transport.Server (CredentialError (..), ServerCredentials (..), loadFileFingerprint, loadServerCredential)
import Simplex.Messaging.Util (catchAll_)
import qualified SMPWeb
import Simplex.Messaging.Server.Web (EmbeddedContent (..), WebHttpsParams (..), serveStaticFiles, attachStaticFiles, runHTTPSServer)
import System.Directory (createDirectoryIfMissing, doesFileExist)
import System.Environment (withArgs)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO.Silently (capture_)
import System.Timeout (timeout)
import Test.Hspec hiding (fit, it)
import Test.Main (ProcessResult (..), captureProcessResult, withStdin)
import UnliftIO (catchAny)
import UnliftIO.Async (async, cancel, race_)
import UnliftIO.Concurrent (threadDelay)
import UnliftIO.Exception (bracket)
import Util
import Web.Embedded (embeddedContent)

#if defined(dbServerPostgres)
import qualified Database.PostgreSQL.Simple as PSQL
import Database.PostgreSQL.Simple.Types (Query (..))
import NtfClient (ntfTestServerDBConnectInfo, ntfTestServerDBConnstr, ntfTestServerDBOpts)
import SMPClient (postgressBracket)
import Simplex.Messaging.Agent.Store.Postgres.Options (DBOpts (..))
import Simplex.Messaging.Notifications.Server.Main
#endif

cfgPath :: HasTestEnv => FilePath
cfgPath = testPath "cli/etc/opt/simplex"

logPath :: HasTestEnv => FilePath
logPath = testPath "cli/etc/var/simplex"

webPath :: HasTestEnv => FilePath
webPath = testPath "cli/var/www"

ntfCfgPath :: HasTestEnv => FilePath
ntfCfgPath = testPath "cli/etc/opt/simplex-notifications"

ntfLogPath :: HasTestEnv => FilePath
ntfLogPath = testPath "cli/etc/var/simplex-notifications"

fileCfgPath :: HasTestEnv => FilePath
fileCfgPath = testPath "cli/etc/opt/simplex-files"

fileLogPath :: HasTestEnv => FilePath
fileLogPath = testPath "cli/etc/var/simplex-files"

cliTests :: Spec
cliTests = do
  describe "SMP server CLI" $ do
    describe "initialize, start and delete the server" $ do
      it "no store log, random password (default)" $ smpServerTest False True
      it "with store log, random password (default)" $ smpServerTest True True
      it "no store log, no password" $ smpServerTest False False
      it "with store log, no password" $ smpServerTest True False
      it "static files" smpServerTestStatic
      it "accept reports about links as chosen at initialization" smpServerTestAcceptReports
      it "cloud scripts disable embedded web without certificates" smpCloudScriptsDisableWeb
#if defined(dbServerPostgres)
  around_ (postgressBracket ntfTestServerDBConnectInfo) $ before_ (createNtfSchema ntfTestServerDBConnectInfo ntfTestServerDBOpts) $
    describe "Ntf server CLI" $ do
      it "should initialize, start and delete the server (no store log)" $ ntfServerTest False
      it "should initialize, start and delete the server (with store log)" $ ntfServerTest True
#endif
  describe "XFTP server CLI" $ do
    it "should initialize, start and delete the server (no store log)" $ xftpServerTest False
    it "should initialize, start and delete the server (with store log)" $ xftpServerTest True
  describe "Static site on HTTPS port" $ do
    it "should serve the replaced web certificate with a 4096-bit RSA key without restart" testStaticSiteCertReload
    it "should throw the error of an invalid credential at start" testStaticSiteInvalidCredential
    it "should agree X25519 with browsers and reject a client without a supported group" testStaticSiteKeyExchange
  describe "Server start" $ do
    it "should exit with the reason of a rejected web certificate" testStartRejectedWebCertificate
    it "should exit with the reason of an invalid credential" testStartInvalidCredential
    it "should exit with the reason of invalid settings of the admin page" testStartInvalidAdminSettings

smpServerTest :: HasTestEnv => Bool -> Bool -> IO ()
smpServerTest storeLog basicAuth = do
  -- init
  capture_ (withArgs (["init", "-y", "--accept-reports", "on"] <> ["--disable-store-log" | not storeLog] <> ["--no-password" | not basicAuth]) $ smpServerCLI cfgPath logPath)
    >>= (`shouldSatisfy` (("Server initialized, please provide additional server information in " <> cfgPath <> "/smp-server.ini") `isPrefixOf`))
  Right ini <- readIniFile $ cfgPath <> "/smp-server.ini"
  lookupValue "STORE_LOG" "enable" ini `shouldBe` Right (if storeLog then "on" else "off")
  lookupValue "STORE_LOG" "log_stats" ini `shouldBe` Right "off"
  lookupValue "TRANSPORT" "port" ini `shouldBe` Right "5223,443"
  lookupValue "TRANSPORT" "websockets" ini `shouldBe` Right "off"
  lookupValue "AUTH" "new_queues" ini `shouldBe` Right "on"
  lookupValue "INACTIVE_CLIENTS" "disconnect" ini `shouldBe` Right "on"
  lookupValue "WEB" "accept_reports" ini `shouldBe` Right "on"
  doesFileExist (cfgPath <> "/ca.key") `shouldReturn` True
  -- start
  r <- lines <$> capture_ (withArgs ["start"] $ (100000 `timeout` smpServerCLI cfgPath logPath) `catchAll_` pure (Just ()))
  r `shouldContain` ["SMP server v" <> simplexmqVersionCommit]
  r `shouldContain` (if storeLog then ["Store log: " <> logPath <> "/smp-server-store.log"] else ["Store log disabled."])
  r `shouldContain` ["Serving SMP protocol on port 5223 (TLS)...", "Serving SMP protocol on port 443 (TLS)...", "Serving static site on port 443 (TLS)..."]
  r `shouldContain` ["expiring clients inactive for 21600 seconds every 3600 seconds"]
  r `shouldContain` (if basicAuth then ["creating new queues requires password"] else ["creating new queues allowed"])
  r `shouldContain` ["reports about links accepted"]
  -- cert
  let certPath = cfgPath </> "server.crt"
  oldCrt@X.Certificate {} <-
    XF.readSignedObject certPath >>= \case
      [cert'] -> pure . X.signedObject $ X.getSigned cert'
      _ -> error "bad crt format"
  r' <- lines <$> capture_ (withArgs ["cert"] $ smpServerCLI cfgPath logPath)
  r' `shouldContain` ["Generated new server credentials"]
  newCrt <-
    XF.readSignedObject certPath >>= \case
      [cert'] -> pure . X.signedObject $ X.getSigned cert'
      _ -> error "bad crt format after cert"
  X.certSignatureAlg oldCrt `shouldBe` X.certSignatureAlg newCrt
  X.certSubjectDN oldCrt `shouldBe` X.certSubjectDN newCrt
  X.certSerial oldCrt `shouldNotBe` X.certSerial newCrt
  X.certPubKey oldCrt `shouldNotBe` X.certPubKey newCrt
  -- delete
  capture_ (withStdin "Y" . withArgs ["delete"] $ smpServerCLI cfgPath logPath)
    >>= (`shouldSatisfy` ("WARNING: deleting the server will make all queues inaccessible" `isPrefixOf`))
  doesFileExist (cfgPath <> "/ca.key") `shouldReturn` False

smpServerTestAcceptReports :: (HasCallStack, HasTestEnv) => IO ()
smpServerTestAcceptReports = do
  ProcessResult {prStdout, prExitCode, prException} <-
    captureProcessResult . withArgs ["init", "-y", "--no-password"] $ smpServerCLI cfgPath logPath
  (prExitCode, show <$> prException) `shouldBe` (ExitFailure 1, Nothing)
  prStdout `shouldSatisfy` B.isInfixOf "Error: non-interactive initialization requires --accept-reports on or --accept-reports off\n"
  doesFileExist iniFile `shouldReturn` False
  void $ capture_ $ withArgs ["init", "-y", "--accept-reports", "off", "--no-password"] $ smpServerCLI cfgPath logPath
  acceptReports `shouldReturn` Right "off"
  r <- lines <$> capture_ (withArgs ["start"] $ (100000 `timeout` smpServerCLI cfgPath logPath) `catchAll_` pure (Just ()))
  r `shouldContain` ["reports about links NOT accepted"]
  deleteServer
  void $ capture_ $ withStdin "\n\n\n\n\n\n\n\n" $ withArgs ["init"] $ smpServerCLI cfgPath logPath
  acceptReports `shouldReturn` Right "on"
  deleteServer
  void $ capture_ $ withStdin "\n\n\n\n\n\n\nn\n" $ withArgs ["init"] $ smpServerCLI cfgPath logPath
  acceptReports `shouldReturn` Right "off"
  where
    iniFile = cfgPath <> "/smp-server.ini"
    acceptReports = (lookupValue "WEB" "accept_reports" =<<) <$> readIniFile iniFile
    deleteServer = void $ capture_ $ withStdin "Y" . withArgs ["delete"] $ smpServerCLI cfgPath logPath

smpServerTestStatic :: (HasCallStack, HasTestEnv) => IO ()
smpServerTestStatic = do
  let iniFile = cfgPath <> "/smp-server.ini"
  capture_ (withArgs ["init", "-y", "--accept-reports", "on", "--no-password", "--web-path", webPath] $ smpServerCLI cfgPath logPath)
    >>= (`shouldSatisfy` (("Server initialized, please provide additional server information in " <> iniFile) `isPrefixOf`))
  doesFileExist (cfgPath <> "/ca.key") `shouldReturn` True
  Right ini <- readIniFile iniFile
  lookupValue "WEB" "static_path" ini `shouldBe` Right (T.pack webPath)
  let transport = [("host", "localhost"), ("port", "5223"), ("log_tls_errors", "off"), ("websockets", "off")]
      web = [("http", "8000"), ("https", "5223"), ("cert", "tests/fixtures/web.crt"), ("key", "tests/fixtures/web.key"), ("static_path", T.pack webPath), ("admin_password", "test admin password"), ("admin_page_token", "test-page_token-1"), ("report_webhook", "http://127.0.0.1:8090/hook"), ("report_webhook_auth", "basic user:password")]
      information = [("source_code", "https://github.com/simplex-chat/simplexmq"), ("admin_email", "admin@example.org"), ("complaints_email", "abuse@example.org")]
      ini' = ini {iniSections = HM.insert "TRANSPORT" transport $ HM.insert "WEB" web $ HM.insert "INFORMATION" information (iniSections ini)}
  writeIniFile iniFile ini'

  Right ini_ <- readIniFile iniFile
  lookupValue "WEB" "https" ini_ `shouldBe` Right "5223"

  g <- C.newRandom
  (rId, qr) <- testNewQueueRecData g QMContact Nothing
  createDirectoryIfMissing True logPath
  sl <- openWriteStoreLog False $ logPath <> "/smp-server-store.log"
  mapM_
    (writeStoreLogRecord sl)
    [ CreateQueue rId qr,
      CreateReport 1 False QueueReport {reason = Nothing, comment = "", reportedAt = RoundedSystemTime 1000, fromAdmin = False},
      SetReportedQueue $ newReportedQueue 1 rId qr testContactLink RSNew $ RoundedSystemTime 1000,
      LinkReport 1 1
    ]
  closeStoreLog sl
  (receiver, calls) <- webhookReceiver []

  let smpServerCLI' = smpServerCLI_ SMPWeb.smpGenerateSite serveStaticFiles attachStaticFiles (Just $ reportsHtml embeddedContent)
  let server = capture_ (withArgs ["start"] $ smpServerCLI' cfgPath logPath `catchAny` print)
      withServer test = withReceiverSocket 8090 $ \s -> withReceiver s receiver $ bracket (async server) cancel test
  withServer $ \_t -> do
    threadDelay 1000000
    nextCall calls `shouldReturn` webhookCall (reportJson 1 "other" "" False "1970-01-01T00:16:40Z" [linkJson testContactLink])
    html <- BL.readFile $ webPath <> "/index.html"

    -- "external" CA signing HTTP credentials
    caHTTP <- loadFileFingerprint "tests/fixtures/web_ca.crt"
    manager <- H1.newManager H1.defaultManagerSettings
    H1.responseBody <$> H1.httpLbs "http://127.0.0.1:8000" manager `shouldReturn` html
    logDebug "Plain HTTP works"

    threadDelay 2000000

    reportPage <- H1.httpLbs "http://127.0.0.1:8000/report" manager
    H1.responseStatus reportPage `shouldBe` N.ok200
    BL.toStrict (H1.responseBody reportPage) `shouldSatisfy` (">Report a link</h1>" `B.isInfixOf`)
    BL.toStrict (H1.responseBody reportPage) `shouldSatisfy` ("mailto:abuse@example.org" `B.isInfixOf`)
    adminPage <- H1.httpLbs "http://127.0.0.1:8000/admin?token=test-page_token-1" manager
    H1.responseStatus adminPage `shouldBe` N.ok200
    BL.toStrict (H1.responseBody adminPage) `shouldSatisfy` ("/media/admin.js" `B.isInfixOf`)
    forM_ ["/media/admin.js", "/media/report.js", "/media/theme.js", "/media/reports.css"] $ \path ->
      H1.parseRequest ("http://127.0.0.1:8000" <> path) >>= (`H1.httpLbs` manager) >>= (`shouldBe` N.ok200) . H1.responseStatus
    noToken <- H1.httpLbs "http://127.0.0.1:8000/admin" manager
    unknownPage <- H1.httpLbs "http://127.0.0.1:8000/unknown" manager
    H1.responseStatus noToken `shouldBe` N.notFound404
    H1.responseStatus unknownPage `shouldBe` N.notFound404
    H1.responseBody noToken `shouldBe` H1.responseBody unknownPage
    logDebug "Report pages work"

    let cfgHttp = defaultTransportClientConfig {clientALPN = Just ["h2", "http/1.1"], useSNI = True}
    runTLSTransportClient defaultSupportedParamsHTTPS Nothing cfgHttp Nothing "localhost" "5223" (Just caHTTP) $ \tls -> do
      tlsALPN tls `shouldBe` Just "http/1.1"
      case getCerts tls of
        X.Certificate {X.certPubKey = X.PubKeyRSA rsa} : _ca -> RSA.public_size rsa `shouldBe` 512
        leaf : _ -> error $ "Unexpected leaf cert: " <> show leaf
        [] -> error "Empty chain"

      getIndexHTTP11 tls `shouldReturn` html
      getHTTP11 tls "/report"
    runTLSTransportClient defaultSupportedParamsHTTPS Nothing cfgHttp Nothing "localhost" "5223" (Just caHTTP) $ \tls -> do
      tlsALPN tls `shouldBe` Just "http/1.1"
      let h2cfg = HC.defaultHTTP2ClientConfig {HC.connTimeout = 1000000}
      bracket (either (error . show) pure =<< HC.attachHTTP2Client h2cfg "localhost" "5223" mempty 65536 tls) HC.closeHTTP2Client $ \h2 -> do
        let req = H2.requestNoBody "GET" "/" []
        HC.sendRequest h2 req (Just 1000000) >>= \case
          Left _ -> pure ()
          Right _ -> expectationFailure "served over HTTP/2"
    logDebug "Combined HTTPS works"

    -- "local" CA signing SMP credentials
    caSMP <- loadFileFingerprint (cfgPath <> "/ca.crt")
    let cfgSmp = defaultTransportClientConfig {clientALPN = Just ["smp/1"], useSNI = False}
    runTLSTransportClient defaultSupportedParams Nothing cfgSmp Nothing "localhost" "5223" (Just caSMP) $ \tls -> do
      tlsALPN tls `shouldBe` Just "smp/1"
      case getCerts tls of
        X.Certificate {X.certPubKey = X.PubKeyEd25519 _k} : _ca -> print _ca -- pure ()
        leaf : _ -> error $ "Unexpected leaf cert: " <> show leaf
        [] -> error "Empty chain"
      runRight_ . void $ smpClientHandshake tls Nothing caSMP supportedClientSMPRelayVRange False Nothing
    logDebug "Combined SMP works"
  where
    getCerts :: TLS 'TClient -> [X.Certificate]
    getCerts tls =
      let X.CertificateChain cc = tlsPeerCert tls
       in map (X.signedObject . X.getSigned) cc
    getIndexHTTP11 :: TLS 'TClient -> IO BL.ByteString
    getIndexHTTP11 tls = do
      getHTTP11 tls "/"
      [len] <- mapMaybe (B.stripPrefix "Content-Length: ") <$> getHeaders
      BL.fromStrict <$> cGet tls (read $ B.unpack len)
      where
        getHeaders =
          getLn tls >>= \case
            "" -> pure []
            h -> (h :) <$> getHeaders
    getHTTP11 :: TLS 'TClient -> B.ByteString -> IO ()
    getHTTP11 tls path = do
      cPut tls $ "GET " <> path <> " HTTP/1.1\r\nHost: localhost\r\n\r\n"
      getLn tls `shouldReturn` "HTTP/1.1 200 OK"

testStaticSiteCertReload :: (HasCallStack, HasTestEnv) => IO ()
testStaticSiteCertReload = do
  copyWebCredential "web"
  race_ (runHTTPSServer staticSiteParams emptyApp) $ do
    threadDelay httpsServerStartWait
    testWebCredentialReload staticSitePort
    testWebCredentialReplaced staticSitePort "web_rsa2048" "web"
    testWebCredentialReplaced staticSitePort "web2" "web2"

testStaticSiteInvalidCredential :: (HasCallStack, HasTestEnv) => IO ()
testStaticSiteInvalidCredential = do
  copyWebCredential "web"
  writeFile (privateKeyFile testWebCredentials) ""
  runHTTPSServer staticSiteParams emptyApp `shouldThrow` (== CENoPrivateKey)

testStaticSiteKeyExchange :: (HasCallStack, HasTestEnv) => IO ()
testStaticSiteKeyExchange = do
  copyWebCredential "web"
  race_ (runHTTPSServer staticSiteParams emptyApp) $ do
    threadDelay httpsServerStartWait
    fp <- loadFileFingerprint "tests/fixtures/web_ca.crt"
    let connect groups = runTLSTransportClient defaultSupportedParamsHTTPS {TLS.supportedGroups = groups} Nothing defaultTransportClientConfig Nothing "localhost" staticSitePort (Just fp) keyExchange
    connect [TLS.X25519MLKEM768, TLS.X25519] `shouldReturn` Just (Just TLS.X25519, Just TLS.FullHandshake)
    connect [TLS.FFDHE2048] `shouldThrow` \case
      TLS.HandshakeFailed (TLS.Error_Protocol _ TLS.HandshakeFailure) -> True
      _ -> False
  where
    keyExchange :: TLS 'TClient -> IO (Maybe (Maybe TLS.Group, Maybe TLS.HandshakeMode13))
    keyExchange TLS {tlsContext} = fmap (\i -> (TLS.infoSupportedGroup i, TLS.infoTLS13HandshakeMode i)) <$> TLS.contextGetInformation tlsContext

httpsServerStartWait :: Int
httpsServerStartWait = 1000000

staticSitePort :: HasTestEnv => ServiceName
staticSitePort = testServerPort 9

staticSiteParams :: HasTestEnv => WebHttpsParams
staticSiteParams =
  WebHttpsParams
    { port = read staticSitePort,
      cert = certificateFile testWebCredentials,
      key = privateKeyFile testWebCredentials,
      checkCredential = checkHTTPSCredentials,
      credentialCheckInterval = testCredentialCheckInterval
    }

emptyApp :: Application
emptyApp _ respond = respond $ responseLBS N.ok200 [] ""

testStartRejectedWebCertificate :: (HasCallStack, HasTestEnv) => IO ()
testStartRejectedWebCertificate = do
  copyWebCredential "web_rsa2048"
  ProcessResult {prStdout, prExitCode, prException} <-
    captureProcessResult . void . newEnv $ withServerCfg webServerCfg $ \cfg_ -> cfg_ {serverStoreCfg = SSCMemory Nothing}
  (prExitCode, show <$> prException) `shouldBe` (ExitFailure 1, Nothing)
  prStdout `shouldSatisfy` B.isInfixOf "Error: unsupported HTTPS credentials, required 4096-bit RSA\n"

testStartInvalidCredential :: (HasCallStack, HasTestEnv) => IO ()
testStartInvalidCredential = do
  writeFile (testPath "empty.key") ""
  ProcessResult {prStdout, prExitCode, prException} <-
    captureProcessResult . void . loadServerCredential $
      ServerCredentials {caCertificateFile = Nothing, certificateFile = fixtureFile "web" ".crt", privateKeyFile = testPath "empty.key"}
  (prExitCode, show <$> prException) `shouldBe` (ExitFailure 1, Nothing)
  prStdout `shouldBe` "invalid credential: no private key\n"

testStartInvalidAdminSettings :: (HasCallStack, HasTestEnv) => IO ()
testStartInvalidAdminSettings = do
  let iniFile = cfgPath <> "/smp-server.ini"
      tokenError = "Error: [WEB] admin_page_token must have 16 characters or more, only letters, digits, - and _\n"
  void $ capture_ $ withArgs ["init", "-y", "--accept-reports", "on", "--no-password", "--disable-store-log", "--web-path", webPath] $ smpServerCLI cfgPath logPath
  Right ini <- readIniFile iniFile
  forM_
    [ ([("admin_password", "15 characters..")], "Error: [WEB] admin_password must have 16 characters or more\n"),
      ([("admin_page_token", "15-characters--")], tokenError),
      ([("admin_page_token", "prohibited/character")], tokenError),
      ([("report_webhook", "not a url")], "Error: [WEB] report_webhook: not an absolute URI\n"),
      ([("report_webhook", "ftp://hooks.example.com/smp")], "Error: [WEB] report_webhook: scheme must be http or https\n"),
      ([("report_webhook", "https://hooks.example.com:/smp")], "Error: [WEB] report_webhook: empty port\n"),
      ([("report_webhook", "https://user:password@hooks.example.com/smp")], "Error: [WEB] report_webhook: userinfo (user:pass@) not allowed; put credentials in the auth setting\n"),
      ([("report_webhook", "http://hooks.example.com/smp"), ("report_webhook_auth", "basic user:password")], "Error: [WEB] report_webhook: http with the auth setting on a non-loopback host not allowed"),
      ([("report_webhook", "https://hooks.example.com/smp"), ("report_webhook_auth", "basic user")], "Error: [WEB] report_webhook_auth: basic auth expects user:password\n"),
      ([("report_webhook_auth", "basic user:password")], "Error: [WEB] report_webhook_auth is set without report_webhook\n")
    ]
    $ \(settings, message) -> do
      let web = [("http", "8000"), ("static_path", T.pack webPath)] <> settings
      writeIniFile iniFile ini {iniSections = HM.insert "WEB" web $ iniSections ini}
      ProcessResult {prStdout, prExitCode, prException} <-
        captureProcessResult . withArgs ["start"] $
          smpServerCLI_ SMPWeb.smpGenerateSite serveStaticFiles attachStaticFiles (Just $ reportsHtml embeddedContent) cfgPath logPath
      (prExitCode, show <$> prException) `shouldBe` (ExitFailure 1, Nothing)
      prStdout `shouldSatisfy` B.isInfixOf message

smpCloudScriptsDisableWeb :: HasCallStack => IO ()
smpCloudScriptsDisableWeb = do
  linode <- readFile "scripts/smp-server-linode.sh"
  digitalOceanInit <-
    readFile "scripts/smp-server-digitalocean-droplet/files/opt/simplex/initialize_server.sh"
  digitalOceanLogin <-
    readFile "scripts/smp-server-digitalocean-droplet/files/opt/simplex/on_login.sh"
  linode `shouldSatisfy` ("init_opts+=(--disable-web)" `isInfixOf`)
  linode `shouldSatisfy` ("web.crt" `isInfixOf`)
  linode `shouldSatisfy` ("web.key" `isInfixOf`)
  linode `shouldSatisfy` ("uncomment WEB https/cert/key" `isInfixOf`)
  digitalOceanInit
    `shouldSatisfy` ("smp-server init -l --disable-web --ip $ip_address" `isInfixOf`)
  digitalOceanLogin `shouldSatisfy` ("web.crt" `isInfixOf`)
  digitalOceanLogin `shouldSatisfy` ("web.key" `isInfixOf`)
  digitalOceanLogin `shouldSatisfy` ("uncomment WEB https/cert/key" `isInfixOf`)

#if defined(dbServerPostgres)
createNtfSchema :: PSQL.ConnectInfo -> DBOpts -> IO ()
createNtfSchema connInfo DBOpts {schema} = do
  db <- PSQL.connect connInfo
  void $ PSQL.execute_ db $ Query $ "CREATE SCHEMA " <> schema
  PSQL.close db

ntfServerTest :: HasTestEnv => Bool -> IO ()
ntfServerTest storeLog = do
  capture_ (withArgs (["init", "--database=" <> B.unpack ntfTestServerDBConnstr] <> ["--disable-store-log" | not storeLog]) $ ntfServerCLI ntfCfgPath ntfLogPath)
    >>= (`shouldSatisfy` (("Server initialized, you can modify configuration in " <> ntfCfgPath <> "/ntf-server.ini") `isPrefixOf`))
  Right ini <- readIniFile $ ntfCfgPath <> "/ntf-server.ini"
  lookupValue "STORE_LOG" "enable" ini `shouldBe` Right (if storeLog then "on" else "off")
  lookupValue "STORE_LOG" "log_stats" ini `shouldBe` Right "off"
  lookupValue "TRANSPORT" "port" ini `shouldBe` Right "443"
  lookupValue "TRANSPORT" "websockets" ini `shouldBe` Right "off"
  doesFileExist (ntfCfgPath <> "/ca.key") `shouldReturn` True
  r <- lines <$> capture_ (withArgs ["start"] $ (100000 `timeout` ntfServerCLI ntfCfgPath ntfLogPath) `catchAll_` pure (Just ()))
  r `shouldContain` ["SMP notifications server v" <> simplexmqVersionCommit]
  r `shouldContain` (if storeLog then ["Store log: " <> ntfLogPath <> "/ntf-server-store.log"] else ["Store log disabled."])
  r `shouldContain` ["Serving NTF protocol on port 443 (TLS)..."]
  r `shouldNotSatisfy` any (B.unpack ntfTestServerDBConnstr `isInfixOf`)
  capture_ (withStdin "Y" . withArgs ["delete"] $ ntfServerCLI ntfCfgPath ntfLogPath)
    >>= (`shouldSatisfy` ("WARNING: deleting the server will make all queues inaccessible" `isPrefixOf`))
  doesFileExist (cfgPath <> "/ca.key") `shouldReturn` False
#endif

xftpServerTest :: HasTestEnv => Bool -> IO ()
xftpServerTest storeLog = do
  capture_ (withArgs (["init", "-p", testDir, "-q", "10gb"] <> ["--disable-store-log" | not storeLog]) $ xftpServerCLI fileCfgPath fileLogPath)
    >>= (`shouldSatisfy` (("Server initialized, you can modify configuration in " <> fileCfgPath <> "/file-server.ini") `isPrefixOf`))
  Right ini <- readIniFile $ fileCfgPath <> "/file-server.ini"
  lookupValue "STORE_LOG" "enable" ini `shouldBe` Right (if storeLog then "on" else "off")
  lookupValue "STORE_LOG" "log_stats" ini `shouldBe` Right "off"
  lookupValue "TRANSPORT" "port" ini `shouldBe` Right "443"
  doesFileExist (fileCfgPath <> "/ca.key") `shouldReturn` True
  r <- lines <$> capture_ (withArgs ["start"] $ (100000 `timeout` xftpServerCLI fileCfgPath fileLogPath) `catchAll_` pure (Just ()))
  r `shouldContain` ["SimpleX XFTP server v" <> simplexmqVersionCommit]
  r `shouldContain` (if storeLog then ["Store log: " <> fileLogPath <> "/file-server-store.log"] else ["Store log disabled."])
  r `shouldContain` ["Listening on port 443..."]
  capture_ (withStdin "Y" . withArgs ["delete"] $ xftpServerCLI fileCfgPath fileLogPath)
    >>= (`shouldSatisfy` ("WARNING: deleting the server will make all queues inaccessible" `isPrefixOf`))
  doesFileExist (cfgPath <> "/ca.key") `shouldReturn` False
