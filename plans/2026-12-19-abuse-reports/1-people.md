# Link reports

## 1. User stories

- U1. A person opens a link page on the server, follows "Report this link to the server operator", confirms that the link is sent to the server, picks a reason, adds a comment and sends the report.
- U2. A person who reports a blocked link is told that it is already blocked, and why.
- U3. An operator logs in at `/admin` and sees the reported links with their report counts in five lists: New, In review, Reported again, Blocked and Processed.
- U4. An operator sees the profile of a reported link: name, full name, short description, description, picture and welcome message; those that are not set are left out.
- U5. An operator opens all stored reports of a link: reason, comment and time. New reports are marked.
- U6. An operator blocks a link, puts it in review, dismisses it, unblocks it, or deletes its reports, one or all.
- U12. An operator selects links in a list and blocks them in one step, and sees how many blocks are left today.
- U7. An operator adds links received through another channel, sees what they are, and reviews or blocks them.
- U8. A link that was dismissed or unblocked keeps that decision when it is reported again; it is shown in Reported again with the count of new reports.
- U9. A person reports up to 10 links at once.
- U10. A person finds the operator's SimpleX address, email and GPG key on the report page.
- U11. An operator is alerted by their monitoring while links are in New or Reported again.

## 2. Pages

The pages have the style of the server information page, with its theme switch.

| Page | Who | Shows |
|---|---|---|
| link page | anyone | the report link at all widths, with a warning before `/report` is opened |
| `/report` | anyone | the field for links, the reasons, the comment and the operator's contacts |
| `/report?link=<link>` | anyone | the same with the link filled in; the blocked message for a blocked link |
| `/admin?token=<token>` | operator | the login form, or the view named after `#` |

Views of `/admin`:

| View | Shows |
|---|---|
| `#new`, `#review`, `#reported`, `#blocked`, `#processed` | the links of one list |
| `#reports=<reported queue ID>` | the profile, the status, all stored reports and the actions |
| `#add` | the field for links, then each link with its profile, status and actions |

Rules:

- R1 (U1, U2). The link page and `/report` are the same for the operator and for everyone else.
- R2 (U3). `/admin` with a wrong or missing token is answered as an address that does not exist.
- R10 (U3). The token stays in the address. After a reload, the operator is still logged in and sees the same view.
- R3 (U9). One link per line. With more than 10 links, a warning is shown and "Send report" is disabled.
- R4 (U10). The contacts are the complaints contacts of the server information, else the administrative contacts; without either, the section is left out.
- R21 (U10). A contact link or "How it works" opens in a new tab when its host is not the host of the page.
- R5 (U6). Block is confirmed once, with the reason and the notice chosen in the confirmation. Delete is confirmed twice.
- R19 (U6). The notice is "No notice", 1 day, 1 week, 1 month or 1 year; 1 week is selected at first. The confirmation states that the app of the link's owner will not create new links on the server until the notice expires and, for several links, that the notices of one owner are added up.
- R6 (U6). All actions of `/admin` look like links.
- R11 (U4). Pictures are blurred. A picture is shown when the operator points to it, taps it or moves the keyboard focus to it.
- R12 (U1, U9). A deleted link and a link that never existed are answered in the same way, and the answer to a report is the same with and without earlier reports.
- R13 (U7). In Add links, a deleted link with reports is shown as Deleted, with its reports; without reports, it is shown as a link that does not exist.
- R14 (U7). Review all moves the active links to In review, except those already there; Block all blocks the active links. Blocked, deleted and missing links are skipped.
- R22 (U12). In a list, each link that can be blocked has "Select". Above the list: "N of M selected", "Select all" or "Clear selection", and "Block selected". The selection is kept while the links stay in the list.
- R23 (U12). With a daily limit of blocks, the bar and the Block confirmation show "N blocks left today". When more links are selected than blocks are left, the confirmation states that only the first N links will be blocked. Blocking of several links stops when the limit is reached.
- R20 (U1, U9). After 5 reports in a minute from one address, or 30 from one network, the form is shown again with its text and "Too many reports were sent from your network, please try again in a minute."
- R15 (U1, U5). Within the limits of R20, a report about an active link is always accepted. Above 200 stored reports of a link, old ones are dropped, those without a comment first; the counts of reports are not reduced.
- R16 (U1, U7, U9). Short and full links of addresses, groups, channels and relays are accepted, with any domain and with `simplex:`. One-time invitation links are not accepted, and their link pages have no report link. Links of the same queue have one entry in the lists.
- R17 (U4). A full link has no profile on the server; the operator sees the link, its status and reports.
- R18 (U4, U6, U7). For a full link of a queue without a recorded mode, a red warning is shown in the entry of the link and in the confirmation of Block: "The server does not know if this is an address or a one-time invitation. It is recommended to verify this link by connecting to it."
- R7 (U5). A report is new when it was received after the operator's last decision about the link.
- R8 (U6). A blocked link stays in Blocked when its reports are deleted.
- R9 (U3). After 3 wrong passwords in an hour from one network, login from it is refused until the hour ends.

