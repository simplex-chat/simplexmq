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

A/B, 30 Dec, builder box 1: CLI of simplex-chat e34dc95a4b with simplexmq as a local package,
base 6b6d6562c against this branch at fa1c84075; allocation of the RTS `-s` output,
100 group messages or 150 direct messages less a run without messages; two rounds.

| Unit | Base, KiB per message | Branch, KiB per message | Difference |
|---|---:|---:|---:|
| group message sent to 19 members, without receipts | 23,702 and 23,691 | 22,900 and 22,895 | −802 and −796 KiB, −3.4% |
| direct message received, with its receipt sent | 2,708 and 2,708 | 2,649 and 2,648 | −59 and −60 KiB, −2.2% |

## Change

- `getConnWithSndQueues`: the connection data, the send queues,
  and a query whether a receive queue exists, so that the connection type is the type `getConn` returns.
  `sendMessagesB_` uses it.
- `getRcvConn`: the connection ID of the queue, then `getConn`;
  the receive queue returned is the connection's queue whose server, port and recipient ID match.
  A duplex connection holds all its receive queues; a receive or contact connection holds only its first queue,
  and for another of its queues the queue is read as on master.

```mermaid
flowchart LR
  subgraph send["sendMessagesB_, per connection"]
    S0["before: getConn<br>connection, receive queues, send queues"] --> S1["after: getConnWithSndQueues<br>connection, a receive queue exists, send queues"]
  end
  subgraph receive["getRcvConn, per message"]
    R0["before: receive queue<br>then getConn: connection, receive queues, send queues"] --> R1["after: connection ID<br>then getConn<br>queue of the connection by server, recipient ID<br>receive or contact connection, another queue: read as before"]
  end
```

## Tests

- SQLite store tests, new:
  - `getRcvConn` of a connection with two receive queues, as during rotation, returns each queue with the duplex connection;
    it also passes on master;
  - `getRcvConn` of a receive connection with two receive queues returns the matching second queue, read as on master;
  - `getConnWithSndQueues` returns each connection type,
    and `SEConnNotFound` for a contact connection with a send queue.
- Existing: the SQLite store tests and the functional API tests, among them message delivery, batch sends and connection switch.
