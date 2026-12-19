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
| Receiving | removed | queue confirmed, ratchet stored | last blob + 23 days | Receiving · Done · Failed |
| Done | removed | deleted | — | — |
| Failed | removed | deleted | — | — |

```text
Waiting   + confirmation P (final)          -> Done:      the call returns (blob, Nothing); delete
Waiting   + confirmation Q (more)           -> Receiving: store the ratchet, the queue's DH secret, the message hash,
                                                          the cleanup time; notifications on (Q11);
                                                          the call returns (blob, Just connId)
Waiting   + confirmation J (rejection)      -> Failed:    the call fails with ASERejected
Waiting   + the call's timeout              -> Failed:    the call fails with ASETimeout; delete
Waiting   + a confirmation without an entry -> Failed:    ERR ASENoPendingRequest, as today;
                                                          the cleanup deletes the connection at its cleanup time
Receiving + A_SRV_REPLY more, integrity OK  -> Receiving: SREPLY; the cleanup time moved; ackDel
Receiving + A_SRV_REPLY final, integrity OK -> Done:      SREPLY; ackDel; delete
Receiving + A_SRV_REPLY, integrity error    -> Failed:    ERR (A_SERVICE ASEBadReply); ackDel; delete
Receiving + any other error on the queue    -> Failed:    ERR; delete
Receiving + cancelServiceRequest            -> Failed:    delete
Receiving + the cleanup time passed         -> Failed:    the cleanup deletes the connection; DEL_CONNS
any       + a message other than A_SRV_REPLY -> unchanged: prohibited; ack
```

Only Waiting is held in memory, by the call. A Receiving reply connection is identified in the database:
a receiving connection with `service_request_expires_at` and its confirmation processed.
Its queue is subscribed at start as any other,
so its blobs arrive as events after a restart and after a stop of the agent too.

Receiving has no time limit for the exchange: the app ends the wait with `cancelServiceRequest`.
The agent deletes an abandoned reply connection only as a leak guard, 23 days after its last blob:
the 2 days of the service's cleanup of an unfinished reply connection, and the 21 days for which a router keeps
an undelivered message ([Server/Env/STM.hs:219][srv219]). The deletion is notified as `DEL_CONNS`, as the cleanup
notifies it ([Agent.hs:3051][a3050]).

`SREPLY` and `ERR` of a reply connection are notified by the subscriber's thread inside `processSMP`,
under the connection lock ([Agent.hs:3699][a3698]), in the order of the blobs, as `MSG` events are.
The final `SREPLY` or an `ERR` is the last event of an exchange; the connection is deleted with it.
An `SREPLY` can be read by the app before the call that returned the first blob has returned.
So the app keeps the events of an ID that it does not know until its pending request calls return;
an ID that none of them returns is a reply connection that the app does not know, and the app cancels it.
Events read after `cancelServiceRequest` were notified before it.

The service's agent, for one request:

| State | Invitation | Reply connection | `service_request_expires_at` | Next |
|---|---|---|---|---|
| Received | stored | none | — | Sending · Closing · Ended |
| Sending | deleted | blobs stored; secured by the first reply | last reply + 2 days | Sending · Closing · Ended |
| Closing | deleted | deleted with wait for delivery | unset | Ended |
| Ended | deleted | deleted | — | — |

The reply connection's ID is the request's invitation ID, which the service has from `SREQ`.

```text
any      + a reply with a blob over its limit -> unchanged: CMD LARGE; nothing stored
Received + sendServiceReply(Async), more  -> Sending: stored at once; secure; submit (ICReply)
Received + sendServiceReply(Async), final -> Closing: stored at once, closed; secure; submit (ICReplyDel)
Received + reject, or 180 s passed        -> Ended
Sending, Closing + sendServiceReply(Async) again -> unchanged: nothing stored; the synchronous call secures, submits
Sending  + sendServiceReplyNext, more     -> Sending: blobs stored, the cleanup time moved; ICReply enqueued
Sending  + sendServiceReplyNext, final    -> Closing: blobs stored, closed; ICReplyDel enqueued
Sending  + the cleanup time passed        -> Ended:   the connection deleted with its pending blobs
Sending, Closing + AUTH on a delivery     -> Ended:   ERR; the connection deleted with its pending blobs
Sending, Closing + a blob expired         -> Ended:   MERR; MERRS; the connection deleted with its pending blobs
Closing  + the final blob delivered       -> Ended:   SSENT; the connection deleted, as today
any      + a restart of the service       -> unchanged: the stored blobs and commands resumed
```

