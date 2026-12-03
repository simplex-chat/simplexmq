# Requests timed out before sending removed from the client

## Problem

`sendProtocolCommand_` (`Client.hs`) adds the request to `sentCommands`, then writes it to `sndQ` with `nonBlockingWriteTBQueue`: when `sndQ` is full, a forked thread waits for space. `getResponse` waits for the response for the request timeout and then sets `pending` to `False`. The send thread does not send a request with `pending = False`.

A request removed from `sentCommands` only by its response (`processMsg`) or by the end of the connection (`failPendingRequests`) stays in `sentCommands` for the life of the connection when it timed out before it was sent, as no response arrives. It holds the command: for `RFWD` and `PFWD`, the encrypted block of about 16 KB. The forked writer holds the encoded transmission until `sndQ` has space.

When a server stops reading a connection, its `sndQ` fills and every command sent on it leaves a thread, and after the timeout an entry in `sentCommands`. On 3 Dec, with smp12 and smp18 forwarding in 40–170 s:

- smp9 and smp10, as proxies, failed 5–14 forwarded messages per second for 8 hours; their threads grew from 250 K to 344 K and 413 K, and smp9 reached 14.4 GB live heap and 29.4 GB in use before a restart;
- smp4 kept 72–78% memory use, from 45%, after the destinations recovered;
- the chat relay on the directory host was OOM-killed at 4.5 GB; broadcast-bot reached 97% memory and 3.6 cores.

## Decisions

- A request that was not sent is removed from `sentCommands` when its sender stops waiting:
  - the thread forked by a full `sndQ` writes the request only while `pending` is `True`, and removes it from `sentCommands` once `pending` is `False`;
  - the send thread removes a request with `pending = False` from `sentCommands` instead of skipping it;
  - a request that fails the size or authorization check after `mkTransmission_` added it is removed with the error.
- A request sent before its timeout stays in `sentCommands` until its response arrives, so late responses are still processed as `STResponse`.
- Batched commands are always sent and are unchanged.

## Test

`ClientTests`: on a client whose `sndQ` is not read, commands beyond the queue size time out, their forked writers stop, and `sentCommands` holds only the requests in `sndQ`.
