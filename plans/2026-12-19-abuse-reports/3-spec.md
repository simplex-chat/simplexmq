# Specification

## 1. Parts

```mermaid
flowchart LR
  LP[Link page] -- "/report?link=" --> RW
  AP[Admin page, admin.js] -- "POST /admin?token=, JSON" --> RW
  subgraph smp-server
    RW[Web routes: /report, /admin]
    subgraph QS[Queue store]
      Q[(queues)]
      R[(reported queues and their reports)]
    end
    CP[Control port]
    BQ[blockStoreQueue, unblockStoreQueue]
  end
  RW -- reports, status --> R
  RW -- link data, queue status --> Q
  RW --> BQ
  CP --> BQ
  BQ --> Q
  BQ -- status of a reported queue --> R
```

| Module | Content |
|---|---|
| `Server/QueueStore.hs` | report types, lists, limits |
| `Server/QueueStore/Types.hs` | report methods of `QueueStoreClass` |
| `Server/QueueStore/STM.hs` | reports in memory, written to the store log |
| `Server/QueueStore/Postgres.hs` | reports in tables `reported_queues` and `queue_reports` |
| `Server/StoreLog.hs` | records `RQUEUE`, `REPORT`, `RSTATUS`, `RDELETE`, `RREMOVE` |
| `Server/Reports.hs` | link content |
| `Server/Web/Reports.hs` | routes, commands and their JSON, `/report` |
| `Server.hs` | `blockStoreQueue` and `unblockStoreQueue`, shared with the control port |
| `Server/Prometheus.hs` | metric `simplex_smp_reported_queues` |
| `Server/Main.hs` | `[WEB] admin_password` and `admin_page_token`, contacts, routes; reports in `database import` and `database export` |
| `apps/common/Web/static/reports.html` | template of `/report` and `/admin` |
| `apps/common/Web/static/media/admin.js` | views of `/admin` |
| `apps/common/Web/static/media/report.js` | limit of links on `/report` and `/admin`, one submit on `/report` |
| `apps/common/Web/static/media/theme.js` | light and dark theme of `/report` and `/admin` |
| `apps/common/Web/static/media/reports.css` | styles of `/report`, `/admin` and the warning on the link page |
| `apps/common/Web/static/link.html`, `media/contact.js` | report link on the pages of contact links, with the short or full link filled in, and warning |

## 2. Types

Store:

```haskell
data QueueReport = QueueReport
  { reason :: Maybe BlockingReason,
    comment :: Text,
    reportedAt :: SystemSeconds
  }

data ReportStatus = RSNew | RSReview | RSBlocked BlockingReason | RSDismissed | RSUnblocked

newtype ReportedQueueId = ReportedQueueId Int64

newtype QueueReportId = QueueReportId Int64

type ContactLink = ConnectionLink 'CMContact

data ReportedQueue = ReportedQueue
  { reportedQueueId :: ReportedQueueId,
    queueRecipientId :: Maybe RecipientId,
    queueSenderId :: SenderId,
    queueLinkId :: Maybe LinkId,
    link :: ContactLink,
    reportStatus :: ReportStatus,
    statusAt :: SystemSeconds,
    statusReportId :: QueueReportId,
    reportCount :: Int,
    newReportCount :: Int
  }

data ReportList = RLNew | RLReview | RLReported | RLBlocked | RLProcessed

data ReportCounts = ReportCounts
  { countNew :: Int,
    countReview :: Int,
    countReported :: Int,
    countBlocked :: Int,
    countProcessed :: Int
  }

class QueueStoreClass q s where
  addQueueReport :: s -> q -> ContactLink -> QueueReport -> IO (Either ErrorType ())
  addReviewedQueue :: s -> q -> ContactLink -> SystemSeconds -> IO (Either ErrorType ())
  setReportedLink :: s -> ReportedQueueId -> ConnShortLink 'CMContact -> IO (Either ErrorType ())
  setReportStatus :: s -> ReportedQueueId -> ReportStatus -> SystemSeconds -> IO (Either ErrorType ())
  getReportedQueues :: s -> ReportList -> Maybe (SystemSeconds, ReportedQueueId) -> Int -> IO (Either ErrorType [ReportedQueue])
  getReportedQueue :: s -> ReportedQueueId -> IO (Either ErrorType (Maybe ReportedQueue))
  getRecipientReportedQueue :: s -> RecipientId -> IO (Either ErrorType (Maybe ReportedQueue))
  getLinkReportedQueue :: s -> ContactLink -> IO (Either ErrorType (Maybe ReportedQueue))
  getQueueReports :: s -> ReportedQueueId -> IO (Either ErrorType [(QueueReportId, QueueReport)])
  getReportCounts :: s -> IO (Either ErrorType ReportCounts)
  deleteQueueReport :: s -> ReportedQueueId -> QueueReportId -> IO (Either ErrorType ())
  deleteQueueReports :: s -> ReportedQueueId -> IO (Either ErrorType ())
```

