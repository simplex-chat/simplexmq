# Queue update dates spread over the day and written once per subscription batch

## Problem

An SMP server with PostgreSQL storage writes `msg_queues.updated_at` on the first command of each queue after 00:00 UTC, in one transaction per queue, also for each SUB of a subscription batch. On servers with about 2.3 M messages a day, the rows updated per second rise from 60–90 before 00:00 UTC to 767–974 in the first 15 minutes after it, and stay above the daily level for about 2 hours.

## Decisions

- `queueDate` (`QueueStore.hs`) returns the date of a queue at a time: the UTC date of that time moved back by 0–86,399 seconds, computed from the first 4 bytes of the recipient ID.
- `roundSystemTime` (`SystemTime.hs`) rounds a time, moved back by a number of seconds modulo the period, down to the period; `getRoundedSystemTime` uses it with 0 seconds.
- `dueQueueDate` (`QueueStore.hs`) returns the queue date when the date read with the command is earlier, so the server writes a date only when it is later than the date read with the command, also for the UTC dates stored before the upgrade.
- The queue date is stored when a queue is created; `withQueue_` (`Server.hs`) writes it when `dueQueueDate` returns it, in place of a comparison with the UTC date.
- The queue date is at most one day earlier than the UTC date.
- `updateQueuesTime` (`QueueStoreClass`) sets the dates of several queues:
  - PostgreSQL: one `UPDATE … FROM unnest(…)` statement in one transaction;
  - memory: `updateQueueTime` for each queue.
- `prepareBatchSubs` (`Server.hs`) calls `updateQueuesTime` for the queues that `subscribable` selects (not blocked, with a successful service association), with the dates `dueQueueDate` returns.
- `updateQueueTime`, called by `withQueue_` for each SUB of the batch, compares the date in memory and performs no write.
- When `updateQueuesTime` returns an error, `withQueue_` writes the date of each SUB as before.
- The stored date identifies a window of one day, as before, so the precision of the stored metadata is unchanged.

```mermaid
gantt
  title Date of a queue with an offset of 6 hours
  dateFormat YYYY-MM-DD HH:mm
  axisFormat %d %H:%M
  section UTC day
  4 Dec :2026-12-04 00:00, 24h
  5 Dec :2026-12-05 00:00, 24h
  section Queue date
  3 Dec :2026-12-04 00:00, 6h
  4 Dec :2026-12-04 06:00, 24h
  5 Dec :2026-12-05 06:00, 18h
```

```mermaid
sequenceDiagram
  participant C as Client
  participant S as SMP server
  participant D as PostgreSQL
  C->>S: batch of SUB
  S->>S: prepareBatchSubs: queues with a due date (dueQueueDate)
  S->>D: one UPDATE for these queues
  S->>S: withQueue_ per SUB: dates equal, no write
  S-->>C: responses
```

## Test

- `MsgStoreTests`, "Queue date":
  - the date of a queue changes once in every 86,400 seconds, to a day-aligned value at most one day before the UTC date;
  - the hours of the day when the dates of 1,000 random queues change include all 24 hours;
  - a date is due only when the stored date is earlier than the queue date.
- `MsgStoreTests`, "should update the dates of several queues", memory and PostgreSQL stores: dates are set in the store; a deleted queue is unchanged.
- Sandbox, PostgreSQL store, master and this change, a server clock set to 23:57 UTC, 2,000 queues:
  - writes of `updated_at` while one message is sent to each queue every 30 seconds across 00:00 UTC;
  - statements, commits and stored dates when one client subscribes to the 2,000 queues with past dates.
