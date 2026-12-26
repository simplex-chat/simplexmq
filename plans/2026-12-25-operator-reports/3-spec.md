# Specification

## 1. Types

```haskell
data QueueReport = QueueReport
  { reason :: Maybe BlockingReason,
    comment :: Text,
    reportedAt :: SystemSeconds,
    fromAdmin :: Bool
  }

data STMQueueStore q = STMQueueStore
  { reports :: TMap ReportedQueueId (ReportedQueue, NonEmpty QueueReportId),
    storedReports :: TMap QueueReportId (QueueReport, Set ReportedQueueId),
    ...
  }

data SessionCommand
  = ...
  | ACGetReport QueueReportId
  | ACAddLinks (NonEmpty ContactLink) (Maybe BlockingReason) Text
  | ACBlock (NonEmpty ContactLink) BlockingInfo Text
  | ACDeleteReport QueueReportId
  | ACRemoveFromReports ReportedQueueId
  | ...

data AdminResponse
  = ...
  | ARReport (QueueReportId, QueueReport) [AdminLink] (Maybe Int)
  | ARLinkErrors [(ContactLink, AdminError)]
  | ...

data AdminError
  = ...
  | AEComment Int

data AdminLink = AdminLink
  { link :: ContactLink,
    linkState :: Maybe LinkState,
    reported :: Maybe ReportedQueue,
    reportReason :: Maybe BlockingReason
  }
```

`reports` keeps the links of a queue, newest report first. `storedReports` keeps each report and the queues it is linked to.

`QueueStoreClass`:

```haskell
addQueueReport :: s -> q -> ContactLink -> Either QueueReport QueueReportId -> IO (Either ErrorType QueueReportId)
addAdminReport :: s -> q -> ContactLink -> Either QueueReport QueueReportId -> ReportStatus -> SystemSeconds -> IO (Either ErrorType QueueReportId)
getReport :: s -> QueueReportId -> IO (Either ErrorType (Maybe (QueueReport, [ReportedQueue])))
getReportReason :: s -> ReportedQueueId -> IO (Either ErrorType (Maybe BlockingReason))
deleteQueueReport :: s -> QueueReportId -> IO (Either ErrorType ())
removeFromReports :: s -> ReportedQueueId -> IO (Either ErrorType ())
```

`Left` adds a new report linked to the queue; `Right` links an existing report. A queue already linked to the report is left unchanged. `addReviewedQueue` and `deleteQueueReports` are removed.

## 2. State machines

Reported queue, by action:

| Action | Before | After |
|---|---|---|
| link of a report | none or any status | link added, counts + 1; new count + 1 when the report ID is above `statusReportId` |
| Review on Add links | none, New, Reported again, Processed | link of a report of the operator, status In review, new count 0 |
| any status change | any | `statusReportId` = the last report ID of the server: `lastQueueReportId` in memory, the last value of the sequence of `queue_reports` in PostgreSQL |
| Block | none, any status except Blocked | queue blocked, link of a report of the operator, status Blocked, new count 0 |
| Delete report on the report's page | has 2 or more links | link removed, counts reduced |
| Delete report on the report's page | has 1 link | reported queue deleted |
| Remove from all reports | any | all links and the reported queue deleted; the reports stay |

Report:

| Action | After |
|---|---|
| form on `/report` | one report, linked to every accepted queue of the form |
| Review all, Block all, Block selected | one report of the operator, linked to every queue of the action |
| Review or Block of one link | one report of the operator with one link |
| its last link removed by Remove from all reports | report kept without links |
| its last link removed by the limit of 200 links of a queue | report deleted |
| Delete report | report and all its links deleted |

## 3. Flows

Form on `/report`:

```mermaid
flowchart LR
  F[form] --> L1[first accepted queue]
  L1 -->|addQueueReport Left report| R[(report ID)]
  R --> L2[next accepted queue]
  L2 -->|addQueueReport Right report ID| R
```

Block:

```mermaid
sequenceDiagram
  participant P as admin.js
  participant W as Web/Reports.hs
  participant B as blockStoreQueue
  participant Q as queue store
  P->>W: block [links, info, comment]
  loop each link, until the block quota is used up
    W->>Q: queue of the link, or of its reported queue
    W->>W: list is not Blocked
    W->>B: block with info
    B->>Q: blockQueue, status of an existing reported queue
    W->>Q: addAdminReport, status Blocked: Left report for the first blocked link, Right report ID for the further ones
  end
  W->>Q: report marked unsent, when report_webhook is set
  W-->>P: linkErrors [[link, error]]
```