Report page:

```haskell
data ReportRequest = ReportRequest
  { links :: NonEmpty ContactLink,
    reason :: Maybe BlockingReason,
    comment :: Text
  }

data ReportResponse = RRAccepted | RRBlocked BlockingReason | RRNotHosted | RRBusy

processReport :: MsgStoreClass s => KeyHash -> s -> ReportRequest -> IO (NonEmpty (ContactLink, ReportResponse))
```

Admin page:

```haskell
data AdminCommand
  = ACLogin Text
  | ACLogout
  | ACSession SessionCommand

data SessionCommand
  = ACGetList ReportList (Maybe (SystemSeconds, ReportedQueueId))
  | ACGetReports ReportedQueueId
  | ACGetLinks [ContactLink]
  | ACAddLink ContactLink
  | ACReview ReportedQueueId
  | ACBlock RecipientId BlockingInfo
  | ACUnblock RecipientId
  | ACDismiss ReportedQueueId
  | ACDeleteReport ReportedQueueId QueueReportId
  | ACDeleteReports ReportedQueueId

data AdminResponse
  = ARLoggedIn SessionToken
  | ARLinks ReportCounts [AdminLink] (Maybe Int)
  | ARReports AdminLink [(QueueReportId, QueueReport)] (Maybe Int)
  | AROk
  | ARError AdminError

data AdminLink = AdminLink
  { link :: ContactLink,
    linkState :: Maybe LinkState,
    reported :: Maybe ReportedQueue
  }

data LinkState = LinkState
  { queueId :: RecipientId,
    queueMode :: Maybe QueueMode,
    queueStatus :: ServerEntityStatus,
    content :: Maybe (Either String LinkContent)
  }

data LinkContent = LinkContent
  { displayName :: Text,
    fullName :: Text,
    shortDescr :: Maybe Text,
    description :: Maybe Text,
    image :: Maybe LinkImage,
    message :: Maybe Text
  }

data LinkImage = LIPicture Text | LINotShown

data AdminError = AELogin | AELoginLimit | AESession | AENotFound | AEList ReportList | AEQuota Int | AEStore ErrorType
```

- `ACGetList` returns at most 100 links, ordered by `statusAt` and `reportedQueueId`, the latest first, after the given position of the last shown link. "Show 100 more" asks for the next 100 while the count of the list is higher; after a command, the page asks again for as many links as it showed.
- `ACGetList` and `ACGetLinks` both return `ARLinks`; a deleted link has only `reported`, found by its link ID or sender ID; a link that does not exist has neither.
- "Review all", "Block all" and "Block selected" are sent as one command per link; the errors are shown with their links after the last command. Blocking stops at the first `AEQuota`.
- The last field of `ARLinks` and `ARReports` is the number of blocks left today, from `blocksLeftToday`: `Nothing` when `daily_block_queue_quota` is 0, 0 when blocking is prohibited or the quota of the day is used.
- `BlockingInfo` has the reason and an optional `ClientNotice` with its duration in seconds. It is stored with the queue status and sent to the owner's app in the `BLOCKED` error.
- Until the notice expires, the owner's app refuses to create contact links on the server or, for a preset server, on all preset servers. The app adds up the durations of the notices.
- `ContactLink` is a short or a full link; its parser accepts any domain and `simplex:`, and refuses invitation links.
- The queue of a link is found by the IDs in the link, whatever its domain:
  - short link: by the link ID derived from its key;
  - full link: by the sender ID of its first queue, when the key hash in the queue's server address is this server's and the link is unchanged by encoding and parsing; any other full link is answered as a link that does not exist.
- A queue is found only when `isContactQueue` is true for it; any other queue is answered as a link that does not exist.
- The warning to verify a link is shown when the link is full and `queueMode` is `Nothing`.
- `content` is `Nothing` for a full link.
- Links of one request that have the same queue are stored as one report.
- A stored full link, or a stored short link with another link ID, is replaced when a short link of the same queue is reported or added and a profile is read from its link data.

