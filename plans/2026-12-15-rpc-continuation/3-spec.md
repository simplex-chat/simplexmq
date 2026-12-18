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

data ServiceBlob = ServiceBlob
  { blobEnd :: ServiceReplyEnd,
    blobBody :: MsgBody
  }
  deriving (Eq, Show)

data AgentMessage
  = ...
  | AgentServiceResponse ServiceBlob -- was AgentServiceResponse MsgBody
  | ...

data AMessage
  = ...
  | A_SRV_REPLY ServiceBlob

data AMsgType = ... | A_SRV_REPLY_

data AgentMessageType
  = ...
  | AM_SRV_RESP -- the confirmation with a final first blob, as today
  | AM_SRV_RESP_MORE -- the confirmation with a first blob that more follow
  | AM_SRV_REPLY_ -- a later blob

data AgentServiceError
  = ...
  | ASEBadReply -- a blob missing, out of order or not decrypted

-- the largest blob: the first of an exchange, in the confirmation, and every other one; exported
firstReplyBlobLength :: Int
firstReplyBlobLength = e2eEncConnInfoLength PQSupportOn - 3

nextReplyBlobLength :: Int
nextReplyBlobLength = e2eEncAgentMsgLength PQSupportOn - 46

-- Agent/Store.hs

data InternalCommand
  = ...
  | ICReplyDel -- as ICReply, then delete the connection with wait for delivery
  | ICReply -- secure the reply queue when new; submit the pending blobs

-- Agent/Client.hs

type ServiceBlobHandler = Either AgentErrorType ServiceBlob -> IO ()

data PendingServiceRequest = PendingServiceRequest
  { firstBlob :: TMVar (Either AgentErrorType ServiceBlob),
    laterBlob :: ServiceBlobHandler
  }

-- in AgentClient, in place of TMap ConnId (TMVar (Either AgentErrorType MsgBody))
serviceRequests :: TMap ConnId PendingServiceRequest
```

The blob lengths:

| Message | Padded length | Padding | Header | Tag and end | Blob |
|---|---|---|---|---|---|
| Confirmation | 11,106 | 2 | none | 1: `P` or `Q` | 11,103 |
| Agent message | 13,618 | 2 | 42: `M`; the message ID; the previous hash | 2: `R` and the end | 13,572 |

The mark of each blob: `SRFinal` on the last blob of the final reply, `SRMore` on every other blob.

## 2. State machines

The requester's agent, for one request (`serviceRequests` and the reply connection):

| State | Entry in `serviceRequests` | Reply connection | Next |
|---|---|---|---|
| Waiting | `firstBlob` empty | reply queue, `service_request_expires_at` set | Done · Receiving · Failed |
| Receiving | present; the call has returned | queue confirmed, ratchet stored | Receiving · Done · Failed |
| Done | removed | deleted | — |
| Failed | removed | deleted | — |

```text
Waiting   + confirmation P (final)        -> Done:      firstBlob := Right blob; the call returns; delete
Waiting   + confirmation Q (more)         -> Receiving: store the ratchet, the queue's DH secret, the message hash;
                                                        firstBlob := Right blob; the call returns; start the timer
Waiting   + confirmation J (rejection)    -> Failed:    firstBlob := Left ASERejected
Waiting   + the call's timeout            -> Failed:    the call fails with ASETimeout
Receiving + A_SRV_REPLY more, integrity OK  -> Receiving: laterBlob (Right blob); ackDel
Receiving + A_SRV_REPLY final, integrity OK -> Done:      laterBlob (Right blob); ackDel; delete
Receiving + A_SRV_REPLY, integrity error    -> Failed:    laterBlob (Left ASEBadReply); ackDel; delete
Receiving + any other error on the queue    -> Failed:    laterBlob (Left error); delete
Receiving + the timer at the deadline       -> Failed:    laterBlob (Left ASETimeout); delete
Receiving + cancelServiceRequest            -> Failed:    delete; the handler is not called
Receiving + closeAgentClient                -> Failed:    laterBlob (Left INACTIVE); the entry removed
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
- a final blob or an error is passed by the path that removes the entry from `serviceRequests`,
  in the STM transaction that finds it, so each exchange has one such call and no call after it;
  a blob that more follow is passed only while the entry exists;
- it can be called for the second blob before the call's thread has returned the first one,
  so the caller keeps the blobs in order;
- its exceptions are caught and logged, and the message is acknowledged.

