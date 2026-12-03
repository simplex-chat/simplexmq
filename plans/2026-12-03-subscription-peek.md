# Subscription peek limited to queues with messages

## Problem

`tryPeekMsgs` of the PostgreSQL message store (`MsgStore/Postgres.hs`) reads the first message of every queue in a subscription batch (`prepareBatchSubs`, `Server.hs`), with one probe of `idx_messages_recipient_id_message_id` per queue, also for queues without messages.

On a server with 55 M queues, of which 98% have `msg_queue_size = 0`, this query ranks third by blocks read, after the metrics query and the batch queue load: 1.98 M calls, 183 M blocks read from outside shared buffers, 28 ms per call (`pg_stat_statements`).

## Decisions

- `tryPeekMsgs` selects the queues of the batch from `msg_queues` with `msg_queue_size > 0`, and probes `messages` for those queues only.
- The condition is read in the same statement as the peek, after the subscriptions of the batch are registered.
- `msg_queue_size` is 0 only for a queue without messages:
  - `messages` and `msg_queue_size` were added in one migration;
  - `write_message` adds 1 for each inserted message, under the queue's row lock;
  - `try_del_msg`, `try_del_peek_msg` and `delete_expired_msgs` subtract the number of deleted rows under the same lock, and set 0 only when the queue has no messages;
  - `importMessages` (`smp-server database import --table messages`) deletes the messages, copies the message log and sets every `msg_queue_size` from `messages` in one transaction.
- `tryPeekMsg` and the STM message store are unchanged.

## Test

- `MsgStoreTests`, "should peek the first message of each queue in a batch", for the memory and the PostgreSQL stores: queues emptied by `tryDelMsg`, `tryDelPeekMsg` and expiration, and a queue never written to, are peeked after a message is written to each.
- `MsgStoreTests`, "should import messages with queue sizes in one transaction": an import that fails on a message of a missing queue keeps the stored messages and sizes; a successful import replaces them and sets the sizes and the quota state.
