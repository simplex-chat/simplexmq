# Operator reports

## 1. Problem

A link added by the operator on Add links has no report and no date. A reported link can exist without reports, so its reason and history are lost. The Block dialog shows Spam for every link, whatever the reasons of its reports. A form with several links is stored as a separate report for each link, so the operator cannot see which links were reported together.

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
| Add links | Reason and Comment fields; Review and Block add a report of the operator; a link whose saved link is not updated is shown with the error, and its action and report are kept |
| Tab "Without links" | after Processed, shown while reports without links exist; each such report with its reason, time, comment, "Operator" mark and "Open report", newest first, in pages of 100; the tab row wraps, with "Add links" on a second line at 1280 px; the New list in place of the tab when it has no reports |
| Reports of a link | a report of the operator is marked "Operator"; each report has the link "Open report" in place of Delete; "Remove from all reports" in place of "Delete all reports" |
| Report page `#report=<id>` | the heading "Report" and the tab title "SimpleX Chat - Report"; the report, "Delete report", and every link of the report with its actions; "Back to the list" and "Delete report" lead to the tab "Without links" for a report opened from it, and to New otherwise |
| Block dialog | the reason of the reports is preselected; a Comment field; every block adds a report of the operator |
| `/report` | up to 20 links in one report; the text after a sent report is "Thank you for your report." or the text of `report_confirmation` |
| Admin JSON | `fromAdmin` in each report; one request with all links of Review all, Block all or Block selected |
| `[WEB]` settings | `report_webhook`, `report_webhook_auth` and `report_confirmation`; smp-server does not start with `report_webhook_auth` set and `report_webhook` unset |
| Webhook call | a JSON POST request for each report; the body of a call is at most 60 KB, and the profiles of the further links are left out |

Screens of a local server with test data:

`/report`, the result of one form with two links of one queue, a link of another server, a blocked link and one more link:

![/report results](images/1-01-report-form-results.png)

Report page of a report of the operator, with its two links:

![Report page](images/1-02-report-page.png)

Reports of a link, with a report of the operator, "Open report" and "Remove from all reports":

![Reports of a link](images/1-03-link-page-operator-report.png)

Add links with Reason and Comment:

![Add links](images/1-04-add-links-reason-comment.png)

Block dialog with the reason Content preselected from the reports of the link:

![Block dialog](images/1-05-block-dialog-preselected.png)

Confirmation of "Remove from all reports" for a blocked link:

![Remove from all reports](images/1-06-remove-from-all-reports.png)

Tab "Without links" with three reports, one of them a report of the operator:

![Without links](images/1-07-without-links-tab.png)

Report page of a report opened from the tab "Without links":

![Report without links](images/1-08-without-links-report-page.png)

## 4. Flows

Add links:

```mermaid
sequenceDiagram
  actor O as Operator
  participant P as Admin page
  participant S as smp-server
  O->>P: links, Reason, Comment, Review or Review all
  P->>S: links, reason, comment
  S->>S: one new report of the operator, linked to each queue, status In review
  S-->>P: each link that failed, with its error
  O->>P: Block or Block all, reason and comment in the dialog
  P->>S: links, reason, notice, comment
  S->>S: block each queue, one report of the operator, status Blocked
  S-->>P: each link that failed, with its error
```

Reason preselected in the Block dialog:

```mermaid
flowchart LR
  L[links of the dialog] --> R[reason of each link: newest report with Spam or Content, or none]
  R -->|one reason for all links| P[reason preselected, Block enabled]
  R -->|different reasons, or none for all| E[empty option, Block disabled until a reason is chosen]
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
  Linked --> NoLinks: last queue removed from all its reports by the operator
  NoLinks --> [*]: Delete report
  Linked --> [*]: Delete report, or last link removed under the limit of 200 links
  note right of NoLinks: listed on the tab Without links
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
  opt report_webhook set
    S->>S: after the last link, report marked unsent
    S-->>W: report complete
    loop until the receiver answers 2xx
      W->>S: report, its links and their profiles
      W->>R: POST {"report": ...}
    end
    W->>S: report marked sent
  end
```

## 5. Rules

