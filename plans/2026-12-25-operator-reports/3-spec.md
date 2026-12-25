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
  | ACAddLink ContactLink (Maybe BlockingReason) Text (Maybe QueueReportId)
  | ACBlock ContactLink BlockingInfo Text (Maybe QueueReportId)
  | ...

data AdminResponse
  = ...
  | ARReport (QueueReportId, QueueReport) [AdminLink] (Maybe Int)
  | ARReportAdded QueueReportId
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
addAdminReport :: s -> q -> ContactLink -> Either QueueReport QueueReportId -> ReportStatus -> IO (Either ErrorType QueueReportId)
getReport :: s -> QueueReportId -> IO (Either ErrorType (Maybe (QueueReport, [ReportedQueue])))
getReportReason :: s -> ReportedQueueId -> IO (Either ErrorType (Maybe BlockingReason))
```

`Left` adds a new report linked to the queue; `Right` links an existing report. A queue already linked to the report is left unchanged. `addReviewedQueue` is removed.

## 2. State machines

Reported queue, by action:

| Action | Before | After |
|---|---|---|
| link of a report | none or any status | link added, counts + 1; new count + 1 when the report is newer than the status |
| Review on Add links | none, New, Reported again, Processed | link of a report of the operator, status In review, new count 0, `statusReportId` = newest link |
| Block | none, any status except Blocked | queue blocked, link of a report of the operator, status Blocked, new count 0 |
| delete a report on the queue's page | has 2 or more links | link removed, counts reduced |
| delete the last report | has 1 link | reported queue deleted |
| Delete all reports | any | all links and the reported queue deleted |

Report:

| Action | After |
|---|---|
| form on `/report` | one report, linked to every accepted queue of the form |
| Review all, Block all, Block selected | one report of the operator, linked to every queue of the action |
| Review or Block of one link | one report of the operator with one link |
| its last link removed | report deleted |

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
  P->>W: block [link, info, comment, report ID or null]
  W->>Q: queue of the link, or of its reported queue
  W->>W: list is not Blocked
  W->>B: block with info
  B->>Q: blockQueue, status of an existing reported queue
  W->>Q: addAdminReport, status Blocked
  W-->>P: report ID
```

Store log restore:

```mermaid
flowchart LR
  RQ[RQUEUE] -->|stored queue| U[update, keep links]
  RQ -->|new queue| P[(pending queues)]
  RP[REPORT] --> S[report stored]
  S -->|pending queue| F[queue with its first link]
  S -->|stored queue| A[link added]
  RL[RLINK] -->|pending queue| F
  RL -->|stored queue| A
  RS[RSTATUS] --> P
  RS --> U
  E[end of log] -->|each pending queue| O[report of the operator dated statusAt]
```

## 4. Protocol and API

Admin JSON:

| Command | `data` | Response |
|---|---|---|
| `getReport` | report ID | `report`: `[[id, report], links, blocks left]` |
| `addLink` | `[link, reason, comment, report ID]`; reason `"spam"`, `"content"` or `null`; report ID or `null` | `reportAdded`: report ID |
| `block` | `[link, {reason, notice}, comment, report ID]` | `reportAdded`: report ID |

A comment longer than 1000 characters is refused with the error `comment`. Reports have `fromAdmin: true|false`. A link has `reportReason` when a report of its queue has Spam or Content.

Admin page addresses: `#reports=<queue ID>` shows a queue and its reports; `#report=<report ID>` shows a report and its queues.

Store log records:

```
REPORT <rqId> <rId> <reason> <reportedAt> [admin] <comment JSON>
RLINK <rqId> <rId>
RREMOVE <rqId> <rId>
RDELETE <rqId>
```

`REPORT` adds a report and its link to a queue; `RLINK` links an existing report. A `REPORT` record without `admin` is a report of a person. A record of an old store log is read with the same meaning.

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

The down migration gives each link its own row of `queue_reports`: the first link keeps the row, every further link gets a copy.

A new reported queue is inserted with `last_report_id` 0, and its first link sets it in the same transaction. Each added link sets `last_report_id`; the removal of a link sets it to the newest remaining link. A report without links is deleted in the same transaction.

The import from a store log sets the identity of `queue_reports` above every report ID and every `status_report_id`.

## 6. Changes by module

| Module | Change |
|---|---|
| `QueueStore.hs` | `fromAdmin`, its store log encoding, `checkAdminReport`; `addStoredReport` returns `NonEmpty`; `isBlockedQueue` removed |
| `QueueStore/Types.hs` | `addQueueReport`, `addAdminReport`, `getReport`, `getReportReason`; `addReviewedQueue` removed |
| `QueueStore/STM.hs` | reports and links, deletion rules, restore of pending queues, next report number |
| `QueueStore/Postgres.hs` | `queue_report_queues`, `from_admin`, `last_report_id`, deletion rules, import and export |
| `QueueStore/Postgres/Migrations.hs`, `server_schema.sql` | migration above |
| `StoreLog.hs` | `RLINK` record |
| `StoreLog/ReadWrite.hs` | reports and links, pending queues during restore |
| `Server/Main.hs` | import and export of reports and links |
| `Web/Reports.hs` | one report for each form, `getReport`, `addLink` and `block` with comment and report ID, `reportReason`, comment length |
| `admin.js` | Reason and Comment fields on Add links, Comment in the Block dialog, preselected Block reason, one report for Review all, Block all and Block selected, report page, "Operator" in reports, deletion in every list |

## 7. Tests

| Rule or answer | Test |
|---|---|
| R1 | `testReportLists`, `testDeleteReports`, store log cases of old logs, schema dump |
| R2 | `testAdminCommands` (`reportReason`), `testAdminJSON` |
| R3 | `testRecordEncoding`, `testAdminJSON`, `testStoreLogRestart` |
| R4 | `testAddedLinks`, `testAddLinks` |
| R5 | `testReportForms`, `testSharedReports`, store log cases of links |
| R6 | `testAdminCommands`, `testAddLinks` |
| R7 | store log case of a deleted reviewed report |

## 8. Order of work

One pull request with these changes and the webhook (D5); the reports changes are committed first, and the numbering fix of D15 in its own commit.
