# VACUUM after up migrations on SQLite

Status: measured; VACUUM gives a gain by D1 and is kept, with temp_store FILE (D4).
Code references: master 85d0202d; simplex-chat #8331 at 57e484890.

## 1. Current behaviour

- `run` (src/Simplex/Messaging/Agent/Store/SQLite/Migrations.hs:44-48): after up migrations, `VACUUM` once when `vacuum` is set.
- `vacuum` is set by simplex-chat:
  - apps: always (`mobileDbOpts`, Options/SQLite.hs:107);
  - CLI: unless `--disable-vacuum` (Options/SQLite.hs:48-56).
- Every connection sets `PRAGMA auto_vacuum = FULL` (`connectDB`, src/Simplex/Messaging/Agent/Store/SQLite.hs:126). The mode applies to a new database, or after a VACUUM.
- simplex-chat #8331 at 1,000,000 items, desktop:
  - up text: 14.5-15.3 s;
  - VACUUM: 46.6-54.4 s;
  - file size after the migration equals the size after VACUUM in that measurement; in section 3, the databases built by inserts and not vacuumed before the migration are 6.7-7.2% smaller after VACUUM, as their indexes are repacked.
- Builds with an encryption flag of direct-sqlcipher (`commoncrypto`, `openssl` or `tomcrypt`): `SQLITE_TEMP_STORE=2` (direct-sqlcipher.cabal:88-89), and the temporary database of VACUUM is kept in memory.

```mermaid
flowchart LR
  U["up migrations<br>one transaction each"] --> V{"vacuum set"}
  V -->|yes| X["VACUUM"]
  V -->|no| E["store opened"]
  X --> E
```

## 2. Decisions

| ID | decision |
|---|---|
| D1 | VACUUM gives nothing when, in both measured databases, no read is faster after it by more than 20% and 2 ms, warm or cold, and the file shrinks by at most 1% |
| D2 | VACUUM is kept for a database whose `auto_vacuum` is not FULL |
| D3 | an aged database is measured with the fresh one |
| D4 | VACUUM is kept and runs with temp_store FILE; temp_store is set back to DEFAULT after it, the value of `connectDB` (2026-12-08) |
| D5 | VACUUM with FILE that fails is repeated with temp_store DEFAULT (2026-12-08) |
| D6, proposed | `createDBStore` of SQLite sets `SQLITE_TMPDIR` to the directory of the database, before its connection, when neither `SQLITE_TMPDIR` nor `TMPDIR` is set; it replaces the Mobile.hs change of D5 |

## 3. Measurement

Fork-only workflow `vacuum-probe` in evgeny-simplex/simplex-chat, branch `ep/vacuum-probe`, on ubuntu-24.04 with SQLite 3.45.1.
Data and statements: `gen_data.py` and `catalog.json` of simplex-chat 0ad0ac98f, the probe of #8331.

```mermaid
flowchart LR
  G["gen_data.py, seed 8314<br>1,000,000 items"] --> F["fresh database"]
  F --> A["aged database"]
  F --> M1["up text of 20261124_chat_list_indexes"]
  A --> M2["up text of 20261124_chat_list_indexes"]
  M1 --> S1["migrated"]
  M2 --> S1a["migrated"]
  S1 --> V1["VACUUM"] --> S2["vacuumed"]
  S1a --> V2["VACUUM"] --> S2a["vacuumed"]
```

Databases:

| database | content |
|---|---|
| fresh | the generated data in the SQLite schema of simplex-chat master c98fb47 |
| aged | fresh, then the oldest 300,000 items deleted and 300,000 items inserted, in transactions of 1,000 |

Connection settings, as `connectDB`:
- busy_timeout 100
- foreign_keys ON
- secure_delete ON
- auto_vacuum FULL
- temp_store MEMORY, as `SQLITE_TEMP_STORE=2`

Metrics, for each database, migrated and vacuumed:

| metric | source |
|---|---|
| file bytes | file size |
| page_count | `PRAGMA page_count` |
| free pages | `PRAGMA freelist_count` |
| unused bytes share | `dbstat`, `SUM(unused) / SUM(pgsize)`, for `chat_items` and each of its indexes |
| leaf order | `dbstat` in `path` order: share of leaf pages followed by the next page, pointer-map pages skipped |
| read times | the SQLite read texts of `catalog.json`: warm medians of 15 (5 above 1 s), S1 and S2 alternated; cold medians of 3 after `vm.drop_caches=3`, for the reads of the #8331 table |
| rows | digest of each read, equal in both states |
| VACUUM time and peak memory | a process that runs only VACUUM, temp_store MEMORY and FILE: wall clock and max RSS |