- R1 (U1, U3; D1, D6). A reported queue always has at least one report.
- R2 (U2; D2, D10). In the Block dialog, the reason is preselected from the reports of the link.
- R3 (U3; D3). Each report has a flag "submitted by operator", `fromAdmin` in the admin JSON.
- R4 (U1; D4). A link added by the operator gets a report of the operator, dated at the addition.
- R5 (D13). A report is one submission: one form on `/report`, or one action of the operator; it is linked to every queue it names.
- R6 (D14). Every block on the admin page adds a report of the operator.
- R7 (D15). A report added after a restore is new for every queue whose status changed before it.
- R8 (U4; D17, D18). A report has one or more queues, and a queue can be in several reports; `#report=<id>` shows a report and its links.
- R9 (D21, D22). With "Remove from all reports" on a queue's page, the queue is removed from all its reports; the reports stay, and a blocked queue stays blocked.
- R10 (D7, D21, D23). A report is deleted only on its page, for all its queues; a queue left without reports leaves the lists.
- R11 (D20, D68). A report left without queues by "Remove from all reports" is kept and listed on the tab "Without links".
- R12 (D16, D39, D51). A report has up to 20 links, counted as typed; the links field of Add links has the same limit.
- R13 (D24). Visible texts call a submission a "report" and mark a report of the operator "Operator".
- R14 (D25). A report whose last link is removed under the limit of 200 links of a queue is deleted.
- R15 (U5; D26, D29, D31, D33, D37). Each report gets one webhook call with all its saved links, once all its links are saved; a form without a saved link gets none.
- R16 (U6; D27, D28). A call is retried until the receiver accepts it, also after a restart.
- R17 (U7; D74, D75). Reports saved before the upgrade, or while `report_webhook` is unset, get no call.
- R18 (D35, D83). Without `report_webhook`, nothing is sent; smp-server does not start with an invalid webhook setting, or with `report_webhook_auth` set and `report_webhook` unset.
- R19 (D36). No call is made for Review in the lists, Dismiss, Unblock or deletions.
- R20 (U1, U3; D8, D14, D38). A report of the operator has the reason chosen by the operator and an optional comment.
- R21 (U5; D29, D30, D32, D35). A call contains only the report number, the saved links with their profiles without images, the reason, the comment, the operator mark and the time of the report. The address of the receiver and its authorization are set only by the operator, in the server settings; authorization over http is accepted only to localhost, and redirects are not followed.
- R22 (U1, U3; D9). At the upgrade, each reported queue without reports gets a report of the operator with the reason Other, dated at its last status change.
- R23 (U3; D12). A report of the operator is not counted as new.
- R24 (U5; D87). The body of a call is at most 60 KB; the profiles of the further links are left out.
- R25 (D71). When the saved link of a queue is not updated after Review or Block, the link is shown with the error; the action and its report of the operator are kept.
- R26 (D92). After a sent report, `/report` shows "Thank you for your report.", or the text of `report_confirmation` set by the operator.

Further behaviour is decided in 2-decisions.md.

## 6. System design

```mermaid
flowchart LR
  P[Person] -->|form| RP["/report page"]
  O[Operator] -->|actions| AP[admin page]
  RP --> S[smp-server]
  AP --> S
  S --> ST[(reports and reported queues: memory store with store log, or PostgreSQL)]
  S -->|report complete, report_webhook set| W[webhook worker]
  W -->|oldest unsent report| ST
  W -->|POST| R[receiver of the operator]
  W -->|sent mark| ST
```

Reports and reported queues depend on each other:

```mermaid
flowchart LR
  DR[Delete report] --> RD[report and its links deleted]
  RD -->|queue left without reports| QD[reported queue deleted, a blocked queue stays blocked]
  RF[Remove from all reports] --> QR[queue removed from its reports, reported queue deleted]
  QR -->|report left without links| RK[report kept, listed on the tab Without links]
  LIM[limit of 200 links of a queue] --> LD[one older link of the queue removed]
  LD -->|report left without links| RD2[report deleted]
```

## 7. Core types

```haskell
data QueueReport = QueueReport
  { reason :: Maybe BlockingReason,
    comment :: Text,
    reportedAt :: SystemSeconds,
    fromAdmin :: Bool
  }
```
