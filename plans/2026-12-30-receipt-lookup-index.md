# Receipt and delivery lookups by index

## Problem

At each acknowledgement of a received message, the agent reads it with `getRcvMsg`,
which joins the sent message that a received receipt refers to:
`LEFT JOIN snd_messages s ON s.conn_id = r.conn_id AND s.rcpt_internal_id = r.internal_id`.
SQLite does not use the index `idx_snd_messages_rcpt_internal_id (conn_id, rcpt_internal_id)` for this join:
without statistics, the planner reads all sent rows of the connection by the primary key `(conn_id, internal_snd_id)`.
A sent A_MSG row is kept until an OK receipt arrives or for 21 days (`storedMsgDataTTL`),
so a connection with a member of a group above 20 members, which sends no receipts, keeps thousands of rows,
and each acknowledgement on it reads all of them.
The same scan is made by each delivery of a sent message, which reads the sent row by `(conn_id, internal_id)`:
the index `idx_snd_messages_conn_id_internal_id (conn_id, internal_id)` is not used either.

| Query | Runs | Read of `snd_messages` |
|---|---|---|
| `getRcvMsg` | `ackMessageAsync` and `ackMessage'`: up to twice per acknowledged message | join on `rcpt_internal_id`, primary key scan |
| `getLastMsg` | each duplicate message | the same join, primary key scan |
| `getSndMsgViaRcpt` | each receipt | by primary key |
| `updateSndMsgRcpt` | each receipt | by primary key |
| `getPendingQueueMsg` | each delivery of a sent message | join on `internal_id`, primary key scan |
| `deleteSndMsgDelivery` | each delivered message | by `internal_id`, primary key scan |

## Change

SQLite migration `m20261230_snd_message_indexes` replaces two indexes:

```sql
CREATE INDEX idx_snd_messages_rcpt_internal_id ON snd_messages(conn_id, rcpt_internal_id, internal_id, rcpt_status)
WHERE rcpt_internal_id IS NOT NULL;
CREATE UNIQUE INDEX idx_snd_messages_conn_id_internal_id ON snd_messages(conn_id, internal_id);
```

- The planner uses the first for both joins on `rcpt_internal_id`, and the second for both reads by `internal_id`,
  with SQLite 3.39.2 and 3.55.0.
- The first holds only the rows that have a receipt; inserts of sent rows no longer update it.
  It is not unique: one received A_RCVD message can hold receipts of several sent messages,
  and each of them is given its internal ID (`messagesRcvd`, Agent.hs).
- The second is unique as no two rows can have the same `(conn_id, internal_id)`:
  `createSndMsg` inserts the sent row with the internal ID of its `messages` row,
  whose primary key is `(conn_id, internal_id)`, and no other statement inserts sent rows or changes `internal_id`.
- A database with a duplicate fails the migration, which is rolled back, as `m20261230_message_indexes` of the SQLCipher 4.22.0 change does.
  Duplicates are found by `SELECT conn_id, internal_id, count(*) FROM snd_messages GROUP BY conn_id, internal_id HAVING count(*) > 1`.
- The down migration restores both previous indexes.
- PostgreSQL is unchanged: its planner uses the existing indexes, before and after `ANALYZE`.

```mermaid
flowchart LR
  A["acknowledgement"] --> G["getRcvMsg"]
  G -->|"before"| P["all sent rows of the connection<br>by primary key (conn_id)"]
  G -->|"after"| I["partial covering index<br>(conn_id, rcpt_internal_id)"]
  D["delivery"] --> Q["getPendingQueueMsg<br>deleteSndMsgDelivery"]
  Q -->|"before"| P
  Q -->|"after"| U["unique index<br>(conn_id, internal_id)"]
```

## Measurements

30 Dec, builder box 2, Linux x86_64, C benchmark on SQLCipher databases with the agent schema,
one connection with N kept sent rows, 100 of them with a receipt, and 110 received messages;
microseconds per call.

| SQLite | Call | N = 100 | 10,000 | 100,000 |
|---|---|---:|---:|---:|
| 3.39.2 | `getRcvMsg`, before | 14.8 | 452 | 37,460 |
| 3.39.2 | `getRcvMsg`, after | 10.4 | 10.4 | 10.3 |
| 3.39.2 | `getLastMsg`, before | 8.9 | 448 | 37,400 |
| 3.39.2 | `getLastMsg`, after | 4.4 | 4.4 | 4.5 |
| 3.39.2 | insert of a sent row, before | 3.1 | 3.3 | 3.8 |
| 3.39.2 | insert of a sent row, after | 2.6 | 2.9 | 3.3 |
| 3.39.2 | `updateSndMsgRcpt`, before | 1.8 | 3.4 | 4.0 |
| 3.39.2 | `updateSndMsgRcpt`, after | 1.8 | 2.8 | 3.0 |
| 3.55.0 | `getRcvMsg`, before | 14.2 | 441 | 37,169 |
| 3.55.0 | `getRcvMsg`, after | 10.4 | 10.6 | 10.1 |

The reads by `internal_id`, run one at a time on the same box, at random rows of the connection:

| SQLite | Call | N = 10,000 | 100,000 |
|---|---|---:|---:|
| 3.39.2 | `getPendingQueueMsg`, before | 420 | 36,340 |
| 3.39.2 | `getPendingQueueMsg`, after | 10.0 | 40.9 |
| 3.39.2 | `deleteSndMsgDelivery` select, before | 439 | 36,874 |
| 3.39.2 | `deleteSndMsgDelivery` select, after | 4.8 | 27.5 |
| 3.55.0 | `getPendingQueueMsg`, before | 410 | 36,310 |
| 3.55.0 | `getPendingQueueMsg`, after | 9.9 | 40.6 |
| 3.55.0 | `deleteSndMsgDelivery` select, before | 426 | 36,394 |
| 3.55.0 | `deleteSndMsgDelivery` select, after | 4.7 | 27.4 |

- With the receipt index alone, these reads are unchanged: 421 and 441 at N = 10,000 on 3.39.2.
- Database size at N = 100,000: 11,592 pages before, 10,975 after.
- The migration takes 18 ms at N = 10,000 and 104 ms at N = 100,000.
- PostgreSQL 16, N = 10,000 and 100,000: `getRcvMsg` 0.03–0.1 ms, by index scan of the existing index.

## Tests

- SQLite store tests, new: the sent message of a received receipt is returned by `getRcvMsg`,
  and the join plan uses the index.
- Agent SQLite schema dump: the schema, the down migration and the lint.
- Existing SQLite store tests of sent messages and work items, among them `getPendingQueueMsg`.
- Functional API tests of delivery receipts.
