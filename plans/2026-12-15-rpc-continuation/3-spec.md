# Streamed replies to service requests: specification

Part 3 of the plan. Rules and reasons: [1-people.md](1-people.md). Decisions: [2-decisions.md](2-decisions.md).
Line numbers are of simplexmq master at ab2e289d. The parts of a reply are cut as Q7, option A, recommends.

## 1. Types

```haskell
-- Agent/Protocol.hs

data ServiceReplyEnd = SRMore | SRFinal
  deriving (Eq, Show)

-- 'T' when no more parts follow, as `final` in the RFC
instance Encoding ServiceReplyEnd

-- "more" and "final"
instance ToJSON ServiceReplyEnd
instance FromJSON ServiceReplyEnd

data ServiceReply = ServiceReply
  { replyEnd :: ServiceReplyEnd,
    replyPart :: MsgBody
  }
  deriving (Eq, Show)

data AgentMessage
  = ...
  | AgentServiceResponse ServiceReply -- was AgentServiceResponse MsgBody
  | ...

data AMessage
  = ...
  | A_SRV_REPLY ServiceReply

data AMsgType = ... | A_SRV_REPLY_

data AgentMessageType
  = ...
  | AM_SRV_RESP -- the confirmation of a reply of one part, as today
  | AM_SRV_RESP_MORE -- the confirmation of a reply in several parts
  | AM_SRV_REPLY_ -- a later part

data AgentServiceError
  = ...
  | ASEBadReply -- a part missing, out of order or not decrypted

-- the largest part: in the confirmation, and in each later agent message; not exported
firstReplyPartLength :: Int
firstReplyPartLength = e2eEncConnInfoLength PQSupportOn - 3

nextReplyPartLength :: Int
nextReplyPartLength = e2eEncAgentMsgLength PQSupportOn - 46

-- Agent/Client.hs

type ServiceReplyHandler = Either AgentErrorType ServiceReply -> IO ()

data PendingServiceRequest = PendingServiceRequest
  { firstReply :: TMVar (Either AgentErrorType ServiceReply),
    laterReply :: ServiceReplyHandler
  }

-- in AgentClient, in place of TMap ConnId (TMVar (Either AgentErrorType MsgBody))
serviceRequests :: TMap ConnId PendingServiceRequest
```

The part lengths:

| Message | Padded length | Padding | Header | Tag and end | Part |
|---|---|---|---|---|---|
| Confirmation | 11,106 | 2 | none | 1: `P` or `Q` | 11,103 |
| Agent message | 13,618 | 2 | 42: `M`; the message ID; the previous hash | 2: `R` and the end | 13,572 |

## 2. State machines

The requester's agent, for one request (`serviceRequests` and the reply connection):

| State | Entry in `serviceRequests` | Reply connection | Next |
|---|---|---|---|
| Waiting | `firstReply` empty | reply queue, `service_request_expires_at` set | Done · Receiving · Failed |
| Receiving | present; the call has returned | queue confirmed, ratchet stored | Receiving · Done · Failed |
| Done | removed | deleted | — |
| Failed | removed | deleted | — |

```text
Waiting   + confirmation P (final)        -> Done:      firstReply := Right reply; the call returns; delete
Waiting   + confirmation Q (more)         -> Receiving: store the ratchet, the queue's DH secret, the message hash;
                                                        firstReply := Right reply; the call returns; start the timer
Waiting   + confirmation J (rejection)    -> Failed:    firstReply := Left ASERejected
Waiting   + the call's timeout            -> Failed:    the call fails with ASETimeout
Receiving + A_SRV_REPLY more, integrity OK  -> Receiving: laterReply (Right reply); ackDel
Receiving + A_SRV_REPLY final, integrity OK -> Done:      laterReply (Right reply); ackDel; delete
Receiving + A_SRV_REPLY, integrity error    -> Failed:    laterReply (Left ASEBadReply); ackDel; delete
Receiving + any other error on the queue    -> Failed:    laterReply (Left error); delete
Receiving + the timer at the deadline       -> Failed:    laterReply (Left ASETimeout); delete
Receiving + cancelServiceRequest            -> Failed:    delete; the handler is not called
Receiving + closeAgentClient                -> Failed:    laterReply (Left INACTIVE); the entry removed
any       + a message other than A_SRV_REPLY -> unchanged: prohibited; ack
```

The deadline is the request's time plus `max timeout serviceResponseTimeout`; it is stored
as `service_request_expires_at` of the reply connection.
The timer's thread waits for the deadline or the removal of the entry, whichever is first;
at the deadline, it takes the connection lock, as `cancelServiceRequest` does.
After `closeAgentClient`, the reply connection is deleted by the cleanup after its deadline,
as today ([Agent.hs:3576-3582][a3576]).

The handler's contract:

