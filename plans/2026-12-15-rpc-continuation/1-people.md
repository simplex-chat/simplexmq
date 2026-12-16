# Streamed replies to service requests

Part 1 of the plan, for people. Decisions: [2-decisions.md](2-decisions.md). Specification: [3-spec.md](3-spec.md).
Open questions: [questions.md](questions.md).
In the directory search plan of simplex-chat, `plans/2026-12-15-directory-search/`, search responses are sent
in these replies.

A rule with a question in its source is a proposal until that question is answered: it states the recommended option.

Words:

- *Service request*: one request to the contact address of a service, answered on a reply queue
  that the requester creates for that request only ([RFC][rfc]).
- *Requester*: the app or bot that sends the request. *Service*: the bot that answers it.
- *Reply*: the service's answer to a request, one body of bytes, opaque to the agent.
- *Part*: the bytes of a reply in one message. *Exchange*: a request and all the parts of its reply.
- *Router*: an SMP server.

Line numbers are of simplexmq master at ab2e289d.

## 1. Problem

A service answers a request with one message, at most 11,106 bytes before encryption.
The first page of 10 directory results with their pictures is 110,315 bytes of JSON;
the draft [#7939][pr7939] cuts a page to what fits one message, often one entry.

| What | Today | Code |
|---|---|---|
| Reply message | one `AgentServiceResponse` body, the only message on the reply queue | [Protocol.hs:947-969][p947] |
| Service | sends the reply as the queue's confirmation, then deletes the connection | [Agent.hs:1798-1812][a1798] |
| Requester | waits for one reply, then deletes the reply queue | [Agent.hs:1855-1871][a1855] |
| Requester's wait | one `TMVar` for each request | [Client.hs:397][c397] |
| Size | 11,106 bytes with PQ in a confirmation; 13,618 in a later message | [Protocol.hs:346-356][p346] |
| Waits | the requester 30 s, set for each request; the service 180 s | [Env/SQLite.hs:238-239][e238] |
| RFC | several reply messages, ending with `final = T` | [RFC:77-90][rfc77] |
| Built | "One request, one response — no continuation, no streaming." | [implementation plan:9][impl9] |

## 2. User stories

| | Who, when | Outcome needed |
|---|---|---|
| U1 | A person searching the directory in the app | Up to 10 results with pictures, shown as they arrive |
| U2 | A bot author whose reply is larger than one message | Sends it as a reply, without uploading a file |
| U4 | A person who changes the search text | The old request stops, in the app and at the service |
| U5 | People on older app versions | Their requests are answered as today |

Progress sent by a service before its reply is out of scope (Q7).

## 3. Product surface

- Agent API, requester: the call returns the first part of the reply;
  each later part is passed to a handler given with the call.
- Agent API, requester: a cancel call for an exchange that continues after its first part.
- Agent API, service: unchanged; a reply of any length is sent with the call of today.
- Chat core and apps: through the directory search plan; nothing new on screen in this plan.
- SMP routers: unchanged.

## 4. Flows

A reply sent in three parts ([1-01](images/1-01-exchange.svg)):

```mermaid
sequenceDiagram
  participant RA as Requester's app
  participant RG as Requester's agent
  participant RR as Reply router
  participant AR as Address router
  participant SG as Service's agent
  participant S as Service
  RA->>RG: request, with a handler
  RG->>RR: NEW: a reply queue
  RG->>AR: request and the reply queue, through a proxy
  AR->>SG: request
  SG->>S: SREQ
  S->>SG: the reply, one body of 30 KB
  SG->>RR: SKEY, then part 1 as the confirmation, through a proxy
  RR->>RG: part 1
  RG->>RA: part 1, the call returns
  SG->>RR: parts 2 and 3, as agent messages
  RR->>RG: each part after the ACK of the one before
  RG->>RA: parts 2 and 3, to the handler
  RG->>RR: DEL: the reply queue
  Note over SG: the reply connection is deleted once part 3 is delivered
```

## 5. Principles and rules

- **R1** (U1, U2; D1). A reply is sent in parts in order, on the request's own reply queue.
  The last part is marked final, and the exchange ends with it.
- **R2** (U1, U2; D4). The agent sends and delivers the parts and does not read them.
  How a response is encoded in a reply is decided by the service and the requester's app.
- **R3** (U1; D3). The requester's call returns the first part, with its mark.
  Each later part is passed to the handler given with the call, as soon as it arrives.
- **R4** (U1, U2; D5, Q7). The agent fills each message: 11,103 bytes of the reply in the first,
  13,572 in each later one, and the rest in the last.
- **R5** (U1, U2; [RFC, objective 3][rfc27]). Each part is encrypted under the request's double ratchet,
  numbered and chained to the part before. At a part that is missing, out of order or not decrypted,
  the exchange ends with an error.
- **R6** (U1; [RFC, objective 1][rfc27]; D2). Each request has its own reply queue and ratchet, deleted at the end.
  A part is one SMP message, padded as every message is; nothing else is padded.
- **R7** (U4; [RFC, replies][rfc77]). The requester ends an exchange by deleting the reply queue:
  at the final part, at the exchange's time limit, or when its app cancels.
  The service's agent learns of the end at its next delivery, and drops the parts not yet delivered.
- **R8** (U1). The call waits for the first part up to its timeout, 30 s by default.
  The requester ends the exchange 180 s after the request; the service's agent drops a part
  that is not delivered 180 s after the reply.
- **R9** (U5; D4). A reply longer than one message is sent only to a request whose protocol states
  that the requester's app reads replies in parts. A request from an older app gets a reply of one message, as today.
- **R10** (U2). A service rejects a request only before its reply.
- **R11** (U4; [RFC, out of scope][rfc107]). Nothing of an exchange is kept after its end.
  It ends at a restart of the requester, and at the disposal of its agent, with an error.
- **R12** ([RFC, request][rfc73]). A request stays one message.

## 6. System design

The agents of the requester and of the service change; the routers pass ordinary messages.

```mermaid
flowchart LR
  subgraph R["Requester"]
    RA["App or bot"] -->|"request, handler"| RG["Agent: reply queue"]
    RG -->|"the first part returned, later ones to the handler"| RA
  end
  subgraph Routers["SMP routers"]
    AR["Address router: the service's address queue"]
    RR["Reply router: the request's reply queue"]
  end
  subgraph S["Service"]
    SG["Agent: cuts the reply into parts"] -->|"SREQ"| SB["Bot"]
    SB -->|"the reply, one body"| SG
  end
  RG -->|"request, through a proxy"| AR --> SG
  SG -->|"parts, through a proxy"| RR --> RG
```

| Component | Change |
|---|---|
| Requester's agent | keeps the reply queue until the final part; passes later parts to the handler; cancel |
| Service's agent | cuts a long reply into parts, stored at once; deletes the connection once they are delivered |
| Agent messages | the first part's mark in the confirmation; a new agent message for later parts |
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
    q2 --> q4: the first part, final
    q2 --> q3: the first part with more, returned by the call
    q3 --> q3: a later part with more, to the handler
    q3 --> q4: a later part, final, to the handler
    q2 --> qx: rejected or timeout
    q3 --> qx: 180 s, a part missing or not decrypted, or cancel
    q4 --> [*]: reply queue deleted
    qx --> [*]: reply queue deleted
  }
  state "Service's agent" as SV {
    s1: Received
    s2: Sending
    sx: Ended
    [*] --> s1: SREQ to the service
    s1 --> s2: the reply, its parts stored, the queue secured
    s2 --> s2: a part delivered
    s1 --> sx: rejected, or 180 s passed
    s2 --> sx: the requester gone, or 180 s passed for a part
    s2 --> [*]: the final part delivered, reply connection deleted
    sx --> [*]: reply connection deleted
  }
