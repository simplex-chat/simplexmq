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

### D3 (Q2). The first reply returned, the others by a handler

- Decision: the requester's call returns the first reply; each later one is passed to a handler,
  and in chat it is sent as an event. How the replies are used is decided by the layer above the RPC.
- Date: 2026-12-15
- Place: the SimpleX group of the cc Claude Code session, the owner's message about MCP and service RPC.
- Shapes: R3, R8

### D4. Blobs are opaque

- Decision: the RPC layer sends and delivers blobs in order, the last one marked final,
  and does not read them. How a response is encoded into blobs is decided by the service and the app.
- Date: 2026-12-16
- Place: the SimpleX group of the cc Claude Code session, the owner's message on block encodings.
- Shapes: R2, R9

### D5 (Q3). Large responses streamed

- Decision: the RPC carries large responses as a stream of blobs, delivered as they arrive.
  It states the largest blob of a message, so that the service fills each message.
- Date: 2026-12-16
- Place: the SimpleX group of the cc Claude Code session, the owner's message on JSONL and streaming;
  it answers question Q3, the limit of a response in messages.
- Shapes: R4