Results: run https://github.com/evgeny-simplex/simplex-chat/actions/runs/48014968641, probe 4267325b1, 1,000,000 items, SQLite 3.45.1.

| metric | fresh, migrated | fresh, vacuumed | aged, migrated | aged, vacuumed |
|---|---|---|---|---|
| file bytes | 1,623,003,136 | 1,513,816,064 | 1,627,516,928 | 1,509,769,216 |
| free pages | 0 | 0 | 0 | 0 |
| unused share, all btrees | 0.092 | 0.026 | 0.097 | 0.026 |
| unused share, `chat_items` | 0.073 | 0.073 | 0.073 | 0.073 |
| `chat_items` leaves followed by the next page | 0.103 | 0.998 | 0.073 | 0.997 |

| step | fresh | aged |
|---|---|---|
| up text | 4.9 s | 4.6 s |
| VACUUM, temp_store MEMORY | 15.6 s, max RSS 1,576 MB | 15.5 s, max RSS 1,571 MB |
| VACUUM, temp_store FILE | 19.5 s, max RSS 28 MB | 19.4 s, max RSS 28 MB |

Reads, ms, migrated → vacuumed, fresh database; the aged database within 10% of these, except the cold pages of group 17, 0.47-0.58 → 0.57-0.61:

| read | warm | cold |
|---|---|---|
| users list, contacts count | 1.07 → 1.07 | 35.0 → 2.9 |
| users list, groups count | 2.15 → 2.14 | 20.6 → 3.6 |
| users list, silent count | 0.77 → 0.77 | 7.8 → 2.4 |
| direct chat list, all chats | 0.85 → 0.83 | 32.9 → 25.0 |
| group chat list, all chats | 5.91 → 5.82 | 69.9 → 42.9 |
| first unread lookup, `GROUP BY user_id` | 1.87 → 1.86 | 19.8 → 2.7 |
| message search, last 100 | 1,319 → 1,209 | 10,087 → 1,605 |
| message search, 100 after the middle item | 698 → 658 | 5,832 → 932 |
| pages of group 17, three reads | 0.03 → 0.03 | 0.58-0.63 → 0.50-0.60 |

- Warm reads: none faster by more than 20%.
- Rows equal in both states for every read.
- D1: 12 gains in each database, the file shrink and 11 cold reads. VACUUM is kept.

## 4. Change (D4)

At 1,000,000 items, VACUUM with temp_store MEMORY: 15.6 s, max RSS 1,576 MB; with temp_store FILE: 19.5 s, max RSS 28 MB (section 3).

```mermaid
flowchart LR
  U["up migrations"] --> V{"vacuum set"}
  V -->|no| E["store opened"]
  V -->|yes| F["PRAGMA temp_store = FILE<br>VACUUM"]
  F -->|ok| S["PRAGMA temp_store = DEFAULT"]
  F -->|SQLError| M["PRAGMA temp_store = DEFAULT<br>VACUUM"] --> S
  S --> E
```