A reply stores its blobs in one transaction: each blob is stored with `storeSentMsg`, as `enqueueMessageB` stores
a batch ([Agent.hs:2515-2521][a2514]). `storeSentMsg` returns an error as a value after earlier writes
([Agent.hs:2562-2580][a2561]), and a transaction is committed unless an exception is thrown
([SQLite/Common.hs:105-109][sq105], [Postgres/Common.hs:101-104][pg101]). So inside the reply's transaction,
an error of any blob is thrown as a dedicated exception that holds it, which rolls the whole transaction back.
The exception is caught around `withTransaction`, before `handleDBErrors` turns any exception into `SEInternal`
([Client.hs:2504-2519][c2503]), and the error that it holds is returned.

The first reply stores in its transaction:

- the reply connection, with the invitation's ID as its ID ([AgentStore.hs:545-547][as543]), its ratchet
  and its send queue, as `newConnToAcceptDR` and `startJoinInvitationDR` store them
  ([Agent.hs:1524-1529][a1523], [Agent.hs:1582-1589][a1581]), and its cleanup time;
- its first blob, as `storeConfirmation` stores it ([Agent.hs:4471-4486][a4470]), and its other blobs;
- for an asynchronous call, its command, as `enqueueCommand` stores it ([Agent.hs:2221-2224][a2220]);
- for a final reply, the closing of the connection;
- the deletion of the invitation, which today follows the send ([Agent.hs:1799-1805][a1798]).

A repeated first reply is taken as the same reply: when the connection with the invitation's ID exists,
the call stores nothing, neither its blobs nor its mark, and returns without an error.
A crash between the first reply and its result therefore leaves nothing to repeat twice.
A synchronous repeat secures the queue and submits the blobs, which the interrupted call did not.
Of two first replies made at once, the second gets `SEConnDuplicate` from the insert of the connection
([AgentStore.hs:545-547][as543]), which rolls its transaction back; it is taken as a reply already made,
and the call returns as a repeat does.

A rejection keeps a random connection ID, as today ([Agent.hs:1779-1783][a1778]), so only a reply's connection
has the invitation's ID. A reply after a rejection finds neither that connection nor the invitation, which
the rejection deleted, and fails, as today.

A synchronous reply that fails to secure the queue or to submit its blobs deletes nothing:
the reply is stored, and its connection is left to its repeat or to the cleanup.
After a final reply, the connection is deleted with wait for delivery, as today.

A later reply stores in its transaction its blobs and its command,
with the moved cleanup time or the closing of the connection.

The closing of the connection unsets its cleanup time and marks it deleted with wait for delivery
([AgentStore.hs:2789-2795][as2787]).

The reply connection is created with its cleanup time, its creation plus `messageTimeout`, 2 days
([Env/SQLite.hs:237][e237]), the time the agent tries to deliver a message; each later reply moves it
to its own time plus `messageTimeout`. An unfinished connection is an error of the service,
which finalizes each exchange; the cleanup deletes it at its cleanup time.
A closed connection is deleted once nothing is left to deliver, or after `connDeleteDeliveryTimeout`,
as today ([AgentStore.hs:616-635][as614]).

The first expired blob ends the exchange, because a later blob would follow a gap in the message numbers:
the agent notifies `MERR` and `MERRS`, as for the reply of today, and deletes the connection with its pending blobs;
a later reply then fails with `CONN NOT_FOUND`.

A blob expires as messages do today ([Agent.hs:2663-2674][a2662], [Agent.hs:2703-2710][a2702]):
on temporary errors, the first blob after `serviceResponseTimeout`, as `AM_SRV_RESP`,
and a later blob after `messageTimeout`, as any agent message; on `QUOTA`, either after `quotaExceededTimeout`.
The cleanup time of the reply connection bounds both.

