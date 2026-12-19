---
Proposed: 2026-12-18
Protocol: agent-protocol (no version change)
Amends: 2026-07-11-service-rpc, section "Replies"
---

# Streamed replies to service requests

Implementation plan: [plans/2026-12-15-rpc-continuation](../plans/2026-12-15-rpc-continuation/1-people.md).

## Problem

A service answers a request with one reply message, at most 11,106 bytes before encryption. The
[service RPC RFC](./done/2026-07-11-service-rpc.md) designed several reply messages, delivered through a callback while
the client runs; its implementation sends one reply message for each request.

Two services need more:

1. The directory. The first page of 10 search results with their pictures is 110,315 bytes, ten times one message.
   Today a page is cut to what fits one message, often one entry.
2. Name purchase. A purchase passes through steps, commit and then reveal, that can take several hours in the worst
   case. With one reply, a client has to poll the service with new requests, and each request sets up a new reply
   queue and ratchet.

## Objectives

1. A service sends a response of any size, and responses known over time, as replies to one request.
2. The agent does not read the replies. Their encoding, and how the blobs of an exchange relate, are decided
   by the service and the client application.
3. The security objectives of the service RPC RFC hold for every reply message.
4. A client waits for later replies at the cost of an open reply queue, in the background too,
   and an exchange continues across restarts of both agents. For apps that receive in the background
   through push notifications, the reply queue gets notifications (open question Q11 of the plan).
5. Clients of today keep working: a reply of one message is the reply message of today.

## Solution

Each reply of the service is a call of its agent with a non-empty list of blobs and a flag that marks the reply final.
Each blob is one message. Every reply names the request by the ID that the service receives with it,
which is also the reply connection's ID. The blobs of one call are stored in one database transaction.

The first blob is the confirmation of the reply queue, as the one reply is today; a final first blob is today's message.
Each later blob is an agent message on the same ratchet, numbered and chained to the message before.
The last blob of the final reply is marked final.

The client's request call returns the first blob, with the reply connection's ID when more blobs follow.
Each later blob is an agent event of that connection. The client application matches the events
by the connection's ID; to route them to callbacks, it keeps its own map from IDs to callbacks.
The application cancels an exchange by its connection's ID, which deletes the reply queue.

Both agents store an exchange after its first blob. The service's agent accepts later replies,
and delivers the stored blobs in order, also after its restart. The client's reply queue is subscribed
as any other queue, so later blobs arrive after a restart and while the application is in the background.
Only the client's wait for the first blob is held in memory, by the call.

The directory sends all blobs of a page in one reply. The name service sends a reply at each step of a purchase.

## Design

Syntax uses [ABNF][1] with [case-sensitive strings extension][2]. `agentConfirmation`, `agentMessage` and
`agentMsgHeader` are as in the [agent protocol](../protocol/agent-protocol.md).

### Reply messages

The first blob is sent in the `agentConfirmation` envelope of the reply queue, as today.
Each later blob is an `aMessage` of `agentMessage`, after its header.

```abnf
agentServiceResponse = %s"P" blob / %s"Q" blob ; P - the only blob, as today; Q - more blobs follow
agentServiceReply = %s"R" replyEnd blob ; aMessage
replyEnd = %s"T" / %s"F" ; T - no more blobs follow
blob = *OCTET ; the application's bytes, to the end of the message
```

A blob fills at most one message:

| Message | Padded length | Padding length | Header | Tag and end | Largest blob |
|---|---|---|---|---|---|
| Confirmation | 11,106 | 2 | none | 1: `P` or `Q` | 11,103 |
| Agent message | 13,618 | 2 | 42: `M`, the message ID, the previous hash | 2: `R` and the end | 13,572 |

The lengths are those of a connection with post-quantum keys, the smaller ones, so they hold for every reply
connection. The agent exports both limits, and a call with a larger blob fails without sending any.

The reply messages are encrypted under the request's double ratchet and padded as every message is.
The ratchet's numbering and the message hash chain detect a missing, reordered or undecryptable blob,
and the client ends the exchange with an error. The reply router sees the number of messages of each exchange
and their times.

### Service