`addLinks` follows the same steps with `checkReviewed` in place of the block, and status In review.

Store log restore:

```mermaid
flowchart LR
  RN[RNEW] --> S[(reports)]
  RQ[RQUEUE] -->|stored queue| U[update, keep links]
  RQ -->|new queue| P[(pending queues)]
  RL[RLINK] -->|pending queue| F[queue with its first link]
  RL -->|stored queue| A[link added]
  RS[RSTATUS] --> P
  RS --> U
  RD[RDROP] --> D[report and its links deleted]
  RU[RUNLINK] --> X[queue removed from its reports]
  RT[RLAST] --> N[next report ID above it]
  OR[old REPORT] --> S
  OR --> F
  OR --> A
  OD[old RREMOVE, RDELETE] -->|queue left without reports, kept by the old server| P
  E[end of log] -->|each pending queue| O[report of the operator dated statusAt]
```

RQUEUE and RSTATUS raise the next report number above their status report ID.

## 4. Protocol and API

Admin JSON:

| Command | `data` | Response |
|---|---|---|
| `getReport` | report ID | `report`: `[[id, report], links, blocks left]` |
| `addLinks` | `[links, reason, comment]`; reason `"spam"`, `"content"` or `null` | `linkErrors`: `[[link, error]]` |
| `block` | `[links, {reason, notice}, comment]` | `linkErrors`: `[[link, error]]` |
| `deleteReport` | report ID | `ok` |
| `removeFromReports` | reported queue ID | `ok` |

The comment of `addLinks` and `block` is cleaned as the comment of `/report`: NUL characters are removed, CRLF becomes LF, and spaces at both ends are removed. A cleaned comment longer than 1000 characters is refused with the error `comment`. Reports have `fromAdmin: true|false`. A link has `reportReason` when a report of its queue has Spam or Content.

Admin page addresses: `#reports=<queue ID>` shows a queue and its reports; `#report=<report ID>` shows a report and its queues.

Store log records:

```
RNEW <rId> <reason> <reportedAt> [admin] <comment JSON>
RLINK <rqId> <rId>
RDROP <rId>
RUNLINK <rqId>
RLAST <rId>
```

A `RNEW` record without `admin` is a report of a person. Compaction writes `RLAST` with the last report ID of the server when that ID is above all written report and status IDs; restore raises the next report ID above it. The export from PostgreSQL writes the last value of the sequence the same way, and the import sets the sequence above it. `REPORT`, `RREMOVE` and `RDELETE` are read from old store logs only, with the meaning they had on the old server.

## 5. Database

```sql
queue_reports
  queue_report_id BIGINT PRIMARY KEY GENERATED ALWAYS AS IDENTITY
  reason TEXT
  comment TEXT NOT NULL
  reported_at BIGINT NOT NULL
  from_admin BOOLEAN NOT NULL DEFAULT FALSE

queue_report_queues
  reported_queue_id BIGINT NOT NULL REFERENCES reported_queues ON DELETE CASCADE
  queue_report_id BIGINT NOT NULL REFERENCES queue_reports ON DELETE CASCADE
  PRIMARY KEY (reported_queue_id, queue_report_id)
  INDEX (queue_report_id)

reported_queues
  ...
  last_report_id BIGINT NOT NULL
  FOREIGN KEY (reported_queue_id, last_report_id) REFERENCES queue_report_queues (reported_queue_id, queue_report_id) DEFERRABLE INITIALLY DEFERRED
```

Migration `20261225_operator_reports`:

```mermaid
flowchart TD
  A[add from_admin] --> B[report of the operator for each reported queue without reports]
  B --> C[create queue_report_queues, one link for each row of queue_reports]
  C --> D[drop queue_reports.reported_queue_id]
  D --> E[add last_report_id, set to the newest link, add the foreign key]
```

The down migration gives each link its own row of `queue_reports`, with new IDs above all report IDs, ordered by report ID; `status_report_id` of each queue becomes the newest of its rows whose report ID was not above the old `status_report_id`, or 0; the sequence is set above the new IDs; `report_count` and `new_report_count` are kept; a report without links is deleted.

