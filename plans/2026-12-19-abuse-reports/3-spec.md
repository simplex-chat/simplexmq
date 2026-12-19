# Specification

The feature is one pull request. The web part, `apps/common/Web/`, is implemented with its mock server; the server part is the specification of its next steps.

## 1. Types

```haskell
data ReportReason = RRSpam | RRContent | RROther

data ReportedLink = ReportedLink
  { linkId :: LinkId,
    linkType :: ContactConnType,
    linkKey :: LinkKey
  }

data Report = Report
  { reportId :: Int64,
    linkId :: LinkId,
    reason :: ReportReason,
    comment :: Maybe Text,
    createdAt :: SystemSeconds,
    statusHash :: ByteString
  }

data LinkAction = LABlock | LAUnblock | LADismiss

data LinkDecision = LinkDecision
  { action :: LinkAction,
    lastReportId :: Int64,
    decidedBy :: ModeratorName,
    decidedAt :: SystemSeconds
  }

data DecisionRequest
  = DRBlock {reason :: BlockingReason, notice :: Maybe ClientNotice}
  | DRUnblock
  | DRDismiss

data ReportStatus
  = RSOpen
  | RSDecided {action :: LinkAction, decidedAt :: SystemSeconds}

data LinkList = LLOpen | LLBlocked | LLDismissed

data DestinationPattern
  = DPHost Text
  | DPDomain Text
  | DPRange (Word8, Word8, Word8, Word8) Word8

data BlockedDestination = BlockedDestination
  { destination :: DestinationPattern,
    reason :: BlockingReason,
    createdBy :: ModeratorName,
    createdAt :: SystemSeconds
  }

newtype ModeratorName = ModeratorName Text

data Moderator = Moderator
  { name :: ModeratorName,
    passwordHash :: ByteString
  }
```

- `ReportedLink.linkType` is `CCTGroup`, `CCTChannel` or `CCTContact`. The link key decrypts the link data, and the panel shows the link with the host of this server.
- `LinkAction` is the JSON string `block`, `unblock` or `dismiss`. `DecisionRequest` and `ReportStatus` use `taggedObjectJSON`; their constructors are records, so the fields are beside `type`.
- `DPHost` is a host name or an onion address. An IPv4 address is a `DPRange` with prefix 32, written without the prefix. `DPDomain` holds the domain of `*.domain` and matches its subdomains only. IPv6 addresses are refused with `invalidDestination`.
- `refused` of the API is a counter in memory per destination, reset on restart.

## 2. State machines

The list of a link is computed from its reports and its decision:

| Last decision | Report with an ID above the decision's `lastReportId` | List |
|---|---|---|
| none | any | open |
| any | yes | open |
| block | no | blocked |
| unblock | no | dismissed |
| dismiss | no | dismissed |

```
linkList(link) =
  case decision(link) of
    Nothing -> LLOpen
    Just d | lastReportId(link) > lastReportId d -> LLOpen
    Just d -> if action d == LABlock then LLBlocked else LLDismissed
```

Decisions:

| Request | Link not blocked | Link blocked |
|---|---|---|
| `DRBlock` | queue blocked with the reason and notice, counted against the quota | decision recorded; blocking info and quota unchanged ("Keep blocked") |
| `DRUnblock` | decision recorded | queue unblocked |
| `DRDismiss` | decision recorded | 400 `badRequest` |

Each decision sets `lastReportId` to the ID of the link's newest report.

Status of one report:

```
reportStatus(report) =
  case decision(link report) of
    Just d | reportId report <= lastReportId d -> RSDecided (action d) (decidedAt d)
    _ -> RSOpen
```

## 3. Flows

```mermaid
sequenceDiagram
  participant B as Browser
  participant W as smp-server web
  participant Q as Queue store
  participant R as Report store
  B->>W: POST /report/api/link {link}
  W->>Q: link data by link ID from contactShortLinkKdf
  W-->>B: hosted, otherServer or notFound
  B->>W: POST /report/api/reports {link, reason, comment}
  W->>R: reported link with its type and key, report with the hash of a random status token
  W-->>B: {statusToken}
  B->>W: POST /moderation/api/links/{id}/decision {block}
  W->>Q: blockQueue with BlockingInfo, within the daily quota
  W->>R: decision
  W-->>B: link detail
```

## 4. Protocol and API

### Web API

All requests and responses are JSON objects with the tag in `type`, as `taggedObjectJSON`. A POST requires `Content-Type: application/json`, a body of at most 64 KiB, and an `Origin` that is absent or equal to the request host; otherwise 415, 413 or 403 with `{"type": "badRequest"}`. An `Origin` of `null` is refused with 403.