Reasons:

- Spam
- Content
- Other

Texts:

- Warning: "Once you click Continue, the link will be sent to the server for verification."
- Blocked link: "Connection is already blocked by server operator: Content violates conditions of use." When one link is opened or reported, the page also has the link "How it works" to the blog post on server abuse.
- Other links: "Only links of SimpleX addresses, groups and channels are accepted: <links>"
- Missing link: "This link does not exist on this server."
- After a report: "Thank you for your report, we will review it and act as appropriate."

## 3. Flows

Report:

```mermaid
flowchart LR
  A[Link page] --> W{Warning}
  W -- Cancel --> A
  W -- Continue --> B["/report?link=..."]
  B --> C{Queue status}
  C -- active --> D[Form, up to 10 links] --> E[POST /report] --> F[Result for each link]
  C -- blocked --> G[Already blocked]
  C -- not on this server --> H[Does not exist]
```

Operator:

```mermaid
flowchart LR
  T{Page token} -- wrong --> N[404]
  T -- right --> L[Log in] --> V[Lists]
  V --> R[Reports of a link]
  V --> A[Add links]
  R --> X[Review, Block, Unblock, Dismiss, Delete]
  A --> X
```

Status of a reported link:

```mermaid
stateDiagram-v2
  [*] --> New: first report
  [*] --> InReview: added by the operator
  New --> InReview: Review
  Dismissed --> InReview: added by the operator
  Unblocked --> InReview: added by the operator
  New --> Dismissed: Dismiss
  InReview --> Dismissed: Dismiss
  New --> Blocked: Block
  InReview --> Blocked: Block
  Dismissed --> Blocked: Block
  Unblocked --> Blocked: Block
  Blocked --> Unblocked: Unblock
  Unblocked --> Dismissed: Dismiss, if reported again
  New --> [*]: all reports deleted
  InReview --> [*]: Delete all reports
  Dismissed --> [*]: Delete all reports
  Unblocked --> [*]: Delete all reports
  Blocked --> [*]: Delete all reports, if the queue is deleted
```

Lists:

| List | Statuses | New reports |
|---|---|---|
| New | New | any |
| In review | In review | any |
| Reported again | Dismissed, Unblocked | 1 or more |
| Blocked | Blocked | any |
| Processed | Dismissed, Unblocked | none |

- A list shows the 100 links with the latest changes. A longer list says how many links are shown, and "Show more" shows up to 100 more.
- A report about a blocked link is not stored; the reporter sees the blocked message.
- Reports are kept after the queue is deleted.

## 4. Screenshots

| Warning on the link page | Report form |
|---|---|
| ![Warning](images/1-08-link-warning.png) | ![Report form](images/1-01-report-form.png) |

| Blocked link | Login |
|---|---|
| ![Blocked link](images/1-02-report-blocked.png) | ![Login](images/1-03-admin-login.png) |

| List | Reports of a link |
|---|---|
| ![List](images/1-05-admin-list.png) | ![Reports of a link](images/1-06-admin-reports.png) |

| Add links | Dark theme |
|---|---|
| ![Add links](images/1-07-admin-add-links.png) | ![Dark theme](images/1-04-report-form-dark.png) |
