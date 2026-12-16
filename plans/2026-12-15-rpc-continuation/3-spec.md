# Streamed replies to service requests: specification

Part 3 of the plan. Rules and reasons: [1-people.md](1-people.md). Decisions: [2-decisions.md](2-decisions.md).
Line numbers are of simplexmq master at ab2e289d.

## 1. Types

```haskell
-- Agent/Protocol.hs

data ServiceReplyEnd = SRMore | SRFinal
  deriving (Eq, Show)

-- 'T' when no more blobs follow, as `final` in the RFC
instance Encoding ServiceReplyEnd

-- "more" and "final"
instance ToJSON ServiceReplyEnd
instance FromJSON ServiceReplyEnd

data ServiceReply = ServiceReply
  { replyEnd :: ServiceReplyEnd,
    replyBlob :: MsgBody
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

data AgentMessageType = ... | AM_SRV_REPLY_

data AgentServiceError
  = ...
  | ASEBadReply -- a blob missing or out of order

-- the largest blob: in the confirmation, and in each later agent message
firstReplyBlobLength :: Int
firstReplyBlobLength = e2eEncConnInfoLength PQSupportOn - 3

nextReplyBlobLength :: Int
nextReplyBlobLength = e2eEncAgentMsgLength PQSupportOn - 46

-- Agent/Client.hs

type ServiceReplyHandler = Either AgentErrorType ServiceReply -> IO ()

data PendingServiceRequest = PendingServiceRequest
  { firstReply :: TMVar (Either AgentErrorType ServiceReply),
    laterReply :: ServiceReplyHandler
  }

-- in AgentClient, in place of TMap ConnId (TMVar (Either AgentErrorType MsgBody))
serviceRequests :: TMap ConnId PendingServiceRequest

-- Agent/Store.hs

data InternalCommand
  = ...
  | ICReplyDel -- a final first blob: secure the reply queue and deliver, then delete the connection
  | ICReply -- a first blob that more blobs follow: secure the reply queue and deliver
```

The blob lengths:

| Message | Padded length | Padding | Header | Tag and end | Blob |
|---|---|---|---|---|---|
| Confirmation | 11,106 | 2 | none | 1: `P` or `Q` | 11,103 |
| Agent message | 13,618 | 2 | 42: `M`; the message ID; the previous hash | 2: `R` and the end | 13,572 |

## 2. State machines

The requester's agent, for one request (`serviceRequests` and the reply connection):

| State | Entry in `serviceRequests` | Reply connection | Next |
|---|---|---|---|
| Waiting | `firstReply` empty | reply queue, `service_request_expires_at` set | Done · Streaming · Failed |
| Streaming | present; the call has returned | queue confirmed, ratchet stored | Streaming · Done · Failed |
| Done | removed | deleted | — |
| Failed | removed | deleted | — |

```text
Waiting   + confirmation P (final)       -> Done:      firstReply := Right reply; the call returns; delete
Waiting   + confirmation Q (more)        -> Streaming: store the ratchet, the queue's DH secret, the message hash;
                                                       firstReply := Right reply; the call returns; start the timer
Waiting   + confirmation J (rejection)   -> Failed:    firstReply := Left ASERejected
Waiting   + the call's timeout           -> Failed:    the call fails with ASETimeout
Streaming + A_SRV_REPLY more, integrity OK  -> Streaming: laterReply (Right reply); ACK
Streaming + A_SRV_REPLY final, integrity OK -> Done:      laterReply (Right reply); ACK; delete
Streaming + A_SRV_REPLY, integrity error    -> Failed:    laterReply (Left ASEBadReply); ACK; delete
Streaming + the timer at the deadline       -> Failed:    laterReply (Left ASETimeout); delete
Streaming + cancelServiceRequest            -> Failed:    delete; the handler is not called
any       + a message other than A_SRV_REPLY -> unchanged: prohibited; ACK
```

The deadline is the request's time plus `max timeout serviceResponseTimeout`; it is stored
as `service_request_expires_at` of the reply connection.
`laterReply` is called from the processing of received messages, and it can be called for the second blob
before the call's thread has returned the first one; the caller keeps the blobs in order.

The service's agent, for one request:

| State | Invitation | Reply connection | Next |
|---|---|---|---|
| Received | stored | none | Sending · Closing · Ended |
| Sending | deleted | secured, `service_request_expires_at` set | Sending · Closing · Ended |
| Closing | deleted | deleted once its blobs are delivered | — |
| Ended | deleted | deleted, pending blobs dropped | — |