## 3. Lists

| List | Status | `newReportCount` |
|---|---|---|
| New | new | any |
| In review | review | any |
| Reported again | dismissed or unblocked | above 0 |
| Blocked | blocked | any |
| Processed | dismissed or unblocked | 0 |

- A report adds 1 to `reportCount` and to `newReportCount`.
- A status change by the operator sets `newReportCount` to 0.
- A report leaves the status unchanged.

## 4. Routes

| Request | Result |
|---|---|
| `GET /report` | form with the field for links and the contacts |
| `GET /report?link=` | the form with the link, the blocked message, or that it does not exist |
| `POST /report` | `ReportRequest` as a form, then the result for each link |
| `GET /admin?token=` | the admin page |
| `POST /admin?token=` | `AdminCommand` as JSON, then `AdminResponse` as JSON |
| `/admin` with a wrong or missing token, or without `admin_password` | passed to the static site: 404 |
| `/admin?token=` until the server is started | 503 |
| `HEAD` | the status and headers of `GET` |

Form fields of `POST /report`:

- `links`: one link per line, 1 to 10 different links
- `reason`: spam, content or other
- `comment`

The limit of 10 links is passed to `report.js` in the attribute `data-max-links` of the field, and to `admin.js` in the same attribute of `#admin`.

`POST /admin`:

- `Authorization: Bearer <session token>`, for `ACLogout` and `ACSession`
- HTTP status: 200 with `AdminResponse`, 400 for invalid JSON or a text of more than 4096 characters

```mermaid
sequenceDiagram
  participant B as Admin page
  participant W as Web routes
  participant Q as Queue store
  B->>W: POST /admin?token=, ACBlock
  W->>W: page token, Origin, JSON, session
  W->>Q: getRecipientReportedQueue: current list
  W->>Q: getQueueRec by recipient ID
  W->>Q: blockStoreQueue (daily quota)
  Note over Q: blockStoreQueue: setReportStatus Blocked, if reported
  W-->>B: AROk
  B->>W: POST /admin?token=, ACGetList
  W-->>B: ARLinks
```

## 5. Transitions

| Command | From | Queue | To |
|---|---|---|---|
| review | New | exists | In review |
| add link | New, Reported again, Processed, or no record | exists | In review |
| dismiss | New, In review, Reported again | any | Dismissed |
| block | any but Blocked, or no record | exists | Blocked |
| unblock | Blocked, or no record | exists | Unblocked |
| unblock | any other | blocked | Unblocked |
| delete reports | Blocked | exists | Blocked, 0 reports |
| delete reports | any other | any | no record |
| delete report | New, the last report | any | no record |
| delete report | any other | any | the same status, 1 report less |

- A status change sets `statusReportId` to the highest ID of the stored reports of the queue, or 0 without reports; a new reported queue has 0.
- A stored report is new when its ID is higher than `statusReportId`.
- When the operator deletes a report, `reportCount` is reduced by 1, and `newReportCount` too when the report is new.
- When a report is added to a queue with 200 stored reports, one is dropped: the oldest without a comment among those received more than 72 hours before the added one, else the oldest. `reportCount` and `newReportCount` are not reduced.
- The store log has no record of a dropped report: on replay, the same reports are dropped, as the rule depends only on the times of reports.
- `RRBusy` is returned only when the store fails.
- A link added by the operator has 0 reports.
- A report about a blocked or deleted queue is not stored.
- In PostgreSQL, a report and an added link lock the queue row `FOR NO KEY UPDATE`, so the reported queue of a queue is created once.
- The day of the count of blocks is kept with the count, also in the saved statistics (`qBlockedDay`). On a later day, in UTC, the count is set to 0 by the first block, before the quota is checked, or by the daily statistics log.
- Block and unblock through the control port set the same statuses.
- Block and unblock of a queue without a record change only the queue.
- Reports are kept after the queue is deleted.
- The queue of a reported queue is read by its recipient ID; a deleted queue is not found.
- The recipient ID is set to NULL when the queue record is removed: in PostgreSQL by the foreign key, `db_deleted_ttl` after deletion; in the memory store at deletion.
- A new report to the same queue after its record is deleted creates a reported queue with a new ID.

## 6. Store

