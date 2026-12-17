# Link data update by hash

## 1. Problem

Several owners of a channel change its link data on the same link server.
When two owners write one after the other from the same data, the server stores the later write, and the earlier change is lost.
The owner of the lost change is not informed.

## 2. User stories

- U1. An owner changes the link data after another owner changed it. The server refuses the change, and the owner's app receives the stored data to apply the change to.
- U2. Two owners change the link data at once from the same data. The server stores one change. The other owner's app receives the stored data.
- U3. An owner's app connects to a server that predates the change. The app reads this from the session version before it writes.
- U4. A user of a released app creates, updates and reads short links as before.
- U5. A server operator restarts a server with a store log or with PostgreSQL. After the restart, the server holds the link data of the last write it acknowledged.

## 3. Product surface

- SMP protocol: command `LSWP`, from SMP v24.
- SMP server: memory store with store log, and PostgreSQL store.
- Client library: one function of the functional API.

The agent and the apps keep their behaviour in this step.

## 4. Flows

Two owners write from the same data.

```mermaid
sequenceDiagram
  participant A as Owner A app
  participant S as Link server
  participant B as Owner B app
  A->>S: LGET
  S-->>A: LNK d0
  B->>S: LGET
  S-->>B: LNK d0
  A->>S: LSWP hash(d0) d1
  S-->>A: OK
  B->>S: LSWP hash(d0) d2
  S-->>B: LNK d1
  B->>S: LSWP hash(d1) d3
  S-->>B: OK
```

`d3` is B's change applied to `d1`.

## 5. Principles and rules

- R1 (U1, U2). The server stores the new user data only when the SHA3-256 of its stored encrypted user data equals the hash in the command. The comparison and the store are one step for the queue.
- R2 (U1, U2). When the hashes differ, the server keeps the stored data and answers with it.
- R3 (U1). The server keeps the link ID and the fixed data.
- R4 (U1). The server accepts the command for the queues that accept `LGET`, with link data, signed by a recipient key of the queue.
- R5 (U3). The command is part of SMP v24. Clients send it only in sessions of v24 and later.
- R6 (U4). Commands, responses and encodings of earlier versions are unchanged. The server applies `LSET` as before: the new data replaces the stored data.
- R7 (U5). The store log of the memory store records the link writes of `LSET`, `LSWP` and `LDEL` in the order the server applies them.
- R8 (U1). When the server answers with data whose hash equals the hash of the data the client has just sent, the client counts the write as applied: the answer is to a repeated command whose first answer was lost.

## 6. System design

```mermaid
flowchart LR
  App[Owner app] -->|LSWP hash data| Client[Client library]
  Client -->|v24 session| Server[SMP server]
  Server --> Mem[Memory store]
  Mem --> Log[Store log]
  Server --> PG[PostgreSQL store]
```

State of one queue's link data under `LSWP`:

```mermaid
stateDiagram-v2
  [*] --> Stored: NEW or LSET
  Stored --> Stored: LSWP, equal hash / OK, new user data
  Stored --> Stored: LSWP, other hash / LNK, data kept
  Stored --> [*]: LDEL or DEL
```

The server computes the hash of the stored data for each command. The hash is not stored.

Known limits:
- The store log is flushed after each record and written to disk by the operating system, so U5 holds for restarts of the server; a crash of its host is outside this step.
- The optional store log of the PostgreSQL store (`db_store_log`, off by default) records concurrent link writes in the order of the log writes, after their transactions. The link data in the database is in the order of the transactions.

## 7. Core types

```haskell
newtype LinkDataHash = LinkDataHash ByteString

linkDataHash :: EncUserDataBytes -> LinkDataHash

LSWP :: LinkDataHash -> EncUserDataBytes -> Command Recipient

-- responses
OK :: BrokerMsg
LNK :: SenderId -> QueueLinkData -> BrokerMsg
```
