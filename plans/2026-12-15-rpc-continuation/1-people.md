# Streamed replies to service requests

Part 1 of the plan, for people. Decisions: [2-decisions.md](2-decisions.md). Specification: [3-spec.md](3-spec.md).
In the directory search plan of simplex-chat, `plans/2026-12-15-directory-search/`, search responses are sent
in these replies.

Words:

- *Service request*: one request to the contact address of a service, answered on a reply queue
  that the requester creates for that request only ([RFC][rfc]).
- *Requester*: the app or bot that sends the request. *Service*: the bot that answers it.
- *Blob*: the bytes of one reply message, opaque to the agent.
- *Exchange*: a request and all its blobs. The last blob is marked final.
- *Router*: an SMP server.

Line numbers are of simplexmq master at ab2e289d.

## 1. Problem

A service answers a request with one message, at most 11,106 bytes before encryption.
A page of 10 directory results with their pictures is about 82 KB after compression,
so in the draft [#7939][pr7939] a page is cut to what fits, often one entry.
A service also cannot send progress before its answer.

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
| U2 | A bot author whose answer is larger than one message | Sends it in several messages, without uploading a file |
| U3 | A person waiting for a slow service | Sees progress, then the result |
| U4 | A person who changes the search text | The old request stops, in the app and at the service |
| U5 | People on older app versions | Their requests are answered as today |

## 3. Product surface

- Agent API, requester: the call returns the first blob; each later blob is passed to a handler given with the call.
- Agent API, requester: a cancel call for an exchange that continues after its first blob.
- Agent API, service: the first blob is sent for the request, later blobs for the reply connection,
  each marked final or not.
- Agent API: the largest blob of the first message and of each later message.
- Chat core and apps: through the directory search plan; nothing new on screen in this plan.
- SMP routers: unchanged.

## 4. Flows

A search answered in three blobs ([1-01](images/1-01-exchange.svg)):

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
  S->>SG: blob 1, more
  SG->>RR: SKEY, then blob 1 as the confirmation, through a proxy
  RR->>RG: blob 1
  RG->>RA: blob 1: the call returns
  S->>SG: blob 2 with more, then blob 3 final
  SG->>RR: blobs 2 and 3, as agent messages
  RR->>RG: each blob after the ACK of the one before
  RG->>RA: blobs 2 and 3, to the handler
  RG->>RR: DEL: the reply queue
  Note over SG: the reply connection is deleted once blob 3 is delivered
```

## 5. Principles and rules

- **R1** (U1–U3; D1). An exchange is the request and a sequence of blobs on its own reply queue, in order.
  The last blob is marked final, and the exchange ends with it.
- **R2** (U1, U2; D4). The agent sends and delivers blobs and does not read them.
  How a response is encoded into blobs is decided by the service and the requester's app.
- **R3** (U1, U3; D3). The requester's call returns the first blob, with its mark.
  Each later blob is passed to the handler given with the call, as soon as it arrives.
- **R4** (U1, U2; D5). The agent states the largest blob of the first message and of each later message,
  so that the service fills each message. A larger blob is refused.
- **R5** (U1–U3; [RFC, objective 3][rfc27]). Each blob is encrypted under the request's double ratchet,
  numbered and chained to the blob before. At a blob that is missing or out of order,
  the exchange ends with an error.
- **R6** (U1; [RFC, objective 1][rfc27]; D2). Each request has its own reply queue and ratchet, deleted at the end.
  A blob is one SMP message, padded as every message is; nothing else is padded.
- **R7** (U4; [RFC, replies][rfc77]). The requester ends an exchange by deleting the reply queue:
  at the final blob, at the exchange's time limit, or when its app cancels.
  The service's agent learns of the end at its next delivery, and deletes the reply connection.
- **R8** (U3; D3). The call waits for the first blob up to its timeout, 30 s by default.
  The exchange lasts at most 180 s from the request, at both ends.
- **R9** (U5; D4). A service sends more than one blob only to a request in whose content
  the requester's app accepts a stream. A request from an older app gets one final blob, as today.
- **R10** (U2, U3). A service rejects a request only before its first blob.
  After it, an error is the content of a blob.
- **R11** (U4; [RFC, out of scope][rfc107]). Nothing of an exchange is kept after its end.
  It ends at a restart of the requester.
- **R12** ([RFC, request][rfc73]). A request stays one message.

## 6. System design

The agents of the requester and of the service change; the routers pass ordinary messages.

```mermaid
flowchart LR
  subgraph R["Requester"]
    RA["App or bot"] -->|"request, handler"| RG["Agent: reply queue"]
    RG -->|"the first blob returned, later ones to the handler"| RA
  end
  subgraph Routers["SMP routers"]
    AR["Address router: the service's address queue"]
    RR["Reply router: the request's reply queue"]
  end
  subgraph S["Service"]
    SG["Agent: reply connection until the final blob"] -->|"SREQ"| SB["Bot"]
    SB -->|"blobs, each marked final or not"| SG
  end
  RG -->|"request, through a proxy"| AR --> SG
  SG -->|"blobs, through a proxy"| RR --> RG
```

| Component | Change |
|---|---|
| Requester's agent | keeps the reply queue until the final blob; passes later blobs to the handler; cancel |
| Service's agent | keeps the reply connection until the final blob is delivered; sends later blobs |
| Agent messages | the first blob's mark in the confirmation; a new agent message for later blobs |
| SMP routers | none |

The state of an exchange at both ends ([1-02](images/1-02-states.svg)):

```mermaid
stateDiagram-v2
  state "Requester's agent" as RQ {
    q1: Sending
    q2: Waiting
    q3: Streaming
    q4: Done
    qx: Failed
    [*] --> q1: the app's request
    q1 --> q2: sent
    q2 --> q4: the first blob, final
    q2 --> q3: the first blob with more, returned by the call
    q3 --> q3: a later blob with more, to the handler
    q3 --> q4: a later blob, final, to the handler
    q2 --> qx: rejected or timeout
    q3 --> qx: 180 s, a blob missing, or cancel
    q4 --> [*]: reply queue deleted
    qx --> [*]: reply queue deleted
  }
  state "Service's agent" as SV {
    s1: Received
    s2: Sending
    s3: Closing
    sx: Ended
    [*] --> s1: SREQ to the service
    s1 --> s3: the first blob, final
    s1 --> s2: the first blob with more, the queue secured
    s2 --> s2: a later blob, more
    s2 --> s3: a later blob, final
    s1 --> sx: rejected, or 180 s passed
    s2 --> sx: requester gone, or 180 s passed
    s3 --> [*]: delivered, reply connection deleted
    sx --> [*]: reply connection deleted
  }
```

What each party learns of one request:

- The proxy router: the requester's IP address and the address router's host.
- The address router: that a request arrived, and when.
- The service: the request's content and the reply router's host.
- The reply router: a new queue, the number of its messages and their times, and the requester's IP address.
- Other users: nothing.

Design choices, each with its reason:

- **Routers unchanged.** Every blob is an ordinary send to the secured reply queue ([Client.hs:2132-2136][c2132]).
- **The first blob in the confirmation.** The reply queue is secured and the first blob is sent
  as its confirmation, as the one reply is today ([Agent.hs:1806-1812][a1806]).
  Later blobs are agent messages, numbered and hash-chained in their header ([Agent.hs:2581-2585][a2581]).
- **One blob in each message.** Each message holds one blob, filled by the service,
  so the RFC's list of responses in one message is left out.
- **The final mark.** The first blob's mark is its tag: a final first blob is the `P` message of today,
  so that an older requester reads it. In a later blob, the mark is a field.
- **No agent version change.** A requester's version is agreed with the address's version range,
  which is fixed when the address is created ([Agent.hs:1607-1614][a1607], [Agent.hs:1118-1127][a1118]).
  So the requester's app accepts a stream in the request's content, which the service reads (R9).
- **A handler for later blobs (D3).** It is called from the agent's processing of received messages;
  in chat, an event is added to the output queue.
- **Cancel by the reply connection.** The call returns the reply connection's ID with the first blob;
  the cancel call deletes that connection and its queue.
- **Two limits.** The wait for the first blob is bounded by the call's timeout, as the wait is today.
  The exchange is bounded by 180 s, as the service's reply window is today.
- **The service's reply connection has the deadline too.** The cleanup of expired reply queues
  ([Agent.hs:3576-3582][a3576]) then removes a reply connection whose final blob was never sent.

## 7. Core types

```haskell
-- Agent/Protocol.hs
data ServiceReplyEnd = SRMore | SRFinal

data ServiceReply = ServiceReply {replyEnd :: ServiceReplyEnd, replyBlob :: MsgBody}

-- the first blob, in the confirmation: tag 'P' when final (as today) and 'Q' when more follow
data AgentMessage = ... | AgentServiceResponse ServiceReply | ...

-- each later blob, as an agent message
data AMessage = ... | A_SRV_REPLY ServiceReply

firstReplyBlobLength, nextReplyBlobLength :: Int -- 11103 and 13572 bytes

data AgentServiceError = ... | ASEBadReply -- a blob missing or out of order

-- Agent.hs, the requester
type ServiceReplyHandler = Either AgentErrorType ServiceReply -> IO ()

sendServiceRequest ::
  AgentClient -> NetworkRequestMode -> UserId -> ConnectionRequestUri 'CMContact -> Maybe NominalDiffTime ->
  Maybe C.PrivateKeyEd25519 -> ServiceReplyHandler -> MsgBody -> AE (ConnId, ServiceReply)
sendServiceRequestAsync ::
  AgentClient -> UserId -> ConnectionRequestUri 'CMContact -> Maybe NominalDiffTime ->
  Maybe C.PrivateKeyEd25519 -> ServiceReplyHandler -> MsgBody -> AE (ConnId, ServiceReply)
cancelServiceRequest :: AgentClient -> ConnId -> AE ()

-- Agent.hs, the service
sendServiceReply :: AgentClient -> NetworkRequestMode -> UserId -> InvitationId -> ServiceReply -> AE ConnId
sendServiceReplyAsync :: AgentClient -> ACorrId -> UserId -> InvitationId -> ServiceReply -> AE ConnId
sendServiceReplyNext :: AgentClient -> ConnId -> ServiceReply -> AE ()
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
[a1118]: ../../src/Simplex/Messaging/Agent.hs#L1118-L1127
[a1607]: ../../src/Simplex/Messaging/Agent.hs#L1607-L1614
[a1798]: ../../src/Simplex/Messaging/Agent.hs#L1798-L1812
[a1806]: ../../src/Simplex/Messaging/Agent.hs#L1806-L1812
[a1855]: ../../src/Simplex/Messaging/Agent.hs#L1855-L1871
[a2581]: ../../src/Simplex/Messaging/Agent.hs#L2581-L2585
[a3576]: ../../src/Simplex/Messaging/Agent.hs#L3576-L3582
[c397]: ../../src/Simplex/Messaging/Agent/Client.hs#L397
[c2132]: ../../src/Simplex/Messaging/Agent/Client.hs#L2132-L2136
[e238]: ../../src/Simplex/Messaging/Agent/Env/SQLite.hs#L238-L239
