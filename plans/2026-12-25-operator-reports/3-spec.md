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
    unsentReports :: TVar (Set QueueReportId),
    ...
  }

data ReportCounts = ReportCounts
  { countNew :: Int,
    countReview :: Int,
    countReported :: Int,
    countBlocked :: Int,
    countProcessed :: Int,
    countUnlinked :: Int
  }

data SessionCommand
  = ...
  | ACGetReport QueueReportId
  | ACGetUnlinkedReports (Maybe QueueReportId)
  | ACAddLinks (NonEmpty ContactLink) (Maybe BlockingReason) Text
  | ACBlock (NonEmpty ContactLink) BlockingInfo Text
  | ACDeleteReport QueueReportId
  | ACRemoveFromReports ReportedQueueId
  | ...

data LinkAction
  = LAReview (Maybe BlockingReason)
  | LABlock BlockingInfo

data AdminResponse
  = ...
  | ARReport (QueueReportId, QueueReport) [AdminLink] (Maybe Int)
  | ARUnlinkedReports ReportCounts [(QueueReportId, QueueReport)] (Maybe Int)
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

data ReportWebhookConfig = ReportWebhookConfig
  { webhookUrl :: String,
    webhookAuth :: Maybe RpcAuth,
    retryInterval :: RetryInterval,
    webhookTimeout :: Int
  }

data ReportWebhook = ReportWebhook
  { webhookRequest :: HC.Request,
    webhookManager :: HC.Manager,
    retryInterval :: RetryInterval,
    webhookTimeout :: Int,
    reportSaved :: TMVar (),
    unmarkedReports :: TVar (Set QueueReportId)
  }

data ReportsWeb = ReportsWeb
  { ...,
    reportConfirmation :: Text,
    reportWebhook :: Maybe ReportWebhook
  }
```

`reports` holds the links of a queue, newest report first. `storedReports` holds each report and the queues it is linked to; an empty set marks a report without links. `countUnlinked` is the number of reports without links. `webhookTimeout` is `reportWebhookTimeout`, 10 s, in Main.hs; tests set a shorter one. `unmarkedReports` holds the reports whose unsent mark was not saved.

`QueueStoreClass`:

```haskell
addQueueReport :: s -> q -> ContactLink -> Either QueueReport QueueReportId -> IO (Either ErrorType QueueReportId)
addAdminReport :: s -> q -> ContactLink -> Either QueueReport QueueReportId -> ReportStatus -> SystemSeconds -> IO (Either ErrorType QueueReportId)
getReport :: s -> QueueReportId -> IO (Either ErrorType (Maybe (QueueReport, [ReportedQueue])))
getUnlinkedReports :: s -> Maybe QueueReportId -> Int -> IO (Either ErrorType [(QueueReportId, QueueReport)])
getReportCounts :: s -> IO (Either ErrorType ReportCounts)
getReportReason :: s -> ReportedQueueId -> IO (Either ErrorType (Maybe BlockingReason))
deleteQueueReport :: s -> QueueReportId -> IO (Either ErrorType ())
removeFromReports :: s -> ReportedQueueId -> IO (Either ErrorType ())
getUnsentReport :: s -> IO (Either ErrorType (Maybe QueueReportId))
setReportSent :: s -> QueueReportId -> Bool -> IO (Either ErrorType ())
```

With `Left`, a new report is added and linked to the queue; with `Right`, an existing report is linked. A queue already linked to the report is left unchanged. `addReviewedQueue` and `deleteQueueReports` are removed. `getUnlinkedReports` returns the reports without links whose IDs are below the given ID, newest first, up to the given number.

Server.hs:

```haskell
runSMPServerEnv :: MsgStoreClass s => TMVar Bool -> Env s -> Maybe AttachHTTP -> [IO ()] -> IO ()
```

The further threads are run in `raceAny_` with the other threads of the server, before `stopServer`.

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
| its last link removed by Remove from all reports | report kept without links, listed on the tab Without links |
| its last link removed under the limit of 200 links of a queue | report deleted; in PostgreSQL, while another transaction holds it, kept without links and listed on the tab Without links |
| Delete report | report and all its links deleted |

Sent mark of a report:

```mermaid
stateDiagram-v2
  [*] --> Saving: report saved as sent
  Saving --> Saving: further link saved
  Saving --> Unsent: last link saved, report_webhook set, mark saved, reportSaved filled
  Saving --> Done: last link saved, report_webhook unset
  Saving --> Done: restart before the last link
  Saving --> Marking: last link saved, report_webhook set, mark not saved, error logged, reportSaved filled
  Marking --> Marking: mark not saved by the worker, after the retry interval
  Marking --> Unsent: mark saved by the worker
  Marking --> Done: restart before the mark is saved
  Unsent --> Done: call accepted, mark saved
  Unsent --> Unsent: call accepted, mark not saved, the call is sent again
  Unsent --> [*]: report deleted
  Done --> [*]: report deleted
