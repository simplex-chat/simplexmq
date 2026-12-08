# Old generation collected at 1.5 times its live data in servers

## Problem

The SMP server built with GHC 9.14 delays messages twice as long as the server built with GHC 9.6.3 when the old generation is collected. At 500 messages per second to 50,000 queues with the memory store and the released options `+RTS -N -RTS`, the longest steady delivery latencies of 3 runs per build are:

| build | p99.9 | maximum | gen-1 GC pause, median |
|---|---|---|---|
| GHC 9.6.3, master 58b9ad47 | 0.62 s | 0.77 s | 0.52 s |
| GHC 9.14.1, master-914 dd3dfabf | 1.24 s | 1.52 s | 1.06 s |
| GHC 9.14.2, master-914 dd3dfabf | 1.41 s | 1.67 s | 1.15 s |

## Decisions

- `"-with-rtsopts=-F1.5"` is added to `ghc-options` of the executables `smp-server` and `xftp-server`.
- The RTS reads these options before `GHCRTS` and the command line, so `+RTS -N -RTS` of the systemd units and Docker entrypoints is unchanged, and an `-F` given there replaces `-F1.5`.

```mermaid
flowchart LR
  A["major GC: live data L"] --> B["old generation limit F x L, F = 1.5"]
  B --> C["minor GCs promote data to the old generation"]
  C -->|"old generation larger than F x L"| A
```

## Test

- `smp-server +RTS --info -RTS` and `xftp-server +RTS --info -RTS` print `-F1.5` in "Flag -with-rtsopts".
- Two c6i.2xlarge hosts, server and load client, the load of the table above: the GHC 9.14.1 and 9.14.2 servers of this branch, started with `+RTS -N -RTS`, against the GHC 9.6.3 server: delivery latency, gen-1 GC pauses, CPU, peak throughput and memory.
