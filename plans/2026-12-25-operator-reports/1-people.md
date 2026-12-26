# Operator reports

## 1. Problem

A link added by the operator on Add links has no report and no date. A reported link can exist without reports, so its reason and history are lost. The Block dialog shows Spam for every link, whatever its reports say. A form with several links is stored as a separate report for each link, so the operator cannot see which links were reported together.

An operator who handles reports in another tool, such as a help desk, learns of a new report only from the admin page.

## 2. User stories

- U1. An operator adds a link on Add links and later sees when and by whom it was added, among the reports of the link.
- U2. An operator opens the Block dialog of a link and finds the reason of its reports already chosen.
- U3. An operator reads the reports of a link and tells the reports of people from the reports of the operator.
- U4. An operator opens a report and sees all links that were reported in it.
- U5. An operator receives each new report in their own tool, once, with all its links and their profiles.
- U6. An operator loses no report when the server restarts or their tool is down for a while.
- U7. An operator who sets the webhook on a running server receives the reports made after that, and none of the older ones.

## 3. Product surface

| Place | Change |
|---|---|
| Add links | Reason and Comment fields; Review and Block add a report of the operator |
| Reports of a link | a report of the operator is marked "Operator"; each report has the link "Open report" in place of Delete; "Remove from all reports" in place of "Delete all reports" |
| Report page `#report=<id>` | the report, "Delete report", and every link of the report with its actions |
| Block dialog | the reason of the reports is preselected; a Comment field; every block adds a report of the operator |
| `/report` | up to 20 links in one report |
| Admin JSON | `fromAdmin` in each report; Review all, Block all and Block selected send all their links in one request |
| `[WEB]` settings | `report_webhook` and `report_webhook_auth` |
| Webhook call | a JSON POST request for each report |

## 4. Flows

Add links:

```mermaid
sequenceDiagram
  actor O as Operator
  participant P as admin.js
  participant S as smp-server
  O->>P: links, Reason, Comment
  P->>S: addLinks [links, reason, comment]
  S->>S: one new report of the operator, linked to each queue, status In review
  S-->>P: linkErrors: each link that failed, with its error
  O->>P: Block, reason and comment in the dialog
  P->>S: block [links, info, comment]
  S->>S: block each queue, one report of the operator, status Blocked
  S-->>P: linkErrors
```

Reported queue:

```mermaid
stateDiagram-v2
  [*] --> HasReports: report of a person
  [*] --> HasReports: Review or Block on the admin page
  HasReports --> HasReports: report added or deleted, status changed
  HasReports --> [*]: last report deleted, or Remove from all reports
```

Report:

```mermaid
stateDiagram-v2
  [*] --> Linked: form on /report, or action of the operator
  Linked --> Linked: a further queue linked, or a queue removed
  Linked --> NoLinks: last queue removed by Remove from all reports
  NoLinks --> [*]: Delete report
  Linked --> [*]: Delete report, or last link removed by the limit of 200 links
```

Webhook call of a report:

```mermaid
sequenceDiagram
  actor P as Person or operator
  participant S as smp-server
  participant W as webhook worker
  participant R as receiver
  P->>S: form on /report, or Review or Block
  S->>S: report saved, marked sent
  S->>S: each further link saved
  S->>S: after the last link, report marked unsent
  S-->>W: report complete
  loop until the receiver answers 2xx
    W->>S: report, its links and their profiles
    W->>R: POST {"report": ...}
  end
  W->>S: report marked sent
```

## 5. Rules

- R1 (U1, U3; D1). A reported queue always has at least one report; the database schema and the memory store type rule out a reported queue without reports.
- R2 (U2; D2). The Block dialog takes its preselected reason from the reports of the link.
- R3 (U3; D3). Each report has a flag "submitted by operator", `fromAdmin` in the admin JSON.
- R4 (U1; D4). A link added by the operator gets a report of the operator, dated at the addition.
- R5 (D13). A report is one submission: one form on `/report`, or one action of the operator; it is linked to every queue it names.
- R6 (D14). Every block on the admin page adds a report of the operator.
- R7 (D15). A report added after a restore is new for every queue whose status changed before it.
- R8 (U4; D17, D18). A report has one or more queues, and a queue can be in several reports; `#report=<id>` shows a report and its links.
- R9 (D21, D22). "Remove from all reports" on a queue's page removes the queue from all its reports; the reports stay, and a blocked queue stays blocked.
- R10 (D21, D23). A report is deleted only on its page, for all its queues; a queue left without reports leaves the lists.
- R11 (D20). A report left without queues by "Remove from all reports" is kept.
- R12 (D16). A report has up to 20 links.
- R13 (D24). Visible texts call a submission a "report" and mark a report of the operator "Operator".
- R14 (D25). The limit of 200 links of a queue deletes a report whose last link it removes.
- R15 (U5; D26, D29, D33, D37). Each report gets one webhook call with all its saved links, once all its links are saved; a form without a saved link gets none.
- R16 (U6; D27, D28). A call is retried until the receiver accepts it, also after a restart.
- R17 (U7; Q59, Q60). Reports saved before the upgrade, or while `report_webhook` is unset, get no call.
- R18 (D35). Without `report_webhook`, nothing is sent; an invalid webhook setting stops the server at start.
- R19 (D36). Dismiss, Unblock and deletions send nothing.

Behaviour that follows from the recommended answers, built and awaiting confirmation, is in questions.md.

## 6. Core types

```haskell
data QueueReport = QueueReport
  { reason :: Maybe BlockingReason,
    comment :: Text,
    reportedAt :: SystemSeconds,
    fromAdmin :: Bool
  }
```
