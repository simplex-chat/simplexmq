# Requests not sent removed from SMP clients with a message queue

## Problem

An SMP client with a message queue (the agent, the notification server) keeps the requests of commands that time out or are cancelled, so that late responses are delivered as `STResponse`. A request that was never sent gets no response, and its entry stays in `sentCommands` until the connection closes:

- a request read from `sndQ` after its caller stopped waiting is skipped by the send thread;
- a request whose blocking write to a full `sndQ` is cancelled is never queued.

## Decisions

- The send thread removes a request from `sentCommands` when its caller stopped waiting (`pending` is `False`), instead of only skipping it.
- `sendBlock` removes the requests of a blocking write to `sndQ` when the write is cancelled; `removeRequests` is shared with the removal of `bracketOnError`.
- A request that was sent stays in `sentCommands` until its response, as before.
- `smpClientStub` takes the message queue of the client, for tests.

```mermaid
stateDiagram-v2
  [*] --> registered: sendBlock
  registered --> queued: sndQ has space
  registered --> writing: sndQ full
  writing --> queued: written
  writing --> removed: write cancelled
  queued --> sent: send thread, pending
  queued --> removed: send thread, not pending
  sent --> removed: response
  removed --> [*]
```

## Test

- `BatchingTests`, on a stub with a message queue and a full `sndQ`: a command that times out, and a command whose thread is cancelled, leave `sentCommands` empty.
- Sandbox: one client with a message queue sends 100 messages per second of 15,000 bytes to a relay stopped for 240 s; its live heap and threads during the stop and after recovery, against master.
