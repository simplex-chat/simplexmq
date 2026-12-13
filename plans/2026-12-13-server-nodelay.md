# TCP_NODELAY on the connections accepted by servers

## Problem

At 200 proxied messages per second, PFWD takes about 2 ms or about 6.5 ms to its response, depending on the state of the one connection from the proxy to the destination server. In the 6.5-ms state, 54% of the destination's responses (RRES) leave within 50 µs after the next forwarded command (RFWD) arrives, about 5 ms after their own command. Each response is one 16406-byte TLS record, smaller than the segment size of the connection. The accepted socket has no TCP_NODELAY, so the kernel holds a response until the previous response is acknowledged, and the proxy acknowledges it with its next command.

```mermaid
sequenceDiagram
  participant P as proxy
  participant D as destination
  P->>D: RFWD k, acknowledges RRES k-2
  D-->>P: RRES k-1, released by this acknowledgement
  Note over D: RRES k is ready 0.5 ms later and waits for the acknowledgement of RRES k-1
  P->>D: RFWD k+1, 5 ms later, acknowledges RRES k-1
  D-->>P: RRES k, 5 ms after RFWD k
```

## Decisions

- `runTransportServerSocketState_` sets `NoDelay` on each accepted socket before TLS setup, in the thread of the connection. This covers the TLS connections of the SMP, XFTP and NTF servers and of the remote control host.
- The connections of clients are unchanged: `Transport.Client` sets `NoDelay` only for clients with a certificate.

```mermaid
sequenceDiagram
  participant P as proxy
  participant D as destination, NoDelay
  P->>D: RFWD k
  D-->>P: RRES k, sent when ready
  P->>D: RFWD k+1
  D-->>P: RRES k+1, sent when ready
```

## Test

- Reduced build with all tests.
- Two c6i.2xlarge hosts, the proxy and the destination on one host: PFWD to its response at 200 messages per second and the proxied peak, 20 alternating runs each of this branch, master-914 84df07c6 and master 81da81c9, with a capture of the proxy-to-destination connection; direct messaging and XFTP small files, this branch against master-914.
