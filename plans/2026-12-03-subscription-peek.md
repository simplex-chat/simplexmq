# Subscription peek limited to queues with messages

## Problem

`tryPeekMsgs` of the PostgreSQL message store (`MsgStore/Postgres.hs`) reads the first message of every queue in a subscription batch (`prepareBatchSubs`, `Server.hs`). For each queue it probes `idx_messages_recipient_id_message_id` (1.1 GB on smp12), also for queues without messages.

On smp12, after the metrics query, this query reads the most blocks after the batch queue load: 1.98 M calls, 183 M blocks read from outside shared buffers, 28 ms per call (`pg_stat_statements`).

## Decisions

- `tryPeekMsgs` reads the queues of the batch from `msg_queues` and probes `messages` only for queues with `msg_queue_size > 0`.
- `msg_queues` rows of the batch were read by `getQueues_` of the same batch, so the added reads are served from shared buffers.
- `msg_queue_size` is never 0 for a queue with messages:
  - `messages` and `msg_queue_size` were added in the same migration;
  - `write_message` increments it for every inserted message, under the row lock of the queue;
  - `try_del_msg`, `try_del_peek_msg` and `delete_expired_msgs` decrement it by the number of deleted rows, under the same lock, and reset it to 0 only when the queue has no messages;
  - the journal import is followed by `updateQueueCounts`, which sets it from `messages`.
- `delete_expired_msgs` and `write_message` already treat `msg_queue_size = 0` as an empty queue.
- `tryPeekMsg` and the STM message store are unchanged.

## Test

`MsgStoreTests`, "should peek the first message of each queue in a batch", for the memory and the PostgreSQL stores: queues emptied by `tryDelMsg` and by expiration, and a queue never written to, are peeked after a new message is written to each.
