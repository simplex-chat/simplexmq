# Queue update dates spread over the day and written once per subscription batch

## Problem

An SMP server with PostgreSQL storage writes `msg_queues.updated_at` on the first command of each queue after 00:00 UTC, one transaction per queue. Database writes rise 10–15 times in the first 15 minutes of each UTC day and stay above the daily level for about 2 hours, and a reconnecting client's subscription batch commits one transaction per queue.

## Decisions

- `queueDate` (`QueueStore.hs`) returns the date of a queue at a time: the time is rounded down to a day boundary shifted by a value of the recipient ID, from 0 to 86,399 seconds.
- `roundSystemTime` (`SystemTime.hs`) rounds a time down to a period boundary shifted by a number of seconds; `getRoundedSystemTime` uses it with no shift.
- The queue date is set when a queue is created and compared before each queue command (`withQueue_`, `Server.hs`), in place of the UTC date.
- `updateQueuesTime` (`QueueStoreClass`) sets the dates of several queues:
  - PostgreSQL: one `UPDATE … FROM unnest(…)` statement in one transaction;
  - memory: `updateQueueTime` for each queue.
- `prepareBatchSubs` (`Server.hs`) calls `updateQueuesTime` for the queues of SUB commands that are subscribed, whose date differs from the queue date.
- `withQueue_` finds these queues updated in memory and makes no further database write.
- The stored date of a queue is at most one day earlier than its UTC date.

```mermaid
sequenceDiagram
  participant C as Client
  participant S as SMP server
  participant D as PostgreSQL
  C->>S: batch of SUB
  S->>S: prepareBatchSubs: queues with queueDate ≠ updatedAt
  S->>D: one UPDATE for these queues
  S->>S: withQueue_ per SUB: dates equal, no write
  S-->>C: responses
```

## Test

- `MsgStoreTests`, "queue date":
  - the date of a queue changes once in every 86,400 seconds;
  - the times of day when the dates of 1,000 random queues change are spread over all 24 hours.
- `MsgStoreTests`, "should update the dates of several queues", memory and PostgreSQL stores: dates are set in the store; a deleted queue is unchanged.
- Sandbox, PostgreSQL store, a server clock set to 23:58 UTC, 2,000 queues used every minute:
  - writes of `updated_at` in the first minutes of the day;
  - statements and commits when one client subscribes to 2,000 queues with past dates.