- it is called under the reply connection's lock, so the calls for one exchange are in order, from one of three paths:
  - the subscriber's thread, inside `processSMP` ([Agent.hs:3698][a3698]);
  - the timer's thread, at the deadline;
  - `closeAgentClient`, after the protocol clients are closed;
- it returns at once and does not block;
- a final part or an error is passed by the path that removes the entry from `serviceRequests`,
  in the STM transaction that finds it, so each exchange has one such call and no call after it;
  a part that more follow is passed only while the entry exists;
- it can be called for the second part before the call's thread has returned the first one,
  so the caller keeps the parts in order;
- its exceptions are caught and logged, and the message is acknowledged.

The service's agent, for one request:

| State | Invitation | Reply connection | Next |
|---|---|---|---|
| Received | stored | none | Sending · Ended |
| Sending | deleted | its parts stored; secured; deleted with wait for delivery | Ended |
| Ended | deleted | deleted | — |

```text
Received + sendServiceReply(Async)  -> Sending: all parts stored; secure; submit; delete with wait for delivery
Received + reject, or 180 s passed  -> Ended
Sending  + the final part delivered -> Ended:   SSENT; the connection deleted
Sending  + AUTH on a delivery       -> Ended:   the requester deleted the queue; ERR; the other pending parts deleted
Sending  + a part not delivered 180 s after it was stored -> Ended: MERR for the part; MERRS for the other parts
```

The events are those of the one-message reply of today: `ERR` on `AUTH` ([Agent.hs:2697][a2697]),
and `MERR` with `MERRS` from `notifyDelMsgs` on expiry ([Agent.hs:2807-2816][a2807]).
All parts are stored at once, so they expire together.

A restart of the service between the storing of the parts and `ICReplyDel` can resume the delivery
before the queue is secured ([Agent.hs:2072-2075][a2072], [Agent.hs:2607-2612][a2607]); the delivery gets `AUTH`,
and the parts are deleted. The one-message reply of today has the same window; this plan keeps it.

## 3. Flows

```mermaid
sequenceDiagram
  participant A as Requester's app
  participant RG as Requester's agent
  participant SG as Service's agent
  participant S as Service
  A->>RG: sendServiceRequestAsync, handler
  RG->>SG: AgentContactRequest with AgentServiceRequest
  SG->>S: SREQ invId
  S->>SG: sendServiceReplyAsync invId, a body of 30 KB
  Note over SG: parts stored: Q part 1, then R part 2 more, R part 3 final
  SG->>RG: AgentConfirmation with AgentServiceResponse Q part 1
  RG->>A: (replyConnId, more, part 1)
  SG->>RG: AgentMsgEnvelope with A_SRV_REPLY F part 2
  RG->>A: handler (more, part 2)
  SG->>RG: AgentMsgEnvelope with A_SRV_REPLY T part 3
  RG->>A: handler (final, part 3)
  Note over RG: the reply queue is deleted
  Note over SG: SSENT, then the reply connection is deleted
```

## 4. Protocol and API

Encodings, in the ABNF of the [RFC][rfc]:

```abnf
agentServiceResponse = %s"P" part / %s"Q" part ; P: the only part, as today; Q: more parts follow
agentServiceReply = %s"R" replyEnd part ; an AMessage, after the private header
replyEnd = %s"T" / %s"F" ; T: no more parts follow
part = *OCTET ; the bytes of the part, to the end of the message
```

A reply of up to 11,103 bytes is one `P` message. A longer reply is a `Q` message with its first 11,103 bytes,
then `R` messages of 13,572 bytes each, and the rest in the last one, marked `T`.

`AgentMessageType` letters, stored with the messages: `AM_SRV_RESP_MORE` is `N`, `AM_SRV_REPLY_` is `R`;
the `AMsgType` of `A_SRV_REPLY` is `R`. The letters are unused by the types of today,
and `Q` is avoided, being the first letter of the queue messages.

API:

```haskell
-- the requester
sendServiceRequest ::
  AgentClient -> NetworkRequestMode -> UserId -> ConnectionRequestUri 'CMContact -> Maybe NominalDiffTime ->
  Maybe C.PrivateKeyEd25519 -> ServiceReplyHandler -> MsgBody -> AE (ConnId, ServiceReply)
sendServiceRequestAsync ::
  AgentClient -> UserId -> ConnectionRequestUri 'CMContact -> Maybe NominalDiffTime ->
  Maybe C.PrivateKeyEd25519 -> ServiceReplyHandler -> MsgBody -> AE (ConnId, ServiceReply)
cancelServiceRequest :: AgentClient -> ConnId -> AE ()

-- the service: unchanged signatures, a body of any length
sendServiceReply :: AgentClient -> NetworkRequestMode -> UserId -> InvitationId -> MsgBody -> AE ConnId
sendServiceReplyAsync :: AgentClient -> ACorrId -> UserId -> InvitationId -> MsgBody -> AE ConnId
```

