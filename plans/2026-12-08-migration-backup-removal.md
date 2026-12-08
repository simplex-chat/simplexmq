# Migration backup removed after the first successful start

Status: D1-D7 decided; simplexmq part implemented.
Decided by the owner: the database copy that migrations leave is deleted after the first successful start on the migrated database; the change is careful and surgical.
Code references: simplexmq master 475c496e; simplex-chat master 46bb3a71b.

## 1. Files named `<database>.bak` today

Producers:

| producer | file | when |
|---|---|---|
| simplexmq, migration backup | `<db>.bak` next to the database for `backupPath = Just ""`, `<dir>/<name>.bak` for `Just dir` (Store/SQLite.hs:94-97) | before up migrations of an existing database with MCYesUp, MCYesUpDown or MCConsole (Store/Migrations.hs:52-58), and before down migrations with MCYesUpDown or MCConsole (Store/Migrations.hs:61-65); never for a new database, a refusal or PostgreSQL (Store/Postgres.hs:54, `backup = Nothing`) |
| simplex-chat, storage encryption | `<db>.bak` (Archive.hs:167) | before `sqlCipherExport` re-keys the databases |
| simplex-chat, archive import | `<db>.bak` (Archive.hs:85) | before an imported archive replaces the databases |

Migration configurations:

| caller | `backupPath` | migration backup |
|---|---|---|
| apps, `chatMigrateInitKey` (Mobile.hs:350) | `Just ""` | `<prefix>_chat.db.bak`, `<prefix>_agent.db.bak` |
| Node.js and Python libraries, through `chat_migrate_init` and `chat_migrate_init_queue` (packages/simplex-chat-nodejs/src/core.ts:30-33, packages/simplex-chat-python/src/simplex_chat/core.py:162-164) to `chatMigrateInitKey` | `Just ""` | as the apps |
| CLI, `simplexChatCore` (Core.hs:59) | `--backup-directory`, default `""`; `--disable-backup` gives `Nothing` (Options/SQLite.hs:59-70) | as configured |
| directory service | its own schema: `Nothing` (Directory/Store/Migrate.hs:45); its chat database: the CLI option, through `simplexChatCore` (Directory/Service.hs:258) and `withChatStore` (Directory/Store/Migrate.hs:68-77) | as configured |
| store service | its own schema: `Nothing` (StoreService/Store/Migrate.hs:46); its chat database: the CLI option, through `simplexChatCore` (StoreService/Service.hs:319, StoreService/Options.hs:120-122) | as configured |

Removers:

| remover | files | when |
|---|---|---|
| core `deleteStorage` (Archive.hs:135) | `<db>.bak` | database deleted |
| Kotlin `deleteDatabaseBackups` (DatabaseView.kt:601-604) | `<prefix>_chat.db.bak`, `<prefix>_agent.db.bak` | at chat start when `shouldDeleteDatabaseBackups` is set (SimpleXAPI.kt:754-757), which a successful re-key sets (DatabaseEncryptionView.kt:451) |
| Kotlin `deleteChatDatabaseFilesAndState` (DatabaseView.kt:556) | both `.bak` | database deleted |
| iOS `deleteDatabaseBackups` (FileUtils.swift:207-211) | both `.bak` | at chat start when `shouldDeleteDatabaseBackupsDefault` is set (SimpleXAPI.swift:2486-2489, DatabaseView.swift:456-458), which a successful re-key sets (DatabaseEncryptionView.swift:157) |
| iOS `deleteAppDatabaseAndFiles` (FileUtils.swift:118-119) | both `.bak` | database deleted |

Readers:
- core `sqlCipherExport`: restores `<db>.bak` over the database when `moveExported` fails, in the same call (Archive.hs:164-168);
- after a failed re-key, both apps offer "Restore database backup" when both `.bak` files are newer than the re-key start (Kotlin DatabaseErrorView.kt:256-278; iOS DatabaseErrorView.swift:244-250, FileUtils.swift:181-197).

The migration backup has no reader in the apps.

## 2. Change

```mermaid
sequenceDiagram
  participant App
  participant Core as simplex-chat core
  participant MQ as simplexmq store
  App->>Core: chatMigrateInitKey
  Core->>MQ: createDBStore, chat and agent
  MQ->>MQ: <db>.bak copied, path kept on the store
  Core->>Core: controller created, flag set (Mobile.hs only)
  opt re-key or import while the chat is stopped
    Core->>MQ: forgetMigrationBackup, each store
    Core->>Core: own <db>.bak written
  end
  App->>Core: /_start
  Core->>Core: StartChat: checkStoreNotChanged, startChatController
  Core->>Core: flag taken; users read
  alt Right, non-empty
    Core->>MQ: removeMigrationBackup, each store
    MQ->>MQ: path taken and cleared, file removed; a failure logged
  else error or empty
    Core->>Core: warning logged, backups kept
  end
```

simplexmq:
- SQLite `DBStore`: field `dbMigrationBackup :: TVar (Maybe FilePath)`, `Nothing` at `connectSQLiteStore`.
- `migrateDBSchema`, `mkBackup`: after `copyFile` succeeds, the backup path is written to `dbMigrationBackup`.
- `removeMigrationBackup :: DBStore -> IO ()`, exported by Store/Interface for both backends:
  - SQLite: the path is taken from `dbMigrationBackup` and the field set to `Nothing` in one STM transaction, then the file at the taken path is removed; an exception of the removal is logged with `logWarn` and not rethrown, except an async cancellation (`catchOwn'`); a removal is logged with `logInfo`;
  - PostgreSQL: `pure ()`.
- `forgetMigrationBackup :: DBStore -> IO ()`, SQLite only, as Archive.hs is: `dbMigrationBackup` set to `Nothing`, the file kept.