A new reported queue is inserted with `last_report_id` 0, and its first link sets it in the same transaction. Each added link sets `last_report_id`; the deletion of a report sets it to the newest remaining link of each of its queues, or deletes a queue left without links.

Locks, in this order: the row of `queue_reports` (`FOR UPDATE`) when a report is linked to a further queue or deleted, then the rows of `reported_queues`. The deletion of a report adjusts only the queues whose links it deleted. The limit of 200 links deletes a report left without links only when no other transaction holds that report (`SKIP LOCKED`).

The import from a store log sets the identity of `queue_reports` above every report ID and every `status_report_id`.

## 6. Changes by module

| Module | Change |
|---|---|
| `QueueStore.hs` | `fromAdmin`, its store log encoding, `checkAdminReport`; `addStoredReport` returns `NonEmpty`; `isBlockedQueue` removed |
| `QueueStore/Types.hs` | `addQueueReport`, `addAdminReport`, `getReport`, `getReportReason`, `deleteQueueReport`, `removeFromReports`; `addReviewedQueue` and `deleteQueueReports` removed |
| `QueueStore/STM.hs` | reports and links, deletion rules, restore of pending queues, next report number |
| `QueueStore/Postgres.hs` | `queue_report_queues`, `from_admin`, `last_report_id`, deletion rules, import and export |
| `QueueStore/Postgres/Migrations.hs`, `server_schema.sql` | migration above |
| `StoreLog.hs` | `RNEW`, `RLINK`, `RDROP`, `RUNLINK` and `RLAST` records |
| `StoreLog/ReadWrite.hs` | reports and links, pending queues during restore |
| `Server/Main.hs` | import and export of reports and links |
| `Web/Reports.hs` | one report for each form, `getReport`, `addLinks` and `block` with links and comment, `deleteReport` with a report ID, `removeFromReports`, `reportReason`, comment length, limit of 20 links |
| `admin.js` | Reason and Comment fields on Add links, Comment in the Block dialog, preselected Block reason, one request and one report for Review all, Block all and Block selected, report page with Delete report, "Open report" on a queue's page, "Remove from all reports", "Operator" in reports |

## 7. Tests

| Rule or answer | Test |
|---|---|
| R1 | `testReportLists`, `testDeleteReports`, store log cases of old logs, schema dump |
| R2 | `testAdminCommands` (`reportReason`), `testAdminJSON` |
| R3 | `testRecordEncoding`, `testAdminJSON`, `testStoreLogRestart` |
| R4 | `testAddedLinks`, `testAddLinks` |
| R5 | `testReportForms`, `testSharedReports`, store log cases of links |
| R6 | `testAdminCommands`, `testAddLinks` |
| R7 | store log case of a deleted reviewed report, `testStoreLogRestart` |
| R8 | `testSharedReports`, `testReportForms`, `testAddLinks` |
| R9 | `testAddAndDeleteReports`, `testAdminCommands`, store log case of `RUNLINK` |
| R10 | `testDeleteReports`, `testReportForms`, store log case of `RDROP` |
| R11 | `testReportForms`, store log case of a report without queues |
| R14 | `testReportLimit`, `testStoreLogRestart`, store log cases of the oldest link above the limit |
| R12 | `testReportPage` |

## 8. Order of work

One pull request with these changes and the webhook (D5); the reports changes are committed first, then the numbering fix of D15 and the limit of D16, each in its own commit.

## 9. Report webhook

Types:

```haskell
data ReportWebhookConfig = ReportWebhookConfig
  { webhookUrl :: String,
    webhookAuth :: Maybe RpcAuth,
    retryInterval :: RetryInterval
  }

data ReportWebhook = ReportWebhook
  { webhookConfig :: ReportWebhookConfig,
    webhookRequest :: HC.Request,
    webhookManager :: HC.Manager,
    reportSaved :: TMVar ()
  }

data ReportsWeb = ReportsWeb
  { ...,
    reportWebhook :: Maybe ReportWebhook
  }

data STMQueueStore q = STMQueueStore
  { ...,
    unsentReports :: TVar (Set QueueReportId)
  }
```

`QueueStoreClass`:

```haskell
getUnsentReport :: s -> IO (Either ErrorType (Maybe QueueReportId))
setReportSent :: s -> QueueReportId -> Bool -> IO (Either ErrorType ())
```

