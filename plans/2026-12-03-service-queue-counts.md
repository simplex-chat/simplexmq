# Service queue counts read from the services table

## Problem

`getEntityCounts` of the PostgreSQL queue store (`QueueStore/Postgres.hs`) counts the queues of receiving and notification services with `COUNT(1)` over `msg_queues`. It runs at every `prometheus_interval`, at every server stats log entry and for the control port command `stats`.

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
- The STM queue store is unchanged.

## Test

`ServerTests`, "Service message subscriptions", for the memory and the PostgreSQL stores: the metrics `simplex_smp_rcv_services_queues_count` and `simplex_smp_ntf_services_queues_count` after queues are associated with a receiving and a notification service, after a queue is deleted by its recipient, after a queue is deleted by the operator, and after a notifier is deleted.
