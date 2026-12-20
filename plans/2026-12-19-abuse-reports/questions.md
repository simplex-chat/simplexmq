# Questions

- Q1. Login over plain HTTP, as on an onion address.
  - The session cookie is `Secure`, so browsers keep it only over HTTPS and on 127.0.0.1.
  - Keep `Secure` (recommended): `/admin` is used over HTTPS.
  - Drop `Secure` on plain HTTP ports.
- Q2. Reset of the daily block quota.
  - The count of blocks is reset only by the stats logging thread; with stats logging off, the quota is never reset.
  - Reset at midnight UTC in its own thread (recommended).
  - Keep the reset in the stats thread.
- Q3. Reports of a deleted queue.
  - Implemented: reported queues are keyed by recipient ID, which is kept after the queue is deleted; a report to a deleted queue is refused, as its link is not found.
  - Key reported queues by link ID; the recipient ID is set to NULL when the queue is deleted (recommended).
    - Admin commands and `/admin?queue=` take the link ID.
    - A record without recipient ID is only dismissed or deleted.
    - Store log records take the link ID; `REPORT` also has the recipient ID; the `DELETE` record of the queue sets it to NULL.
  - Keep the recipient ID as the key.
- Q4. Limits of `POST /report`, after the MVP, as in the store service of simplex-chat.
  - 5 reports a minute per address, 30 per network (recommended).
    - Address: IPv4 address or IPv6 /64; network: IPv4 /24 or IPv6 /48; the peer address of the connection.
    - Key: SHA-256 of a random salt, made at each start, and the address or network; addresses are not stored.
    - Fixed one-minute windows in memory, at most 32768 keys; over the limit, `429` with `Retry-After`.
  - Other limits.

Q3, recommended schema:

```mermaid
erDiagram
  reported_queues ||--o{ queue_reports : link_id
  reported_queues {
    BYTEA link_id PK
    BYTEA recipient_id "UNIQUE, NULL after the queue is deleted"
    BYTEA short_link
    TEXT report_status
    BIGINT status_at
    BIGINT report_count
    BIGINT new_report_count
  }
  queue_reports {
    BIGINT queue_report_id PK
    BYTEA link_id FK "ON DELETE CASCADE"
    TEXT reason
    TEXT comment
    BIGINT reported_at
  }
```

Q4, recommended order:

```mermaid
flowchart LR
  P[POST /report] --> A{address key: under 5 this minute}
  A -- no --> T[429, Retry-After]
  A -- yes --> N{network key: under 30 this minute}
  N -- no --> T
  N -- yes --> R[processReport]
```