The service's agent, for one request:

| State | Invitation | Reply connection | `service_request_expires_at` | Next |
|---|---|---|---|---|
| Received | stored | none | — | Sending · Closing · Ended |
| Sending | deleted | blobs stored; secured by the first reply | request time + 180 s | Sending · Closing · Ended |
| Closing | deleted | deleted with wait for delivery | unset | Ended |
| Ended | deleted | deleted | — | — |

```text
any      + a reply with a blob over its limit -> unchanged: CMD LARGE; nothing stored
Received + sendServiceReply(Async), more  -> Sending: blobs stored; the deadline set; secure; submit (ICReply)
Received + sendServiceReply(Async), final -> Closing: blobs stored; secure; submit; delete with wait (ICReplyDel)
Received + reject, or 180 s passed        -> Ended
Sending  + sendServiceReplyNext, more     -> Sending: blobs stored; ICReply enqueued
Sending  + sendServiceReplyNext, final    -> Closing: blobs stored; the deadline unset; ICReplyDel enqueued
Sending  + sendServiceReplyNext, deadline passed -> Ended: ASETimeout; the connection deleted
Sending  + the cleanup after the deadline -> Ended:   the connection deleted with its pending blobs
Sending, Closing + AUTH on a delivery     -> Ended:   ERR; the connection deleted with its pending blobs
Sending, Closing + a blob not delivered 180 s after it was stored -> unchanged: MERR for it; MERRS for the others
Closing  + the final blob delivered       -> Ended:   SSENT; the connection deleted, as today
```

A closing connection whose blobs expired is deleted once nothing is left to deliver, as today.

In the synchronous first call, the queue is secured and the blobs are submitted in the call, as today;
in the asynchronous one, by `ICReply` or `ICReplyDel`.
The commands of one connection are processed in the order they were enqueued, under the connection lock
([AgentStore.hs:1717-1742][as1717], [Agent.hs:2475][a2475]), so the blobs of a later reply are submitted
after the first reply's command has secured the queue. A command finds the queue secured
and only submits ([Agent.hs:4445-4456][a4445]).

The events are those of the one-message reply of today: `ERR` on `AUTH` ([Agent.hs:2697][a2697]),
and `MERR` with `MERRS` from `notifyDelMsgs` on expiry ([Agent.hs:2807-2816][a2807]).

A restart of the service between the storing of the blobs and the command that secures the queue
can resume the delivery before the queue is secured ([Agent.hs:2072-2075][a2072], [Agent.hs:2607-2612][a2607]);
the delivery gets `AUTH`, and the connection is deleted.
The one-message reply of today has the same window; this plan keeps it.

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
  S->>SG: sendServiceReplyAsync invId more [blob 1, blob 2]
  SG->>S: replyConnId
  Note over SG: blobs 1 and 2 stored, then ICReply secures the queue and submits them
  SG->>RG: AgentConfirmation with AgentServiceResponse Q blob 1
  RG->>A: (replyConnId, more, blob 1)
  SG->>RG: AgentMsgEnvelope with A_SRV_REPLY F blob 2
  RG->>A: handler (more, blob 2)
  S->>SG: sendServiceReplyNext replyConnId final [blob 3]
  Note over SG: blob 3 stored, then ICReplyDel submits it
  SG->>RG: AgentMsgEnvelope with A_SRV_REPLY T blob 3
  RG->>A: handler (final, blob 3)
  Note over RG: the reply queue is deleted
  Note over SG: SSENT, then the reply connection is deleted
```

## 4. Protocol and API

Encodings, in the ABNF of the [RFC][rfc]:

```abnf
agentServiceResponse = %s"P" blob / %s"Q" blob ; P: the only blob, as today; Q: more blobs follow
agentServiceReply = %s"R" replyEnd blob ; an AMessage, after the private header
replyEnd = %s"T" / %s"F" ; T: no more blobs follow
blob = *OCTET ; the bytes of the blob, to the end of the message
```

`AgentMessageType` letters, stored with the messages: `AM_SRV_RESP_MORE` is `N`, `AM_SRV_REPLY_` is `R`;
the `AMsgType` of `A_SRV_REPLY` is `R`. The letters are unused by the types of today,
and `Q` is avoided, being the first letter of the queue messages.

API:

```haskell
-- the requester
sendServiceRequest ::
  AgentClient -> NetworkRequestMode -> UserId -> ConnectionRequestUri 'CMContact -> Maybe NominalDiffTime ->
  Maybe C.PrivateKeyEd25519 -> ServiceBlobHandler -> MsgBody -> AE (ConnId, ServiceBlob)