```

`Saving` and `Done` are stored as sent. `Unsent` is stored as unsent. In `Marking`, the report ID is in `unmarkedReports`, and the worker saves the mark before its next call. A mark that `setReportSent` returns as `Left` is saved in neither the memory store nor PostgreSQL: in the memory store, the set of unsent reports is changed only after the store log write; in PostgreSQL, the transaction is rolled back, and a failed write of its store log is only logged.

Worker:

```mermaid
stateDiagram-v2
  [*] --> Marking
  Marking --> Marking: store error of setReportSent rId False, after the retry interval
  Marking --> Reading: each report of unmarkedReports marked unsent and removed from it
  Reading --> Reading: store error of getUnsentReport, after the retry interval
  Reading --> Waiting: no unsent report
  Waiting --> Marking: reportSaved taken
  Reading --> Sending: oldest unsent report
  Sending --> Sending: store error, HTTP error, timeout or non-2xx, after the retry interval
  Sending --> Marking: report deleted
  Sending --> Marking: 2xx, setReportSent rId True
```

```
forever
  each rId of unmarkedReports: withRetryInterval retryInterval
    setReportSent rId False: Right -> rId removed from unmarkedReports, Left -> error logged, retry
  rId_ <- withRetryInterval retryInterval: getUnsentReport, retried on a store error
  Nothing -> take reportSaved
  Just rId -> withRetryInterval retryInterval
    getReport rId: Nothing -> done
    queues: link and content of each reported queue, read now
    POST, webhookTimeout: 2xx -> setReportSent rId True, other -> retry
```

## 3. Flows

Form on `/report`:

```mermaid
flowchart LR
  F[form] --> L1[first accepted queue]
  L1 -->|addQueueReport Left report| R[(report ID)]
  R --> L2[next accepted queue]
  L2 -->|addQueueReport Right report ID| R
  R --> C[completeReport]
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
    opt queue found by its link
      W->>Q: updateReportedLink
      opt link not saved
        W->>W: link and error added to linkErrors, report ID kept for the further links
      end
    end
  end
  W->>Q: completeReport: report marked unsent, when report_webhook is set
  W-->>P: linkErrors [[link, error]]
```

`addLinks` is processed with the same steps, with `checkReviewed` in place of the block, and status In review.

```
completeReport rId, when report_webhook is set:
  setReportSent rId False: Left -> error logged, rId added to unmarkedReports
  fill reportSaved
```

Tabs of the admin page, in this order, and the views they open:

```mermaid
flowchart LR
  N["New #new"] --> R["In review #review"]
  R --> RA["Reported again #reported"]
  RA --> B["Blocked #blocked"]
  B --> P["Processed #processed"]
  P --> U["Without links #unlinked, while countUnlinked > 0"]
  U --> A["Add links #add"]
  U -->|"no reports: #new replaces #unlinked"| N
  U -->|"Open report, browser Back or Forward, typed address"| RU["report page #report=id, reportBack #unlinked"]
  RU -->|Back to the list, Delete report| U
  O["any other view, a reload, a new browser tab"] --> RN["report page #report=id, reportBack #new"]
  RN -->|Back to the list, Delete report| N
```

The view `#unlinked` is opened with `getUnlinkedReports` and `null`, then with the ID of the last received report, until the shown number of reports, 100 at first, is reached or a page has fewer than 100 reports; "Show <n> more" raises that number by 100, as in the other lists. Each report is shown as on a queue's page, without the mark "New". The tab is left out of the bar when `unlinked` is 0. When the view receives no reports, `#unlinked` is replaced by `#new` with `history.replaceState`, as after "Delete report", and the New list is shown.