simplex-chat, on master with simplex-chat#8484:
- `ChatController`: field `removeMigrationBackups :: TVar Bool`, `False` in `newChatController`.
- `chatMigrateInitKey` (Mobile.hs): sets it to `True` after ``ExceptT (initialize ...) `closeOnError` [chatStore, agentStore]`` returns the controller, outside it, so a failed start leaves it unset (D2).
- `StartChat` (Library/Commands.hs:616-619): inside `checkStoreNotChanged`, after `startChatController` returns, the flag is taken and set to `False` in one STM transaction; when it was `True`, the users are read with `withFastStore' getUsers`:
  - `Right` with a non-empty list: `removeMigrationBackup` for the chat store and the agent store (D3);
  - an error or an empty list: a warning is logged and both backups are kept (D6).
- `startChatController` itself is unchanged; its other caller, the CLI (Core.hs:97), never removes.
- `forgetMigrationBackup` on both stores (D4):
  - `sqlCipherExport`: inside `when (key /= key')` (Archive.hs:155), before `backup` (Archive.hs:158);
  - `importArchive`: before `backup` (Archive.hs:78). Both run only while the chat is stopped (`checkChatStopped`, Commands.hs:3917-3918), that is, between `chatMigrateInitKey` and the first start. After a successful re-key or import, `setStoreChanged` makes `StartChat` refuse on that controller (Commands.hs:619, 3925-3926); after one that throws after its backup, such as a re-key with a wrong current key, a later start on the same controller succeeds and finds no path.
- The CLI (Core.hs), the directory service and the store service never set the flag (D1).
- Apps are unchanged.

Removed: only the path that `mkBackup` wrote in the same process for the same store, at the first successful start of a controller made by `chatMigrateInitKey`, when no re-key or import ran on that controller. The re-key and import backups, other `.bak` files and any file left by earlier runs are never removed by this change.

## 3. Tests

simplexmq, tests/AgentTests/MigrationTests.hs, SQLite; `createStoreWithBackup` takes the backup path, and `createStore` calls it with `Nothing`:

| test | expected |
|---|---|
| up migration of an existing database with `Just ""` | `<db>.bak` exists after `createDBStore`; after `removeMigrationBackup`, it is absent, and the test's `<db>.exported` and `<db>.bak2` files remain |
| up migration with `Just ""`; the test deletes `<db>.bak`, then calls `removeMigrationBackup` | no exception; a second call after the test writes a new `<db>.bak` leaves that file |
| up migration with `Just dir` | `<dir>/<name>.bak` exists after `createDBStore` and is absent after `removeMigrationBackup`; a `<db>.bak` written by the test next to the database remains |
| no pending migration, a `<db>.bak` written by the test | `removeMigrationBackup` leaves it |
| up migration with `Just ""`, then `forgetMigrationBackup` | `removeMigrationBackup` leaves `<db>.bak` |
| refused migration (MCError) | `Left`; a `<db>.bak` written by the test remains, no backup created |
| new database | no `<db>.bak` |

simplex-chat, tests/MobileTests.hs:

| test | expected |
|---|---|
| chat and agent databases one migration behind, `chatMigrateInitKey` with "yesUp" | `Right`; both `.bak` exist until the first `/_start`, and neither after it |
| chat database one migration behind, agent database current, an agent `.bak` written by the test | `Right`; after the first start, the chat `.bak` is absent and the agent `.bak` remains |
| as the first, with the chat database's `users` table dropped, so `initialize` fails | `Left`; both `.bak` exist |
| as the first, then `/_db encryption` with a wrong current key before the first start, failing after its backup | the re-key fails; `/_start` succeeds; both `.bak` written by the re-key remain |
| as the first, then a column of `users` read by `userQuery` renamed with `/sql chat` before the first start, so the users read fails after it | `/_start` succeeds; both `.bak` remain |
| current databases and `.bak` files written by the test, as after a re-key | `Right`; after the start, both `.bak` remain |
| pending migration with "error" | refusal; no `.bak` |

Controls, each run once:
- removal tests on code without the removal, failing at the absence checks;
- keep tests after `forgetMigrationBackup` on code without it, failing at the presence checks.

## 4. Order of work

1. simplexmq pull request: the field, `removeMigrationBackup`, `forgetMigrationBackup`, tests.
2. simplex-chat pull request after its merge, after the VACUUM bump, on master with simplex-chat#8484: the bump, the flag, the `StartChat` removal, the `forgetMigrationBackup` calls, tests.

## 5. Decisions

| ID | decision |
|---|---|
| D1 | the CLI, the directory service and the store service are unchanged: their users choose the backup directory and can disable backups; the Node.js and Python libraries are included, as they start through `chatMigrateInitKey` (2026-12-08) |
| D2 | a file whose origin is not known is never removed: a migration backup left by a start that fails after its migration stays until the next migration replaces it, and is removed after that start (2026-12-08) |
| D3 | the backup is removed in the `StartChat` command, after the first successful `startChatController` of a controller made by `chatMigrateInitKey`, not at controller creation (2026-12-08) |
| D4 | a re-key or an import calls `forgetMigrationBackup` on both stores before it writes its backup (2026-12-08) |
| D5 | a removal failure is logged and not rethrown; an async cancellation is rethrown (`catchOwn'`) (2026-12-08) |
| D6 | the removal runs only when the users read after `startChatController` returns `Right` with a non-empty list; otherwise a warning is logged and the backups are kept (2026-12-08) |
| D7 | the flag is a `TVar Bool` on `ChatController` and the path a field of `DBStore`, not a `MigrationConfig` or `DBOpts` value (2026-12-08) |

The pull request description names the case of D2: a start that fails or is stopped after its migration, such as an app ended during VACUUM, which VACUUM with temp_store FILE makes rare.
