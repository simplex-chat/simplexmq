# Abuse reports and the moderation panel

## 1. Problem

People who find spam, scams or illegal content behind a SimpleX link have no way to tell the operator of the server that hosts the link. Operators block links only from the command line, one link at a time, and cannot see what was reported.

## 2. User stories

- U1. A person who received a link opens the server's report page from the link, picks a reason and sends the report.
- U2. A person who reported a link opens the status link later and sees whether the operator blocked it.
- U3. A person who opens the report page of the wrong server is sent to the report page of the server that hosts the link.
- U4. An operator logs in to the panel and sees the reported links, the newest first, with their profile, reasons and comments.
- U5. An operator blocks a reported link with a reason shown in the apps, and may also stop the owner's app from creating new links for a time.
- U6. An operator dismisses a report, or unblocks a link blocked by mistake.
- U7. An operator stops forwarding messages to a server that ignores abuse, and the apps that send through this server see the reason.
- U8. An operator runs the pages and the panel against a mock server on a laptop, without an SMP server.

## 3. Product surface

The report page is `https://<server host>/report`, and the panel is `https://<server host>/moderation`. Both use the SimpleX design of the badges and domains web apps and of simplex.chat: GT Walsheim headings with the blue gradient, Manrope text, the light and dark grounds, and pill buttons. The theme of the system is used until the theme switch in the header is pressed; the choice is kept in the browser for all pages of the server, the server information page included.

| Report page | Dark theme | Sent |
|---|---|---|
| ![Report form](images/1-01-report-form.png) | ![Report form, dark](images/1-02-report-form-dark.png) | ![Report sent](images/1-03-report-sent.png) |

| Link on another server | Panel login |
|---|---|
| ![Another server](images/1-04-report-other-server.png) | ![Panel login](images/1-05-panel-login.png) |

Panel, reported links:

![Panel links](images/1-06-panel-links.png)

Panel, servers that this server does not forward to:

![Panel servers](images/1-07-panel-servers.png)

Panel, dark theme:

![Panel links, dark](images/1-08-panel-links-dark.png)

## 4. Flows

Report (U1, U2, U3):

```mermaid
flowchart LR
  A[Report page with the link] --> B{Server hosts the link?}
  B -- yes --> C[Link card and reasons]
  B -- another server --> D[Report on that server]
  B -- not found --> E[Link not found]
  C --> F[Send report]
  F --> G[Status link]
  G --> H[Status: waiting, blocked, unblocked or reviewed]
```

Decision (U4, U5, U6):

```mermaid
stateDiagram-v2
  [*] --> Open: first report
  Open --> Blocked: Block link, or Keep blocked
  Open --> Dismissed: Dismiss
  Blocked --> Open: new report
  Dismissed --> Open: new report
  Blocked --> Unblocked: Unblock link
  Unblocked --> Open: new report
```

The panel lists Unblocked links under Dismissed. An open link that is blocked has "Keep blocked" in place of "Dismiss".

Forwarding (U7), with the recommended answers of Q1 and Q2:

```mermaid
sequenceDiagram
  participant App
  participant Proxy as This server (proxy)
  participant Dest as Listed server
  App->>Proxy: PRXY to the listed server
  Proxy-->>App: ERR PROXY PROTOCOL BLOCKED reason
  Note over App: no direct fallback; the reason is shown after a simplex-chat change
  App->>Proxy: PFWD in an open session
  Proxy-->>App: ERR PROXY NO_SESSION after the session closes
```

## 5. Principles and rules

- R1 (U1, U3). A report goes only to the server that hosts the link. No operator collects reports for other operators' servers.
- R2 (U1). Group, channel and contact links can be reported. Invitation links and relay links cannot.
- R3 (U1). The report holds the link, a reason (spam, illegal content or other) and an optional comment of up to 500 characters.
- R4 (U1). The reporter's IP address is kept in memory for one hour to limit reports and link checks, and is not saved with the report.
- R5 (U2). The status link shows the report time and the decision taken after it, and nothing else. It works until 30 days after the decision.
- R6 (U4). The panel shows the profile from the link data as text. Images are shown blurred until the operator opens them.
- R7 (U4). Each operator logs in with a name and password, and the panel records who decided.
- R8 (U5). A block uses the existing block of the queue, with its reason and client notice, and counts against the daily block quota of the ini file.
- R9 (U6). A new report about a dismissed, blocked or unblocked link returns it to Open.
- R10 (U7). Each operator decides which servers its own servers do not forward to. An entry is a host name, `*.domain`, an IPv4 address or an IPv4 range.
- R11 (U7), pending Q2. Apps do not fall back to a direct connection when the proxy refuses a listed server.
- R12 (U1, U4). The pages run no inline scripts and load nothing from other hosts. Panel requests from other origins are refused.
- R13 (U8). The mock server implements the same API as smp-server, and the tests run the pages in Chrome against it.
- R14 (U4), pending Q6. The server keeps the link of each reported link, and the panel shows it.

## 6. System design

```mermaid
flowchart TB
  subgraph Browser
    RP[Report page]
    MP[Panel]
  end
  subgraph smp-server
    WEB[Web: static pages and JSON API]
    RS[(Report store)]
    QS[(Queue store)]
    DL[(Destination list)]
    PX[Proxy: PRXY and PFWD]
  end
  RP -- /report/api --> WEB
  MP -- /moderation/api --> WEB
  WEB --> RS
  WEB -- link data, block, unblock --> QS
  WEB -- add, remove --> DL
  PX -- check destination --> DL
  App[SimpleX app] -- PRXY, PFWD --> PX
  MOCK[Mock server, Node.js] -. same API .-> RP
  MOCK -. same API .-> MP
```

## 7. Core types

```ts
type LinkType = "group" | "channel" | "contact"
type ReportReason = "spam" | "content" | "other"
type BlockReason = "spam" | "content"

type LinkCheck =
  | {type: "hosted"; linkType: LinkType; linkData: unknown; blocked: boolean}
  | {type: "otherServer"; host: string}
  | {type: "notFound"}

type Decision =
  | {type: "block"; reason: BlockReason; notice: {ttl: number | null} | null}
  | {type: "unblock"}
  | {type: "dismiss"}

type LinkAction = "block" | "unblock" | "dismiss"

type ReportStatus = {type: "status"; reportedAt: string; decision: {type: "open"} | {type: "decided"; action: LinkAction; decidedAt: string}}

type LinkSummary = {
  linkId: string
  link: string
  linkType: LinkType
  linkData: unknown
  blockReason: BlockReason | null
  list: "open" | "blocked" | "dismissed"
  reports: Record<ReportReason, number>
  firstReportAt: string
  lastReportAt: string
  decision: {action: LinkAction; decidedBy: string; decidedAt: string} | null
}

type Destination = {destination: string; reason: BlockReason; createdBy: string; createdAt: string; refused: number}
```