```mermaid
erDiagram
  reported_queues ||--o{ queue_reports : reported_queue_id
  reported_queues {
    BIGINT reported_queue_id PK
    BYTEA recipient_id "UNIQUE, FK msg_queues ON DELETE SET NULL"
    BYTEA sender_id
    BYTEA link_id
    BYTEA link
    TEXT report_status
    BIGINT status_at
    BIGINT status_report_id
    BIGINT report_count
    BIGINT new_report_count
  }
  queue_reports {
    BIGINT queue_report_id PK
    BIGINT reported_queue_id FK
    TEXT reason
    TEXT comment
    BIGINT reported_at
  }
```

Table `reported_queues`:

- `reported_queue_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY`
- `recipient_id BYTEA UNIQUE REFERENCES msg_queues ON DELETE SET NULL ON UPDATE RESTRICT`
- `sender_id BYTEA NOT NULL`
- `link_id BYTEA`, NULL for a queue without a short link
- `link BYTEA NOT NULL`, as reported
- `report_status TEXT NOT NULL`
- `status_at BIGINT NOT NULL`
- `status_report_id BIGINT NOT NULL`
- `report_count BIGINT NOT NULL`
- `new_report_count BIGINT NOT NULL`
- index `(report_status, status_at, reported_queue_id)`
- index `sender_id`
- index `link_id`

Table `queue_reports`:

- `queue_report_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY`
- `reported_queue_id BIGINT NOT NULL REFERENCES reported_queues ON DELETE CASCADE`
- `reason TEXT`
- `comment TEXT NOT NULL`
- `reported_at BIGINT NOT NULL`
- index `(reported_queue_id, queue_report_id)`

Records of `smp-server-store.log`:

```
RQUEUE <reported queue ID> <recipient ID, empty after deletion> <sender ID> <link ID, may be empty> <link> <status> <seconds> <status report ID> <reports> <new reports>
REPORT <reported queue ID> <report ID> <spam|content|other> <seconds> <JSON comment>
RSTATUS <reported queue ID> <new|review|blocked=spam|blocked=content|dismissed|unblocked> <seconds> <status report ID> <reports> <new reports>
RREMOVE <reported queue ID> <report ID>
RDELETE <reported queue ID>
```

- `RQUEUE` creates the reported queue, or replaces all its fields and keeps its reports; the first report writes `RQUEUE` and `REPORT`, and `setReportedLink` writes `RQUEUE`.
- Compaction writes, per reported queue, `RQUEUE` with counts 0, its stored reports oldest first, then `RSTATUS` with the counts.
- Replay of the `DELETE` record of a queue removes the recipient ID from its reported queue.
- The memory store numbers reported queues and reports from the highest restored IDs; `database import` numbers reported queues anew and keeps the IDs of reports.
- In PostgreSQL, a status change locks the row of the reported queue before it reads the highest report ID.

| Limit | Value |
|---|---|
| stored reports per queue | 200 |
| age of reports without a comment that are dropped first | 72 hours |
| comment | 1000 characters |
| links per report | 10 |
| links in Add links, checked by `limitLinks` of `report.js` | 10 |
| link in a report or in a command, as sent and as encoded by the server | 4096 characters |
| request body | 65536 bytes |
| queues returned by `ACGetList`, shown at first and added by "Show more" | 100 |
| profile image | 2048 pixels a side |

## 7. Admin access

- `[WEB] admin_password`: 16 characters or more; a shorter one stops the server at start.
- `[WEB] admin_page_token`, optional: 16 characters or more, letters, digits, `-` and `_`; another value stops the server at start. Without it, `/admin` is opened without a token.
- The page token and the password are compared as SHA3-256 hashes in constant time.
- Login limit: 3 wrong passwords an hour per network, IPv4 /24 or IPv6 /48 of the peer address of the connection; the limit of a network includes each of its addresses. Over it, every login is answered with `AELoginLimit`.
- An attempt is counted before the password is compared, and a right password is not counted. The counts are kept in memory, for at most 32768 networks, in windows of one hour, by the key of section 10.
- Session token: 32 random bytes, kept in server memory for 12 hours; the admin page keeps it in `sessionStorage`. The page token stays in the address, and commands are sent to the same address. Log out and a restart of the server end the session.
- `POST /report` and `POST /admin`: the Origin header, when sent, must match the Host header.
- The body of `POST /report` must be a URL-encoded form, and the body of `POST /admin` must be JSON.
- Headers of every response: `Content-Security-Policy` without inline scripts and styles, `X-Content-Type-Options: nosniff`, `Referrer-Policy: same-origin`, `Cache-Control: no-store`.
- Text from links and reports is HTML-escaped on `/report` and set as text on `/admin`. Profile images are shown only as the `data:` URIs of the apps: `image/png` and `image/jpg` in base64, with a PNG or sequential JPEG image of at most 2048 pixels a side. For any other image, the page says that the picture is not shown.

