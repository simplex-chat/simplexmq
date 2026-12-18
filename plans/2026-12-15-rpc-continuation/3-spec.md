# Streamed replies to service requests: specification

Part 3 of the plan. Rules and reasons: [1-people.md](1-people.md). Decisions: [2-decisions.md](2-decisions.md).
Line numbers are of simplexmq master at b1b0efd7.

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

data AEvent (e :: AEntity) where
  ...
  SREPLY :: ServiceBlob -> AEvent AEConn -- a later blob, at the requester

data AEventTag (e :: AEntity) where
  ...
  SREPLY_ :: AEventTag AEConn

-- Agent/Store.hs

data InternalCommand
  = ...
  | ICReplyDel -- as ICReply, then delete the connection with wait for delivery
  | ICReply -- secure the reply queue when new; submit the pending blobs

-- Agent/Client.hs

-- the wait for the first blob, in place of TMap ConnId (TMVar (Either AgentErrorType MsgBody))
serviceRequests :: TMap ConnId (TMVar (Either AgentErrorType ServiceBlob))
```

The blob lengths:

| Message | Padded length | Padding | Header | Tag and end | Blob |
|---|---|---|---|---|---|
| Confirmation | 11,106 | 2 | none | 1: `P` or `Q` | 11,103 |
| Agent message | 13,618 | 2 | 42: `M`; the message ID; the previous hash | 2: `R` and the end | 13,572 |

The mark of each blob: `SRFinal` on the last blob of the final reply, `SRMore` on every other blob.

## 2. State machines

The requester's agent, for one request (`serviceRequests` and the reply connection):

| State | Entry in `serviceRequests` | Reply connection | `service_request_expires_at` | Next |
|---|---|---|---|---|
| Waiting | the call's `TMVar` | reply queue | request time + the call's timeout | Done · Receiving · Failed |
| Receiving | removed | queue confirmed, ratchet stored | last blob + 2 days | Receiving · Done · Failed |
| Done | removed | deleted | — | — |
| Failed | removed | deleted | — | — |

```text
Waiting   + confirmation P (final)          -> Done:      the call returns (blob, Nothing); delete
Waiting   + confirmation Q (more)           -> Receiving: store the ratchet, the queue's DH secret, the message hash,
                                                          the cleanup time; the call returns (blob, Just connId)
