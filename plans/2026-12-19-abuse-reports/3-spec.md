# Specification

## 1. Parts

```mermaid
flowchart LR
  LP[Link page] -- "/report?link=" --> RW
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
| `Server/StoreLog.hs` | records `REPORT`, `RSTATUS`, `RDELETE` |
| `Server/Reports.hs` | link content |
| `Server/Web/Reports.hs` | routes, commands, pages |
| `Server.hs` | `blockStoreQueue` and `unblockStoreQueue`, shared with the control port |
| `Server/Main.hs` | `[WEB] admin_password`, routes; reports in `database import` and `database export` |
| `apps/common/Web/static/reports.html` | page template |

## 2. Types

```haskell
data QueueReport = QueueReport
  { reason :: Maybe BlockingReason,
    comment :: Text,
    reportedAt :: SystemSeconds
  }

data ReportStatus = RSNew | RSReview | RSBlocked BlockingReason | RSDismissed | RSUnblocked

data ReportedQueue = ReportedQueue
  { reportedQueueId :: RecipientId,
    link :: AConnShortLink,
    reportStatus :: ReportStatus,
    statusAt :: SystemSeconds,
    reportCount :: Int,
    newReportCount :: Int
  }

data ReportList = RLNew | RLReview | RLReported | RLBlocked | RLProcessed

class QueueStoreClass q s where
  addQueueReport :: s -> q -> AConnShortLink -> QueueReport -> IO (Either ErrorType ())
  setReportStatus :: s -> RecipientId -> ReportStatus -> SystemSeconds -> IO (Either ErrorType ())
  getReportedQueues :: s -> ReportList -> Int -> IO (Either ErrorType [ReportedQueue])
  getReportedQueue :: s -> RecipientId -> IO (Either ErrorType (Maybe ReportedQueue))
  getQueueReports :: s -> RecipientId -> IO (Either ErrorType [QueueReport])
  getReportCounts :: s -> IO (Either ErrorType (Map ReportList Int))
  deleteQueueReports :: s -> RecipientId -> IO (Either ErrorType ())

data ReportRequest = ReportRequest {link :: AConnShortLink, reason :: Maybe BlockingReason, comment :: Text}

data ReportResponse = RRAccepted | RRBlocked BlockingReason | RRNotHosted | RRBusy

data AdminCommand
  = ACLogin ByteString
  | ACLogout
  | ACReview RecipientId
  | ACBlock RecipientId BlockingReason
  | ACUnblock RecipientId
  | ACDismiss RecipientId
  | ACDelete RecipientId

data AdminResponse = ARLoggedIn ByteString | ARLoggedOut | ARReportStatus ReportStatus | ARReportsDeleted | ARError AdminError

data AdminError = AELogin | AESession | AENotFound | AEList ReportList | AEQuota Int | AEStore ErrorType
```

The link ID of a contact link is derived from its key; the link ID of an invitation link is in the link. Only short links are accepted.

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
| `GET /report` | form with the link field |
| `GET /report?link=` | form, blocked message, or not hosted; operator view with a session |
| `POST /report` | `ReportRequest`, then thank you, blocked message, not hosted or busy |
| `GET /admin` | login form, or `?list=new\|review\|reported\|blocked\|processed` |
| `GET /admin?queue=` | all stored reports of the queue: reason, comment, time |
| `POST /admin` | `AdminCommand`, then 303 to `/admin?list=`, `/admin?queue=` or `/report?link=` |

Form fields of `POST /admin`:

- `command`: login, logout, review, block, unblock, dismiss or delete
- `queue`: recipient ID
- `link`
- `reason`: spam or content
- `password`
- `return`: a list name, `queue` or `link`

Command order:

```mermaid
sequenceDiagram
  participant B as Browser
  participant W as Web routes
  participant Q as Queue store
  B->>W: POST /admin command=block
  W->>W: session, Origin, form
  W->>Q: getReportedQueue: current list
  W->>Q: getQueueRec by recipient ID
  W->>Q: blockStoreQueue (daily quota)
  Note over Q: blockStoreQueue: setReportStatus Blocked, if reported
  W-->>B: 303 Location