```

What each party learns of one request, with private routing, the apps' default:

- The proxy router: the requester's IP address and the address router's host.
- The address router: that a request arrived, and when.
- The service: the request's content and the reply router's host.
- The reply router: a new queue, the number of its messages and their times, and the requester's IP address.
- Other users: nothing.

Design choices, each with its reason:

- **The service sends one reply.** The agent cuts it into full messages, so every producer fills them alike,
  and all parts are stored before the reply queue is secured and delivered in order
  ([Agent.hs:1806-1812][a1806], [Agent.hs:2352-2355][a2352]).
- **Routers unchanged.** Every part is an ordinary send to the secured reply queue ([Client.hs:2132-2136][c2132]).
- **The first part in the confirmation.** The reply queue is secured and the first part is sent
  as its confirmation, as the one reply is today. Later parts are agent messages,
  numbered and hash-chained in their header ([Agent.hs:2581-2585][a2581]).
- **The final mark.** The first part's mark is its tag: a final first part is the `P` message of today,
  so that an older requester reads it. In a later part, the mark is a field.
- **No agent version change.** A requester's version is agreed with the range in the fixed data
  of the address's short link ([Agent.hs:1363-1365][a1363], [Agent.hs:1607-1614][a1607]).
  The fixed data is signed when the short link is made, and kept on each update
  ([Agent.hs:1281-1293][a1281], [Agent.hs:1272-1276][a1272]).
  The range in the link's other data is signed again on each update ([Agent.hs:1278][a1278]), but requesters
  do not read it; reading it would need a fallback for addresses whose link data is older.
  So a long reply depends on the request's protocol (R9).
- **A handler for later parts (D3).** It is called from the agent's processing of received messages:
  it returns at once; in chat, it adds the part to a queue of the stream.
- **Cancel by the reply connection.** The call returns the reply connection's ID with the first part;
  the cancel call deletes that connection and its queue.
- **Two limits.** The wait for the first part is bounded by the call's timeout, as the wait is today.
  The exchange is bounded by 180 s, as the service's reply window is today.
- **The delivery event after the final part.** `SSENT` keeps its meaning, the delivery of the reply.

## 7. Core types

```haskell
-- Agent/Protocol.hs
data ServiceReplyEnd = SRMore | SRFinal