`reportBack` is the address of "Back to the list" and of the view after "Delete report", `#new` when the page is loaded. At each `hashchange`, `reportBack` is set to `#unlinked` when `shownHash`, the address of the view shown before the change, is `#unlinked`, and to `#new` otherwise. `shownHash` is set by `show` after a view is drawn, also after the `history.replaceState` of "Delete report" and of the redirect of an empty tab.

Link and profile of a reported queue, for the admin page and for the call (`reportedLinkState`):

```mermaid
flowchart LR
  RQ[reported queue] -->|no recipient ID| N[no link state]
  RQ -->|recipient ID| G[getQueueRec]
  G -->|AUTH| N
  G -->|other error| E[error]
  G -->|queue| S[getLinkState of the saved link]
```

Server start, with `report_webhook` set:

```mermaid
flowchart LR
  M[Main.hs] -->|ReportWebhook| W[newReportsWeb]
  W -->|reportsWebThreads: runReportWebhook| R[runSMPServerEnv further threads]
  R --> A[raceAny_ with the server threads]
  A -->|thread ends or fails, other threads cancelled| S[stopServer]
```

The worker is not run in maintenance mode; the server stops on an exception of the worker, as on an exception of the other threads.

Store log restore:

```mermaid
flowchart LR
  RN[RNEW] --> S[(reports)]
  RN -->|unsent| US[(unsent reports)]
  RSE[RSENT] -->|removed| US
  RUS[RUNSENT] -->|added| US
  RQ[RQUEUE] -->|stored queue| U[update, keep links]
  RQ -->|new queue| P[(pending queues)]
  RL[RLINK] -->|pending queue| F[queue with its first link]
  RL -->|stored queue| A[link added]
  RS[RSTATUS] --> P
  RS --> U
  RD[RDROP] --> D[report and its links deleted]
  RU[RUNLINK] --> X[queue removed from its reports]
  RT[RLAST] --> N[next report ID above it]
  RQT[RQLAST] --> NQ[next reported queue number above it]
  OR[old REPORT] --> S
  OR --> F
  OR --> A
  OR --> C[counted as new]
  OD[old RREMOVE, RDELETE] --> OX[reports of the queue removed]
  OX -->|queue left without reports, kept by the old server| P
  E[end of log] -->|each pending queue| O[report of the operator dated statusAt]
  O --> CR[recipient ID removed from each reported queue whose queue is not restored]
```

At the restore of RQUEUE and RSTATUS, the next report number is raised above their status report ID. The recipient ID of a reported queue is removed at the end of the log, as at a deletion of the queue in the running server, also when the DELETE record of the queue was written between RQUEUE and the first link. A report of an old `REPORT` record is counted as new also when its ID is below the status report ID.

## 4. Protocol and API

Admin JSON:

| Command | `data` | Response |
|---|---|---|
| `getReport` | report ID | `report`: `[[id, report], links, blocks left]` |
| `getUnlinkedReports` | `null`, or a report ID: the reports below it | `unlinkedReports`: `[counts, [[id, report]], blocks left]` |
| `addLinks` | `[links, reason, comment]`; reason `"spam"`, `"content"` or `null` | `linkErrors`: `[[link, error]]` |
| `block` | `[links, {reason, notice}, comment]` | `linkErrors`: `[[link, error]]` |
| `deleteReport` | report ID | `ok` |
| `removeFromReports` | reported queue ID | `ok` |

The comment of `addLinks` and `block` is cleaned as the comment of `/report`: NUL characters are removed, CRLF becomes LF, and spaces at both ends are removed. A cleaned comment longer than 1000 characters is refused with the error `comment`. Reports have `fromAdmin: true|false`. A link has `reportReason` when a report of its queue has Spam or Content. The counts of `links` and `unlinkedReports` have `unlinked`, from `countUnlinked`. In `linkErrors` of `addLinks` and `block`, a link whose saved link is not updated has the error of the store, and its action and report are kept.

Admin page addresses: `#reports=<queue ID>` shows a queue and its reports; `#report=<report ID>` shows a report and its queues.

