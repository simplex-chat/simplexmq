# OpenSSL usable at exit

## Problem

A process that exits while other threads write to a SQLCipher store can crash: in 300 exits of a GHC program with 2–8 threads writing through keyed connections, 10 crashed in OpenSSL's random number lock, which OpenSSL's cleanup at exit had released.

## Decisions

- cabal.project: direct-sqlcipher at 4cd53db5, simplex-chat/direct-sqlcipher#6 merged: master 2330df3d with a constructor that makes the first OpenSSL initialisation with `OPENSSL_INIT_NO_ATEXIT`, so OpenSSL registers no cleanup at exit, and the amalgamation check of #7.
- protocol/crypto-registry.md: the pin of direct-sqlcipher.
- Unchanged: SQLCipher 4.5.2 on SQLite 3.39.2, the code, the bound `direct-sqlcipher ==2.3.*` and the cipher settings.

```mermaid
flowchart LR
  S[simplexmq] --> D[direct-sqlcipher 4cd53db5]
  D --> C[SQLCipher 4.5.2]
  D --> O[OpenSSL: no cleanup at exit]
```

## Tests

- Reduced build with all tests.
- In direct-sqlcipher: its tests, plain and with OpenSSL; 300 exits with writing threads, with and without the constructor.
