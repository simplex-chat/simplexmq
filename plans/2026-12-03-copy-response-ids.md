# Queue IDs of server responses copied out of the received block

## Problem

`tDecodeClient` parses server responses from the received transport block (16,384 bytes) without copying, so the IDs in `IDS` and `NID` are slices of that block. A slice keeps the whole block in memory for as long as the ID is kept.

The agent keeps the IDs of `IDS` in `RcvQueue` (`newRcvQueue_`, `Agent/Client.hs`), and `addNewQueueSubscription` keeps that queue in `currentSubs` until the session ends. Each queue created with a subscription then retains up to one block, about 16 KB.

A test client that kept the IDs of 30,000 created queues had 473 MiB of byte arrays at its peak (`+RTS -hT`); with copied IDs, 6 MiB.

The server copies the IDs of received commands since #1906 (`tDecodeServer`).

## Decisions

- `protocolP` of `BrokerMsg` copies these IDs:
  - `IDS`: `rcvId`, `sndId`, `linkId`, `serviceId` and the notifier ID of `serverNtfCreds`;
  - `NID`: the notifier ID.
- The `Maybe` fields are copied with `<$!>`, so the copy is made when the response is evaluated.
- `copyEntityId` is also used by `tDecodeServer`.
- `SOK`, `LNK` and `PKEY` are unchanged: their IDs are kept one per session or not kept.

## Test

`BatchingTests`, "tDecodeClient": the IDs of `IDS` and `NID` responses decoded from a batch are equal to the encoded IDs and do not point into the block.