Webhook request:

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

`Authorization` is left out without `report_webhook_auth`. Redirects are not followed.

Size of the body (`webhookBody`, `maxWebhookBodySize` = 61440 bytes): the body of a call is at most 60 KB; the profiles of the further links are left out. `content` is added to the links in the order of `queues` while the encoded body stays within that size; from the first link whose `content` would exceed it, that link and every later link are sent without `content`. Every link is sent.

```mermaid
flowchart TD
  Q[n links of the report] --> K[k = n]
  K --> E[body encoded: content for the first k links]
  E -->|at most 61440 bytes| S[POST]
  E -->|above 61440 bytes, k > 1| D[k - 1]
  D --> E
  E -->|above 61440 bytes, k = 1| Z[body encoded without content]
  Z --> S
```

Settings:

| Setting | Check | Error at start |
|---|---|---|
| `report_webhook` | `validateUrl` | `Error: [WEB] report_webhook: <reason>` |
| `report_webhook_auth` | `parseRpcAuth` | `Error: [WEB] report_webhook_auth: <reason>` |
| `report_webhook_auth` without `report_webhook` | `reportWebhookConfig` | `Error: [WEB] report_webhook_auth is set without report_webhook` |

An empty port is refused by `validateUrl` also for `resolver_endpoint`.

`report_confirmation` is read in Main.hs and passed to `newReportsWeb` as `reportConfirmation`; it is shown escaped, in one paragraph, on the page of one link and above the results on the page of several links, when a link of the form is accepted. `defaultReportConfirmation` of Web/Reports.hs is "Thank you for your report.", also written by Init.hs into the generated ini file:

```
# Text shown on the page /report after a report is sent.
# report_confirmation = Thank you for your report.
```

```mermaid
flowchart LR
  I["[WEB] report_confirmation"] -->|missing or empty| D[defaultReportConfirmation]
  I -->|text| T[that text]
  D --> R[reportConfirmation]
  T --> R
  R -->|a report accepted for one link or more| P["/report: paragraph of the text, then the results of each link"]
```

Store log records:

```
RNEW <rId> [unsent ]<reason> <reportedAt> [admin ]<comment JSON>
RLINK <rqId> <rId>
RDROP <rId>
RUNLINK <rqId>
RLAST <rId>
RQLAST <rqId>
RSENT <rId>
RUNSENT <rId>
```

An `RNEW` record without `admin` is a report of a person. A new report is logged as `RNEW` without `unsent`; `RUNSENT` follows its last link. A report of `RNEW` without `unsent`, or of the old `REPORT`, is restored as sent. At compaction, `unsent` is written for unsent reports, `RLAST` with the last report ID of the server when that ID is above all written report and status IDs, and `RQLAST` with the last reported queue number when it is above all written reported queue numbers; at the restore, the next report ID and the next reported queue number are raised above them. At the export from PostgreSQL, the last values of the sequences of `queue_reports` and `reported_queues` are written the same way. At the import, the IDs of reports and the numbers of reported queues are kept; the sequence of `queue_reports` is set above the last report ID, and the sequence of `reported_queues` above the last reported queue number. `REPORT`, `RREMOVE` and `RDELETE` are read from old store logs only, with the meaning they had on the old server.

## 5. Database

```sql
queue_reports
  queue_report_id BIGINT PRIMARY KEY GENERATED ALWAYS AS IDENTITY
  reason TEXT
  comment TEXT NOT NULL
  reported_at BIGINT NOT NULL
  from_admin BOOLEAN NOT NULL DEFAULT FALSE
  webhook_sent BOOLEAN NOT NULL DEFAULT TRUE
  INDEX (queue_report_id) WHERE NOT webhook_sent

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
  A[add from_admin] --> B[report of the operator for each reported queue without reports, dated status_at; its status_report_id set to that report, report_count + 1]
  B --> C[create queue_report_queues, one link for each row of queue_reports]
  C --> D[drop queue_reports.reported_queue_id]
  D --> E[add last_report_id, set to the newest link, add the foreign key]
  E --> F[add webhook_sent, true for existing reports, and its index]
```

Its down migration:

