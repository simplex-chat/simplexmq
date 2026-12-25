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
  { reports :: TMap ReportedQueueId (ReportedQueue, NonEmpty (QueueReportId, QueueReport)),
    ...
  }

data SessionCommand
  = ...
  | ACAddLink ContactLink (Maybe BlockingReason)
  | ACBlockLink ContactLink BlockingInfo
  | ...

data AdminLink = AdminLink
  { link :: ContactLink,
    linkState :: Maybe LinkState,
    reported :: Maybe ReportedQueue,
    reportReason :: Maybe BlockingReason
  }
```

`QueueStoreClass`:

```haskell
addQueueReport :: s -> q -> ContactLink -> QueueReport -> IO (Either ErrorType ())
addAdminReport :: s -> q -> ContactLink -> QueueReport -> ReportStatus -> IO (Either ErrorType ())
getReportReason :: s -> ReportedQueueId -> IO (Either ErrorType (Maybe BlockingReason))
```

`addReviewedQueue` is removed.

## 2. State machines

Reported queue, by action:

| Action | Before | After |
|---|---|---|
| report of a person | none or any status | report added, counts + 1, new count + 1 |
| Review on Add links | none, New, Reported again, Processed | report of the operator added, status In review, new count 0, `statusReportId` = its ID |
| Block on Add links | none, any status except Blocked | queue blocked, report of the operator added, status Blocked, new count 0, `statusReportId` = its ID |
| delete a report | has 2 or more reports | report removed, counts reduced |
| delete the last report | has 1 report | reported queue deleted |
| Delete all reports | any | reported queue deleted |

`addAdminReport` checks the queue status: with status Blocked the queue may be blocked; with other statuses it must not be blocked.

## 3. Flows

Block on Add links:

```mermaid
sequenceDiagram
  participant P as admin.js
  participant W as Web/Reports.hs
  participant B as blockStoreQueue
  participant Q as queue store
  P->>W: blockLink [link, info]
  W->>Q: queue of the link, or of its reported queue
  W->>W: list is not Blocked
  W->>B: block with info
  B->>Q: blockQueue, status of an existing reported queue
  W->>Q: addAdminReport, status Blocked
```

Store log restore:

```mermaid
flowchart LR
  RQ[RQUEUE] -->|stored queue| U[update, keep reports]
  RQ -->|new queue| P[(pending queues)]
  RP[REPORT] -->|pending queue| F[queue with its first report]
  RP -->|stored queue| A[report added]
  RS[RSTATUS] --> P
  RS --> U
  E[end of log] -->|each pending queue| O[report of the operator dated statusAt]
```

## 4. Protocol and API

Admin JSON:

| Command | `data` |
|---|---|
| `addLink` | `[link, reason]`, reason `"spam"`, `"content"` or `null` |
| `blockLink` | `[link, {reason, notice}]` |

Reports have `fromAdmin: true|false`. A link has `reportReason` when a report of its queue has Spam or Content.

Store log `REPORT` record: `REPORT <rqId> <rId> <reason> <reportedAt> [admin] <comment JSON>`; a record without `admin` is a report of a person.

## 5. Database

Migration `20261225_operator_reports`:

```sql
ALTER TABLE queue_reports ADD COLUMN from_admin BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE reported_queues ADD COLUMN last_report_id BIGINT;

WITH added AS (
  INSERT INTO queue_reports (reported_queue_id, reason, comment, reported_at, from_admin)
  SELECT r.reported_queue_id, NULL, '', r.status_at, TRUE
  FROM reported_queues r
  WHERE NOT EXISTS (SELECT 1 FROM queue_reports q WHERE q.reported_queue_id = r.reported_queue_id)
  RETURNING reported_queue_id, queue_report_id
)
UPDATE reported_queues r
SET status_report_id = a.queue_report_id, report_count = r.report_count + 1
FROM added a
WHERE r.reported_queue_id = a.reported_queue_id;

UPDATE reported_queues r
SET last_report_id = (SELECT MAX(q.queue_report_id) FROM queue_reports q WHERE q.reported_queue_id = r.reported_queue_id);

ALTER TABLE reported_queues ALTER COLUMN last_report_id SET NOT NULL;

DROP INDEX idx_queue_reports_reported_queue_id;
ALTER TABLE queue_reports ADD CONSTRAINT queue_reports_reported_queue_id_queue_report_id_key UNIQUE (reported_queue_id, queue_report_id);

ALTER TABLE reported_queues ADD CONSTRAINT reported_queues_reported_queue_id_last_report_id_fkey
  FOREIGN KEY (reported_queue_id, last_report_id) REFERENCES queue_reports (reported_queue_id, queue_report_id)
  DEFERRABLE INITIALLY DEFERRED;
```

A new reported queue is inserted with `last_report_id` 0, and the insertion of its first report sets it in the same transaction. Each added report sets `last_report_id`; deletion of a report sets it to the newest remaining report.

## 6. Changes by module

| Module | Change |
|---|---|
| `QueueStore.hs` | `fromAdmin`, its store log encoding, `checkAdminReport`; `addStoredReport` returns `NonEmpty`; `isBlockedQueue` removed |
| `QueueStore/Types.hs` | `addAdminReport`, `getReportReason`; `addReviewedQueue` removed |
| `QueueStore/STM.hs` | `NonEmpty` reports, `addAdminReport`, deletion rules, restore of pending queues |
| `QueueStore/Postgres.hs` | `from_admin`, `last_report_id`, `addAdminReport`, deletion rules, import and export |
| `QueueStore/Postgres/Migrations.hs`, `server_schema.sql` | migration above |
| `StoreLog/ReadWrite.hs` | pending queues during restore |
| `Web/Reports.hs` | `ACAddLink` with reason, `ACBlockLink`, `reportReason` |
| `admin.js`, `reports.css` | Reason field on Add links, preselected Block reason, "Operator" in reports, deletion in every list |

## 7. Tests

| Rule or answer | Test |
|---|---|
| R1 | `testReportLists`, `testDeleteReports`, store log cases of old logs, schema dump |
| R2 | `testAdminCommands` (`reportReason`), `testAdminJSON` |
| R3 | `testRecordEncoding`, `testAdminJSON`, `testStoreLogRestart` |
| R4 | `testAddedLinks`, `testAddLinks` |

## 8. Order of work

One pull request with these changes and the webhook (D5); the reports changes are committed first.