At a restart of the service, the deliveries and the commands are resumed from the database
([Agent.hs:2014-2015][a2013]), and a later reply reads the reply connection from the database.
So an exchange continues after a restart with nothing held in memory.
The service has the reply connection's ID before its first reply: the invitation's ID, in `SREQ`.

In the synchronous first call, the queue is secured and the blobs are submitted in the call, as today;
in the asynchronous one, by `ICReply` or `ICReplyDel`.
The commands of one connection are processed in the order they were enqueued, under the connection lock
([AgentStore.hs:1719-1744][as1717], [Agent.hs:2476][a2475]), by one worker for each connection and server
([Agent.hs:2240-2242][a2239]). A later reply's command is stored with the reply queue's server,
as the first reply's command is ([Agent.hs:1813][a1812]), so both are processed by one worker in order,
and the blobs of a later reply are submitted after the first reply's command has secured the queue.
A command finds the queue secured and only submits ([Agent.hs:4446-4457][a4445]).

The events are those of the one-message reply of today: `ERR` on `AUTH` ([Agent.hs:2698][a2697]),
and `MERR` with `MERRS` from `notifyDelMsgs` on expiry ([Agent.hs:2808-2817][a2807]).

At a restart, the delivery of a reply queue that is not yet secured is not resumed:
`resumeMsgDelivery` skips a new queue that its sender secures, as it skips a replacement queue
([Agent.hs:2073-2076][a2072], [Agent.hs:2608-2613][a2607]). The queue's command, resumed with the others,
secures it and submits its blobs. The other flows secure such a queue before they store a message for it:
[Agent.hs:4411-4412][a4410]; [Agent.hs:4420-4423][a4419]; [Agent.hs:4428-4432][a4427].
So the change applies to replies only.
A synchronous first call that a restart interrupts after its transaction is completed by its repeat.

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
  Note over SG: the connection invId and blobs 1 and 2 stored, then ICReply secures the queue and submits them
  SG->>RG: AgentConfirmation with AgentServiceResponse Q blob 1
  RG->>A: (blob 1, Just replyConnId)
  SG->>RG: AgentMsgEnvelope with A_SRV_REPLY F blob 2
  RG->>A: replyConnId SREPLY (more, blob 2)
  S->>SG: sendServiceReplyNext invId final [blob 3]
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

-- the service: the first reply, to the request's invitation, whose ID becomes the reply connection's ID
sendServiceReply ::
  AgentClient -> NetworkRequestMode -> UserId -> InvitationId -> ServiceReplyEnd -> NonEmpty MsgBody -> AE ()
sendServiceReplyAsync ::
  AgentClient -> ACorrId -> UserId -> InvitationId -> ServiceReplyEnd -> NonEmpty MsgBody -> AE ()