- `run`, branch `MTRUp`: VACUUM with `PRAGMA temp_store = FILE`. When it fails with an SQLError, the error is logged as a warning, temp_store is set to DEFAULT and VACUUM runs again (D5). temp_store is set to DEFAULT after VACUUM in every case: `connectDB` leaves it at DEFAULT, 0, and the compile-time `SQLITE_TEMP_STORE` applies.
- VACUUM with FILE needs free space of about the size of the database in the temporary directory; without it, VACUUM fails with `SQLITE_FULL` and runs again with temp_store DEFAULT.
- The temporary database of VACUUM is attached without a key, so SQLCipher encrypts it with the key of the main database (ATTACH, direct-sqlcipher cbits/sqlite3.c:119656-119664).
- Temporary file directory, in SQLite's order (cbits/sqlite3.c:41379-41417): `sqlite3_temp_directory`, `SQLITE_TMPDIR`, `TMPDIR`, /var/tmp, /usr/tmp, /tmp, the current directory. `SQLITE_TMPDIR` and `TMPDIR` are read once, at the first database open of the process (`unixTempFileInit` in `sqlite3_os_init`, cbits/sqlite3.c:41391-41394, 43644).
- Android sets `TMPDIR` for app processes from Android 13 (ActivityThread, android13-release); android12L-release sets only `java.io.tmpdir`. Without `TMPDIR`, no directory of SQLite's list is writable for an app: VACUUM with FILE fails with `SQLITE_IOERR_GETTEMPPATH` once the temporary database needs a file, beyond its page cache, and the repeated VACUUM keeps the memory use of today.
- D6: `createDBStore` of SQLite sets `SQLITE_TMPDIR` to the directory of the database,
  before its connection, when neither `SQLITE_TMPDIR` nor `TMPDIR` is set.
  - In the apps, the libraries and the CLI, the first `createDBStore` of a process opens SQLite's first connection,
    so `sqlite3_os_init` reads the value; a later call changes nothing that SQLite reads.
  - The core sets the variable itself, so the libc that SQLite uses sees it;
    an app that sets `TMPDIR` before it loads the core is not seen by a core that runs under ARM translation
    (section 6).
  - Cost: the environment is process-wide; while `setenv` runs, another thread of the process that reads
    the environment (`getenv` in any library) can read a changed or freed environment;
    it runs only while neither variable is set, at most at the first opens of a process.
  - iOS and Android 13 and later set `TMPDIR`, so they are unchanged;
    on Linux desktop and the CLI without `TMPDIR`, the temporary file of VACUUM is beside the database;
    on Windows, SQLite reads neither variable (cbits/sqlite3.c:48434-48440, Cygwin builds only),
    so the `setenv` has no effect there.
- Test, tests/AgentTests/MigrationTests.hs, SQLite: a database created without `auto_vacuum = FULL`, with free pages, is in mode 1 without free pages after up migrations, and `temp_store` of the store's connection is 0, as before. Its VACUUM opens no temporary file, as the temporary database stays within its page cache, so the test guards only that VACUUM runs and that temp_store is DEFAULT after it; the effect of FILE is shown by the measurement of section 3.
- The repeated VACUUM is not tested: SQLite skips a temporary directory that is not writable and takes the first writable directory of its list (/var/tmp in the CI container); the one setting a test could change, `sqlite3_temp_directory` (`PRAGMA temp_store_directory`), refuses a directory that is not writable (cbits/sqlite3.c:138015-138021) and is a process-wide value that SQLite allows to change only while no other thread uses SQLite, while the tests run in parallel.
- Test of D6, run alone in the `sequential` group of tests/Test.hs, as the environment is process-wide:
  with neither variable set, `createDBStore` sets `SQLITE_TMPDIR` to the database directory;
  with either set, both are unchanged; the environment is restored after the test.
- simplex-chat: `cabal.project` and `scripts/nix/sha256map.nix` after the merge.

## 5. Order of work

1. This plan.
2. The `vacuum-probe` run; its results in section 3.
3. The change of section 4 in simplexmq.
4. simplex-chat: the bump.
5. D6 in simplexmq, then the simplex-chat bump.

## 6. First start after the update on Android

The start measurement of the android-perf workflow: an emulator of API 30, armeabi-v7a, 2048 MB, which runs the
32-bit core under ARM translation; a chat database of 1,000,000 messages (1.55 GB) from master c98fb47cb, updated to
master d57f346560, whose migration `20261124_chat_list_indexes` runs on the first start.

| build | `SQLITE_TMPDIR`, `TMPDIR` seen by the core | first start | chat database after |
|---|---|---|---|
| master d57f346560 | not printed | ended by an out-of-memory abort in VACUUM, 115.8 s after the open began | 1,530,085,376 bytes |
| the app sets `TMPDIR` to its cache directory | `[Nothing,Nothing]` | ended as above, 115.8 s after the open began | 1,530,085,376 bytes |
| `PRAGMA temp_store_directory` with a lock (simplexmq #2135) | not printed | migrated and vacuumed in 155.6 s | 1,467,543,552 bytes |
| D6 | 1st open `[Nothing,Nothing]`, 2nd open `[Just "/data/user/0/chat.simplex.app",Nothing]` | migrated and vacuumed in 154.3 s | 1,467,535,360 bytes |

- The first measurement, without the marker: https://github.com/evgeny-simplex/simplex-chat/actions/runs/48198073374
- The second measurement, with the marker: https://github.com/evgeny-simplex/simplex-chat/actions/runs/48228413270
- The app opens the database twice at the first start: with "error", which refuses the migration, then with "yesUp".
- After an abort, the next start finds no migration to apply, and VACUUM does not run.