## 8. Link content

The server decrypts the user data of the link with the key in the short link for the admin page, with `decryptUnverifiedUserData`. The link data hash and the signatures of the root key and the owners are not checked. The server reads, from the JSON of the app:

- exactly one of `profile`, `groupProfile` and `relayProfile`: `displayName`, `fullName`, `shortDescr`, `description`, `image`;
- `message.text`.

Of a name, description or message of more than 1000 characters, the page shows the first 1000 and "Show all", which shows the rest.

Data that starts with `X` is decompressed with zstd first, up to 65536 bytes, as in the apps.

## 9. Tests

`tests/ReportsTests.hs`, with the memory store and with PostgreSQL:

- log records: encoding and parsing;
- store: lists, Reported again, counts, the 200-report limit with old and recent reports, with and without comments, and its counts, added links, deletion of one report and of all reports in each list, reports after the queue is deleted;
- store log: restart and compaction, with queues without reports;
- server: short and full links with a server domain, another domain and `simplex:`, two links of one queue; full links of another server; a form with thousands of lines; invitation links, and contact links with the sender ID of a messaging queue, and of queues without a mode, secured and not; link content of contact, group, relay and compressed links; reports and every command, the daily quota and its reset, sessions, the login limit, the limits of reports, the end of sessions and of both limits, the metric after a report, Review, Dismiss and Block;
- JSON: every command and response, encoded and parsed;
- HTTP: `/report` with one link, 10 links, 11 links and repeated links, contacts, Origin, content type, escaping; `/admin` with the right, a wrong and no token, login, and a command with and without a session; a wrong token has the same answer as an unknown address.

`tests/CoreTests/StoreLogTests.hs`: report records through compaction, `database import` and `database export`.

`tests/CLITests.hs`: `/report` and `/admin` of a server started from the command line.

The scripts of the pages are checked in a browser before each review.

## 10. Throttling

- Limits of `POST /report`: 5 reports a minute per address, 30 per network. A report with several links is counted once; a form with an error is not counted.
- Address: IPv4 address or IPv6 /64; network: IPv4 /24 or IPv6 /48; both from the peer address of the connection.
- Key: SHA3-256 of a random salt, made at each start, and the address or network.
- Counts: fixed one-minute windows in memory, at most 32768 keys.
- Over the limit: `429` with `Retry-After: 60` and the filled form; the report is neither stored nor counted.
- `GET /report?link=` with a valid link has its own counts with the same limits. Over them, the form with the link is shown without reading the link from the store.

```mermaid
flowchart LR
  P[POST /report, valid form] --> A{address key: under 5 this minute}
  A -- no --> T[429, Retry-After]
  A -- yes --> N{network key: under 30 this minute}
  N -- no --> T
  N -- yes --> R[processReport]
```

## 11. Metric

- Gauge `simplex_smp_reported_queues` in `smp-server-metrics.txt`: the number of reported queues in each list, from `getReportCounts`.
- Label `list`: `new`, `review`, `reported`, `blocked` or `processed`. All five are written, with 0 for an empty list.
- It is written every `prometheus_interval`; without this setting, metrics are not saved.
- When the store fails, the metrics file is not written, as for the other counts read from the store; the previous file is kept.

Alert rule, in the operator's Prometheus:

```yaml
- alert: ReportedLinks
  expr: sum by (instance) (simplex_smp_reported_queues{list=~"new|reported"}) > 0
  for: 5m
  annotations:
    summary: "{{ $value }} reported links to review on {{ $labels.instance }}"
```

```mermaid
flowchart LR
  R[POST /report] --> Q[Queue store]
  O[Decision in /admin] --> Q
  Q -- getReportCounts --> M[smp-server-metrics.txt] --> P{new + reported above 0 for 5 minutes}
  P -- yes --> A[Alert]
  P -- no --> C[Alert is cleared]
```
