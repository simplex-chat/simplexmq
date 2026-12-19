# Specification

The feature is one pull request. The web part, `apps/common/Web/`, is implemented with its mock server; the server part is the specification of its next steps.

## 1. Types

```haskell
data ReportReason = RRSpam | RRContent | RROther

data ReportedLinkType = RLTGroup | RLTChannel | RLTContact

data Report = Report
  { linkId :: LinkId,
    reason :: ReportReason,
    comment :: Maybe Text,
    createdAt :: SystemSeconds,
    statusHash :: ByteString
  }

data LinkAction = LABlock BlockingInfo | LAUnblock | LADismiss

data LinkDecision = LinkDecision
  { action :: LinkAction,
    decidedBy :: ModeratorName,
    decidedAt :: SystemSeconds
  }

data LinkList = LLOpen | LLBlocked | LLDismissed

data DestinationPattern
  = DPHost TransportHost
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

`DPDomain` holds the domain of `*.domain` and matches its subdomains only. `refused` of the API is a counter in memory per destination, reset on restart.

## 2. State machines

The list of a link is computed from its reports and its decision:

| Last decision | Report after the decision | List |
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
    Just d | lastReportAt(link) > decidedAt d -> LLOpen
    Just d -> if action d is LABlock then LLBlocked else LLDismissed
```

Status of one report:

```
reportStatus(report) =
  case decision(link report) of
    Just d | decidedAt d >= createdAt report -> action d, decidedAt d
    _ -> open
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
  W->>R: add report with the hash of a random status token
  W-->>B: {statusToken}
  B->>W: POST /moderation/api/links/{id}/decision {block}
  W->>Q: blockQueue with BlockingInfo, within the daily quota
  W->>R: decision
  W-->>B: link detail
```

## 4. Protocol and API

### Web API

All requests and responses are JSON objects with the tag in `type`, as `taggedObjectJSON`. A POST requires `Content-Type: application/json`, a body of at most 64 KiB, and an `Origin` that is absent or equal to the request host; otherwise 415, 413 or 403 with `{"type": "badRequest"}`.

| Method and path | Request | Response | Errors |
|---|---|---|---|
| POST /report/api/link | `{link}` | `hosted {linkType, linkData, blocked}`, `otherServer {host}`, `notFound` | 400 `invalidLink`, 400 `notReportable` |
| POST /report/api/reports | `{link, reason, comment}` | `accepted {statusToken}` | 400 `invalidLink`, `notReportable`, `badRequest`, 404 `notFound`, 429 `rateLimited {retryAfter}`, 503 `busy` |
| POST /report/api/status | `{statusToken}` | `status {reportedAt, decision}` | 404 `notFound` |
| POST /moderation/api/login | `{name, password}` | `session {name, blocksToday, blockQuota}` | 401 `invalidLogin`, 429 `rateLimited {retryAfter}` |
| POST /moderation/api/logout | `{}` | `loggedOut` | |
| GET /moderation/api/session | | `session` | 401 `loginRequired` |
| GET /moderation/api/links?list= | | `links {counts {open, blocked, dismissed}, links [LinkSummary]}` | 401 `loginRequired`, 400 `badRequest` |
| GET /moderation/api/links/{linkId} | | `link {LinkSummary, comments [{reason, comment, createdAt}]}` | 401, 404 `notFound` |
| POST /moderation/api/links/{linkId}/decision | `block {reason, notice}`, `unblock`, `dismiss` | `link` | 401, 404, 400 `badRequest`, 409 `quotaReached {quota}` |
| GET /moderation/api/destinations | | `destinations {destinations [Destination]}` | 401 |
| POST /moderation/api/destinations | `{destination, reason}` | `destination` | 401, 400 `invalidDestination`, 409 `duplicate` |
| POST /moderation/api/destinations/delete | `{destination}` | `deleted` | 401, 404 |

`LinkSummary` is `{linkId, linkType, linkData, blocked, list, reports {spam, content, other}, firstReportAt, lastReportAt, decision}`. `linkId` is base64url. `linkData` is the decoded JSON of the link's user data, decompressed when it starts with `X`; the server does not read its fields. Comments are the 50 newest. Times are ISO 8601 UTC.

Limits, as ini options of `[WEB]`:

| Option | Default |
|---|---|
| `report_rate_limit` | 10 reports per address per hour |
| `open_links_limit` | 10000 open links; a report about a link that is not open is refused with `busy` above it |
| `moderators_file` | `moderators.txt` in the config folder; no panel without it |

### Sessions and pages

- The session cookie is `smp_moderation=<token>; Path=/moderation; HttpOnly; SameSite=Strict; Secure`. The token is 24 random bytes; sessions are kept in memory and end after 12 hours or at logout.
- Passwords in `moderators_file` are lines `name:<argon2id hash>`, written by `smp-server moderator add <name>`. Argon2id is added to the primitive registry.
- The status token is 16 random bytes; `statusHash` is its SHA3-256. Reports are deleted 30 days after the decision that follows them.
- Every page and API response has the header `Content-Security-Policy: default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; font-src 'self'; connect-src 'self'; form-action 'none'; frame-ancestors 'none'; base-uri 'none'`, and `Referrer-Policy: no-referrer`.
- The API is served on the HTTPS port and on the SMP port with HTTP/1.1 ALPN, and not on the plain HTTP port.

