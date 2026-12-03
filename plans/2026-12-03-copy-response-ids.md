# IDs copied out of received transport blocks

## Problem

An ID parsed from a received transport block (16,384 bytes for SMP and XFTP, 512 bytes for notifications) is a slice of that block, and the whole block stays allocated while the ID is reachable.

The agent stores the IDs of an `IDS` response in `RcvQueue` (`newRcvQueue_`, `Agent/Client.hs`) and in its subscriptions (`addNewQueueSubscription`), where they remain until the queue is unsubscribed or deleted, or the agent stops. One agent that created 20,000 queues used 477 MB of live heap.

## Decisions

- `Encoding EntityId` (`Transport.hs`) copies the bytes of every parsed ID into a new allocation.
- The copy is made when the ID is parsed, so a parsed transmission references its own ID bytes.
- The copy applies to every `EntityId` parsed by SMP, notification and XFTP clients and servers: entity IDs of transmissions and IDs inside commands and responses.
- `tDecodeServer` copies the correlation ID only, as the entity ID is copied when it is parsed.

```mermaid
flowchart LR
  block["received block<br/>16,384 bytes"] --> parse["smpP @EntityId"]
  parse --> copy["B.copy<br/>24 bytes"]
  copy --> kept["RcvQueue,<br/>subscriptions,<br/>server maps"]
```

## Test

- `BatchingTests`, "tDecodeClient": the transmission entity ID and the IDs of `IDS` and `NID` responses decoded from a batch are equal to the encoded IDs and are outside the block.
- `BatchingTests`, "tDecodeServer": the client-side entity ID is outside the block.
