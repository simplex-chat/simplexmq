# VACUUM after up migrations on SQLite

Status: measurement; the change of section 4 follows its result.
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
  - file size after the migration equals the size after VACUUM.
- iOS builds: `SQLITE_TEMP_STORE=2` (direct-sqlcipher, `commoncrypto` flag): the temporary database of VACUUM is kept in memory.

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

## 4. Change, when D1 holds

```mermaid
flowchart LR
  U["up migrations"] --> V{"vacuum set"}
  V -->|no| E["store opened"]
  V -->|yes| P{"PRAGMA auto_vacuum"}
  P -->|"1, FULL"| E
  P -->|"0 or 2"| X["VACUUM<br>the mode becomes FULL"] --> E
```

- `run`, branch `MTRUp`: VACUUM only when `vacuum` is set and `PRAGMA auto_vacuum` is not 1 (D2).
- Tests, tests/AgentTests/MigrationTests.hs, SQLite:
  - a database created without `auto_vacuum = FULL` is in mode 1 after up migrations;
  - a database in mode 1 is not vacuumed after up migrations.
- simplex-chat: `cabal.project` and `scripts/nix/sha256map.nix` after the merge.

## 5. Order of work

1. This plan.
2. The `vacuum-probe` run; its results in section 3.
3. The change of section 4 when D1 holds; otherwise the results alone.
