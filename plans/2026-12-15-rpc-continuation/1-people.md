# Streamed replies to service requests

Part 1 of the plan, for people. Decisions: [2-decisions.md](2-decisions.md). Specification: [3-spec.md](3-spec.md).
Questions: [questions.md](questions.md).
The RFC of this change: [2026-12-18-service-rpc-streamed-replies][rfc2].
In the directory search plan of simplex-chat, `plans/2026-12-15-directory-search/`, search responses are sent
in these replies.

A rule with a question in its source is a proposal until that question is answered: it states the recommended option.

Words:

- *Service request*: one request to the contact address of a service, answered on a reply queue
  that the requester creates for that request only ([RFC][rfc]).
- *Requester*: the app or bot that sends the request. *Service*: the bot that answers it.
- *Blob*: bytes sent in one message, opaque to the agent.
- *Reply*: one call of the service: a non-empty list of blobs, marked final or not.
- *Exchange*: a request and the blobs of all its replies.
- *Router*: an SMP server.

Line numbers are of simplexmq master at b1b0efd7.

## 1. Problem

A service answers a request with one message, at most 11,106 bytes before encryption.
The first page of 10 directory results with their pictures is 110,315 bytes;
the draft [#7939][pr7939] cuts a page to what fits one message, often one entry.

| What | Today | Code |
|---|---|---|
| Reply message | one `AgentServiceResponse` body, the only message on the reply queue | [Protocol.hs:949-971][p947] |
| Service | sends the reply as the queue's confirmation, then deletes the connection | [Agent.hs:1799-1813][a1798] |
| Requester | waits for one reply, then deletes the reply queue | [Agent.hs:1856-1872][a1855] |
| Requester's wait | one `TMVar` for each request | [Client.hs:401][c397] |
| Size | 11,106 bytes with PQ in a confirmation; 13,618 in a later message | [Protocol.hs:348-358][p346] |
| Waits | the requester 30 s, set for each request; the service 180 s | [Env/SQLite.hs:238-239][e238] |
| RFC | several reply messages, ending with `final = T` | [RFC:77-90][rfc77] |
| Built | "One request, one response — no continuation, no streaming." | [implementation plan:9][impl9] |

## 2. User stories

| | Who, when | Outcome needed |
|---|---|---|
| U1 | A person searching the directory in the app | Up to 10 results with pictures, shown as they arrive |
| U2 | A bot author whose response exceeds one message | Sends it in blobs, in one reply or more, without a file |
| U3 | A person buying a name in the app | Sees each step of a purchase, which can take hours, without polling |
| U4 | A person who changes the search text | The old request stops, in the app and at the service |
| U5 | People on older app versions | Their requests are answered as today |

The directory sends all blobs of a page in one reply (U1).
A name service sends a reply at each step of a purchase, commit and then reveal (U3).
A purchase can take several hours in the worst case; the app waits for its replies, also in the background
with notifications (R14, Q11), and it can still send a new request later.

## 3. Product surface

- Agent API, service: a call for each reply, with a non-empty list of blobs and a flag that marks it final.
  Every call names the request by the ID that the service receives with it, which is also the reply connection's ID,
  also after a restart of the service; a repeated first call stores nothing again.
  The largest blob of the first message and of each later one are exported.
- Agent API, requester: the call returns the first blob, with the reply connection's ID when more follow;
  each later blob is an agent event of that connection, also after a restart of the requester.
- Agent API, requester: a cancel call for an exchange that continues after its first blob;
  the app decides how long it waits for later blobs.
- Chat core and apps: through the directory search plan; nothing new on screen in this plan.
- SMP routers: unchanged.

## 4. Flows

An exchange of two replies, three blobs in all ([1-01](images/1-01-exchange.svg)):

```mermaid
sequenceDiagram
  participant RA as Requester's app
  participant RG as Requester's agent
  participant RR as Reply router
  participant AR as Address router
  participant SG as Service's agent
  participant S as Service
  RA->>RG: request
  RG->>RR: NEW: a reply queue
  RG->>AR: request and the reply queue, through a proxy
  AR->>SG: request
  SG->>S: SREQ
  S->>SG: reply 1: blobs 1 and 2, more
  SG->>RR: SKEY, then blob 1 as the confirmation, through a proxy
  RR->>RG: blob 1
  RG->>RA: blob 1 and the reply connection's ID, the call returns
  SG->>RR: blob 2, as an agent message
  S->>SG: reply 2: blob 3, final
  SG->>RR: blob 3, as an agent message
  RR->>RG: each blob after the ACK of the one before
  RG->>RA: blobs 2 and 3, as events of the reply connection
  RG->>RR: DEL: the reply queue
  Note over SG: the reply connection is deleted once blob 3 is delivered
```

## 5. Principles and rules

- **R1** (U1-U3; D1, D7, D8). A service answers a request with one reply or more.
  Each reply is a call with a non-empty list of blobs; each blob is one message.
  The blobs of a call are stored at once, all or none.
  The blobs are delivered in order, on the request's own reply queue.
  The reply marked final ends the exchange, and its last blob is marked final.
- **R2** (U1, U2; D4, D7). The agent sends and delivers the blobs and does not read them.
  How a response is encoded in blobs, and how the blobs relate, is decided by the service and the requester's app.
- **R3** (U1, U3; D3). The requester's call returns the first blob, with the reply connection's ID when more follow.
  Each later blob is an agent event of that connection, with its mark, as soon as it arrives.
- **R4** (U1, U2; D5, D7). Each blob fits one message:
  the first blob of an exchange is at most 11,103 bytes;
  every other blob is at most 13,572.
  The agent exports both limits, and a call with a larger blob fails without sending any.
- **R5** (U1, U2; [RFC, objective 3][rfc27]). Each blob is encrypted under the request's double ratchet,
  numbered and chained to the blob before. At a blob that is missing, out of order or not decrypted,
  the exchange ends with an error.
- **R6** (U1; [RFC, objective 1][rfc27]; D2). Each request has its own reply queue and ratchet, deleted at the end.
  A blob is one SMP message, padded as every message is; nothing else is padded.
- **R7** (U4; [RFC, replies][rfc77]). The requester ends an exchange by deleting the reply queue:
  at the final blob, or when its app cancels.
  The service's agent learns of the end at its next delivery: it drops the blobs not yet delivered,
  and later calls of the service fail. A blob that expires before its delivery ends the exchange too.
- **R8** (U1, U3; D9). The requester's call waits for the first blob up to its timeout, 30 s by default,
  and the service makes its first reply within 180 s of the request, as today.
  After the first blob, the agents set no time limit for the exchange: the service finalizes it,
  and the requester's app decides how long it waits.
  An unfinished exchange is an error case: the service's reply connection is deleted 2 days after its last reply.
  The requester's agent deletes its reply connection only as a leak guard, 23 days after its last blob.
- **R9** (U5; D4). More than one blob is sent only to a request whose protocol states
  that the requester's app reads several blobs. A request from an older app gets one final reply of one blob, as today.
- **R10** (U2). A service rejects a request only before its first reply.
- **R11** (U4; [RFC, out of scope][rfc107]; D10). Nothing of an exchange is kept after its end.
  At the requester, only the wait for the first blob is held in memory, by the call: a restart before the first blob
  ends the request. After it, the reply connection is stored; later blobs arrive as events, also after a restart.
  What the app keeps of an exchange is its own concern, out of scope.
- **R12** ([RFC, request][rfc73]). A request stays one message.
- **R13** (U3; D10). At the service, an exchange is stored until its final blob is delivered.
  After a restart of the service, its stored blobs are delivered in order, and the service continues it
  with later replies, by the request's ID that it received with the request.
  A repeated first reply is taken as the same reply and stores nothing again;
  a failed one leaves the stored reply to its repeat.
- **R14** (U3; Q11). Once a first blob with more arrives, the requester's agent turns notifications on
  for the reply queue, so that later blobs reach an app in the background.

## 6. System design

The agents of the requester and of the service change; the routers pass ordinary messages.

```mermaid
flowchart LR
  subgraph R["Requester"]
    RA["App or bot"] -->|"request"| RG["Agent: reply connection"]
    RG -->|"the first blob returned, later ones as events"| RA
  end
  subgraph Routers["SMP routers"]
    AR["Address router: the service's address queue"]
    RR["Reply router: the request's reply queue"]
  end
  subgraph S["Service"]
    SG["Agent: each blob as one message"] -->|"SREQ"| SB["Bot"]
    SB -->|"replies: lists of blobs, the last one final"| SG
  end
  RG -->|"request, through a proxy"| AR --> SG
  SG -->|"blobs, through a proxy"| RR --> RG
```

| Component | Change |
|---|---|
| Requester's agent | stores the reply connection until the final blob or cancel; notifies later blobs as events |
| Service's agent | stores and sends the blobs of each reply; keeps the reply connection until the final reply |
| Agent messages | the first blob's mark in the confirmation; a new agent message for later blobs |
| SMP routers | none |

The state of an exchange at both ends ([1-02](images/1-02-states.svg)):

```mermaid
stateDiagram-v2
  state "Requester's agent" as RQ {
    q1: Sending
    q2: Waiting
    q3: Receiving
    q4: Done
    qx: Failed
    [*] --> q1: the app's request
    q1 --> q2: sent
    q2 --> q4: the first blob, final
    q2 --> q3: the first blob with more, returned by the call with the connection's ID
    q3 --> q3: a later blob with more, an event
    q3 --> q4: a later blob, final, an event
    q2 --> qx: rejected, timeout, or a restart
    q3 --> qx: a blob missing or not decrypted, cancel, or 23 days after the last blob
    q4 --> [*]: reply queue deleted
    qx --> [*]: reply queue deleted
  }
  state "Service's agent" as SV {
    s1: Received
    s2: Sending
    s3: Closing
    sx: Ended
    [*] --> s1: SREQ to the service
    s1 --> s2: a reply with more, the queue secured
    s1 --> s3: a final reply, the queue secured
    s2 --> s2: a later reply with more
    s2 --> s3: a later reply, final
    s3 --> sx: the final blob delivered, the connection deleted
    s1 --> sx: rejected, or 180 s passed
    s2 --> sx: the requester gone, a blob expired, or unfinished 2 days after the last reply
    sx --> [*]
  }
```

What each party learns of one request, with private routing, the apps' default:

- The proxy router: the requester's IP address and the address router's host.
- The address router: that a request arrived, and when.
- The service: the request's content and the reply router's host.
- The reply router: a new queue, the number of its messages and their times, and the requester's IP address.
- Other users: nothing.

Design choices, each with its reason:

- **A call for each reply (D7).** Each call takes a non-empty list of blobs and a flag that marks it final,
  so a service sends a response that is known at once in one call, and pieces known over time in later calls.
  Each blob is one message, so the agent neither cuts nor joins the service's bytes.
- **One transaction for each call (D8).** The blobs of a call are stored in one transaction with `storeSentMsg`,
  as the agent stores a batch of messages ([Agent.hs:2515-2521][a2514]). An error of any blob is thrown,
  so the transaction is rolled back, and a call stores all its blobs or none.
- **The request's ID as the reply connection's ID.** The service has it from the request, before its first reply,
  and the first reply stores the connection, its blobs, its command and the deletion of the invitation at once.
  So a crash leaves the first reply made or not made, and a repeated first reply finds it and stores nothing again.
- **The first call secures the queue.** The first call stores its blobs, then secures the reply queue
  and submits them, as the one reply is today ([Agent.hs:1807-1813][a1806], [Agent.hs:2353-2356][a2352]).
  A later call stores its blobs and leaves their submission to a command processed after the first call's,
  and at a restart the delivery to a queue not yet secured waits for that command,
  so no blob is delivered before the queue is secured.
- **Routers unchanged.** Every blob is an ordinary send to the secured reply queue ([Client.hs:2136-2140][c2132]).
- **The first blob in the confirmation.** The first blob is sent as the reply queue's confirmation,
  as the one reply is today. Later blobs are agent messages,
  numbered and hash-chained in their header ([Agent.hs:2582-2586][a2581]).
- **The final mark.** The first blob's mark is its tag: a final first blob is the `P` message of today,
  so that an older requester reads it. In a later blob, the mark is a field.
- **No agent version change.** A requester's version is agreed with the range in the fixed data
  of the address's short link ([Agent.hs:1364-1366][a1363], [Agent.hs:1608-1615][a1607]).
  The fixed data is signed when the short link is made, and kept on each update
  ([Agent.hs:1282-1294][a1281], [Agent.hs:1273-1277][a1272]).
  The range in the link's other data is signed again on each update ([Agent.hs:1279][a1278]), but requesters
  do not read it; reading it would need a fallback for addresses whose link data is older.
  So more than one blob depends on the request's protocol (R9).
- **Events for later blobs (D3).** A later blob is an agent event of the reply connection, as a message is,
  so it needs no state in memory and arrives also after a restart of the requester.
  The app matches the events by the connection's ID that the call returned; an app that routes them to callbacks
  keeps its own map from IDs to callbacks, as for directory search.
  For a name purchase that takes hours, the open reply queue costs only messages, without a new connection;
  the app waits in the background instead of polling, with notifications for the reply queue (Q11).
  An app keeps the events of an ID it does not know until its pending request calls return;
  a reply connection that none of them returns is one the app does not know, and the app cancels it.
- **Cancel by the reply connection.** The call returns the reply connection's ID with a first blob
  that more follow; the cancel call deletes that connection and its queue.
- **A time limit for the first response only (D9).** The wait for the first blob is bounded by the call's timeout,
  and the service's first reply by 180 s, as today. Later blobs come when the service has them,
  as the steps of a purchase complete; the requester's app ends a wait with the cancel call.
- **Exchanges stored (D10).** At the service, the first reply reads the stored invitation, as today
  ([Agent.hs:1785-1791][a1784], called at [Agent.hs:1801][a1800]); a later reply reads the stored reply connection.
  The blobs and the commands that submit them are stored and resumed at start ([Agent.hs:2014-2015][a2013]),
  so a service continues an exchange after its restart, by the request's ID, with nothing held in memory.
  At the requester, the reply connection is stored once the first blob is received, and its queue is subscribed
  at start as any other, so later blobs arrive after a restart too.
- **The cleanup of an unfinished exchange.** The service's reply connection without a final reply is deleted
  2 days after its last reply: `messageTimeout`, the time the agent tries to deliver a message
  ([Env/SQLite.hs:237][e237]). The connection only waits for the next blob, so it is kept as long as a blob is.
  A blob that expires ends the exchange there, because the requester would find a gap in the message numbers.
  The requester's agent deletes its reply connection only as a leak guard, 23 days after its last blob:
  the service's 2 days, and the 21 days for which a router keeps an undelivered message
  ([Server/Env/STM.hs:219][srv219]).
- **The delivery event after the final blob.** `SSENT` keeps its meaning, the delivery of the reply.

## 7. Core types

```haskell
-- Agent/Protocol.hs
data ServiceReplyEnd = SRMore | SRFinal

data ServiceBlob = ServiceBlob {blobEnd :: ServiceReplyEnd, blobBody :: MsgBody}

-- the first blob, in the confirmation: tag 'P' when final (as today) and 'Q' when more follow
data AgentMessage = ... | AgentServiceResponse ServiceBlob | ...

-- each later blob, as an agent message
data AMessage = ... | A_SRV_REPLY ServiceBlob

data AgentServiceError = ... | ASEBadReply -- a blob missing, out of order or not decrypted

-- the largest blob: the first of an exchange, and every other one
firstReplyBlobLength :: Int
nextReplyBlobLength :: Int

-- each later blob at the requester, an event of the reply connection
data AEvent e = ... | SREPLY :: ServiceBlob -> AEvent AEConn

-- Agent.hs, the requester: the first blob, and the reply connection's ID when more follow
sendServiceRequest ::
  AgentClient -> NetworkRequestMode -> UserId -> ConnectionRequestUri 'CMContact -> Maybe NominalDiffTime ->
  Maybe C.PrivateKeyEd25519 -> MsgBody -> AE (MsgBody, Maybe ConnId)
sendServiceRequestAsync ::
  AgentClient -> UserId -> ConnectionRequestUri 'CMContact -> Maybe NominalDiffTime ->
  Maybe C.PrivateKeyEd25519 -> MsgBody -> AE (MsgBody, Maybe ConnId)
cancelServiceRequest :: AgentClient -> ConnId -> AE ()

-- Agent.hs, the service: the first reply; the request's invitation ID becomes the reply connection's ID
sendServiceReply ::
  AgentClient -> NetworkRequestMode -> UserId -> InvitationId -> ServiceReplyEnd -> NonEmpty MsgBody -> AE ()
sendServiceReplyAsync ::
  AgentClient -> ACorrId -> UserId -> InvitationId -> ServiceReplyEnd -> NonEmpty MsgBody -> AE ()

-- Agent.hs, the service: each later reply, by the same ID
sendServiceReplyNext :: AgentClient -> InvitationId -> ServiceReplyEnd -> NonEmpty MsgBody -> AE ()
```

[rfc]: ../../rfcs/done/2026-07-11-service-rpc.md
[rfc2]: ../../rfcs/2026-12-18-service-rpc-streamed-replies.md
[rfc27]: ../../rfcs/done/2026-07-11-service-rpc.md#security-objectives
[rfc73]: ../../rfcs/done/2026-07-11-service-rpc.md#request
[rfc77]: ../../rfcs/done/2026-07-11-service-rpc.md#replies
[rfc107]: ../../rfcs/done/2026-07-11-service-rpc.md#out-of-scope
[impl9]: ../2026-07-11-service-rpc-implementation.md
[pr7939]: https://github.com/simplex-chat/simplex-chat/pull/7939
[p947]: ../../src/Simplex/Messaging/Agent/Protocol.hs#L949-L971
[p346]: ../../src/Simplex/Messaging/Agent/Protocol.hs#L348-L358
[a1272]: ../../src/Simplex/Messaging/Agent.hs#L1273-L1277
[a1278]: ../../src/Simplex/Messaging/Agent.hs#L1279
[a1281]: ../../src/Simplex/Messaging/Agent.hs#L1282-L1294
[a1363]: ../../src/Simplex/Messaging/Agent.hs#L1364-L1366
[a1607]: ../../src/Simplex/Messaging/Agent.hs#L1608-L1615
[a1798]: ../../src/Simplex/Messaging/Agent.hs#L1799-L1813
[a1806]: ../../src/Simplex/Messaging/Agent.hs#L1807-L1813
[a1855]: ../../src/Simplex/Messaging/Agent.hs#L1856-L1872
[a1784]: ../../src/Simplex/Messaging/Agent.hs#L1785-L1791
[a1800]: ../../src/Simplex/Messaging/Agent.hs#L1801
[a2013]: ../../src/Simplex/Messaging/Agent.hs#L2014-L2015
[a2352]: ../../src/Simplex/Messaging/Agent.hs#L2353-L2356
[a2514]: ../../src/Simplex/Messaging/Agent.hs#L2515-L2521
[a2581]: ../../src/Simplex/Messaging/Agent.hs#L2582-L2586
[c397]: ../../src/Simplex/Messaging/Agent/Client.hs#L401
[c2132]: ../../src/Simplex/Messaging/Agent/Client.hs#L2136-L2140
[e237]: ../../src/Simplex/Messaging/Agent/Env/SQLite.hs#L237
[srv219]: ../../src/Simplex/Messaging/Server/Env/STM.hs#L219
[e238]: ../../src/Simplex/Messaging/Agent/Env/SQLite.hs#L238-L239
