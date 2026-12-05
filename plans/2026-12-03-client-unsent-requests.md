# Memory of requests not sent before their timeout limited in the SMP client

## Problem

An SMP client limits the memory and threads held for a request only once the request is sent. A request whose caller stopped waiting before it was sent remains in `sentCommands` until the connection closes.

## Decisions

- A request that is not sent is removed from `sentCommands` (`removeRequest`, `Client.hs`):
  - when its caller stops waiting while the request waits for space in `sndQ`: the thread forked for the write removes it once `pending` is `False`;
  - when the send thread reads a request with `pending = False` from `sndQ`;
  - when the request fails the size or authorization check, as a single command or in a batch (`TBError`).
- A caller that is killed while waiting sets `pending` to `False`, as a timeout does.
- `removeRequest` removes the entry only when it is the same request: equal `corrId` and the same `pending` variable.
- A request sent before its timeout stays in `sentCommands` until its response, which is processed as `STResponse` when it is late.
- `getSentCommandsCount` returns the number of requests in `sentCommands`, for tests.

```mermaid
stateDiagram-v2
  [*] --> registered: mkTransmission_
  registered --> removed: size or authorization check fails
  registered --> queued: sndQ has space
  registered --> waitingForSpace: sndQ is full
  waitingForSpace --> queued: space while pending
  waitingForSpace --> removed: pending = False
  queued --> sent: send thread, pending
  queued --> removed: send thread, pending = False
  sent --> removed: response
  removed --> [*]
```

`pending` is set to `False` when the caller times out or is killed.

## Test

`ClientTests`, on a client whose `sndQ` is not read:

- commands beyond the queue size time out, and `sentCommands` holds only the requests in `sndQ`;
- commands that fail the authorization or the size check leave `sentCommands` empty;
- killed callers leave only the requests in `sndQ`.
