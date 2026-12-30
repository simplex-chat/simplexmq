# libntruprime at -O3

## Problem

In the cores built with gcc (the Linux CLI and desktop), sntrup761 takes 6.7 ms of CPU per message on each side, 44% of the CPU of a received message on x86-64. Its C files are compiled at -O2, where gcc 13 does not vectorise their loops.

## Decisions

- The C files of libntruprime, without cbits/sntrup761.c, are in the internal library `ntruprime` with `cc-options: -fwrapv`, and `-O3` under `if os(linux)`; the main library depends on it. Cabal passes its own `-O2` before `cc-options`, so `-O3` is the last optimisation option of the C compiler.
- Cabal's OS of the Android cores is `android`, of the iOS and macOS cores `osx`, of the Windows cores `windows`: these cores keep libntruprime's -O2.
- cbits/sntrup761.c, which includes the KEM of libntruprime, stays in the main library at -O2, with the include directories it needs.
- scripts/ci/sntrup761-c.sh reads the unconditional fields of every stanza that starts with `library`, so the C check of the fixtures compiles the sources of both libraries at -O2.

## Measurements

Key pair, encapsulation and decapsulation of bench.c, 100 iterations:

| compiler | CPU | -O2 | -O3 |
|---|---|---:|---:|
| gcc 13.3 | x86-64, Xeon 8375C | 6.7 ms | 1.5 ms |
| gcc 13.3 | arm64, Neoverse-N2 | 4.4 ms | 1.7 ms |
| gcc 11.4 | x86-64, Xeon Platinum 8573C | 6.3 ms | 3.4 ms |
| gcc 11.4 | arm64, CPU part 0xd84 | 4.1–4.2 ms | 1.9 ms |
| clang 18.1 | x86-64, Xeon 8375C | 2.6 ms | 2.6 ms |
| clang 11, 12 and 14 | arm64, Neoverse-N2 | 3.1–3.4 ms | 3.1–3.4 ms |

The Android, iOS, macOS and Windows cores are built with clang and keep -O2; the Linux CLI and desktop cores are built with gcc: gcc 11.4 in the Ubuntu 22.04 builds, the AppImage included, and gcc 13.3 in the Ubuntu 24.04 builds.

## Constant-time checks

libntruprime's tests of the 24 primitives that sntrup761 uses, conventional and with valgrind (branch conditions and memory addresses independent of secrets), pass at -O2 and -O3 with gcc 13.3 and clang 18.1 on x86-64 and with gcc 13.3 and clang 14 on arm64 ([fork run](https://github.com/evgeny-simplex/simplexmq/actions/runs/52601239015) for arm64), and with gcc 11.4 in Ubuntu 22.04 on x86-64 and arm64 ([fork run](https://github.com/evgeny-simplex/simplexmq/actions/runs/52663791007)).

## Test

- Reduced build with `/Core tests/Encryption tests/`, which contains the sntrup761 tests.
- The object of core_invsntrup761.c, built by Cabal, compared with one built at -O2; the time of the key pair with the objects of the build.