- The first reply is made within 180 s of the request, as today. It reads the stored request,
  and it can be made after a restart of the service within that time.
- The reply connection's ID is the request's ID, which the service receives with the request.
  The first reply stores the reply connection, its blobs and the deletion of the stored request
  in one transaction, so a repeated first reply finds the connection and stores nothing again:
  it is taken as the same reply, also when two are made at once. A rejection keeps a connection ID of its own.
- A synchronous reply that fails to send deletes nothing: the reply is stored,
  and its connection is left to its repeat or to the cleanup.
- A reply stores all its blobs in one transaction, or none.
- The first reply secures the reply queue before any blob is delivered. The blobs of later replies are submitted
  after it, also when a later reply is made before the first one's network operations complete, and after a restart.
- The service makes later replies by the request's ID, also after its restart.
  The agent needs nothing in memory to continue an exchange.
- After the final reply, the reply connection is deleted once its blobs are delivered.
  The delivery event of the reply follows its final blob.
- A correctly working service finalizes each exchange. An unfinished reply connection is an error case,
  deleted 2 days after its last reply: the time the agent tries to deliver a message.
- When the client has deleted the reply queue, the next delivery fails; the agent deletes the reply connection
  with its blobs not yet delivered, and later replies fail.
- A blob that is not delivered within its time ends the exchange in the same way,
  because a later blob would follow a gap in the message numbers.

### Client

- The request call waits for the first blob up to its timeout, 30 s by default, as today. The wait is held in memory;
  a restart before the first blob ends the request.
- The call returns the first blob and `Maybe ConnId`: `Nothing` when that reply was final, the reply connection's ID
  when more blobs follow.
- Each later blob is an event of the reply connection, with its end mark. The final blob, or an error,
  is the last event of the exchange, and the reply connection is deleted with it.
- An event can be read before the request call has returned the first blob. So the application keeps the events
  of an ID it does not know until its pending request calls return; a reply connection that none of them returns
  is one the application does not know, and it cancels it.
- After the first blob, the agent sets no time limit for the exchange. The application decides how long it waits,
  and cancels. The agent deletes a reply connection only as a leak guard, 23 days after its last blob:
  the 2 days of the service's cleanup and the 21 days for which a router keeps an undelivered message.
- Proposed, pending the plan's question Q11: once a first blob with more arrives, the agent turns notifications on
  for the reply queue, so that later blobs reach an application in the background through push notifications.

### Clients of today

A client of today reads the `P` confirmation only. More than one blob is sent only to a request whose application
protocol states that the client reads several; a request of an older client gets one final reply of one blob.

The agent version is unchanged. A client agrees its version with the range in the fixed data of the address's
short link, which is signed when the link is made and kept on each update. The range in the link's other data
is signed again on each update, but clients do not read it, and reading it would need a fallback for addresses
whose link data is older. So the number of blobs depends on the request's application protocol.

### Changes to the service RPC RFC

The section "Replies" of the [service RPC RFC](./done/2026-07-11-service-rpc.md) is changed as follows.

- One blob in each message. A list of application responses in one message, `agentResponse`, is replaced
  by a list of blobs in each call of the service, one blob in each message. The first blob is `agentServiceResponse`
  in the confirmation; each later one is `agentServiceReply`.
- The final flag is set on the call of the service, and it marks the last blob of that call.
- The callback is replaced by events of the reply connection. The request call returns the reply connection's ID
  with a first blob that more follow.
- The exchange is stored by both agents after its first blob. The client no longer ends an exchange at its restart;
  only the wait for the first blob is in memory.
- The deadline applies to the first reply only. After it, the application decides how long it waits,
  and an unfinished exchange is cleaned up as an error case.
- The service names the request by its ID in every reply; the reply connection has that ID.

Unchanged:

- the request;
- the reply queue and the ratchet of each request;
- the rejection;
- idempotency.

### Out of scope

- The state of an exchange in the client application across its restarts: whether the application keeps it,
  or cancels the reply connection at its next event, is its own choice.
- MCP over service requests, which is paused: the blobs carry any encoding that an application chooses.

[1]: https://tools.ietf.org/html/rfc5234
[2]: https://tools.ietf.org/html/rfc7405
