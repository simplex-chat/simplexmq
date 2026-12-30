# Fewer queue reads per sent and received message

## Problem

The agent reads queues that it does not use, for each message sent and each message received.
It spends the CPU and battery of the apps on each message, most in groups.

- A message sent to each connection loads the connection with its receive queues,
  two private keys each, decoded from DER, and the notification and link keys of a queue that has them;
  sending uses the connection data and the send queues only.
- A received message loads its receive queue, then the connection with all its receive queues, the same queue included.

Profiled 29 Dec, simplex-chat e34dc95a4b with simplexmq 3c607d362b, profiled CLI builds on Linux x86_64,
150 messages less a run without messages:

| Unit | Read made redundant | Share of allocation |
|---|---|---|
| group message sent to 19 members | receive queues loaded to send | 3.5% (833 KiB of 23.3 MiB) |
| direct message sent | receive queues loaded to send | 1.2% |
| group message received, per member | first read of the receive queue, 49 KiB | 2.1% and 2.3% (two runs) |
| delivery receipt received by a group sender | first read of the receive queue, 49 KiB | 2.8% |

The read of the connection ID that replaces the first read of the receive queue is not profiled.

## Change

- `getConnWithSndQueues`: the connection data, the send queues,
  and a query whether a receive queue exists, so that the connection type is the type `getConn` returns.
  `sendMessagesB_` uses it.
- `getRcvConn`: the connection ID of the queue, then the connection data and its queues once;
  the receive queue returned is the one whose server, port and recipient ID match.
- `toSomeConn`: the connection of each type from its data and queues,
  in `getAnyConn_`, `getRcvConn` and `getAnyConns_` (PostgreSQL).

```mermaid
flowchart LR
  subgraph send["sendMessagesB_, per connection"]
    S0["before: getConn<br>connection, receive queues, send queues"] --> S1["after: getConnWithSndQueues<br>connection, a receive queue exists, send queues"]
  end
  subgraph receive["getRcvConn, per message"]
    R0["before: receive queue<br>then getConn: connection, receive queues, send queues"] --> R1["after: connection ID<br>then connection, receive queues, send queues<br>queue = findQ server, recipient ID"]
  end
```

## Tests

- SQLite store tests, new:
  - `getRcvConn` of a connection with two receive queues, as during rotation, returns each queue with the duplex connection;
    it also passes on master;
  - `getRcvConn` of a receive connection with two receive queues returns the matching second queue;
  - `getConnWithSndQueues` returns each connection type,
    and `SEConnNotFound` for a contact connection with a send queue.
- Existing: the SQLite store tests and the functional API tests, among them message delivery, batch sends and connection switch.
