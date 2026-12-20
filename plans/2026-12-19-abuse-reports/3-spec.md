# Specification

## 1. Parts

```mermaid
flowchart LR
  LP[Link page] -- "/report?link=" --> RW
  subgraph smp-server
    RW[Web routes: /report, /admin]
    RS[(smp-server-reports.log)]
    QS[(Queue store)]
    CP[Control port]
    BQ[blockSenderQueue, unblockSenderQueue]
  end
  RW --> RS
  RW -- link data, status --> QS
  RW --> BQ
  CP --> BQ
  BQ --> QS
```

| Module | Content |
|---|---|
| `Server/Reports.hs` | report store and its log |
| `Server/Web/Reports.hs` | routes, commands, pages |
| `Server.hs` | `blockSenderQueue` and `unblockSenderQueue`, shared with the control port |
| `Server/Main.hs` | `[WEB] admin_password`, store and routes |
| `apps/common/Web/static/reports.html` | page template |

## 2. Types

```haskell
data LinkReport = LinkReport
  { reason :: Maybe BlockingReason,
    comment :: Text,
    reportedAt :: SystemSeconds
  }

data LinkStatus = LSNew | LSReview | LSBlocked BlockingReason | LSDismissed | LSUnblocked

data LinkList = LLNew | LLReview | LLBlocked | LLProcessed

data ReportedLink = ReportedLink
  { link :: AConnShortLink,
    linkStatus :: LinkStatus,
    statusAt :: SystemSeconds,
    reportCount :: Int,
    reports :: [LinkReport]
  }

data ReportRequest = ReportRequest {link :: AConnShortLink, reason :: Maybe BlockingReason, comment :: Text}

data ReportResponse = RRAccepted | RRBlocked BlockingReason | RRNotHosted | RRBusy

data AdminCommand
  = ACLogin ByteString
  | ACLogout
  | ACReview AConnShortLink
  | ACBlock AConnShortLink BlockingReason
  | ACUnblock AConnShortLink
  | ACDismiss AConnShortLink
  | ACDelete AConnShortLink

data AdminResponse = ARLoggedIn ByteString | ARLoggedOut | ARLinkStatus LinkStatus | ARLinkDeleted | ARError AdminError

data AdminError = AELogin | AESession | AENotFound | AEStatus (Maybe LinkStatus) | AEQuota Int | AEStore ErrorType
```

The link ID of a contact link is derived from its key; the link ID of an invitation link is in the link. Only short links are accepted.

## 3. Routes

| Request | Result |
|---|---|
| `GET /report` | form with the link field |
| `GET /report?link=` | form, blocked message, or not hosted; operator view with a session |
| `POST /report` | `ReportRequest`, then thank you, blocked message, not hosted or busy |
| `GET /admin` | login form, or `?list=new\|review\|blocked\|processed` |
| `POST /admin` | `AdminCommand`, then 303 to `/admin?list=` or `/report?link=` |

Form fields of `POST /admin`:

- `command`: login, logout, review, block, unblock, dismiss or delete
- `link`
- `reason`: spam or content
- `password`
- `return`: a list name, or `link`

Command order:

```mermaid
sequenceDiagram
  participant B as Browser
  participant W as Web routes
  participant S as Report store
  participant Q as Queue store
  B->>W: POST /admin command=block
  W->>W: session, Origin, form
  W->>S: current status
  W->>Q: blockSenderQueue (daily quota)
  Q-->>W: previous queue status
  W->>S: status Blocked
  W-->>B: 303 Location
```

## 4. Transitions

| Command | From | To |
|---|---|---|
| review | New | In review |
| dismiss | New, In review | Dismissed |
| block | any but Blocked, or no record | Blocked |
| unblock | Blocked | Unblocked |
| delete | any but Blocked | no record |
| report | Dismissed, Unblocked | New |

A report about a blocked queue is not stored.

## 5. Store

`smp-server-reports.log` in the log directory. One record per line:

```
report <link> <spam|content|other> <seconds> <JSON comment>
status <link> <new|review|blocked=spam|blocked=content|dismissed|unblocked> <seconds>
count <link> <reports>
delete <link ID>
```

The log is compacted at start: the stored reports of each link, oldest first, its status, and its count when reports were dropped.

| Limit | Value |
|---|---|
| links in New and In review | 1000 |
| stored reports per link | 20 |
| comment | 1000 characters |
| form | 16384 bytes |
| links shown in a list | 100 |

## 6. Admin access

- `[WEB] admin_password`: 16 characters or more; a shorter one stops the server at start. Without it, `/admin` says that administration is not configured, and reports are accepted.
- Login: the password is compared as SHA-256 hashes in constant time; a wrong password is answered after 1 second.
- Session: 32 random bytes, kept in memory for 12 hours, in the cookie `smp_admin; Path=/; HttpOnly; Secure; SameSite=Strict`.
- POST: the Origin header, when sent, must match the Host header; the body must be a URL-encoded form.
- Headers of every response: `Content-Security-Policy` without inline scripts and styles, `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`, `Cache-Control: no-store`.
- All text from links and reports is HTML-escaped. Profile images are shown only as `data:image/` URIs.

## 7. Link content

The operator view decrypts the link data with the key in the link and reads, from the JSON of the app:

- `profile`, `groupProfile` or `relayProfile`: `displayName`, `fullName`, `shortDescr` or `description`, `image`;
- `message.text`.

Data that starts with `X` is decompressed with zstd first.

## 8. Tests

`tests/ReportsTests.hs`:

- log records: encoding and parsing;
- store: lists, transitions, restart with compaction, pending limit;
- server: link content of contact, invitation, group and compressed links; reports and every command, the daily quota, sessions;
- HTTP: pages, login, cookie, Origin, content type, escaping, block from the link page.

`tests/CLITests.hs`: `/report` and `/admin` of a server started from the command line.
