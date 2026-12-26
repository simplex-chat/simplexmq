# Streamed replies to service requests: decisions

The owner's decisions, each with its date and place.

## Scope

### D1. Replies continue in further messages

- Decision: a service request is answered in a sequence of messages, so that streamed and large responses arrive.
  It is designed for the in-app directory search.
- Date: 2026-12-15
- Place: the SimpleX group of the cc Claude Code session, the owner's request of that day;
  the roadmap item "Discovery" of the chat program.
- Shapes: R1

### D6. MCP over service RPC paused

- Decision: the design of MCP over service RPC is paused; the streamed replies serve the directory search first,
  without the constraints of MCP.
- Date: 2026-12-16
- Place: the SimpleX group of the cc Claude Code session, the owner's message of about 20:40 UTC.
- Shapes: R2

## Privacy

### D2 (Q1). Replies as sent

- Decision: replies are not padded beyond their messages.
  The reply router sees how many messages each exchange takes; each message is padded as every SMP message is.
- Date: 2026-12-15
- Place: the decision page of the plan, question Q1, option A.
- Shapes: R6

## Replies

### D3 (Q2). The first blob returned, the others as events

- Decision: the requester's call returns the first blob of the replies, with the reply connection's ID
  when more blobs follow; each later blob is an agent event of that connection, not a callback.
  How the blobs are used is decided by the layer above the RPC.
- Date: 2026-12-18; it replaces the handler of 2026-12-15, and the callback of the RFC's section on replies.
- Place: the SimpleX group of the cc Claude Code session, the owner's messages on the agent API.
- Shapes: R3

### D4. Blobs are opaque

- Decision: the RPC layer sends and delivers blobs in order, the last one marked final,
  and does not read them. How a response is encoded into blobs is decided by the service and the app.
- Date: 2026-12-16
- Place: the SimpleX group of the cc Claude Code session, the owner's message on block encodings.
- Shapes: R2, R9

### D5 (Q3). Large responses streamed

- Decision: large responses are sent by the RPC as a stream of blobs, delivered as they arrive.
- Date: 2026-12-16
- Place: the SimpleX group of the cc Claude Code session, the owner's message on JSONL and streaming;
  it answers question Q3, the limit of a response in messages.
- Shapes: R4

### D7 (Q7). A call for each reply, with a list of blobs

- Decision: each reply of a service is a separate agent call, which takes a list of blobs
  and a flag that marks the list final. Whether blobs are separate replies or pieces of one response
  is decided by their encoding, above the agent. The directory sends all blobs of a page in one reply;
  a service such as name purchase sends a reply at each step of its progress, so that the app does not poll.
- Date: 2026-12-18
- Place: the SimpleX group of the cc Claude Code session, the owner's messages on the agent API;
  it answers question Q7, who forms the blobs of a reply.
- Shapes: R1, R2, R4

### D8. The blobs of a call stored at once

- Decision: the blobs of one call are stored in one database transaction, with the agent's batch store of messages.
- Date: 2026-12-18
- Place: the SimpleX group of the cc Claude Code session, the owner's message on the agent API.
- Shapes: R1

## Time and persistence

### D9. A time limit for the first response only

- Decision: the 180 s limit applies to the first response, as today. After it, the requester's agent sets no limit:
  the application decides how long to wait, and cancels. A correctly working service finalizes each exchange;
  an unfinished exchange is an error case, which the service's agent cleans up.
- Date: 2026-12-18
- Place: the SimpleX group of the cc Claude Code session, the owner's messages on time limits.
- Shapes: R8

### D10. Exchanges stored by the agents

- Decision: the service's agent stores every exchange that is not finalized, and accepts further replies for it,
  also after a restart, by the ID that the service holds. Whether the service's app keeps an exchange
  or leaves it to the agent's cleanup is its own choice. At the requester, only the call for the first reply
  is held in memory; later blobs arrive as events of the stored reply connection.
  Keeping the state of an exchange in the requester's app is out of scope.
- Date: 2026-12-18
- Place: the SimpleX group of the cc Claude Code session, the owner's messages on restarts.
- Shapes: R11, R13

## Notifications

### D11 (Q11). Notifications off for reply queues

- Decision: reply queues keep notifications off for now, as today, also while they wait for later blobs.
  Later blobs are received when the app runs.
- Date: 2026-12-21
- Place: the open questions page of the cc Claude Code session, question Q11, option C.
- Shapes: R14