```text
Received + sendServiceReply(Async) final -> Closing: secure, deliver, delete with wait for delivery (ICReplyDel)
Received + sendServiceReply(Async) more  -> Sending: secure, deliver (ICReply)
Received + reject, or 180 s passed       -> Ended
Sending  + sendServiceReplyNext more     -> Sending: enqueue A_SRV_REPLY
Sending  + sendServiceReplyNext final    -> Closing: enqueue A_SRV_REPLY; delete with wait for delivery
Sending  + AUTH on a delivery            -> Ended:   the requester deleted the queue; notify ERR once
Sending  + the deadline passed           -> Ended:   the cleanup deletes the connection
```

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
  S->>SG: sendServiceReplyAsync invId (more, blob 1)
  SG->>RG: AgentConfirmation with AgentServiceResponse Q blob 1
  RG->>A: (replyConnId, more, blob 1)
  S->>SG: sendServiceReplyNext replyConnId (more, blob 2)
  SG->>RG: AgentMsgEnvelope with A_SRV_REPLY F blob 2
  RG->>A: handler (more, blob 2)
  S->>SG: sendServiceReplyNext replyConnId (final, blob 3)
  SG->>RG: AgentMsgEnvelope with A_SRV_REPLY T blob 3
  RG->>A: handler (final, blob 3)
  Note over RG: the reply queue is deleted
  Note over SG: the reply connection is deleted once blob 3 is delivered
```

## 4. Protocol and API

Encodings, in the ABNF of the [RFC][rfc]:

```abnf
agentServiceResponse = %s"P" body / %s"Q" body ; P: the only blob, as today; Q: more blobs follow
agentServiceReply = %s"R" replyEnd body ; an AMessage, after the private header
replyEnd = %s"T" / %s"F" ; T: no more blobs follow
body = *OCTET ; the blob, to the end of the message
```

`AgentMessageType` of `A_SRV_REPLY` is `R`; the letter is unused by the message types of today.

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

-- the service
sendServiceReply :: AgentClient -> NetworkRequestMode -> UserId -> InvitationId -> ServiceReply -> AE ConnId
sendServiceReplyAsync :: AgentClient -> ACorrId -> UserId -> InvitationId -> ServiceReply -> AE ConnId
sendServiceReplyNext :: AgentClient -> ConnId -> ServiceReply -> AE ()
```

Errors:

- a first blob over `firstReplyBlobLength`, or a later blob over `nextReplyBlobLength`: `CMD LARGE`;
- `sendServiceReplyNext` on a connection other than a service's reply connection: `CMD PROHIBITED`;
- `sendServiceReplyNext` after the end of the exchange: `CONN NOT_FOUND`, as the connection is deleted;
- `cancelServiceRequest` on a connection other than a request's reply queue: `CMD PROHIBITED`.

Events are unchanged: `SSENT` follows the delivery of the first blob, as today.

## 5. Database

No migration. `connections.service_request_expires_at` is set on the service's reply connection too,
to the request's time plus `serviceResponseTimeout`; the cleanup of expired reply queues then reaps it.
Its reading at confirmations is unchanged, because a send connection receives none.

## 6. Changes by module

Agent/Protocol.hs:

- `ServiceReplyEnd`, `ServiceReply` and their encodings; `firstReplyBlobLength` and `nextReplyBlobLength`.
- `AgentServiceResponse ServiceReply`: tag `P` for `SRFinal`, `Q` for `SRMore` ([Protocol.hs:958-969][p958]).
- `A_SRV_REPLY`, `A_SRV_REPLY_` and `AM_SRV_REPLY_`, each `R`; `aMessageType`.
- `ASEBadReply`.

Agent/Client.hs:

- `PendingServiceRequest` and `serviceRequests` ([Client.hs:397][c397]).

Agent/Store.hs and Store/AgentStore.hs:

- `ICReply`, encoded `REPLY` beside `REPLY_DEL` ([Store.hs:546-628][s546]).

Agent.hs, the service:

- `replyRequest_` checks the blob's length, and passes the end to `prepareReply` and to the send
  ([Agent.hs:1798-1812][a1798]).
- `prepareReply` creates the reply connection with `serviceRequestExpiresAt` set
  ([Agent.hs:1814-1828][a1814]); `newConnToAcceptDR` takes the expiry ([Agent.hs:1523-1528][a1523]).
- `sendReplySync` deletes the connection after a final blob only; `sendReplyAsync` enqueues `ICReplyDel`
  for a final blob and `ICReply` for a blob that more follow ([Agent.hs:2352-2355][a2352]).
- `sendServiceReplyNext`: gets the connection; checks that it is a `SndConnection`
  with `serviceRequestExpiresAt`; checks the length; `enqueueMessage` with `A_SRV_REPLY`;
  after a final blob, `deleteConnectionAsync'` with wait for delivery.
- The delivery worker ([Agent.hs:2627-2800][a2627]):
  - sends `AM_SRV_REPLY_` with `sendAgentMessage`, as other agent messages;
  - on `AUTH`, notifies `ERR` once and deletes the reply connection with its pending blobs;
  - expires it after `serviceResponseTimeout`, as `AM_SRV_RESP`.

Agent.hs, the requester:

- `serviceRequest_` ([Agent.hs:1855-1871][a1855]):
  - registers `PendingServiceRequest` with the handler;
  - sets the deadline to the request's time plus `max timeout serviceResponseTimeout`;
  - returns the reply connection's ID with the first blob;
  - removes the entry and deletes the connection after an error or a final blob, as today;
  - after a blob that more follow, keeps both and starts a thread that ends the exchange at the deadline.