| Method and path | Request | Response | Errors |
|---|---|---|---|
| POST /report/api/link | `{link}` | `hosted {linkType, linkData, blocked}`, `otherServer {host}`, `notFound` | 400 `invalidLink`, 400 `notReportable`, 429 `rateLimited {retryAfter}` |
| POST /report/api/reports | `{link, reason, comment}` | `accepted {statusToken}` | 400 `invalidLink`, `notReportable`, `otherServer {host}`, `badRequest`, 404 `notFound`, 429 `rateLimited {retryAfter}`, 503 `busy` |
| POST /report/api/status | `{statusToken}` | `status {reportedAt, decision: ReportStatus}` | 404 `notFound` |
| POST /moderation/api/login | `{name, password}` | `session {name, blocksToday, blockQuota}` | 401 `invalidLogin`, 429 `rateLimited {retryAfter}` |
| POST /moderation/api/logout | `{}` | `loggedOut` | |
| GET /moderation/api/session | | `session` | 401 `loginRequired` |
| GET /moderation/api/links?list= | | `links {counts {open, blocked, dismissed}, links [LinkSummary]}` | 401 `loginRequired`, 400 `badRequest` |
| GET /moderation/api/links/{linkId} | | `link {LinkSummary, comments [{reason, comment, createdAt}]}` | 401, 404 `notFound` |
| POST /moderation/api/links/{linkId}/decision | `DecisionRequest` | `link` | 401, 404, 400 `badRequest`, 409 `quotaReached {quota}` |
| GET /moderation/api/destinations | | `destinations {destinations [Destination]}` | 401 |
| POST /moderation/api/destinations | `{destination, reason}` | `destination` | 401, 400 `invalidDestination`, 409 `duplicate` |
| POST /moderation/api/destinations/delete | `{destination}` | `deleted` | 401, 404 |

Other paths under `/report/api/` and `/moderation/api/` are answered with 404 `notFound`, the panel paths after the session check.

`LinkSummary` is `{linkId, link, linkType, linkData, blockReason, list, reports {spam, content, other}, firstReportAt, lastReportAt, decision {action, decidedBy, decidedAt}}`.

- `linkId` is base64url. `link` is the short link with the host of this server.
- `linkData` is the decoded JSON of the link's user data, decompressed when it starts with `X`; the server does not read its fields.
- `blockReason` is the reason of the queue's current block, or null.
- Comments are the 50 newest. Times are ISO 8601 UTC.

Limits, as ini options of `[WEB]`:

| Option | Default |
|---|---|
| `report_rate_limit` | 10 reports per address per hour |
| `link_check_rate_limit` | 60 link checks per address per hour |
| `open_links_limit` | 10000 open links; a report about a link that is not open is refused with `busy` above it |
| `link_reports_limit` | 1000 reports per link; more are refused with `busy` |
| `moderators_file` | `moderators.txt` in the config folder; no panel without it |

### Sessions and pages

- The session cookie is `smp_moderation=<token>; Path=/moderation; HttpOnly; SameSite=Strict; Secure`. The token is 24 random bytes; sessions are kept in memory and end after 12 hours or at logout.
- After 10 failed logins from an address within an hour, logins from it are refused with `rateLimited`.
- Passwords in `moderators_file` are lines `name:<argon2id hash>`, written by `smp-server moderator add <name>`.
- The status token is 16 random bytes; `statusHash` is its SHA3-256. Reports are deleted 30 days after the decision that follows them, and a reported link with its last report.
- The report page, the panel and every API response have the header `Content-Security-Policy: default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self'; connect-src 'self'; form-action 'none'; frame-ancestors 'none'; base-uri 'none'`. Every static and API response has `X-Content-Type-Options: nosniff` and `Referrer-Policy: no-referrer`. The information page and the link pages, which have inline scripts, have no `Content-Security-Policy`.
- The API is served where the static site is served over TLS: on the SMP port, for TLS connections with SNI, when that port is shared with HTTPS (`Server.hs:211`), otherwise on the HTTPS port of `[WEB]`. It is not served on the plain HTTP port.

### Proxy refusal

With the recommended answers of Q1 and Q2:

- `PRXY srv` to a server one of whose hosts matches a blocked destination is answered with `ERR PROXY (PROTOCOL (BLOCKED BlockingInfo {reason, notice = Nothing}))`. The encoding exists since SMP v12, below the minimum supported version, so no version change is needed.
- Ranges, single addresses included, are matched against IPv4 hosts of the server and against the addresses the proxy resolves for its host names before it connects.
- The agent treats the error as neither temporary nor a host error (`temporaryAgentError`, `serverHostError`), so it does not send directly.
- Adding a destination closes the proxy's sessions to the servers it matches, so the next `PFWD` is answered with `NO_SESSION` and the agent's new `PRXY` is refused.

The apps parse this error and show no text for it (simplex-chat `SimpleXAPI.kt`, `ProxyError.PROTOCOL`). The text with the reason is a change of simplex-chat, outside this pull request.

## 5. Database

PostgreSQL, a new migration of the server schema:

```sql
CREATE TABLE reported_links(
  link_id BYTEA PRIMARY KEY,
  link_type TEXT NOT NULL,
  link_key BYTEA NOT NULL
);

CREATE TABLE link_reports(
  report_id BIGINT PRIMARY KEY GENERATED ALWAYS AS IDENTITY,
  link_id BYTEA NOT NULL REFERENCES reported_links ON DELETE CASCADE,
  reason TEXT NOT NULL,
  comment TEXT,
  created_at BIGINT NOT NULL,
  status_hash BYTEA NOT NULL UNIQUE
);
CREATE INDEX idx_link_reports_link_id_report_id ON link_reports(link_id, report_id);

CREATE TABLE link_decisions(
  link_id BYTEA PRIMARY KEY REFERENCES reported_links ON DELETE CASCADE,
  action TEXT NOT NULL,
  last_report_id BIGINT NOT NULL,
  decided_by TEXT NOT NULL,
  decided_at BIGINT NOT NULL
);

CREATE TABLE blocked_destinations(
  destination TEXT PRIMARY KEY,
  reason TEXT NOT NULL,
  created_by TEXT NOT NULL,
  created_at BIGINT NOT NULL
);
```

The memory store keeps the same four relations in STM and appends each change to `smp-server-reports.log`, compacted on restart as the queue store log.

## 6. Changes by module

| Module | Change |
|---|---|
| `apps/common/Web/static/report.html`, `moderation.html`, `media/report.js`, `media/moderation.js`, `media/reports.js`, `media/reports.css`, `media/theme.js`, fonts with `media/Manrope-OFL.txt` | the pages (done) |
| `apps/common/Web/mock/`, `apps/common/Web/test/` | mock server, screenshots, tests (done) |
| `apps/common/Web/static/link.html`, `index.html` | a "Report" link: on the link pages to `/report#link=<page address>`, on the information page beside the contacts for complaints |
| `apps/common/Web/Embedded.hs`, `Server/Web.hs` | embed both pages; `generateSite` writes `report/index.html` and `moderation/index.html`; the headers of section 4 |
| `Server/Web/Reports.hs` (new) | WAI middleware for `/report/api` and `/moderation/api` in front of `staticFiles` |
| `Server/Reports/Store.hs`, `STM.hs`, `Postgres.hs` (new) | report store |
| `Server/Moderators.hs` (new) | moderators file, Argon2id check, sessions, login limit |
| `Server.hs` | the web servers start after `newEnv`: `runSMPServer` receives a function from the server environment to the web application and starts `serveStaticFiles` and `attachStaticFiles` with it; block and unblock shared by the control port and the panel; destination check in `PRXY`; closing of matching proxy sessions |
| `Server/Main.hs`, `Server/Main/Init.hs` | the web servers passed to `runSMPServer` instead of started before it (`Server/Main.hs:420-431`); ini options; `moderator add` command |
| `Client/Agent.hs` | close the clients of the servers that match a destination |
| `Transport/Client.hs` | address check of the resolved addresses in `TransportClientConfig` |
| `protocol/crypto-registry.md` | Argon2id; new uses: SHA3-256 of status tokens, secretbox decryption of link data by the server, ChaChaDRG for session and status tokens |
| `.github/workflows/build.yml`, `scripts/ci/README.md` | job `web-test` (done) |

## 7. Tests

| Rule | Test |
|---|---|
| R1, R2 | store.test.mjs "link check"; Haskell: report of a link of another server is answered `otherServer` |
| R3 | store.test.mjs "validates the reason and the comment" |
| R4 | store.test.mjs "limits reports per address per hour", "limits link checks per address per hour"; Haskell: no address in the report store |
| R5 | store.test.mjs "returns a status token that shows the decision made after the report"; Haskell: a report in the second of the decision; expiry after 30 days |
| R6 | pages.test.mjs "shows names and descriptions from link data as text", "logs in, blocks a link ..." (blurred images) |
| R7 | api.test.mjs "panel API"; store.test.mjs "logs in with a name and password ...", "ends a session after 12 hours", "refuses logins from an address after 10 failures in an hour" |
| R8 | store.test.mjs "blocks with the daily quota ..."; Haskell: a panel block answers `BLOCKED` to LGET and counts against the control port quota |
| R9 | store.test.mjs "reopens a dismissed link when a new report arrives", "moves links between lists by decisions", "keeps a reported blocked link blocked ..." |
| R10 | links.test.mjs "parseDestination"; Haskell: `PRXY` to a listed host, a `*.domain`, an IPv4 address and a resolved address in a range |
| R11 | Haskell agent test: a refused `PRXY` fails the message without a direct send under `SPFAllow` |
| R12 | api.test.mjs "pages", "rejects requests from other origins and from opaque origins"; pages.test.mjs checks that no page reports an error |
| R13 | `npm test` in `apps/common/Web`, job `web-test` |
| R14 | store.test.mjs "shows the link of a reported link with this server's host" |

## 8. Order of work

The steps are commits of one pull request, each with its tests.

1. Web pages, mock server and tests, CI job `web-test` (done).
2. Report store with the reported links, web API in smp-server started after the server environment, moderators file and sessions, the "Report" links of the link pages.
3. Panel decisions: block and unblock through the queue store, the shared quota.
4. Blocked destinations: store, `PRXY` check, session closing, resolved address check.