```mermaid
flowchart TD
  W[drop the index of webhook_sent and webhook_sent] --> A
  A[drop the foreign key and last_report_id] --> B[add queue_reports.reported_queue_id]
  B --> C[one new row of queue_reports for each link, IDs above all report IDs, in the order of report ID]
  C --> D[status_report_id: the newest new row of the queue whose report ID is not above the old status_report_id, or 0]
  D --> E[rows without a queue deleted, so reports without links are deleted]
  E --> F[sequence set above the new IDs]
  F --> G[drop queue_report_queues and from_admin]
```

`report_count` and `new_report_count` are kept by the down migration.

The import from a store log and the export to it keep the marks.

A new reported queue is inserted with `last_report_id` 0, and it is set by its first link in the same transaction. With each added link, `last_report_id` is set; with the deletion of a report, it is set to the newest remaining link of each of its queues, or a queue left without links is deleted.

Locks, in this order: the row of `msg_queues` of the queue when a report is added to it or linked to it; the row of `queue_reports` (`FOR UPDATE`) when a report is linked to a further queue or deleted; then the rows of `reported_queues`. With the deletion of a report, only the queues whose links were deleted are adjusted. Under the limit of 200 links, a report left without links is deleted only when no other transaction holds that report (`SKIP LOCKED`).

Reports without links are selected from `queue_reports` with `NOT EXISTS` of a row of `queue_report_queues`, ordered by `queue_report_id` descending, below the ID of the request; `countUnlinked` is counted by the same condition in the transaction of the other counts.

At the import from a store log, the identity of `queue_reports` is set above every report ID and every `status_report_id`, and reported queues are inserted with their numbers (`OVERRIDING SYSTEM VALUE`) and with `last_report_id` of their newest link, with the identity of `reported_queues` set above every number and the `RQLAST` number.

## 6. Changes by module

| Module | Change |
|---|---|
| `QueueStore.hs` | `fromAdmin`, its store log encoding, `checkAdminReport`; `droppedReport` in place of `addStoredReport`; `isNewReport` exported; `isBlockedQueue` removed; `countUnlinked` |
| `QueueStore/Types.hs` | `addQueueReport`, `addAdminReport`, `getReport`, `getUnlinkedReports`, `getReportReason`, `deleteQueueReport`, `removeFromReports`, `getUnsentReport`, `setReportSent`; `addReviewedQueue` and `deleteQueueReports` removed |
| `QueueStore/STM.hs` | reports and links, deletion rules, restore of pending queues, `clearDeletedRecipients`, next report number, `unsentReports` changed after the store log write, reports without links and their count |
| `QueueStore/Postgres.hs` | `queue_report_queues`, `from_admin`, `last_report_id`, `webhook_sent`, deletion rules, import of reported queues with their numbers, import and export with the sequences of `queue_reports` and `reported_queues`, reports without links and their count |
| `QueueStore/Postgres/Migrations.hs`, `server_schema.sql` | migrations above |
| `StoreLog.hs` | `RNEW` with `unsent`, `RLINK`, `RDROP`, `RUNLINK`, `RLAST`, `RQLAST`, `RSENT` and `RUNSENT` records |
| `StoreLog/ReadWrite.hs` | reports and links, pending queues during restore, recipient IDs of deleted queues removed at the end of the restore, old `REPORT` counted as new |
| `Server.hs` | further threads of `runSMPServerEnv` |
| `Server/Main.hs` | import and export of reports and links; webhook settings, `report_webhook_auth` refused without `report_webhook`, the threads of the reports page as further threads; empty port; `report_confirmation` |
| `Main/Init.hs` | webhook settings and `report_confirmation` as comments |
| `Names/HttpResolver.hs` | `authHeader` exported |
| `Web/Reports.hs` | one report for each form, `getReport`, `addLinks` and `block` with links and comment, `deleteReport` with a report ID, `removeFromReports`, `reportReason`, comment length, limit of 20 links; `ReportWebhook`, `completeReport`, worker with the retry of unsent marks, `reportsWebThreads`, request, `reportedLinkState`; `LinkAction` for Review and Block of admin links; the error of the saved link in `linkErrors`; `getUnlinkedReports`; the size of the body of a call; `reportConfirmation` and `defaultReportConfirmation` |
| `admin.js` | Reason and Comment fields on Add links, Comment in the Block dialog, preselected Block reason, one request and one report for Review all, Block all and Block selected, report page with the heading "Report" and Delete report, "Open report" on a queue's page, "Remove from all reports", "Operator" in reports, the tab Without links |