data ServiceReply = ServiceReply {replyEnd :: ServiceReplyEnd, replyPart :: MsgBody}

-- the first part, in the confirmation: tag 'P' when final (as today) and 'Q' when more follow
data AgentMessage = ... | AgentServiceResponse ServiceReply | ...

-- each later part, as an agent message
data AMessage = ... | A_SRV_REPLY ServiceReply

data AgentServiceError = ... | ASEBadReply -- a part missing, out of order or not decrypted

-- Agent.hs, the requester
type ServiceReplyHandler = Either AgentErrorType ServiceReply -> IO ()

sendServiceRequest ::
  AgentClient -> NetworkRequestMode -> UserId -> ConnectionRequestUri 'CMContact -> Maybe NominalDiffTime ->
  Maybe C.PrivateKeyEd25519 -> ServiceReplyHandler -> MsgBody -> AE (ConnId, ServiceReply)
sendServiceRequestAsync ::
  AgentClient -> UserId -> ConnectionRequestUri 'CMContact -> Maybe NominalDiffTime ->
  Maybe C.PrivateKeyEd25519 -> ServiceReplyHandler -> MsgBody -> AE (ConnId, ServiceReply)
cancelServiceRequest :: AgentClient -> ConnId -> AE ()

-- Agent.hs, the service: as today
sendServiceReply :: AgentClient -> NetworkRequestMode -> UserId -> InvitationId -> MsgBody -> AE ConnId
sendServiceReplyAsync :: AgentClient -> ACorrId -> UserId -> InvitationId -> MsgBody -> AE ConnId
```

[rfc]: ../../rfcs/2026-07-11-service-rpc.md
[rfc27]: ../../rfcs/2026-07-11-service-rpc.md#security-objectives
[rfc73]: ../../rfcs/2026-07-11-service-rpc.md#request
[rfc77]: ../../rfcs/2026-07-11-service-rpc.md#replies
[rfc107]: ../../rfcs/2026-07-11-service-rpc.md#out-of-scope
[impl9]: ../2026-07-11-service-rpc-implementation.md
[pr7939]: https://github.com/simplex-chat/simplex-chat/pull/7939
[p947]: ../../src/Simplex/Messaging/Agent/Protocol.hs#L947-L969
[p346]: ../../src/Simplex/Messaging/Agent/Protocol.hs#L346-L356
[a1272]: ../../src/Simplex/Messaging/Agent.hs#L1272-L1276
[a1278]: ../../src/Simplex/Messaging/Agent.hs#L1278
[a1281]: ../../src/Simplex/Messaging/Agent.hs#L1281-L1293
[a1363]: ../../src/Simplex/Messaging/Agent.hs#L1363-L1365
[a1607]: ../../src/Simplex/Messaging/Agent.hs#L1607-L1614
[a1798]: ../../src/Simplex/Messaging/Agent.hs#L1798-L1812
[a1806]: ../../src/Simplex/Messaging/Agent.hs#L1806-L1812
[a1855]: ../../src/Simplex/Messaging/Agent.hs#L1855-L1871
[a2352]: ../../src/Simplex/Messaging/Agent.hs#L2352-L2355
[a2581]: ../../src/Simplex/Messaging/Agent.hs#L2581-L2585
[c397]: ../../src/Simplex/Messaging/Agent/Client.hs#L397
[c2132]: ../../src/Simplex/Messaging/Agent/Client.hs#L2132-L2136
[e238]: ../../src/Simplex/Messaging/Agent/Env/SQLite.hs#L238-L239