-- the service: each later reply, by the same ID; it stores the blobs and enqueues a command
sendServiceReplyNext :: AgentClient -> InvitationId -> ServiceReplyEnd -> NonEmpty MsgBody -> AE ()
```

Errors:

- a blob over its limit: `CMD LARGE`, and nothing is stored;
- `sendServiceReplyNext` on a connection without a cleanup time, as any other connection
  or a reply connection after its final reply: `CMD PROHIBITED`;
- `sendServiceReplyNext` on a deleted connection, as after `AUTH`, an expired blob or the cleanup: `CONN NOT_FOUND`;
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
the last blob plus 23 days.
A service's reply connection has the invitation's ID as its ID; the IDs of both are random bytes of one length.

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

- `replyRequest_` ([Agent.hs:1799-1805][a1798]):
  - checks the length of each blob before anything is stored;
  - returns at once when the reply connection with the invitation's ID exists, or when the insert of it
    gets `SEConnDuplicate`; a synchronous call then secures the queue and submits the blobs;
  - otherwise stores the first reply in one transaction, as section 2 lists, and then sends it.
- `prepareReply` ([Agent.hs:1815-1829][a1814]) and `newConnToAcceptDR` ([Agent.hs:1524-1529][a1523])
  take the connection's ID and its cleanup time; the stores of the connection, the ratchet, the send queue,
  the blobs, the command and the deletion of the invitation run in the transaction of the reply.
  A rejection passes no ID, so its connection gets a random one, as today ([Agent.hs:1779-1783][a1778]).
- In that transaction, each blob is stored with `storeSentMsg` without `submitSentMsg`,
  and an error of any blob is thrown as a dedicated exception, which is caught before `handleDBErrors`.
- A synchronous reply secures the queue and submits the pending blobs, as `sendReplySync` does
  ([Agent.hs:1807-1813][a1806]); it deletes the connection with wait for delivery after a final reply,
  and nothing after a failure. `sendReplySync` stays as today for rejections, which delete after a failure too.
- `sendReplyAsync` stores `ICReplyDel` for a final reply and `ICReply` for a reply that more follow,
  with the reply queue's server ([Agent.hs:2353-2356][a2352]). `ICReplyDel` runs `sendReplySync`, as today,
  for rejections and final replies; `ICReply` secures and submits, and deletes nothing.
- `sendServiceReplyNext`, under the connection lock:
  - gets the connection, a `SndConnection` with `serviceRequestExpiresAt`;
  - checks the length of each blob;
  - in one transaction, stores the blobs with `storeSentMsg` and the command, `ICReply`,
    or `ICReplyDel` for a final reply, with the reply queue's server; it moves the cleanup time,
    or for a final reply closes the connection; an error of any blob is thrown as the dedicated exception;
  - starts the command worker of the connection and that server.
- `resumeMsgDelivery` ([Agent.hs:2608-2613][a2607]) also skips a queue with status `New` that its sender secures.
- The delivery worker ([Agent.hs:2628-2801][a2627]):
  - sends `AM_SRV_RESP_MORE` with `sendConfirmation`, as `AM_SRV_RESP`; `AM_SRV_REPLY_` with `sendAgentMessage`;
  - notifies `SSENT` after `AM_SRV_RESP`, and after `AM_SRV_REPLY_` whose blob is final;
  - on `AUTH` for either: `ERR` as for `AM_SRV_RESP`; the reply connection deleted with its pending blobs;
  - expires `AM_SRV_RESP_MORE` as `AM_SRV_RESP`, and `AM_SRV_REPLY_` as any agent message;
    after the expiry of either, deletes the reply connection with its pending blobs.

Agent.hs, the requester:

- `serviceRequest_` ([Agent.hs:1856-1872][a1855]):
  - registers the call's `TMVar`, as today, and removes it when the call returns;
  - returns the first blob's body, and `Just` the reply connection's ID when more follow;
  - deletes the connection after an error, the timeout or a final first blob, as today;
  - keeps the connection after a first blob that more follow.
- The `JOIN` worker puts its error into the call's `TMVar` ([Agent.hs:2296-2308][a2295]).
- `processConnInfo` ([Agent.hs:3984-4002][a3983]): for `AgentServiceResponse` with `SRMore`,
  stores the ratchet, the queue's DH secret and the message hash, as `processConf` and `AgentConnInfo` do
  ([Agent.hs:4012-4019][a4011], [Agent.hs:4032-4034][a4031]), and the cleanup time; turns notifications on,
  as `toggleConnectionNtfs` does ([Agent.hs:3357-3373][a3356]), pending Q11; then fills the `TMVar`.
  A confirmation without an entry is `ERR ASENoPendingRequest`, as today ([Agent.hs:3998-4002][a3997]).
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
- [protocol/agent-protocol.md][proto], the consolidated specification, updated with the code,
  as rfcs/README.md requires on every code change that affects protocol behavior:
  - "Service requests", one request and one reply ([agent-protocol.md:210-235][pr210]);
  - the list of decrypted messages ([agent-protocol.md:302-306][pr302]);
  - the syntax of `agentServiceResponse`, and `aMessage` with `agentServiceReply`
    ([agent-protocol.md:345-351][pr345]);
  - "Send service request" ([agent-protocol.md:758-763][pr758]);
  - the events `SREQ`, `SSENT`, and the new `SREPLY` ([agent-protocol.md:819-820][pr819]).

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
| R8 | a later blob not delivered within `messageTimeout`, short in the test: `MERR`; the reply connection deleted |
| R1 | a repeated first reply, sync and async: nothing stored again, and the blobs are delivered once |
| R1 | two first replies made at once: one is stored; both calls succeed; the blobs are delivered once |
| R1 | a synchronous first reply with more, with the reply router down: it fails; its repeat delivers the blobs |
| R1 | a reply after a rejection fails, as today |
| R1 | a blob that fails to store returns its own error, not `SEInternal` |
| R9 | an agent of today receiving `P`: one reply, as today |
| R10 | rejection before the first reply: the call fails with `ASERejected`, as today |
| R11 | the requester's agent restarted after the first blob: a later blob is `SREPLY` after the restart |
| R11 | the requester's agent restarted before the first blob: `ERR ASENoPendingRequest`; the connection deleted |
| R13 | an async first reply of 2 blobs with the reply router down and a restart before `ICReply`: both delivered |
| R13 | the same: neither `AUTH` nor `MERR` at the service |
| R13 | the service's agent restarted between two replies: a later reply by the invitation's ID is delivered |
| R14 | a first blob with more turns notifications on for the reply queue; the final blob or cancel deletes them |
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
   - cancel, notifications (Q11), and the cleanup time of the reply connection.
4. The functional tests of section 7, then the RFC, the implementation plan and protocol/agent-protocol.md.

simplex-chat calls `sendServiceReplyAsync` once ([Commands.hs:1580][cm1580])
and `sendServiceRequestAsync` once ([Commands.hs:6573][cm6573]). When it updates simplexmq:

- the first call passes `SRFinal` and one blob, and `CRServiceReplyAccepted` takes the request's ID,
  which is the reply connection's ID ([Commands.hs:1578-1581][cm1578]);
- the second takes the first blob from its result; at `Just` a reply connection, from a service
  that does not follow R9, it calls `cancelServiceRequest`, so that no `SREPLY` follows for a connection
  that chat does not know.

[rfc]: ../../rfcs/done/2026-07-11-service-rpc.md
[rfc2]: ../../rfcs/2026-12-18-service-rpc-streamed-replies.md
[rfcs]: ../../rfcs/README.md
[impl]: ../2026-07-11-service-rpc-implementation.md
[proto]: ../../protocol/agent-protocol.md
[pr210]: ../../protocol/agent-protocol.md#L210-L235
[pr302]: ../../protocol/agent-protocol.md#L302-L306
[pr345]: ../../protocol/agent-protocol.md#L345-L351
[pr758]: ../../protocol/agent-protocol.md#L758-L763
[pr819]: ../../protocol/agent-protocol.md#L819-L820
[srv219]: ../../src/Simplex/Messaging/Server/Env/STM.hs#L219
[sq105]: ../../src/Simplex/Messaging/Agent/Store/SQLite/Common.hs#L105-L109
[pg101]: ../../src/Simplex/Messaging/Agent/Store/Postgres/Common.hs#L101-L104
[as543]: ../../src/Simplex/Messaging/Agent/Store/AgentStore.hs#L545-L547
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
[c2503]: ../../src/Simplex/Messaging/Agent/Client.hs#L2504-L2519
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
[a2561]: ../../src/Simplex/Messaging/Agent.hs#L2562-L2580
[a2239]: ../../src/Simplex/Messaging/Agent.hs#L2240-L2242
[a1812]: ../../src/Simplex/Messaging/Agent.hs#L1813
[a1581]: ../../src/Simplex/Messaging/Agent.hs#L1582-L1589
[a3050]: ../../src/Simplex/Messaging/Agent.hs#L3051
[a3356]: ../../src/Simplex/Messaging/Agent.hs#L3357-L3373
[a3997]: ../../src/Simplex/Messaging/Agent.hs#L3998-L4002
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
