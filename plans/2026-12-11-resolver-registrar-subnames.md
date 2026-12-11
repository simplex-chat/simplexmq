# Subnames resolved through the subname registrar

Code references: master aaa6c948.

## Problem

Subnames are created and listed through the subname registrar (`createSubname`, `getChildren`). The resolver also answers a subname whose registry node is owned by the holder of the name above it, and such a subname is not in the list of the names app.

## Decisions

- `record_owner` (scripts/resolver/service/snrc-resolve.py) answers a subname only when it is owned in the registry by the subname registrar that the registrar's `subnameHook()` names, and that registrar's `ownerOf` names a holder. The record's `owner` is that holder.
- The branch that answers a subnode owned by the 2LD's holder is removed, with the read of the 2LD's owner in `record_owner` and in the first round of reads (`lookup_reads`).
- scripts/resolver/README.md states the rule.

```mermaid
flowchart TD
  Q["subname query"] --> O{"registry owner of the node"}
  O -->|zero| U["not registered"]
  O -->|"subnameHook()"| H{"ownerOf of the node"}
  O -->|any other address| U
  H -->|zero, or reverted| U
  H -->|holder| R["registered, owner = holder"]
```

## Test

- `RegistrationV2Tests`: `/resolve` answers 404 `unregistered` for a subnode that the 2LD's holder owns in the registry.
- `RegistrationV2Tests`: the subname that reports its parent's dates is held by the subname registrar.
