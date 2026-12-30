# Receipt lookup by index

## Problem

At each acknowledgement of a received message, the agent reads it with `getRcvMsg`,
which joins the sent message that a received receipt refers to:
`LEFT JOIN snd_messages s ON s.conn_id = r.conn_id AND s.rcpt_internal_id = r.internal_id`.
SQLite does not use the index `idx_snd_messages_rcpt_internal_id (conn_id, rcpt_internal_id)` for this join:
without statistics, the planner reads all sent rows of the connection by the primary key `(conn_id, internal_snd_id)`.
A sent A_MSG row is kept until an OK receipt arrives or for 21 days (`storedMsgDataTTL`),
so a connection with a member of a group above 20 members, which sends no receipts, keeps thousands of rows,
and each acknowledgement on it reads all of them.

| Query | Runs | Use of the receipt columns |
|---|---|---|
| `getRcvMsg` | `ackMessageAsync` and `ackMessage'`: up to twice per acknowledged message | join on `rcpt_internal_id`, primary key scan |
| `getLastMsg` | each duplicate message | the same join, primary key scan |
| `getSndMsgViaRcpt` | each receipt | reads them by primary key |
| `updateSndMsgRcpt` | each receipt | writes them by primary key |
| `deleteSndMsgDelivery` | each delivered message | reads `rcpt_status` by `(conn_id, internal_id)`, primary key scan, not changed here |

## Change

SQLite migration `m20261230_receipt_lookup_index`: the index is replaced by a partial covering index.

```sql
CREATE INDEX idx_snd_messages_rcpt_internal_id ON snd_messages(conn_id, rcpt_internal_id, internal_id, rcpt_status)
WHERE rcpt_internal_id IS NOT NULL;
```

- The planner uses it for both joins, with SQLite 3.39.2, 3.45.1 and 3.55.0.
- It holds only the rows that have a receipt; inserts of sent rows no longer update it.
- The down migration restores the previous index.
- PostgreSQL is unchanged: its planner uses the existing index, before and after `ANALYZE`.

```mermaid
flowchart LR
  A["acknowledgement"] --> G["getRcvMsg"]
  G -->|"before"| P["all sent rows of the connection<br>by primary key (conn_id)"]
  G -->|"after"| I["partial covering index<br>(conn_id, rcpt_internal_id)"]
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

- Database size at N = 100,000: 11,592 pages before, 10,975 after.
- The migration takes 18 ms at N = 10,000 and 104 ms at N = 100,000.
- PostgreSQL 16, N = 10,000 and 100,000: `getRcvMsg` 0.03–0.1 ms, by index scan of the existing index.

## Tests

- SQLite store tests, new: the sent message of a received receipt is returned by `getRcvMsg`,
  and the join plan uses the index.
- Agent SQLite schema dump: the schema, the down migration and the lint.
- Functional API tests of delivery receipts.
