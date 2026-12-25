# Operator reports

## 1. Problem

A link added by the operator on Add links has no report and no date. A reported link can exist without reports, so its reason and history are lost. The Block dialog shows Spam for every link, whatever its reports say. A form with several links is stored as a separate report for each link, so the operator cannot see which links were reported together.

## 2. User stories

- U1. An operator adds a link on Add links and later sees when and by whom it was added, among the reports of the link.
- U2. An operator opens the Block dialog of a link and finds the reason of its reports already chosen.
- U3. An operator reads the reports of a link and tells the reports of people from the reports of the operator.
- U4. An operator opens a report and sees all links that were reported in it.

## 3. Product surface

| Place | Change |
|---|---|
| Add links | Reason and Comment fields; Review and Block add a report of the operator |
| Reports of a link | a report of the operator is marked "Operator"; each report has the link "Open report" in place of Delete; "Remove from all reports" in place of "Delete all reports" |
| Report page `#report=<id>` | the report, "Delete report", and every link of the report with its actions |
| Block dialog | the reason of the reports is preselected; a Comment field; every block adds a report of the operator |
| `/report` | up to 20 links in one report |
| Admin JSON | `fromAdmin` in each report |

## 4. Flows

Add links:

```mermaid
sequenceDiagram
  actor O as Operator
  participant P as admin.js
  participant S as smp-server
  O->>P: links, Reason, Comment
  P->>S: addLink [link, reason, comment, null]
  S->>S: new report of the operator, linked to the queue, status In review
  S-->>P: report ID
  P->>S: addLink [next link, reason, comment, report ID]
  S->>S: the same report linked to the next queue
  O->>P: Block, reason and comment in the dialog
  P->>S: block [link, info, comment, null]
  S->>S: block the queue, report of the operator, status Blocked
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