Waiting   + confirmation J (rejection)      -> Failed:    the call fails with ASERejected
Waiting   + the call's timeout              -> Failed:    the call fails with ASETimeout; delete
Waiting   + a confirmation without an entry -> Failed:    ERR ASENoPendingRequest; delete, as today
Receiving + A_SRV_REPLY more, integrity OK  -> Receiving: SREPLY; the cleanup time moved; ackDel
Receiving + A_SRV_REPLY final, integrity OK -> Done:      SREPLY; ackDel; delete
Receiving + A_SRV_REPLY, integrity error    -> Failed:    ERR (A_SERVICE ASEBadReply); ackDel; delete
Receiving + any other error on the queue    -> Failed:    ERR; delete
Receiving + cancelServiceRequest            -> Failed:    delete
Receiving + the cleanup time passed         -> Failed:    the cleanup deletes the connection
any       + a message other than A_SRV_REPLY -> unchanged: prohibited; ack
```

Only Waiting is held in memory, by the call. A Receiving reply connection is identified in the database:
a receiving connection with `service_request_expires_at` and its confirmation processed.
Its queue is subscribed at start as any other,
so its blobs arrive as events after a restart and after a stop of the agent too.
Receiving has no time limit: the app ends the wait with `cancelServiceRequest`. The cleanup time of an abandoned
reply connection is its last blob plus `messageTimeout`, 2 days: by then the service's reply connection is deleted,
2 days after its last reply, which precedes the requester's last blob.

`SREPLY` and `ERR` of a reply connection are notified by the subscriber's thread inside `processSMP`,
under the connection lock ([Agent.hs:3699][a3698]), in the order of the blobs, as `MSG` events are.
The final `SREPLY` or an `ERR` is the last event of an exchange; the connection is deleted with it.
An `SREPLY` can be read by the app before the call that returned the first blob has returned,
so the app matches events by the connection's ID. Events read after `cancelServiceRequest`
were notified before it.

The service's agent, for one request:

| State | Invitation | Reply connection | `service_request_expires_at` | Next |
|---|---|---|---|---|
| Received | stored | none | — | Sending · Closing · Ended |
| Sending | deleted | blobs stored; secured by the first reply | last reply + 2 days | Sending · Closing · Ended |
| Closing | deleted | deleted with wait for delivery | unset | Ended |
| Ended | deleted | deleted | — | — |

```text
any      + a reply with a blob over its limit -> unchanged: CMD LARGE; nothing stored
Received + sendServiceReply(Async), more  -> Sending: blobs stored; secure; submit (ICReply)
Received + sendServiceReply(Async), final -> Closing: blobs stored, closed; secure; submit (ICReplyDel)
Received + reject, or 180 s passed        -> Ended
Sending  + sendServiceReplyNext, more     -> Sending: blobs stored, the cleanup time moved; ICReply enqueued
Sending  + sendServiceReplyNext, final    -> Closing: blobs stored, closed; ICReplyDel enqueued
Sending  + the cleanup time passed        -> Ended:   the connection deleted with its pending blobs
Sending, Closing + AUTH on a delivery     -> Ended:   ERR; the connection deleted with its pending blobs
Sending, Closing + a blob expired         -> unchanged: MERR for it; MERRS for the other expired blobs
Closing  + the final blob delivered       -> Ended:   SSENT; the connection deleted, as today
any      + a restart of the service       -> unchanged: the stored blobs and commands resumed
```

A reply stores its blobs in one transaction: the blobs are stored with `storeSentMsg`, as `enqueueMessageB` stores
a batch ([Agent.hs:2515-2521][a2514]), and an error of any blob rolls the transaction back, so none is stored.
In the same transaction:

- the first reply stores its first blob, as `storeConfirmation` stores it ([Agent.hs:4471-4486][a4470]);
- a later reply moves the cleanup time, and stores its command, as `enqueueCommand` does ([Agent.hs:2221-2224][a2220]);
- a final reply closes the connection: it unsets the cleanup time, and marks the connection deleted
  with wait for delivery ([AgentStore.hs:2789-2795][as2787]).

The reply connection is created with its cleanup time, its creation plus `messageTimeout`, 2 days
([Env/SQLite.hs:237][e237]), the time the agent tries to deliver a message; each later reply moves it
to its own time plus `messageTimeout`. An unfinished connection is an error of the service,
which finalizes each exchange; the cleanup deletes it at its cleanup time.
A closed connection is deleted once nothing is left to deliver, or after `connDeleteDeliveryTimeout`,
as today ([AgentStore.hs:616-635][as614]).

A blob expires as messages do today ([Agent.hs:2663-2674][a2662], [Agent.hs:2703-2710][a2702]):
on temporary errors, the first blob after `serviceResponseTimeout`, as `AM_SRV_RESP`,
and a later blob after `messageTimeout`, as any agent message; on `QUOTA`, either after `quotaExceededTimeout`.
The cleanup time of the reply connection bounds both.

At a restart of the service, the deliveries and the commands are resumed from the database
([Agent.hs:2014-2015][a2013]), and a later reply reads the reply connection from the database.
So an exchange continues after a restart with nothing held in memory.
The service has the reply connection's ID from its first call; in chat, from `CRServiceReplyAccepted`
([Commands.hs:1578-1581][cm1578]).

In the synchronous first call, the queue is secured and the blobs are submitted in the call, as today;
in the asynchronous one, by `ICReply` or `ICReplyDel`.
The commands of one connection are processed in the order they were enqueued, under the connection lock
([AgentStore.hs:1719-1744][as1717], [Agent.hs:2476][a2475]), so the blobs of a later reply are submitted
after the first reply's command has secured the queue. A command finds the queue secured
and only submits ([Agent.hs:4446-4457][a4445]).

The events are those of the one-message reply of today: `ERR` on `AUTH` ([Agent.hs:2698][a2697]),
and `MERR` with `MERRS` from `notifyDelMsgs` on expiry ([Agent.hs:2808-2817][a2807]).

At a restart, the delivery of a reply queue that is not yet secured is not resumed:
`resumeMsgDelivery` skips a new queue that its sender secures, as it skips a replacement queue
([Agent.hs:2073-2076][a2072], [Agent.hs:2608-2613][a2607]). The queue's command, resumed with the others,
secures it and submits its blobs. The other flows secure such a queue before they store a message for it:
[Agent.hs:4411-4412][a4410]; [Agent.hs:4420-4423][a4419]; [Agent.hs:4428-4432][a4427].
So the change applies to replies only.
A synchronous first call that a restart interrupts fails as a call: the service repeats it
by the invitation's ID within the 180 s, and the cleanup deletes the connection of the interrupted call.

## 3. Flows

```mermaid
sequenceDiagram
  participant A as Requester's app
  participant RG as Requester's agent
  participant SG as Service's agent
  participant S as Service
  A->>RG: sendServiceRequestAsync
  RG->>SG: AgentContactRequest with AgentServiceRequest
  SG->>S: SREQ invId
  S->>SG: sendServiceReplyAsync invId more [blob 1, blob 2]
  SG->>S: replyConnId
  Note over SG: blobs 1 and 2 stored, then ICReply secures the queue and submits them
  SG->>RG: AgentConfirmation with AgentServiceResponse Q blob 1
  RG->>A: (blob 1, Just replyConnId)
  SG->>RG: AgentMsgEnvelope with A_SRV_REPLY F blob 2
  RG->>A: replyConnId SREPLY (more, blob 2)
  S->>SG: sendServiceReplyNext replyConnId final [blob 3]
  Note over SG: blob 3 stored, then ICReplyDel submits it
  SG->>RG: AgentMsgEnvelope with A_SRV_REPLY T blob 3
  RG->>A: replyConnId SREPLY (final, blob 3)
  Note over RG: the reply queue is deleted
  Note over SG: SSENT, then the reply connection is deleted