## 7. Tests

| Rule or decision | Test |
|---|---|
| R1 | `testReportLists`, `testDeleteReports`, `testOldSchemaMigration`, store log cases of old logs, schema dump |
| R2 | `testAdminCommands` (`reportReason`), `testAdminJSON` |
| R3 | `testRecordEncoding`, `testAdminJSON`, `testStoreLogRestart` |
| R4 | `testAddedLinks`, `testAddLinks` |
| R5 | `testReportForms`, `testSharedReports`, store log cases of links |
| R6 | `testAdminCommands`, `testAddLinks` |
| R7 | store log case of a deleted reviewed report, `testStoreLogRestart`, `testLinkAfterStatus` |
| R8 | `testSharedReports`, `testReportForms`, `testAddLinks` |
| R9 | `testAddAndDeleteReports`, `testAdminCommands`, store log case of `RUNLINK` |
| R10 | `testDeleteReports`, `testReportForms`, `testDeleteWhileLinked`, store log case of `RDROP` |
| R11 | `testReportForms`, store log case of a report without queues |
| R12 | `testReportPage` |
| R13 | not tested: texts of admin.js |
| R14 | `testReportLimit`, `testStoreLogRestart`, store log cases of the oldest link above the limit |
| R15 | `testWebhookCalls`, `testReportWebhook`, `smpServerTestStatic` |
| R16 | `testWebhookRetries`, `testWebhookReceiverDown`, `testWebhookTimeout`, `testWebhookRestart` in both stores, `testUnsentReports`, `testUnsentReportsRestart` in both stores |
| D85 | `testExtraThreadsStop`, `testExtraThreadError`, `testMaintenanceThreads` |
| D77 | `testUnsentMarkRetryLog`, `testUnsentMarkRetryDB` |
| D72, D43 | `testStoreLogRestart`, `testRecordEncoding`, `testLastReportedQueueExport`, store log cases of removed reported queues |
| D73 | store log case of a reported queue above a removed lower number, imported and exported in PostgreSQL |
| Queue deleted before the first link of its reported queue | store log cases of a DELETE before `RLINK` and before the old `REPORT` |
| D67, D30 | `testReportWebhook` (links typed out of order, a profile that cannot be read) |
| R17, D74, D75 | `testSentMarkMigration`, `testRecordEncoding`, store log cases of old and unsent reports, `testReportWebhook` |
| R18, D81, D83 | `testStartInvalidAdminSettings`, `validateUrlSpec` |
| R19 | `testReportWebhook` |
| R20 | `testAddLinks`, `testAdminCommands` |
| R21 | `testWebhookCalls`, `testReportWebhook`, `testWebhookReceiverDown`, `testStartInvalidAdminSettings` (authorization over http), `testWebhookRetries` (redirect) |
| R22 | `testOldSchemaMigration`, store log cases of old logs |
| R23 | `testAddLinks`, `testAdminCommands` |
| D70 | `testDownMigration` |
| D17, old store logs | store log case of an old report after a status change |
| D79 | `testWebhookCalls` |
| D80, D31, D37 | `testReportWebhook`, `testWebhookCalls` |
| D37, D65 | `testAddLinks`, `testAdminCommands`, `testBlockQuota`, `testAdminJSON` |
| D46 | `testUnsentReports`, `testUnsentReportsRestart` in both stores, store log case of a report without `RUNSENT` |
| R11, D68, D47 | `testSharedReports` and `testUnlinkedReports` in both stores, `testKeptDroppedReport`, `testAdminJSON`, the counts of `reportLists` |
| R25, D71 | `testSavedLinkError` |
| R24, D87 | `testWebhookBodySize` |
| R26, D92 | `testReportPage` (default text), `testReportConfirmation` (text of the setting, escaped) |

## 8. Order of work

One pull request with these changes and the webhook (D5): the reports changes, with the numbering fix of D15 and the limit of D16 in commits of their own, then the webhook, then the fixes of the review rounds.