Errors: `cancelServiceRequest` on a connection other than a request's reply queue is `CMD PROHIBITED`.

Events: `SSENT` is notified after the delivery of the final part, so it keeps its meaning,
the delivery of the reply.

## 5. Database

No migration. The new message types are stored in the existing columns.

## 6. Changes by module

Agent/Protocol.hs:

- `ServiceReplyEnd`, `ServiceReply` and their encodings; `firstReplyPartLength` and `nextReplyPartLength`.
- `AgentServiceResponse ServiceReply`: tag `P` for `SRFinal`, `Q` for `SRMore` ([Protocol.hs:958-969][p958]).
- `A_SRV_REPLY` and `A_SRV_REPLY_`; `AM_SRV_RESP_MORE` and `AM_SRV_REPLY_`;
  `agentMessageType` and `aMessageType` ([Protocol.hs:1043-1051][p1043], [Protocol.hs:1134-1149][p1134]).
- `ASEBadReply`.

Agent/Client.hs:

- `PendingServiceRequest` and `serviceRequests` ([Client.hs:397][c397]).
- `closeAgentClient` ([Client.hs:1011-1024][c1011]), after it closes the protocol clients, ends each exchange
  after its first part under its connection lock: `laterReply (Left INACTIVE)`, the entry removed.
  It is called by `disconnectAgentClient`, with which chat stops,
  and by `disposeAgentClient` in the tests ([Agent.hs:349-362][a349]).
  A request waiting for its first part ends at its timeout, as today.

Agent.hs, the service:

- `replyRequest_` passes the whole body to `prepareReply` ([Agent.hs:1798-1804][a1798]).
- `prepareReply` ([Agent.hs:1814-1828][a1814]) cuts a body longer than `firstReplyPartLength`:
  the first part with `storeConfirmation`, as today; each later part with `storeSentMsg`, as `enqueueMessageB` stores
  messages ([Agent.hs:2514-2580][a2514]), without `submitSentMsg`.
  `sendReplySync` and `ICReplyDel` then secure the queue, submit the pending parts and delete the connection
  with wait for delivery, as today ([Agent.hs:1806-1812][a1806], [Agent.hs:2352-2355][a2352]).
- The delivery worker ([Agent.hs:2627-2800][a2627]):
  - sends `AM_SRV_RESP_MORE` with `sendConfirmation`, as `AM_SRV_RESP`; `AM_SRV_REPLY_` with `sendAgentMessage`;
  - notifies `SSENT` after `AM_SRV_RESP`, and after `AM_SRV_REPLY_` whose part is final;
  - on `AUTH` for either: `ERR` as for `AM_SRV_RESP`; the other pending parts of the connection deleted;
  - expires either `serviceResponseTimeout` after it was stored, on `QUOTA` too, with `notifyDelMsgs`.

Agent.hs, the requester:

- `serviceRequest_` ([Agent.hs:1855-1871][a1855]):
  - registers `PendingServiceRequest` with the handler;
  - sets the deadline to the request's time plus `max timeout serviceResponseTimeout`;
  - returns the reply connection's ID with the first part;
  - removes the entry and deletes the connection after an error or a final part, as today;
  - after a part that more follow, keeps both and starts a thread that ends the exchange at the deadline,
    under the connection lock, unless the entry is removed before it.
- The `JOIN` worker puts its error into `firstReply` ([Agent.hs:2295-2307][a2295]).
- `processConnInfo` ([Agent.hs:3983-4001][a3983]): for `AgentServiceResponse` with `SRMore`,
  stores the ratchet, the queue's DH secret and the message hash, as `processConf` and `AgentConnInfo` do
  ([Agent.hs:4011-4018][a4011], [Agent.hs:4031-4033][a4031]); then fills `firstReply`.
- `processSMP` ([Agent.hs:3691-3880][a3691]), on a connection with an entry in `serviceRequests`:
  - `A_SRV_REPLY` calls `laterReply`, or ends the exchange with `ASEBadReply` when the integrity is not `MsgOk`,
    then `ackDel`, as for `HELLO`; after a final part, the entry is removed and the connection deleted;
  - any other message is prohibited and acknowledged;
  - any error, a decryption error included, ends the exchange: `laterReply` with the error,
    the entry removed, the connection deleted.
  `A_SRV_REPLY` on any other connection is prohibited.
  After a restart, a part on a reply queue without an entry is `ERR ASENoPendingRequest`;
  the connection is deleted.
- `cancelServiceRequest`: removes the entry and deletes the connection, under the connection lock.

Docs:

- [RFC][rfc], "Replies": the encoding as built; one reply, cut into parts.
- [plans/2026-07-11-service-rpc-implementation.md][impl]: its scope and API sections point to this plan.

