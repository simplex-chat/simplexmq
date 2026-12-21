# Entity counts read without scanning msg_queues

## Problem

`getEntityCounts` of the PostgreSQL queue store (`QueueStore/Postgres.hs`) runs at every `prometheus_interval`, at every server stats log entry and for the control port command `stats`. Three of its subqueries read `msg_queues`:

- `notifier_count`: an index-only scan of `idx_msg_queues_notifier_active`, 8.5 M entries on each of the largest servers, with heap fetches for pages that are not all-visible;
- `rcv_service_queues_count` and `ntf_service_queues_count`: `COUNT(1)` over `msg_queues`.

On a server with 55 M queues, the count of notification service queues is planned as a parallel sequential scan of the whole table (14 GB):

```
Parallel Seq Scan on msg_queues
  Filter: ((ntf_service_id IS NOT NULL) AND (deleted_at IS NULL))
```

Over 2.7 days of that server, 64% of all blocks read by PostgreSQL were read by sequential scans (`pg_stat_io`, context `bulkread`), and `msg_queues` was read about 1,700 times. On slower storage the scans saturate the disk, and message forwarding and subscriptions wait for it.

## Decisions

- `rcv_service_queues_count` and `ntf_service_queues_count` are the sums of `services.queue_count` by `service_role`.
- `services.queue_count` is maintained by the triggers of migration `20250915_queue_ids_hash` on insert, update and delete of `msg_queues`, and is already returned to services by `getServiceQueueCountHash` for `SUBS` and `NSUBS`.
- The trigger counts a notification service queue only with `notifier_id IS NOT NULL`. `ntf_service_id` is set only on queues with a notifier (`setQueueService`, `setQueueServices`) and is cleared with the notifier (`addQueueNotifier`, `deleteQueueNotifier`), so the condition selects the same queues.
- `notifier_count` is `pg_class.reltuples` of `idx_msg_queues_notifier_active`, as `queue_count` is `reltuples` of `msg_queues` since migration `20260916_prometheus_indexes`.
- The predicate of that partial index is the condition of the replaced count. `ANALYZE` sets `reltuples` of a partial index to the share of sampled rows that satisfy the predicate, and `VACUUM` to the number of index entries; autovacuum analyzes `msg_queues` after 1% of its rows change (`autovacuum_analyze_scale_factor 0.01`).
- The STM queue store is unchanged.

## Tests

- `ServerTests`, "Service message subscriptions", for the memory and the PostgreSQL stores: the metrics `simplex_smp_rcv_services_queues_count` and `simplex_smp_ntf_services_queues_count` after queues are associated with a receiving and a notification service, after a queue is deleted by its recipient, after a queue is deleted by the operator, and after a notifier is deleted.
- `MsgStoreTests`, "Postgres-only message store": `notifierCount` after `ANALYZE`, with notifiers added, a queue with a notifier deleted and a notifier deleted.