```

## 5. Transitions

| Command | From | To |
|---|---|---|
| review | New | In review |
| dismiss | New, In review, Reported again | Dismissed |
| block | any but Blocked, or no record | Blocked |
| unblock | Blocked, or no record | Unblocked |
| delete | any but Blocked | no record |

```mermaid
stateDiagram-v2
  [*] --> New: first report
  New --> InReview: review
  New --> Dismissed: dismiss
  InReview --> Dismissed: dismiss
  New --> Blocked: block
  InReview --> Blocked: block
  Dismissed --> Blocked: block
  Unblocked --> Blocked: block
  Blocked --> Unblocked: unblock
  Unblocked --> Dismissed: dismiss, if reported again
  Dismissed --> Dismissed: report, newReportCount + 1
  Unblocked --> Unblocked: report, newReportCount + 1
  New --> [*]: delete
  InReview --> [*]: delete
  Dismissed --> [*]: delete
  Unblocked --> [*]: delete
```

- A report about a blocked or deleted queue is not stored.
- Block and unblock through the control port set the same statuses.
- Block and unblock of a queue without reports change only the queue.
- Reports are kept after the queue is deleted.

## 6. Store

Table `reported_queues`:

- `recipient_id BYTEA NOT NULL PRIMARY KEY`
- `short_link BYTEA NOT NULL`
- `report_status TEXT NOT NULL`
- `status_at BIGINT NOT NULL`
- `report_count BIGINT NOT NULL`
- `new_report_count BIGINT NOT NULL`
- index `(report_status, status_at)`

Table `queue_reports`:

- `queue_report_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY`
- `recipient_id BYTEA NOT NULL REFERENCES reported_queues ON DELETE CASCADE`
- `reason TEXT`
- `comment TEXT NOT NULL`
- `reported_at BIGINT NOT NULL`
- index `(recipient_id, queue_report_id)`

Records of `smp-server-store.log`:

```
REPORT <recipient ID> <link> <spam|content|other> <seconds> <JSON comment>
RSTATUS <recipient ID> <new|review|blocked=spam|blocked=content|dismissed|unblocked> <seconds> <reports> <reports since the review>
RDELETE <recipient ID>
```

Compaction writes, per reported queue, its stored reports oldest first, then `RSTATUS`.

| Limit | Value |
|---|---|
| queues in New and In review, for a queue reported the first time | 1000 |
| stored reports per queue | 200 |
| comment | 1000 characters |
| form | 16384 bytes |
| queues shown in a list | 100 |

## 7. Admin access

- `[WEB] admin_password`: 16 characters or more; a shorter one stops the server at start. Without it, `/admin` says that administration is not configured, and reports are accepted.
- Login: the password is compared as SHA-256 hashes in constant time; a wrong password is answered after 1 second.
- Session: 32 random bytes, kept in memory for 12 hours, in the cookie `smp_admin; Path=/; HttpOnly; Secure; SameSite=Strict`.
- POST: the Origin header, when sent, must match the Host header; the body must be a URL-encoded form.
- Headers of every response: `Content-Security-Policy` without inline scripts and styles, `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`, `Cache-Control: no-store`.
- All text from links and reports is HTML-escaped. Profile images are shown only as `data:image/` URIs.

## 8. Link content

The operator view decrypts the link data with the key in the link and reads, from the JSON of the app:

- `profile`, `groupProfile` or `relayProfile`: `displayName`, `fullName`, `shortDescr` or `description`, `image`;
- `message.text`.

Data that starts with `X` is decompressed with zstd first.

## 9. Tests

`tests/ReportsTests.hs`, with the memory store and with PostgreSQL:

- log records: encoding and parsing;
- store: lists, Reported again, counts, the 200-report limit, the pending limit, reports after the queue is deleted;
- store log: restart and compaction;
- server: link content of contact, invitation, group and compressed links; reports and every command, the daily quota, sessions;
- HTTP: pages, login, cookie, Origin, content type, escaping, the reports of a queue, block from the link page.

`tests/CoreTests/StoreLogTests.hs`: report records through compaction, `database import` and `database export`.

`tests/CLITests.hs`: `/report` and `/admin` of a server started from the command line.