### Proxy refusal

`PRXY srv` to a server one of whose hosts matches a blocked destination is answered with `ERR PROXY (PROTOCOL (BLOCKED BlockingInfo {reason, notice = Nothing}))`. The encoding exists since SMP v12, below the minimum supported version, so no version change is needed. For host names, IPv4 ranges are also matched against the addresses the proxy resolves before it connects. The agent treats the error as neither temporary nor a host error (`temporaryAgentError`, `serverHostError`), so it does not send directly. Adding a destination closes the proxy's sessions to the servers it matches, so the next `PFWD` is answered with `NO_SESSION` and the agent's new `PRXY` is refused.

## 5. Database

PostgreSQL, a new migration of the server schema:

```sql
CREATE TABLE link_reports(
  report_id BIGINT PRIMARY KEY GENERATED ALWAYS AS IDENTITY,
  link_id BYTEA NOT NULL,
  reason TEXT NOT NULL,
  comment TEXT,
  created_at BIGINT NOT NULL,
  status_hash BYTEA NOT NULL UNIQUE
);
CREATE INDEX idx_link_reports_link_id_created_at ON link_reports(link_id, created_at);

CREATE TABLE link_decisions(
  link_id BYTEA PRIMARY KEY,
  action TEXT NOT NULL,
  blocking_info TEXT,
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

The memory store keeps the same three relations in STM and appends each change to `smp-server-reports.log`, compacted on restart as the queue store log.

## 6. Changes by module

| Module | Change |
|---|---|
| `apps/common/Web/static/report.html`, `moderation.html`, `media/report.js`, `media/moderation.js`, `media/reports.js`, `media/reports.css`, `media/theme.js` | the pages (done) |
| `apps/common/Web/mock/`, `apps/common/Web/test/` | mock server, screenshots, tests (done) |
| `apps/common/Web/Embedded.hs`, `Server/Web.hs` | embed both pages; `generateSite` writes `report/index.html` and `moderation/index.html`; security headers on static responses |
| `Server/Web/Reports.hs` (new) | WAI middleware for `/report/api` and `/moderation/api` in front of `staticFiles` |
| `Server/Reports/Store.hs`, `STM.hs`, `Postgres.hs` (new) | report store |
| `Server/Moderators.hs` (new) | moderators file, Argon2id check, sessions |
| `Server.hs` | block and unblock shared by the control port and the panel; destination check in `PRXY`; closing of matching proxy sessions |
| `Client/Agent.hs` | close the clients of the servers that match a destination |
| `Transport/Client.hs` | address check of the resolved addresses in `TransportClientConfig` |
| `Server/Main.hs`, `Server/Main/Init.hs` | ini options; `moderator add` command |
| `protocol/crypto-registry.md` | Argon2id |
| `.github/workflows/build.yml`, `scripts/ci/README.md` | job `web-test` (done) |

## 7. Tests

| Rule | Test |
|---|---|
| R1, R2 | store.test.mjs "link check"; Haskell: report of a link of another server is answered `otherServer` |
| R3 | store.test.mjs "validates the reason and the comment" |
| R4 | store.test.mjs "limits reports per address per hour"; Haskell: no address in the report store |
| R5 | store.test.mjs "returns a status token that shows the decision made after the report"; Haskell: expiry after 30 days |
| R6 | pages.test.mjs "shows names and descriptions from link data as text", "logs in, blocks a link ..." (blurred images) |
| R7 | api.test.mjs "panel API"; store.test.mjs "logs in with a name and password ..." |
| R8 | store.test.mjs "blocks with the daily quota ..."; Haskell: a panel block answers `BLOCKED` to LGET and counts against the control port quota |
| R9 | store.test.mjs "reopens a dismissed link when a new report arrives", "moves links between lists by decisions" |
| R10 | links.test.mjs "parseDestination"; Haskell: `PRXY` to a listed host, a `*.domain` and a resolved address in a range |
| R11 | Haskell agent test: a refused `PRXY` fails the message without a direct send under `SPFAllow` |
| R12 | api.test.mjs "pages" and "rejects requests from other origins"; pages.test.mjs checks that no page reports an error |
| R13 | `npm test` in `apps/common/Web`, job `web-test` |

## 8. Order of work

The steps are commits of one pull request, each with its tests.

1. Web pages, mock server and tests, CI job `web-test` (done).
2. Report store, web API in smp-server, moderators file and sessions.
3. Panel decisions: block and unblock through the queue store, the shared quota.
4. Blocked destinations: store, `PRXY` check, session closing, resolved address check.