```

## 4. Protocol and API

Encodings, in the ABNF of the [RFC of this change][rfc2]:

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
-- the requester: the first blob, and the reply connection's ID when more follow
sendServiceRequest ::
  AgentClient -> NetworkRequestMode -> UserId -> ConnectionRequestUri 'CMContact -> Maybe NominalDiffTime ->
  Maybe C.PrivateKeyEd25519 -> MsgBody -> AE (MsgBody, Maybe ConnId)
sendServiceRequestAsync ::
  AgentClient -> UserId -> ConnectionRequestUri 'CMContact -> Maybe NominalDiffTime ->
  Maybe C.PrivateKeyEd25519 -> MsgBody -> AE (MsgBody, Maybe ConnId)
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
- `sendServiceReplyNext` on a connection without a cleanup time, as any other connection
  or a reply connection after its final reply: `CMD PROHIBITED`;
- `sendServiceReplyNext` on a deleted connection, as after `AUTH` or the cleanup: `CONN NOT_FOUND`;
- `cancelServiceRequest` on a connection other than a request's reply queue: `CMD PROHIBITED`.

Events:

- `SREPLY` at the requester, for each later blob, with the reply connection's ID as the entity;
- `SSENT` at the service, after the delivery of the final blob: it keeps its meaning, the delivery of the reply.

## 5. Database

No migration. The new message types and `ICReply` are stored in the existing columns.

`connections.service_request_expires_at` is the cleanup time of the service's reply connection too:
its last reply plus `messageTimeout`, unset by the final reply.
The cleanup of expired requests then deletes a reply connection left unfinished
([Agent.hs:3577-3583][a3576], [AgentStore.hs:2816-2818][as2814]).
Its reading at confirmations is unchanged, because a send connection receives none.
At the requester, it is set as today while the call waits, and after the first blob it is the cleanup time:
the last blob plus `messageTimeout`.

## 6. Changes by module

Agent/Protocol.hs:

- `ServiceReplyEnd`, `ServiceBlob` and their encodings; `firstReplyBlobLength` and `nextReplyBlobLength`, exported.
- `AgentServiceResponse ServiceBlob`: tag `P` for `SRFinal`, `Q` for `SRMore` ([Protocol.hs:960-971][p958]).
- `A_SRV_REPLY` and `A_SRV_REPLY_`; `AM_SRV_RESP_MORE` and `AM_SRV_REPLY_`;
  `agentMessageType` and `aMessageType` ([Protocol.hs:1045-1053][p1043], [Protocol.hs:1136-1151][p1134]).
- `SREPLY` and `SREPLY_`, beside `SREQ` and `SSENT` ([Protocol.hs:419-420][p417], [Protocol.hs:504-505][p502]).
- `ASEBadReply`.

Agent/Store.hs:

- `ICReply`, encoded `REPLY` beside `REPLY_DEL` ([Store.hs:546-628][s546]).

Agent/Client.hs:

- `serviceRequests` holds the first blob with its mark ([Client.hs:401][c397]).

Agent.hs, the service:

- `replyRequest_` ([Agent.hs:1799-1805][a1798]) checks the length of each blob before anything is stored,
  and passes the blobs and the mark to `prepareReply` and to the send.
- `prepareReply` ([Agent.hs:1815-1829][a1814]):
  - creates the reply connection with `serviceRequestExpiresAt`, its creation plus `messageTimeout`;
    `newConnToAcceptDR` takes it ([Agent.hs:1524-1529][a1523]);
  - in one transaction, stores the first blob as `storeConfirmation` does ([Agent.hs:4471-4486][a4470]),
    and each other blob with `storeSentMsg`, as `enqueueMessageB` stores a batch ([Agent.hs:2515-2521][a2514]),
    without `submitSentMsg`; for a final reply, closes the connection in it.
- `sendReplySync` ([Agent.hs:1807-1813][a1806]) secures the queue and submits the pending blobs;
  it deletes the connection with wait for delivery after a final reply, and after a failure with either mark.
  The rejection passes the final mark ([Agent.hs:1779-1783][a1778]).
- `sendReplyAsync` enqueues `ICReplyDel` for a final reply and `ICReply` for a reply that more follow;
  each command calls `sendReplySync` with the mark of its reply ([Agent.hs:2353-2356][a2352]).
- `sendServiceReplyNext`, under the connection lock:
  - gets the connection, a `SndConnection` with `serviceRequestExpiresAt`;
  - checks the length of each blob;
  - in one transaction, stores the blobs with `storeSentMsg` and the command: `ICReply`,
    or `ICReplyDel` for a final reply; it moves the cleanup time, or for a final reply closes the connection;
  - starts the connection's command worker.
- `resumeMsgDelivery` ([Agent.hs:2608-2613][a2607]) also skips a queue with status `New` that its sender secures.
- The delivery worker ([Agent.hs:2628-2801][a2627]):
  - sends `AM_SRV_RESP_MORE` with `sendConfirmation`, as `AM_SRV_RESP`; `AM_SRV_REPLY_` with `sendAgentMessage`;
  - notifies `SSENT` after `AM_SRV_RESP`, and after `AM_SRV_REPLY_` whose blob is final;
  - on `AUTH` for either: `ERR` as for `AM_SRV_RESP`; the reply connection deleted with its pending blobs;
  - expires `AM_SRV_RESP_MORE` as `AM_SRV_RESP`, and `AM_SRV_REPLY_` as any agent message.

Agent.hs, the requester:

- `serviceRequest_` ([Agent.hs:1856-1872][a1855]):
  - registers the call's `TMVar`, as today, and removes it when the call returns;
  - returns the first blob's body, and `Just` the reply connection's ID when more follow;
  - deletes the connection after an error, the timeout or a final first blob, as today;
  - keeps the connection after a first blob that more follow.
- The `JOIN` worker puts its error into the call's `TMVar` ([Agent.hs:2296-2308][a2295]).
- `processConnInfo` ([Agent.hs:3984-4002][a3983]): for `AgentServiceResponse` with `SRMore`,
  stores the ratchet, the queue's DH secret and the message hash, as `processConf` and `AgentConnInfo` do
  ([Agent.hs:4012-4019][a4011], [Agent.hs:4032-4034][a4031]), and the cleanup time; then fills the `TMVar`.
  A confirmation without an entry is `ERR ASENoPendingRequest`, and the connection is deleted, as today.
- `processSMP` ([Agent.hs:3692-3881][a3691]), on a receiving connection with `serviceRequestExpiresAt`:
  - `A_SRV_REPLY` with integrity `MsgOk` is notified as `SREPLY`, and the cleanup time is moved;
    after a final blob, the connection is deleted;
  - `A_SRV_REPLY` with another integrity is `ERR` with `ASEBadReply`, and the connection is deleted;
  - each `A_SRV_REPLY` is acknowledged with `ackDel`, as `HELLO` is;
  - any other message is prohibited and acknowledged;
  - any error, also of decryption, is notified as `ERR` and the connection is deleted.
  `A_SRV_REPLY` on any other connection is prohibited.
- `cancelServiceRequest`: deletes such a connection, under the connection lock.

Docs:

- [rfcs/2026-12-18-service-rpc-streamed-replies.md][rfc2], in this pull request: the change to the section "Replies"
  of the [service RPC RFC][rfc], which stays the record of its own change, as [rfcs/README.md][rfcs] keeps RFCs.
  The code pull request updates the new RFC to the code as built.
- [plans/2026-07-11-service-rpc-implementation.md][impl]: its scope and API sections point to this plan;
  its record of `service_request_expires_at` and of the cleanup includes the service's unfinished reply connection.

## 7. Tests

In tests/AgentTests/FunctionalAPITests.hs, beside the tests of today ([FunctionalAPITests.hs:425-436][t423]):

| Rule | Test |
|---|---|
| R1, R3 | a reply of 2 blobs, then a final reply of 1: the call returns blob 1 and the ID; `SREPLY` for blobs 2 and 3 |
| R1 | one final reply of one blob, sync and async: the call returns the blob and `Nothing`, as today |
| R1 | an async first reply with more, and a later reply made before its command has run: all blobs delivered in order |
| R1 | a later reply after the final one: `CMD PROHIBITED` |
| R1 | the store of a reply whose third blob fails to pad, called below the API's length check: none is stored |
| R4 | blobs of the two exported lengths are delivered; a byte more is `CMD LARGE`, and nothing is stored |
| R4 | the async first reply of three blobs with the router down: all blobs delivered in order after it is up |
| R5 | the second blob deleted from the service's pending messages in the test: `ERR` with `ASEBadReply` |
| R5 | a blob that fails to decrypt: `ERR`, and the reply connection is deleted |
| R7 | cancel after the first blob: the next delivery gets `AUTH`; the service's reply connection is deleted |
| R7 | a later reply after that `AUTH`: `CONN NOT_FOUND` |
| R8 | with `serviceResponseTimeout` of 1 s, a later reply 3 s after the first blob is delivered |
| R8 | the service's reply connection without a final reply is deleted by the cleanup at its cleanup time |
| R8 | the requester's reply connection without a final blob is deleted by the cleanup at its cleanup time |
| R8 | a later blob not delivered within `messageTimeout`, short in the test: `MERR` |
| R9 | an agent of today receiving `P`: one reply, as today |
| R10 | rejection before the first reply: the call fails with `ASERejected`, as today |
| R11 | the requester's agent restarted after the first blob: a later blob is `SREPLY` after the restart |
| R11 | the requester's agent restarted before the first blob: `ERR ASENoPendingRequest`; the connection deleted |
| R13 | the service's agent restarted after an async first reply of 2 blobs: both are delivered after the restart |
| R13 | the service's agent restarted between two replies: a later reply by the reply connection's ID is delivered |
| R5 | a message other than `A_SRV_REPLY` on a reply connection is prohibited, and no `SREPLY` is notified |
| — | `SSENT` after the final blob only |

In tests/AgentTests/ConnectionRequestTests.hs, encoding round trips:

- `AgentServiceResponse` with each end, and `P` from today parsed as `SRFinal`;
- `A_SRV_REPLY` with each end.

## 8. Order of work

One pull request in simplexmq, from branch `ep/rpc-continuation`:

1. Types and encodings with their round-trip tests.
2. The service's side:
   - the first reply with its blobs and mark, stored in one transaction, and `ICReply`;
   - `sendServiceReplyNext` and the cleanup time of the reply connection;
   - the delivery worker: the new types, `SSENT`, `AUTH` and the expiry; the resumption at a restart.
3. The requester's side:
   - the call's result and the confirmation that more follow;
   - later blobs as events, and errors;
   - cancel, and the cleanup time of the reply connection.
4. The functional tests of section 7, then the RFC and the implementation plan.

simplex-chat calls `sendServiceReplyAsync` once ([Commands.hs:1580][cm1580])
and `sendServiceRequestAsync` once ([Commands.hs:6573][cm6573]). When it updates simplexmq,
the first call passes `SRFinal` and one blob, and the second takes the first blob from its result.

[rfc]: ../../rfcs/done/2026-07-11-service-rpc.md
[rfc2]: ../../rfcs/2026-12-18-service-rpc-streamed-replies.md
[rfcs]: ../../rfcs/README.md
[impl]: ../2026-07-11-service-rpc-implementation.md
[cm1578]: https://github.com/simplex-chat/simplex-chat/blob/f596a3cac/src/Simplex/Chat/Library/Commands.hs#L1578-L1581
[cm1580]: https://github.com/simplex-chat/simplex-chat/blob/f596a3cac/src/Simplex/Chat/Library/Commands.hs#L1580
[cm6573]: https://github.com/simplex-chat/simplex-chat/blob/f596a3cac/src/Simplex/Chat/Library/Commands.hs#L6573
[p417]: ../../src/Simplex/Messaging/Agent/Protocol.hs#L419-L420
[p502]: ../../src/Simplex/Messaging/Agent/Protocol.hs#L504-L505
[p958]: ../../src/Simplex/Messaging/Agent/Protocol.hs#L960-L971
[p1043]: ../../src/Simplex/Messaging/Agent/Protocol.hs#L1045-L1053
[p1134]: ../../src/Simplex/Messaging/Agent/Protocol.hs#L1136-L1151
[s546]: ../../src/Simplex/Messaging/Agent/Store.hs#L546-L628
[as614]: ../../src/Simplex/Messaging/Agent/Store/AgentStore.hs#L616-L635
[as1717]: ../../src/Simplex/Messaging/Agent/Store/AgentStore.hs#L1719-L1744
[as2787]: ../../src/Simplex/Messaging/Agent/Store/AgentStore.hs#L2789-L2795
[as2814]: ../../src/Simplex/Messaging/Agent/Store/AgentStore.hs#L2816-L2818
[e237]: ../../src/Simplex/Messaging/Agent/Env/SQLite.hs#L237
[c397]: ../../src/Simplex/Messaging/Agent/Client.hs#L401
[a1523]: ../../src/Simplex/Messaging/Agent.hs#L1524-L1529
[a1778]: ../../src/Simplex/Messaging/Agent.hs#L1779-L1783
[a1798]: ../../src/Simplex/Messaging/Agent.hs#L1799-L1805
[a1806]: ../../src/Simplex/Messaging/Agent.hs#L1807-L1813
[a1814]: ../../src/Simplex/Messaging/Agent.hs#L1815-L1829
[a1855]: ../../src/Simplex/Messaging/Agent.hs#L1856-L1872
[a2013]: ../../src/Simplex/Messaging/Agent.hs#L2014-L2015
[a2072]: ../../src/Simplex/Messaging/Agent.hs#L2073-L2076
[a2220]: ../../src/Simplex/Messaging/Agent.hs#L2221-L2224
[a2295]: ../../src/Simplex/Messaging/Agent.hs#L2296-L2308
[a2352]: ../../src/Simplex/Messaging/Agent.hs#L2353-L2356
[a2475]: ../../src/Simplex/Messaging/Agent.hs#L2476
[a2514]: ../../src/Simplex/Messaging/Agent.hs#L2515-L2521
[a2607]: ../../src/Simplex/Messaging/Agent.hs#L2608-L2613
[a2627]: ../../src/Simplex/Messaging/Agent.hs#L2628-L2801
[a2662]: ../../src/Simplex/Messaging/Agent.hs#L2663-L2674
[a2697]: ../../src/Simplex/Messaging/Agent.hs#L2698
[a2702]: ../../src/Simplex/Messaging/Agent.hs#L2703-L2710
[a2807]: ../../src/Simplex/Messaging/Agent.hs#L2808-L2817
[a3576]: ../../src/Simplex/Messaging/Agent.hs#L3577-L3583
[a3691]: ../../src/Simplex/Messaging/Agent.hs#L3692-L3881
[a3698]: ../../src/Simplex/Messaging/Agent.hs#L3699
[a3983]: ../../src/Simplex/Messaging/Agent.hs#L3984-L4002
[a4011]: ../../src/Simplex/Messaging/Agent.hs#L4012-L4019
[a4031]: ../../src/Simplex/Messaging/Agent.hs#L4032-L4034
[a4410]: ../../src/Simplex/Messaging/Agent.hs#L4411-L4412
[a4419]: ../../src/Simplex/Messaging/Agent.hs#L4420-L4423
[a4427]: ../../src/Simplex/Messaging/Agent.hs#L4428-L4432
[a4445]: ../../src/Simplex/Messaging/Agent.hs#L4446-L4457
[a4470]: ../../src/Simplex/Messaging/Agent.hs#L4471-L4486
[t423]: ../../tests/AgentTests/FunctionalAPITests.hs#L425-L436