A new report is saved as sent. Its sent mark:

```mermaid
stateDiagram-v2
  [*] --> Sent: report saved, links being saved
  Sent --> Unsent: last link saved, report_webhook set; reportSaved filled
  Sent --> [*]: report_webhook unset, or restart before the last link
  Unsent --> Sent: call accepted
```

```
form on /report, or addLinks or block:
  each link: Left report for the first saved link, Right report ID for the further ones
  report_webhook set and a report saved: setReportSent rId False, fill reportSaved
```

Worker:

```mermaid
stateDiagram-v2
  [*] --> Idle
  Idle --> Idle: no unsent report, wait for reportSaved
  Idle --> Sending: oldest unsent report
  Sending --> Sending: store error, HTTP error, timeout or non-2xx, after the retry interval
  Sending --> Idle: report deleted
  Sending --> Idle: 2xx, setReportSent rId True
```

```
loop
  rId <- getUnsentReport, or wait for reportSaved
  withRetryInterval retryInterval
    getReport rId: Nothing -> stop
    queues: link and content of each reported queue, read now
    POST, 10 s timeout: 2xx -> setReportSent rId True, other -> retry
```

Request:

```
POST <report_webhook>
Content-Type: application/json
Authorization: <report_webhook_auth>

{"report": {
  "id": 345,
  "queues": [{"link": "https://smp.example.com/a#...", "content": {"displayName": "...", "fullName": "..."}}],
  "reason": "spam",
  "comment": "...",
  "fromAdmin": false,
  "reportedAt": "2026-12-25T10:20:00Z"}}
```

Store log records:

```
RNEW <rId> [unsent ]<reason> <reportedAt> [admin ]<comment JSON>
RSENT <rId>
RUNSENT <rId>
```

A new report is logged as `RNEW` without `unsent`; `RUNSENT` follows its last link. `RNEW` without `unsent`, and the old `REPORT`, restore a sent report. Compaction writes `unsent` for unsent reports.

Database:

```sql
queue_reports
  ...
  webhook_sent BOOLEAN NOT NULL DEFAULT TRUE
  INDEX (queue_report_id) WHERE NOT webhook_sent
```

Migration `20261226_report_webhook` adds the column and the index; existing reports are sent. The import from a store log and the export to it keep the marks.

Settings:

| Setting | Check | Error at start |
|---|---|---|
| `report_webhook` | `validateUrl` | `Error: [WEB] report_webhook: <reason>` |
| `report_webhook_auth` | `parseRpcAuth` | `Error: [WEB] report_webhook_auth: <reason>` |

`validateUrl` refuses an empty port also for `resolver_endpoint`.

Changes by module:

| Module | Change |
|---|---|
| `QueueStore/Types.hs` | `getUnsentReport`, `setReportSent` |
| `QueueStore/STM.hs` | `unsentReports` |
| `QueueStore/Postgres.hs` | `webhook_sent`, import and export |
| `QueueStore/Postgres/Migrations.hs`, `server_schema.sql` | migration above |
| `StoreLog.hs`, `StoreLog/ReadWrite.hs` | `unsent` in `RNEW`, `RSENT`, `RUNSENT` |
| `Web/Reports.hs` | `ReportWebhook`, unsent mark and `reportSaved` of a complete report, worker, request |
| `Names/HttpResolver.hs` | `authHeader` exported |
| `Server/Main.hs` | settings, worker thread, empty port |
| `Main/Init.hs` | settings as comments |

Tests:

| Rule or answer | Test |
|---|---|
| R15 | `testWebhookCalls`, `testReportWebhook` |
| R16 | `testWebhookRetries`, `testWebhookRestart` in both stores, `testUnsentReports`, `testUnsentReportsRestart` in both stores |
| R17, Q59, Q60 | `testSentMarkMigration`, `testRecordEncoding`, store log cases of old and unsent reports, `testReportWebhook` |
| R18, Q63 | `testStartInvalidAdminSettings`, `validateUrlSpec` |
| Q61 | `testWebhookCalls` |
| Q62, D31, D37 | `testReportWebhook` |
| D37, Q69 | `testAddLinks`, `testAdminCommands`, `testBlockQuota`, `testAdminJSON` |
| Q70 | `testUnsentReports`, `testUnsentReportsRestart` in both stores, store log case of a report without `RUNSENT` |
