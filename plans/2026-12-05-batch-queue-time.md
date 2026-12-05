# Queue update dates of a subscription batch written in one statement

## Problem

An SMP server with PostgreSQL storage writes `msg_queues.updated_at` on the first command of each queue in a UTC day, in one transaction per queue, also for each SUB of a subscription batch. A client that resubscribes its queues after 00:00 UTC, or after reconnecting on a new day, causes one transaction per queue.

## Decisions

- `updateQueuesTime` (`QueueStoreClass`) sets one date for a `NonEmpty` list of queues; `prepareBatchSubs` calls it only when the batch has queues to update:
  - PostgreSQL: one `UPDATE … WHERE recipient_id IN ?` statement in one transaction, as `setQueueServices`;
  - memory: `updateQueueTime` for each queue.
- `prepareBatchSubs` (`Server.hs`) calls `updateQueuesTime` with the UTC date for the queues that `subscribable` selects (not blocked, with a successful service association) whose date differs from it.
- `updateQueueTime`, called by `withQueue_` for each SUB of the batch, compares the date in memory and performs no write.
- When `updateQueuesTime` returns an error, `withQueue_` writes the date of each SUB as before.
- The stored dates are the same as before the change.

```mermaid
sequenceDiagram
  participant C as Client
  participant S as SMP server
  participant D as PostgreSQL
  C->>S: batch of SUB
  S->>S: prepareBatchSubs: subscribed queues with another date
  S->>D: one UPDATE for these queues
  S->>S: withQueue_ per SUB: dates equal, no write
  S-->>C: responses
```

## Test

- `MsgStoreTests`, "should update the dates of several queues", memory and PostgreSQL stores: dates are set in the store; a deleted queue is unchanged.
- `MsgStoreTests`, "should store the dates of several queues in the database".
- Sandbox, PostgreSQL store, master and this change: statements, commits, time and stored dates when one client resubscribes 2,000 queues with past dates.
