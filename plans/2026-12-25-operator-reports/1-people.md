# Operator reports

## 1. Problem

A link added by the operator on Add links has no report and no date. A reported link can exist without reports, so its reason and history are lost. The Block dialog shows Spam for every link, whatever its reports say.

## 2. User stories

- U1. An operator adds a link on Add links and later sees when and by whom it was added, among the reports of the link.
- U2. An operator opens the Block dialog of a link and finds the reason of its reports already chosen.
- U3. An operator reads the reports of a link and tells the reports of people from the reports of the operator.

## 3. Product surface

| Place | Change |
|---|---|
| Add links | a Reason field; Review and Block add a report of the operator |
| Reports of a link | a report of the operator is marked "Operator" |
| Block dialog | the reason of the reports is preselected |
| Admin JSON | `fromAdmin` in each report |

## 4. Flows

Add links:

```mermaid
sequenceDiagram
  actor O as Operator
  participant P as admin.js
  participant S as smp-server
  O->>P: links, Reason
  P->>S: addLink [link, reason]
  S->>S: report of the operator, status In review
  O->>P: Block, reason in the dialog
  P->>S: blockLink [link, info]
  S->>S: block the queue, report of the operator, status Blocked
```

Reported queue:

```mermaid
stateDiagram-v2
  [*] --> HasReports: report of a person
  [*] --> HasReports: Review or Block on Add links
  HasReports --> HasReports: report added or deleted, status changed
  HasReports --> [*]: last report deleted, or Delete all reports
```

## 5. Rules

- R1 (U1, U3; D1). A reported queue always has at least one report; the database schema and the memory store type rule out a reported queue without reports.
- R2 (U2; D2). The Block dialog takes its preselected reason from the reports of the link.
- R3 (U3; D3). Each report has a flag "submitted by operator", `fromAdmin` in the admin JSON.
- R4 (U1; D4). A link added by the operator gets a report of the operator, dated at the addition.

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