sendServiceRequestAsync ::
  AgentClient -> UserId -> ConnectionRequestUri 'CMContact -> Maybe NominalDiffTime ->
  Maybe C.PrivateKeyEd25519 -> ServiceBlobHandler -> MsgBody -> AE (ConnId, ServiceBlob)
cancelServiceRequest :: AgentClient -> ConnId -> AE ()

-- the service: the first reply, to the request's invitation; it returns the reply connection
sendServiceReply ::
  AgentClient -> NetworkRequestMode -> UserId -> InvitationId -> ServiceReplyEnd -> NonEmpty MsgBody -> AE ConnId
sendServiceReplyAsync ::
  AgentClient -> ACorrId -> UserId -> InvitationId -> ServiceReplyEnd -> NonEmpty MsgBody -> AE ConnId

-- the service: each later reply, on the reply connection; it stores the blobs and enqueues a command
sendServiceReplyNext :: AgentClient -> ConnId -> ServiceReplyEnd -> NonEmpty MsgBody -> AE ()
```

Errors:

- a blob over its limit: `CMD LARGE`, and nothing is stored;
- `sendServiceReplyNext` on a connection without the service's deadline, as any other connection
  or a reply connection after its final reply: `CMD PROHIBITED`;
- `sendServiceReplyNext` after the deadline: `AGENT (A_SERVICE ASETimeout)`, and the connection is deleted;
- `sendServiceReplyNext` on a deleted connection, as after `AUTH` or the cleanup: `CONN NOT_FOUND`;
- `cancelServiceRequest` on a connection other than a request's reply queue: `CMD PROHIBITED`.

Events: `SSENT` is notified after the delivery of the final blob, so it keeps its meaning,
the delivery of the reply.

## 5. Database

No migration. The new message types and `ICReply` are stored in the existing columns.

`connections.service_request_expires_at` is set on the service's reply connection too, while its exchange is open:
the request's time plus `serviceResponseTimeout`, unset by the final reply.
The cleanup of expired requests then deletes a reply connection left open
([Agent.hs:3576-3582][a3576], [AgentStore.hs:2814-2816][as2814]).
Its reading at confirmations is unchanged, because a send connection receives none.

## 6. Changes by module

Agent/Protocol.hs:

- `ServiceReplyEnd`, `ServiceBlob` and their encodings; `firstReplyBlobLength` and `nextReplyBlobLength`, exported.
- `AgentServiceResponse ServiceBlob`: tag `P` for `SRFinal`, `Q` for `SRMore` ([Protocol.hs:958-969][p958]).
- `A_SRV_REPLY` and `A_SRV_REPLY_`; `AM_SRV_RESP_MORE` and `AM_SRV_REPLY_`;
  `agentMessageType` and `aMessageType` ([Protocol.hs:1043-1051][p1043], [Protocol.hs:1134-1149][p1134]).
- `ASEBadReply`.

Agent/Store.hs:

- `ICReply`, encoded `REPLY` beside `REPLY_DEL` ([Store.hs:546-628][s546]).

Agent/Client.hs:

- `PendingServiceRequest` and `serviceRequests` ([Client.hs:397][c397]).
- `closeAgentClient` ([Client.hs:1011-1024][c1011]), after it closes the protocol clients, ends each exchange
  after its first blob under its connection lock: `laterBlob (Left INACTIVE)`, the entry removed.
  It is called by `disconnectAgentClient`, with which chat stops,
  and by `disposeAgentClient` in the tests ([Agent.hs:349-362][a349]).
  A request waiting for its first blob ends at its timeout, as today.

Agent.hs, the service:

- `replyRequest_` ([Agent.hs:1798-1804][a1798]) checks the length of each blob before anything is stored,
  and passes the blobs and the mark to `prepareReply` and to the send.
- `prepareReply` ([Agent.hs:1814-1828][a1814]):
  - creates the reply connection with `serviceRequestExpiresAt`: the request's time plus `serviceResponseTimeout`
    for a reply that more follow, unset for a final one; `newConnToAcceptDR` takes it ([Agent.hs:1523-1528][a1523]);
  - stores the first blob with `storeConfirmation`, as today, and each other blob with `storeSentMsg`,
    as `enqueueMessageB` stores messages ([Agent.hs:2514-2580][a2514]), without `submitSentMsg`.
- `sendReplySync` ([Agent.hs:1806-1812][a1806]) secures the queue and submits the pending blobs;
  it deletes the connection with wait for delivery after a final reply, and after a failure with either mark.
- `sendReplyAsync` enqueues `ICReplyDel` for a final reply and `ICReply` for a reply that more follow;
  each command calls `sendReplySync` with the mark of its reply ([Agent.hs:2352-2355][a2352]).
- `sendServiceReplyNext`, under the connection lock:
  - gets the connection, a `SndConnection` with `serviceRequestExpiresAt`, and checks the deadline;
  - checks the length of each blob;
  - in one transaction, stores the blobs with `storeSentMsg`, and unsets `serviceRequestExpiresAt` for a final reply;
  - enqueues `ICReply`, or `ICReplyDel` for a final reply.
- The delivery worker ([Agent.hs:2627-2800][a2627]):
  - sends `AM_SRV_RESP_MORE` with `sendConfirmation`, as `AM_SRV_RESP`; `AM_SRV_REPLY_` with `sendAgentMessage`;
  - notifies `SSENT` after `AM_SRV_RESP`, and after `AM_SRV_REPLY_` whose blob is final;
  - on `AUTH` for either: `ERR` as for `AM_SRV_RESP`; the reply connection deleted with its pending blobs;
  - expires either `serviceResponseTimeout` after it was stored, on `QUOTA` too, with `notifyDelMsgs`.

Agent.hs, the requester:

- `serviceRequest_` ([Agent.hs:1855-1871][a1855]):
  - registers `PendingServiceRequest` with the handler;
  - sets the deadline to the request's time plus `max timeout serviceResponseTimeout`;
  - returns the reply connection's ID with the first blob;
  - removes the entry and deletes the connection after an error or a final blob, as today;
  - after a blob that more follow, keeps both and starts a thread that ends the exchange at the deadline,
    under the connection lock, unless the entry is removed before it.
- The `JOIN` worker puts its error into `firstBlob` ([Agent.hs:2295-2307][a2295]).
- `processConnInfo` ([Agent.hs:3983-4001][a3983]): for `AgentServiceResponse` with `SRMore`,
  stores the ratchet, the queue's DH secret and the message hash, as `processConf` and `AgentConnInfo` do
  ([Agent.hs:4011-4018][a4011], [Agent.hs:4031-4033][a4031]); then fills `firstBlob`.
- `processSMP` ([Agent.hs:3691-3880][a3691]), on a connection with an entry in `serviceRequests`:
  - `A_SRV_REPLY` calls `laterBlob`, or ends the exchange with `ASEBadReply` when the integrity is not `MsgOk`,
    then `ackDel`, as for `HELLO`; after a final blob, the entry is removed and the connection deleted;
  - any other message is prohibited and acknowledged;
  - any error, a decryption error included, ends the exchange: `laterBlob` with the error,
    the entry removed, the connection deleted.
  `A_SRV_REPLY` on any other connection is prohibited.
  After a restart, a blob on a reply queue without an entry is `ERR ASENoPendingRequest`;
  the connection is deleted.
- `cancelServiceRequest`: removes the entry and deletes the connection, under the connection lock.

Docs:

- [RFC][rfc], "Replies": the encoding as built; a call for each reply, one blob in each message.
- [plans/2026-07-11-service-rpc-implementation.md][impl]: its scope and API sections point to this plan;
  its record of `service_request_expires_at` and of the cleanup includes the service's open reply connection.

## 7. Tests

In tests/AgentTests/FunctionalAPITests.hs, beside the tests of today ([FunctionalAPITests.hs:423-434][t423]):

| Rule | Test |
|---|---|
| R1, R3 | a reply of 2 blobs with more and then a final one of 1 blob: blob 1 returned; blobs 2 and 3 to the handler |
| R1 | one final reply of one blob, sync and async: as today, with the new API |
| R1 | an async first reply with more, and a later reply made before its command has run: all blobs delivered in order |
| R1 | a later reply after the final one: `CMD PROHIBITED` |
| R4 | blobs of the two exported lengths are delivered; a byte more is `CMD LARGE`, and nothing is stored |
| R4 | the async first reply of three blobs with the router down: all blobs delivered in order after it is up |
| R5 | the second blob deleted from the service's pending messages in the test: the handler gets `ASEBadReply` |
| R5 | a blob that fails to decrypt: the handler gets an error, and the reply queue is deleted |
| R7 | cancel after the first blob: the next delivery gets `AUTH`; the service's reply connection is deleted |
| R7 | a later reply after that `AUTH`: `CONN NOT_FOUND` |
| R8 | the reply router down after the first blob, with short timeouts: the handler gets `ASETimeout` |
| R8 | a later reply after the service's deadline: `ASETimeout`, and the connection is deleted |
| R8 | a reply connection without a final reply is deleted by the cleanup after the deadline |
| R8 | a blob not delivered within the timeout: `MERR` and `MERRS`; the service's pending blobs are deleted |
| R9 | an agent of today receiving `P`: one reply, as today |
| R10 | rejection before the first reply: the call fails with `ASERejected`, as today |
| R11 | the requester's agent closed after the first blob, by `disposeAgentClient`: the handler gets `INACTIVE` |
| R11 | a blob received after the requester's restart: `ERR ASENoPendingRequest`, and the connection is deleted |
| R5 | a message other than `A_SRV_REPLY` on a reply queue is prohibited and not passed to the handler |
| — | `SSENT` after the final blob only |

In tests/AgentTests/ConnectionRequestTests.hs, encoding round trips:

- `AgentServiceResponse` with each end, and `P` from today parsed as `SRFinal`;
- `A_SRV_REPLY` with each end.

## 8. Order of work

One pull request in simplexmq, from branch `ep/rpc-continuation`:

1. Types and encodings with their round-trip tests.
2. The service's side:
   - the first reply with its blobs and mark, and `ICReply`;
   - `sendServiceReplyNext` and the deadline of the reply connection;
   - the delivery worker: the new types, `SSENT`, `AUTH` and the expiry.
3. The requester's side:
   - the handler and the confirmation that more follow;
   - later blobs and errors;
   - cancel, the timer and the stop of the agent.
4. The functional tests of section 7, then the RFC and the implementation plan.

simplex-chat calls `sendServiceReplyAsync` once ([Commands.hs:1580][cm1580]);
when it updates simplexmq, that call passes `SRFinal` and one blob.

[rfc]: ../../rfcs/2026-07-11-service-rpc.md
[impl]: ../2026-07-11-service-rpc-implementation.md
[cm1580]: https://github.com/simplex-chat/simplex-chat/blob/f596a3cac/src/Simplex/Chat/Library/Commands.hs#L1580
[p958]: ../../src/Simplex/Messaging/Agent/Protocol.hs#L958-L969
[p1043]: ../../src/Simplex/Messaging/Agent/Protocol.hs#L1043-L1051
[p1134]: ../../src/Simplex/Messaging/Agent/Protocol.hs#L1134-L1149
[s546]: ../../src/Simplex/Messaging/Agent/Store.hs#L546-L628
[as1717]: ../../src/Simplex/Messaging/Agent/Store/AgentStore.hs#L1717-L1742
[as2814]: ../../src/Simplex/Messaging/Agent/Store/AgentStore.hs#L2814-L2816
[c397]: ../../src/Simplex/Messaging/Agent/Client.hs#L397
[c1011]: ../../src/Simplex/Messaging/Agent/Client.hs#L1011-L1024
[a349]: ../../src/Simplex/Messaging/Agent.hs#L349-L362
[a1523]: ../../src/Simplex/Messaging/Agent.hs#L1523-L1528
[a1798]: ../../src/Simplex/Messaging/Agent.hs#L1798-L1804
[a1806]: ../../src/Simplex/Messaging/Agent.hs#L1806-L1812
[a1814]: ../../src/Simplex/Messaging/Agent.hs#L1814-L1828
[a1855]: ../../src/Simplex/Messaging/Agent.hs#L1855-L1871
[a2072]: ../../src/Simplex/Messaging/Agent.hs#L2072-L2075
[a2295]: ../../src/Simplex/Messaging/Agent.hs#L2295-L2307
[a2352]: ../../src/Simplex/Messaging/Agent.hs#L2352-L2355
[a2475]: ../../src/Simplex/Messaging/Agent.hs#L2475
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
[a4445]: ../../src/Simplex/Messaging/Agent.hs#L4445-L4456
[t423]: ../../tests/AgentTests/FunctionalAPITests.hs#L423-L434
