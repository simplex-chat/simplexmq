# Link reports

## 1. User stories

- U1. A person opens a link page on the server, follows "Report this link to the server operator", picks a reason, adds a comment and sends the report.
- U2. A person who opens the report page of a blocked link sees the words the app shows for a blocked connection.
- U3. An operator logs in at `/admin` and sees the reported links in four lists: New, In review, Blocked and Processed.
- U4. An operator sees the profile of a reported link: name, description, image and welcome message.
- U5. An operator blocks a link, puts it in review, dismisses it, unblocks it or deletes its record.
- U6. An operator who is logged in opens the report page of any link on the server and blocks it there.

## 2. Pages

Both pages are rendered by smp-server, in the style of the server information page, with its theme switch.

| Page | Who | Shows |
|---|---|---|
| `/report` | anyone | the link field, the reasons and the comment |
| `/report?link=<link>` | anyone | the link, the reasons and the comment; the blocked message for a blocked link |
| `/report?link=<link>` | operator | the same, then the profile, the queue status, the reports and the actions |
| `/admin` | operator | the login form, or the tabs and the links of one list |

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

Link status:

```mermaid
stateDiagram-v2
  [*] --> New: report
  [*] --> Blocked: Block from the link page
  New --> InReview: Review
  New --> Dismissed: Dismiss
  InReview --> Dismissed: Dismiss
  New --> Blocked: Block
  InReview --> Blocked: Block
  Dismissed --> Blocked: Block
  Unblocked --> Blocked: Block
  Blocked --> Unblocked: Unblock
  Dismissed --> New: report
  Unblocked --> New: report
  New --> [*]: Delete
  InReview --> [*]: Delete
  Dismissed --> [*]: Delete
  Unblocked --> [*]: Delete
```

Lists:

| List | Statuses |
|---|---|
| New | New |
| In review | In review |
| Blocked | Blocked |
| Processed | Dismissed, Unblocked |

A report about a blocked link is not stored; the reporter sees the blocked message.

## 4. Screenshots

| Report form | Blocked link |
|---|---|
| ![Report form](images/1-01-report-form.png) | ![Blocked link](images/1-02-report-blocked.png) |

| Login | Dark theme |
|---|---|
| ![Login](images/1-03-admin-login.png) | ![Dark theme](images/1-04-report-form-dark.png) |
