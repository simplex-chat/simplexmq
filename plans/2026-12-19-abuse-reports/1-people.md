# Link reports

## 1. User stories

- U1. A person opens a link page on the server, follows "Report this link to the server operator", picks a reason, adds a comment and sends the report.
- U2. A person who opens the report page of a blocked link sees the words the app shows for a blocked connection.
- U3. An operator logs in at `/admin` and sees the reported queues with their report counts in five lists: New, In review, Reported again, Blocked and Processed.
- U4. An operator sees the profile of a reported link: name, description, image and welcome message.
- U5. An operator opens all stored reports of a queue: reason, comment and time.
- U6. An operator blocks a queue, puts it in review, dismisses it, unblocks it or deletes its reports.
- U7. An operator who is logged in opens the report page of any link on the server and blocks it there.
- U8. A queue that was dismissed or unblocked keeps that decision when it is reported again; it is shown in Reported again with the count of reports since the decision.

## 2. Pages

Both pages are rendered by smp-server, in the style of the server information page, with its theme switch.

| Page | Who | Shows |
|---|---|---|
| `/report` | anyone | the link field, the reasons and the comment |
| `/report?link=<link>` | anyone | the link, the reasons and the comment; the blocked message for a blocked link |
| `/report?link=<link>` | operator | the same, then the profile, the queue status, the reports and the actions |
| `/admin` | operator | the login form, or the tabs and the queues of one list |
| `/admin?report=<reported queue ID>` | operator | the profile, the queue status, all stored reports and the actions |

Reasons, as the app names them:

- Spam
- Content violates conditions of use
- Other

Blocked message, as the app shows it:

- Title: "Connection blocked".
- Text: "Connection is blocked by server operator: \<reason\>."
- Link: "How it works", to the blog post on server abuse.

After a report: "Thank you for your report, we will review it and act as appropriate."

## 3. Flows

Report:

```mermaid
flowchart LR
  A[Link page] --> B["/report?link=..."]
  B --> C{Queue status}
  C -- active --> D[Form] --> E[POST /report] --> F[Thank you]
  C -- blocked --> G[Connection blocked]
  C -- not on this server --> H[Not hosted]
```

Status of a reported queue:

```mermaid
stateDiagram-v2
  [*] --> New: first report
  New --> InReview: Review
  New --> Dismissed: Dismiss
  InReview --> Dismissed: Dismiss
  New --> Blocked: Block
  InReview --> Blocked: Block
  Dismissed --> Blocked: Block
  Unblocked --> Blocked: Block
  Blocked --> Unblocked: Unblock
  Unblocked --> Dismissed: Dismiss, if reported again
  Dismissed --> Dismissed: report
  Unblocked --> Unblocked: report
  New --> [*]: Delete
  InReview --> [*]: Delete
  Dismissed --> [*]: Delete
  Unblocked --> [*]: Delete
```

Lists:

| List | Statuses | Reports since the decision |
|---|---|---|
| New | New | any |
| In review | In review | any |
| Reported again | Dismissed, Unblocked | 1 or more |
| Blocked | Blocked | any |
| Processed | Dismissed, Unblocked | none |

- A report about a blocked queue is not stored; the reporter sees the blocked message.
- Reports are kept after the queue is deleted.

## 4. Screenshots

| Report form | Blocked link |
|---|---|
| ![Report form](images/1-01-report-form.png) | ![Blocked link](images/1-02-report-blocked.png) |

| Login | Dark theme |
|---|---|
| ![Login](images/1-03-admin-login.png) | ![Dark theme](images/1-04-report-form-dark.png) |