## 7. Tests

In tests/AgentTests/FunctionalAPITests.hs, beside the tests of today ([FunctionalAPITests.hs:423-434][t423]):

| Rule | Test |
|---|---|
| R1, R3 | a body of three parts: the first returned by the call; the second and the final third passed to the handler |
| R1 | a body of one part, sync and async: as today, with the new API |
| R4 | bodies of 11,103 bytes and one byte more: one part and two parts |
| R4 | bodies of 11,103 + 13,572 bytes and one byte more: two parts and three parts |
| R4 | the async reply of three parts with the router down: all parts delivered in order after it is up |
| R5 | the second part deleted from the service's pending messages in the test: the handler gets `ASEBadReply` |
| R5 | a part that fails to decrypt: the handler gets an error, and the reply queue is deleted |
| R7 | cancel after the first part: the next delivery gets `AUTH`; the service's pending parts are deleted |
| R8 | the reply router down after the first part, with short timeouts: the handler gets `ASETimeout` |
| R8 | a part not delivered within the timeout: `MERR` and `MERRS`; the service's pending parts are deleted |
| R9 | an agent of today receiving `P`: one reply, as today |
| R10 | rejection before the reply: the call fails with `ASERejected`, as today |
| R11 | the requester's agent closed after the first part, by `disposeAgentClient`: the handler gets `INACTIVE` |
| R11 | a part received after the requester's restart: `ERR ASENoPendingRequest`, and the connection is deleted |
| R5 | a message other than `A_SRV_REPLY` on a reply queue is prohibited and not passed to the handler |
| — | `SSENT` after the final part only |

In tests/AgentTests/ConnectionRequestTests.hs, encoding round trips:

- `AgentServiceResponse` with each end, and `P` from today parsed as `SRFinal`;
- `A_SRV_REPLY` with each end.

## 8. Order of work

One pull request in simplexmq, from branch `ep/rpc-continuation`:

1. Types and encodings with their round-trip tests.
2. The service's side:
   - the parts stored in `prepareReply`;
   - the delivery worker: the new types, `SSENT`, `AUTH` and the expiry.
3. The requester's side:
   - the handler and the confirmation that more follow;
   - later parts and errors;
   - cancel, the timer and disposal.
4. The functional tests of section 7, then the RFC and the implementation plan.

The pull request of the directory search in simplex-chat depends on it and references its commit.

[rfc]: ../../rfcs/2026-07-11-service-rpc.md
[impl]: ../2026-07-11-service-rpc-implementation.md
[p958]: ../../src/Simplex/Messaging/Agent/Protocol.hs#L958-L969
[p1043]: ../../src/Simplex/Messaging/Agent/Protocol.hs#L1043-L1051
[p1134]: ../../src/Simplex/Messaging/Agent/Protocol.hs#L1134-L1149
[c397]: ../../src/Simplex/Messaging/Agent/Client.hs#L397
[c1011]: ../../src/Simplex/Messaging/Agent/Client.hs#L1011-L1024
[a349]: ../../src/Simplex/Messaging/Agent.hs#L349-L362
[a1798]: ../../src/Simplex/Messaging/Agent.hs#L1798-L1804
[a1806]: ../../src/Simplex/Messaging/Agent.hs#L1806-L1812
[a1814]: ../../src/Simplex/Messaging/Agent.hs#L1814-L1828
[a1855]: ../../src/Simplex/Messaging/Agent.hs#L1855-L1871
[a2295]: ../../src/Simplex/Messaging/Agent.hs#L2295-L2307
[a2072]: ../../src/Simplex/Messaging/Agent.hs#L2072-L2075
[a2352]: ../../src/Simplex/Messaging/Agent.hs#L2352-L2355
[a2514]: ../../src/Simplex/Messaging/Agent.hs#L2514-L2580
[a2607]: ../../src/Simplex/Messaging/Agent.hs#L2607-L2612
[a2627]: ../../src/Simplex/Messaging/Agent.hs#L2627-L2800
[a2697]: ../../src/Simplex/Messaging/Agent.hs#L2697
[a2807]: ../../src/Simplex/Messaging/Agent.hs#L2807-L2816
[a3576]: ../../src/Simplex/Messaging/Agent.hs#L3576-L3582
[a3691]: ../../src/Simplex/Messaging/Agent.hs#L3691-L3880
[a3698]: ../../src/Simplex/Messaging/Agent.hs#L3698
[a3983]: ../../src/Simplex/Messaging/Agent.hs#L3983-L4001
[a4011]: ../../src/Simplex/Messaging/Agent.hs#L4011-L4018
[a4031]: ../../src/Simplex/Messaging/Agent.hs#L4031-L4033
[t423]: ../../tests/AgentTests/FunctionalAPITests.hs#L423-L434