- The `JOIN` worker puts its error into `firstReply` ([Agent.hs:2295-2307][a2295]).
- `processConnInfo` ([Agent.hs:3983-4001][a3983]): for `AgentServiceResponse` with `SRMore`,
  stores the ratchet, the queue's DH secret and the message hash, as `processConf` and `AgentConnInfo` do
  ([Agent.hs:4011-4018][a4011], [Agent.hs:4031-4033][a4031]); then fills `firstReply`.
- The agent message processing ([Agent.hs:3753-3772][a3753]): `A_SRV_REPLY` on a connection
  with `serviceRequestExpiresAt` calls `laterReply`, or ends the exchange with `ASEBadReply` when the integrity
  is not `MsgOk`, then acknowledges; after a final blob it removes the entry and deletes the connection.
  Any other message on such a connection, and `A_SRV_REPLY` on any other connection, is prohibited.
  Without an entry, `ERR ASENoPendingRequest` is notified and the connection is deleted.
- `cancelServiceRequest`: removes the entry and deletes the connection, under the connection lock.

Docs:

- [RFC][rfc], "Replies": the encoding as built, one blob in each message.
- [plans/2026-07-11-service-rpc-implementation.md][impl]: its scope and API sections point to this plan.

## 7. Tests

In tests/AgentTests/FunctionalAPITests.hs, beside the tests of today ([FunctionalAPITests.hs:423-434][t423]):

| Rule | Test |
|---|---|
| R1, R3 | three blobs: the first returned by the call; the second and the final third passed to the handler in order |
| R1 | one final blob, sync and async: as today, with the new API; the rejection test unchanged |
| R3 | an async first blob with later blobs enqueued before the queue is secured: delivered in order |
| R4 | blobs of exactly `firstReplyBlobLength` and `nextReplyBlobLength` are delivered; a byte more is `CMD LARGE` |
| R5 | a later blob processed out of order: the handler gets `ASEBadReply`, and the reply queue is deleted |
| R7 | cancel after the first blob: the next delivery gets `AUTH`; the service's reply connection is deleted |
| R7 | after the end, `sendServiceReplyNext` fails with `CONN NOT_FOUND` |
| R8 | a first blob with more, then nothing: the handler gets `ASETimeout` at the deadline, with short timeouts |
| R8 | the service's reply connection without a final blob is deleted by the cleanup after the deadline |
| R11 | the router down between blobs: the later blobs are delivered after it is up |
| R5, R9 | a message other than `A_SRV_REPLY` on a reply queue is prohibited and not passed to the handler |

In tests/AgentTests/ConnectionRequestTests.hs, encoding round trips:

- `AgentServiceResponse` with each end, and `P` from today parsed as `SRFinal`;
- `A_SRV_REPLY` with each end.

## 8. Order of work

One pull request in simplexmq, from branch `ep/rpc-continuation`:

1. Types and encodings with their round-trip tests.
2. The service's side:
   - the first blob with its end;
   - `sendServiceReplyNext`;
   - the delivery worker;
   - the deadline of the reply connection.
3. The requester's side:
   - the handler;
   - the confirmation that more follow;
   - later blobs;
   - cancel and the timer.
4. The functional tests of section 7, then the RFC and the implementation plan.

The pull request of the directory search in simplex-chat depends on it and references its commit.

[rfc]: ../../rfcs/2026-07-11-service-rpc.md
[impl]: ../2026-07-11-service-rpc-implementation.md
[p958]: ../../src/Simplex/Messaging/Agent/Protocol.hs#L958-L969
[c397]: ../../src/Simplex/Messaging/Agent/Client.hs#L397
[s546]: ../../src/Simplex/Messaging/Agent/Store.hs#L546-L628
[a1523]: ../../src/Simplex/Messaging/Agent.hs#L1523-L1528
[a1798]: ../../src/Simplex/Messaging/Agent.hs#L1798-L1812
[a1814]: ../../src/Simplex/Messaging/Agent.hs#L1814-L1828
[a1855]: ../../src/Simplex/Messaging/Agent.hs#L1855-L1871
[a2295]: ../../src/Simplex/Messaging/Agent.hs#L2295-L2307
[a2352]: ../../src/Simplex/Messaging/Agent.hs#L2352-L2355
[a2627]: ../../src/Simplex/Messaging/Agent.hs#L2627-L2800
[a3753]: ../../src/Simplex/Messaging/Agent.hs#L3753-L3772
[a3983]: ../../src/Simplex/Messaging/Agent.hs#L3983-L4001
[a4011]: ../../src/Simplex/Messaging/Agent.hs#L4011-L4018
[a4031]: ../../src/Simplex/Messaging/Agent.hs#L4031-L4033
[t423]: ../../tests/AgentTests/FunctionalAPITests.hs#L423-L434
