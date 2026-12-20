{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DuplicateRecordFields #-}
{-# LANGUAGE ExplicitNamespaces #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}

module ReportsTests (reportsTests) where

import AgentTests.FunctionalAPITests (runRight, withAgent)
import qualified Codec.Compression.Zstd as Z1
import Control.Concurrent (threadDelay)
import Control.Monad
import Data.ByteString.Char8 (ByteString)
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy.Char8 as LB
import qualified Data.ByteString.Short as SB
import Data.Either (isLeft)
import Data.Int (Int64)
import qualified Data.Map.Strict as M
import Data.Maybe (isJust, maybeToList)
import Data.Text (Text)
import Data.Text.Encoding (encodeUtf8)
import qualified Network.HTTP.Client as H1
import qualified Network.HTTP.Types as N
import Network.Wai (responseLBS)
import Network.Wai.Handler.Warp (testWithApplication)
import SMPAgentClient (agentCfg, initAgentServers, testDB, testSMPServer)
import SMPClient (AServerConfig (..), cfg, serverBracket, testPort)
import Simplex.Messaging.Agent (AgentClient, createConnection)
import Simplex.Messaging.Agent.Protocol (AConnShortLink (..), ConnShortLink (..), CreatedConnLink (..), LinkKey (..), SConnectionMode (..), ShortLinkScheme (..), UserConnLinkData (..), UserContactData (..), UserLinkData (..))
import Simplex.Messaging.Client (data NRMInteractive)
import Simplex.Messaging.Compression (compressionLevel)
import qualified Simplex.Messaging.Crypto.Ratchet as CR
import Simplex.Messaging.Encoding.String
import Simplex.Messaging.Protocol (BlockingInfo (..), BlockingReason (..), EntityId (..), SubscriptionMode (..))
import Simplex.Messaging.Server (runSMPServerEnv)
import Simplex.Messaging.Server.Env.STM (Env, ServerConfig (..), msgStore, newEnv)
import Simplex.Messaging.Server.MsgStore.Types (MsgStoreClass)
import Simplex.Messaging.Server.QueueStore (ServerEntityStatus (..))
import Simplex.Messaging.Server.Reports
import Simplex.Messaging.Server.Web (EmbeddedContent (..))
import Simplex.Messaging.Server.Web.Reports
import Simplex.Messaging.SystemTime
import Simplex.Messaging.Transport (TLS, transport)
import Simplex.Messaging.Util (safeDecodeUtf8, tshow)
import Test.Hspec hiding (fit, it)
import UnliftIO.Exception (bracket)
import Util
import Web.Embedded (embeddedContent)

reportsTests :: Spec
reportsTests = do
  describe "Report log" $
    it "should encode and parse records" testRecordEncoding
  describe "Report store" $ do
    it "should move links between lists" testLinkLists
    it "should keep reports, their count and status after restart" testStoreRestart
    it "should refuse new links above the limit of pending links" testPendingLimit
  describe "Reports on server" $ do
    it "should read link content" testLinkContent
    it "should accept reports and process admin commands" testAdminCommands
    it "should serve report and admin pages" testPages

testAdminPassword :: ByteString
testAdminPassword = "test admin password"

testLink :: HasTestEnv => Int -> AConnShortLink
testLink n = ACSL SCMInvitation $ CSLInvitation SLSServer testSMPServer (EntityId $ SB.toShort $ "link " <> B.pack (show n)) (LinkKey "link key")

linkReport :: Maybe BlockingReason -> Text -> Int64 -> LinkReport
linkReport reason comment t = LinkReport {reason, comment, reportedAt = RoundedSystemTime t}

seconds :: Int64 -> SystemSeconds
seconds = RoundedSystemTime

withReportStore :: HasTestEnv => (ReportStore -> IO a) -> IO a
withReportStore = bracket (newReportStore $ testPath "smp-server-reports.log") closeReportStore

linkStatusOf :: ReportStore -> AConnShortLink -> IO (Maybe LinkStatus)
linkStatusOf rs l = fmap linkStatus <$> getReportedLink rs (shortLinkId l)

reportComments :: [LinkReport] -> [Text]
reportComments = map (\LinkReport {comment} -> comment)

testRecordEncoding :: HasTestEnv => IO ()
testRecordEncoding = do
  let l = testLink 1
      records =
        [ RLReport l $ linkReport (Just BRSpam) "spam" 1000,
          RLReport l $ linkReport (Just BRContent) "" 1001,
          RLReport l $ linkReport Nothing "quote \" newline \n unicode \1076 spaces  " 1002,
          RLStatus l LSNew (seconds 1003),
          RLStatus l LSReview (seconds 1004),
          RLStatus l (LSBlocked BRSpam) (seconds 1005),
          RLStatus l (LSBlocked BRContent) (seconds 1006),
          RLStatus l LSDismissed (seconds 1007),
          RLStatus l LSUnblocked (seconds 1008),
          RLCount l 25,
          RLDelete (shortLinkId l)
        ]
  forM_ records $ \r -> do
    strDecode (strEncode r) `shouldBe` Right r
    strEncode r `shouldSatisfy` B.notElem '\n'
  strEncode (RLStatus l (LSBlocked BRContent) (seconds 1006)) `shouldBe` "status " <> strEncode l <> " blocked=content 1006"
  strEncode (RLReport l $ linkReport Nothing "a \"b\"" 1002) `shouldBe` "report " <> strEncode l <> " other 1002 \"a \\\"b\\\"\""
  (strDecode "report unknown" :: Either String ReportLogRecord) `shouldSatisfy` isLeft

testLinkLists :: HasTestEnv => IO ()
testLinkLists = withReportStore $ \rs -> do
  let l1 = testLink 1
      l2 = testLink 2
      lists = M.map (map fst) <$> getReportedLinks rs
  addReport rs l1 (linkReport (Just BRSpam) "first" 1000) `shouldReturn` True
  addReport rs l1 (linkReport Nothing "second" 1001) `shouldReturn` True
  addReport rs l2 (linkReport (Just BRContent) "" 1002) `shouldReturn` True
  lists `shouldReturn` M.fromList [(LLNew, [shortLinkId l2, shortLinkId l1])]
  Just ReportedLink {linkStatus = LSNew, statusAt, reportCount = 2, reports} <- getReportedLink rs (shortLinkId l1)
  statusAt `shouldBe` seconds 1000
  reportComments reports `shouldBe` ["second", "first"]
  setLinkStatus rs l1 LSReview (seconds 1010)
  setLinkStatus rs l2 (LSBlocked BRContent) (seconds 1011)
  lists `shouldReturn` M.fromList [(LLReview, [shortLinkId l1]), (LLBlocked, [shortLinkId l2])]
  setLinkStatus rs l1 LSDismissed (seconds 1020)
  setLinkStatus rs l2 LSUnblocked (seconds 1021)
  lists `shouldReturn` M.fromList [(LLProcessed, [shortLinkId l2, shortLinkId l1])]
  addReport rs l1 (linkReport (Just BRSpam) "again" 1030) `shouldReturn` True
  Just ReportedLink {linkStatus = LSNew, statusAt = statusAt', reportCount = 3} <- getReportedLink rs (shortLinkId l1)
  statusAt' `shouldBe` seconds 1030
  lists `shouldReturn` M.fromList [(LLNew, [shortLinkId l1]), (LLProcessed, [shortLinkId l2])]
  deleteReportedLink rs (shortLinkId l1)
  linkStatusOf rs l1 `shouldReturn` Nothing
  lists `shouldReturn` M.fromList [(LLProcessed, [shortLinkId l2])]

testStoreRestart :: HasTestEnv => IO ()
testStoreRestart = do
  let l1 = testLink 1
      l2 = testLink 2
      l3 = testLink 3
      l4 = testLink 4
  withReportStore $ \rs -> do
    forM_ [1 .. 25] $ \i -> addReport rs l1 (linkReport (Just BRSpam) (tshow i) (1000 + i)) `shouldReturn` True
    addReport rs l2 (linkReport (Just BRContent) "blocked link" 2000) `shouldReturn` True
    setLinkStatus rs l2 (LSBlocked BRContent) (seconds 2001)
    setLinkStatus rs l3 (LSBlocked BRSpam) (seconds 2002)
    addReport rs l4 (linkReport Nothing "deleted link" 2003) `shouldReturn` True
    deleteReportedLink rs (shortLinkId l4)
  replicateM_ 2 $ withReportStore $ \rs -> do
    Just ReportedLink {linkStatus = LSNew, statusAt, reportCount = 25, reports} <- getReportedLink rs (shortLinkId l1)
    statusAt `shouldBe` seconds 1001
    length reports `shouldBe` maxStoredReports
    reportComments reports `shouldBe` map tshow [25 :: Int64, 24 .. 6]
    Just ReportedLink {linkStatus = LSBlocked BRContent, statusAt = statusAt2, reportCount = 1, reports = reports2} <- getReportedLink rs (shortLinkId l2)
    statusAt2 `shouldBe` seconds 2001
    reportComments reports2 `shouldBe` ["blocked link"]
    Just ReportedLink {linkStatus = LSBlocked BRSpam, reportCount = 0, reports = []} <- getReportedLink rs (shortLinkId l3)
    linkStatusOf rs l4 `shouldReturn` Nothing

testPendingLimit :: HasTestEnv => IO ()
testPendingLimit = withReportStore $ \rs -> do
  let r = linkReport (Just BRSpam) "" 1000
  forM_ [1 .. maxPendingLinks] $ \i -> addReport rs (testLink i) r `shouldReturn` True
  addReport rs (testLink 0) r `shouldReturn` False
  linkStatusOf rs (testLink 0) `shouldReturn` Nothing
  addReport rs (testLink 1) r `shouldReturn` True
  setLinkStatus rs (testLink 1) LSReview (seconds 1001)
  addReport rs (testLink 0) r `shouldReturn` False
  setLinkStatus rs (testLink 1) LSDismissed (seconds 1002)
  addReport rs (testLink 0) r `shouldReturn` True
  linkStatusOf rs (testLink 0) `shouldReturn` Just LSNew

withReportsServer :: HasTestEnv => (forall s. MsgStoreClass s => Env s -> ReportsWeb -> IO a) -> IO a
withReportsServer test = case cfg of
  ASrvCfg _ _ cfg' -> do
    env <- newEnv cfg' {transports = [(testPort, transport @TLS, False)], dailyBlockQueueQuota = 3}
    withReportStore $ \rs -> do
      w <- newReportsWeb (reportsHtml embeddedContent) (Just testAdminPassword) rs
      serverBracket (\started -> runSMPServerEnv started env Nothing) (threadDelay 10000) $ \_ -> test env w

withLinkAgent :: HasTestEnv => (AgentClient -> IO a) -> IO a
withLinkAgent = withAgent 1 agentCfg initAgentServers testDB

createContactLink :: AgentClient -> ByteString -> IO AConnShortLink
createContactLink a d = do
  let linkData = UserContactLinkData UserContactData {direct = True, owners = [], relays = [], userData = UserLinkData d, ratchetKeys = Nothing}
  (_, CCLink _ (Just sl)) <- runRight $ createConnection a NRMInteractive 1 True True SCMContact (Just linkData) Nothing CR.IKPQOn False SMSubscribe
  pure $ ACSL SCMContact sl

createInvitationLink :: AgentClient -> ByteString -> IO AConnShortLink
createInvitationLink a d = do
  (_, CCLink _ (Just sl)) <- runRight $ createConnection a NRMInteractive 1 True True SCMInvitation (Just $ UserInvLinkData $ UserLinkData d) Nothing CR.IKUsePQ False SMSubscribe
  pure $ ACSL SCMInvitation sl

contactData :: ByteString
contactData = "{\"profile\":{\"displayName\":\"alice\",\"fullName\":\"Alice <A>\",\"shortDescr\":\"Short description\",\"image\":\"data:image/png;base64,iVBORw0KGgo=\"},\"message\":{\"type\":\"text\",\"text\":\"Welcome message\"},\"business\":false}"

contactContent :: LinkContent
contactContent =
  LinkContent
    { displayName = "alice",
      fullName = "Alice <A>",
      description = Just "Short description",
      image = Just "data:image/png;base64,iVBORw0KGgo=",
      message = Just "Welcome message"
    }

groupData :: ByteString
groupData = "{\"groupProfile\":{\"displayName\":\"team\",\"fullName\":\"\",\"description\":\"Group description\",\"image\":\"https://example.com/image.png\"},\"publicGroupData\":null}"

groupContent :: LinkContent
groupContent = LinkContent {displayName = "team", fullName = "", description = Just "Group description", image = Nothing, message = Nothing}

longDescription :: Text
longDescription = tshow [1 :: Int .. 200]

compressedData :: ByteString
compressedData = B.cons 'X' $ Z1.compress compressionLevel json
  where
    json = "{\"relayProfile\":{\"displayName\":\"relay\",\"description\":\"" <> encodeUtf8 longDescription <> "\"}}"

testLinkContent :: HasTestEnv => IO ()
testLinkContent = withReportsServer $ \env _ -> withLinkAgent $ \a -> do
  let contentOf l =
        getLinkState (msgStore env) l >>= \case
          Right LinkState {content} -> pure content
          Left e -> error $ show e
  (contentOf =<< createContactLink a contactData) `shouldReturn` Right contactContent
  (contentOf =<< createInvitationLink a contactData) `shouldReturn` Right contactContent
  (contentOf =<< createContactLink a groupData) `shouldReturn` Right groupContent
  (contentOf =<< createContactLink a compressedData) `shouldReturn` Right LinkContent {displayName = "relay", fullName = "", description = Just longDescription, image = Nothing, message = Nothing}
  (contentOf =<< createContactLink a "not json") >>= (`shouldSatisfy` isLeft)
  getLinkState (msgStore env) (testLink 1) >>= (`shouldSatisfy` isLeft)

queueStatusOf :: MsgStoreClass s => s -> AConnShortLink -> IO ServerEntityStatus
queueStatusOf st l =
  getLinkState st l >>= \case
    Right LinkState {queueStatus} -> pure queueStatus
    Left e -> error $ show e

testAdminCommands :: HasTestEnv => IO ()
testAdminCommands = withReportsServer $ \env w -> withLinkAgent $ \a -> do
  let st = msgStore env
      rs = reportStore w
      sendReport l reason = processReport rs st ReportRequest {link = l, reason, comment = "comment"}
      admin = processAdminCommand w env
      blocked reason = EntityBlocked BlockingInfo {reason, notice = Nothing}
  contact <- createContactLink a contactData
  inv <- createInvitationLink a contactData
  sendReport contact (Just BRSpam) `shouldReturn` RRAccepted
  sendReport contact Nothing `shouldReturn` RRAccepted
  Just ReportedLink {linkStatus = LSNew, reportCount = 2, reports = [LinkReport {reason = Nothing}, LinkReport {reason = Just BRSpam}]} <- getReportedLink rs (shortLinkId contact)
  admin Nothing (ACReview contact) `shouldReturn` ARError AESession
  admin (Just "unknown token") (ACReview contact) `shouldReturn` ARError AESession
  admin Nothing (ACLogin "wrong password") `shouldReturn` ARError AELogin
  ARLoggedIn token <- admin Nothing (ACLogin testAdminPassword)
  let cmd = admin (Just token)
  cmd (ACUnblock contact) `shouldReturn` ARError (AEStatus $ Just LSNew)
  cmd (ACReview contact) `shouldReturn` ARLinkStatus LSReview
  cmd (ACReview contact) `shouldReturn` ARError (AEStatus $ Just LSReview)
  cmd (ACBlock contact BRContent) `shouldReturn` ARLinkStatus (LSBlocked BRContent)
  queueStatusOf st contact `shouldReturn` blocked BRContent
  sendReport contact (Just BRSpam) `shouldReturn` RRBlocked BRContent
  cmd (ACBlock contact BRSpam) `shouldReturn` ARError (AEStatus $ Just $ LSBlocked BRContent)
  cmd (ACDismiss contact) `shouldReturn` ARError (AEStatus $ Just $ LSBlocked BRContent)
  cmd (ACDelete contact) `shouldReturn` ARError (AEStatus $ Just $ LSBlocked BRContent)
  cmd (ACUnblock contact) `shouldReturn` ARLinkStatus LSUnblocked
  queueStatusOf st contact `shouldReturn` EntityActive
  cmd (ACDismiss contact) `shouldReturn` ARError (AEStatus $ Just LSUnblocked)
  sendReport contact Nothing `shouldReturn` RRAccepted
  linkStatusOf rs contact `shouldReturn` Just LSNew
  cmd (ACDismiss contact) `shouldReturn` ARLinkStatus LSDismissed
  cmd (ACDelete contact) `shouldReturn` ARLinkDeleted
  linkStatusOf rs contact `shouldReturn` Nothing
  cmd (ACDelete contact) `shouldReturn` ARError AENotFound
  cmd (ACReview contact) `shouldReturn` ARError AENotFound
  cmd (ACBlock inv BRSpam) `shouldReturn` ARLinkStatus (LSBlocked BRSpam)
  queueStatusOf st inv `shouldReturn` blocked BRSpam
  sendReport (testLink 1) Nothing `shouldReturn` RRNotHosted
  cmd (ACBlock (testLink 1) BRSpam) `shouldReturn` ARError AENotFound
  cmd (ACBlock contact BRSpam) `shouldReturn` ARLinkStatus (LSBlocked BRSpam)
  group <- createContactLink a groupData
  cmd (ACBlock group BRSpam) `shouldReturn` ARError (AEQuota 3)
  queueStatusOf st group `shouldReturn` EntityActive
  linkStatusOf rs group `shouldReturn` Nothing
  admin (Just token) ACLogout `shouldReturn` ARLoggedOut
  cmd (ACReview inv) `shouldReturn` ARError AESession

testPages :: HasTestEnv => IO ()
testPages = withReportsServer $ \env w -> withLinkAgent $ \a -> do
  contact <- createContactLink a contactData
  let app = reportsMiddleware w env $ \_ respond -> respond $ responseLBS N.notFound404 [] "static file"
      linkStr = strEncode contact
      linkHtml = encodeUtf8 $ escapeHtml $ safeDecodeUtf8 linkStr
      linkQuery = "/report?link=" <> N.urlEncode True linkStr
  testWithApplication (pure app) $ \port -> do
    manager <- H1.newManager H1.defaultManagerSettings
    let request path headers = do
          req <- H1.parseRequest $ "http://127.0.0.1:" <> show port <> B.unpack path
          pure req {H1.requestHeaders = headers, H1.redirectCount = 0}
        get path cookie = request path [("Cookie", c) | c <- maybeToList cookie] >>= (`H1.httpLbs` manager)
        origin = "http://127.0.0.1:" <> B.pack (show port)
        post path cookie params = do
          req <- request path (("Origin", origin) : [("Cookie", c) | c <- maybeToList cookie])
          H1.httpLbs (H1.urlEncodedBody params req) manager

    r1 <- get "/index.html" Nothing
    H1.responseStatus r1 `shouldBe` N.notFound404
    H1.responseBody r1 `shouldBe` "static file"

    r2 <- get "/report" Nothing
    H1.responseStatus r2 `shouldBe` N.ok200
    r2 `bodyContains` ">Report a link</h1>"
    r2 `bodyContains` "<input class=\"reports-input\" id=\"link\" name=\"link\" required>"
    lookup "Content-Security-Policy" (H1.responseHeaders r2) `shouldSatisfy` isJust

    r3 <- get linkQuery Nothing
    H1.responseStatus r3 `shouldBe` N.ok200
    r3 `bodyContains` linkHtml
    r3 `bodyContains` "value=\"spam\""
    r3 `bodyContains` "value=\"other\""
    r3 `bodyLacks` "alice"

    r4 <- get "/report?link=https%3A%2F%2Fexample.com" Nothing
    H1.responseStatus r4 `shouldBe` N.badRequest400
    r4 `bodyContains` "This is not a SimpleX short link."

    let reportParams = [("link", linkStr), ("reason", "spam"), ("comment", "<script>alert(1)</script>")]
    forbidden <- request "/report" [("Origin", "https://example.com")] >>= (`H1.httpLbs` manager) . H1.urlEncodedBody reportParams
    H1.responseStatus forbidden `shouldBe` N.forbidden403
    plain <- request "/report" [("Content-Type", "text/plain")] >>= \req -> H1.httpLbs req {H1.method = "POST", H1.requestBody = H1.RequestBodyBS "link=x"} manager
    H1.responseStatus plain `shouldBe` N.unsupportedMediaType415
    noReason <- post "/report" Nothing [("link", linkStr)]
    H1.responseStatus noReason `shouldBe` N.badRequest400
    noReason `bodyContains` "Choose a reason."
    linkStatusOf (reportStore w) contact `shouldReturn` Nothing
    r5 <- post "/report" Nothing reportParams
    H1.responseStatus r5 `shouldBe` N.ok200
    r5 `bodyContains` "Thank you for your report, we will review it and act as appropriate."
    linkStatusOf (reportStore w) contact `shouldReturn` Just LSNew
    r6 <- post "/report" Nothing [("link", strEncode $ testLink 1), ("reason", "other")]
    H1.responseStatus r6 `shouldBe` N.notFound404
    r6 `bodyContains` "This link is not hosted on this server."

    r7 <- get "/admin" Nothing
    H1.responseStatus r7 `shouldBe` N.ok200
    r7 `bodyContains` "name=\"password\""
    wrongLogin <- post "/admin" Nothing [("command", "login"), ("password", "wrong password")]
    H1.responseStatus wrongLogin `shouldBe` N.forbidden403
    wrongLogin `bodyContains` "Wrong password."
    login <- post "/admin" Nothing [("command", "login"), ("password", testAdminPassword)]
    H1.responseStatus login `shouldBe` N.seeOther303
    lookup "Location" (H1.responseHeaders login) `shouldBe` Just "/admin"
    Just setCookie <- pure $ lookup "Set-Cookie" (H1.responseHeaders login)
    setCookie `shouldSatisfy` ("smp_admin=" `B.isPrefixOf`)
    setCookie `shouldSatisfy` ("; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=43200" `B.isSuffixOf`)
    let cookie = Just $ B.takeWhile (/= ';') setCookie

    r8 <- get "/admin" cookie
    H1.responseStatus r8 `shouldBe` N.ok200
    r8 `bodyContains` "New (1)"
    r8 `bodyContains` linkHtml
    r8 `bodyContains` "&lt;script&gt;alert(1)&lt;/script&gt;"
    r8 `bodyLacks` "<script>alert"
    r8 `bodyContains` "alice (Alice &lt;A&gt;)"
    r8 `bodyContains` "src=\"data:image/png;base64,iVBORw0KGgo=\""

    r9 <- get linkQuery cookie
    r9 `bodyContains` "alice (Alice &lt;A&gt;)"
    r9 `bodyContains` "value=\"block\""

    block <- post "/admin" cookie [("command", "block"), ("link", linkStr), ("reason", "content"), ("return", "link")]
    H1.responseStatus block `shouldBe` N.seeOther303
    lookup "Location" (H1.responseHeaders block) `shouldBe` Just linkQuery
    queueStatusOf (msgStore env) contact `shouldReturn` EntityBlocked BlockingInfo {reason = BRContent, notice = Nothing}

    r10 <- get linkQuery Nothing
    H1.responseStatus r10 `shouldBe` N.ok200
    r10 `bodyContains` ">Connection blocked</h1>"
    r10 `bodyContains` "Connection is blocked by server operator: Content violates conditions of use."
    r10 `bodyContains` "#preventing-server-abuse-without-compromising-e2e-encryption\">How it works</a>"
    r10 `bodyLacks` "value=\"spam\""

    r11 <- get "/admin?list=blocked" cookie
    r11 `bodyContains` "Blocked (1)"
    r11 `bodyContains` "value=\"unblock\""

    noSession <- post "/admin" Nothing [("command", "unblock"), ("link", linkStr)]
    H1.responseStatus noSession `shouldBe` N.seeOther303
    queueStatusOf (msgStore env) contact `shouldReturn` EntityBlocked BlockingInfo {reason = BRContent, notice = Nothing}

    logout <- post "/admin" cookie [("command", "logout")]
    H1.responseStatus logout `shouldBe` N.seeOther303
    lookup "Set-Cookie" (H1.responseHeaders logout) `shouldBe` Just "smp_admin=; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=0"
    r12 <- get "/admin" cookie
    r12 `bodyContains` "name=\"password\""
  where
    bodyContains r s = unless (s `B.isInfixOf` body r) $ expectationFailure $ "expected " <> show s <> " in:\n" <> B.unpack (body r)
    bodyLacks r s = when (s `B.isInfixOf` body r) $ expectationFailure $ "unexpected " <> show s <> " in:\n" <> B.unpack (body r)
    body = LB.toStrict . H1.responseBody
