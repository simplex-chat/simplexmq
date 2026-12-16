# `/sql` without a libffi closure

## Problem

With the GHC 9.14 core that Nix builds for iOS, `/sql chat` and `/sql agent` in the chat console stop the app:

```
Assertion failed: (trampoline_handle), function ffi_trampoline_table_alloc_block_invoke, file closures.c, line 258.
```

- `execSQL` (src/Simplex/Messaging/Agent/Store/SQLite.hs) calls `execWithCallback` of direct-sqlcipher. It makes a C function of the Haskell callback with `foreign import ccall "wrapper"` (`mkCExecCallback`), which the RTS on aarch64 allocates with libffi: `createAdjustor`, then `ffi_closure_alloc`.
- The libffi of this core, Apple's libffi-40 from Nix, opens its trampolines at the path of the build machine, `/nix/store/…-libffi-40/lib/libffi-trampolines.dylib`, and asserts when the file is absent.
- In the iOS and Android cores of simplex-chat master-914, `execSQL` is the only app code that reaches a `wrapper` function.

With any core, also the GHC 9.6.3 cores of the released apps, `/sql` with a value that is not UTF-8, such as a key or an ID in a BLOB column, ends the app process:

- `execWithCallback` returns texts decoded on use, with a handler that throws `DecodeError`.
- The texts are first used when `chat_send_cmd_retry`, which the apps call, encodes the response, outside the exception handler of the command. GHC wraps each `foreign export` in `runIO`, which reports the exception and exits with code 1.

## Decisions

- `execSQL` passes to `sqlite3_exec` a static C function, `simplex_add_sql_result_row` (`foreign export`), and a stable pointer to the list of rows, as `connectDB` registers `simplex_xor_md5_combine`.
- The rows of UTF-8 text are as before: the column names of the first row, then the values of each row, joined with `|`, NULL as an empty string. Text is decoded with `safeDecodeUtf8`, which replaces bytes that are not UTF-8 with `?`.
- An error is an `SQLError` with the code and the message of SQLite; its context is `execSQL "<query>"`.

```mermaid
flowchart LR
  E["execSQL"] -->|before| W["execWithCallback<br>mkCExecCallback"] --> A["createAdjustor<br>ffi_closure_alloc"] --> X["assertion in the Nix iOS core"]
  W --> D["texts decoded on use"] --> Y["DecodeError in chat_send_cmd_retry<br>runIO: exit 1"]
  E -->|after| S["sqlite3_exec<br>simplex_add_sql_result_row<br>stable pointer to the rows"] --> R["rows<br>? for bytes that are not UTF-8"]
```

## Tests

- `/SQLite store/execSQL/`: column names and rows with NULL and non-ASCII text, several statements, a statement without rows, a syntax error, a value that is not UTF-8.
- simplex-chat, with this commit pinned: `/SimpleX Directory service bot/should suspend and resume group, send message to owner/`, which sends `/sql chat UPDATE …`.
- The iOS app in the simulator, chat console: `/sql chat` and `/sql agent` with a count, then `/sql chat select x'ff' as b`, with the Nix core that pins this commit, with the Nix core of simplex-chat master-914, and with the core of master-914 built with cabal, whose libffi allocates closures with `vm_remap`, as the libffi of the GHC 9.6.3 Nix core does.
