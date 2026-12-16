# Windows builds with GHC 9.14.2

## Problem

On Windows, GHC 9.14.2 stops at the first Template Haskell splice of a package that depends on simplexmq, such as `Simplex.Chat.Badges` of simplex-chat:

```
ghc-9.14.2.exe: internal error: linker: trying to link COMMON symbols __blst_platform_cap with incompatible sizes: previous size 0, new size 4
```

To run a splice, GHC loads the objects of simplexmq with its RTS linker. blst defines `__blst_platform_cap` in src/cpuid.c, which src/server.c includes, and declares it as a COMMON symbol of 4 bytes in its COFF assembly, which build/assembly.S includes. The RTS linker of GHC 9.14.2 enters a defined symbol with size 0, and stops at a COMMON symbol of a larger size with the same name (rts/linker/PEi386.c, GHC issue 27420). The RTS linker of GHC 9.14.1 allocates every COMMON symbol anew.

## Decisions

- simplexmq.cabal, on Windows: `cc-options: -D__BLST_NO_CPUID__`. server.c then omits cpuid.c, and the COMMON symbol of the assembly is the only one; it is zero, so the assembly takes the paths for CPUs without ADX and SHA extensions.
- Other platforms: unchanged.

```mermaid
flowchart LR
  S["server.o<br>__blst_platform_cap, defined"] --> L["RTS linker of GHC 9.14.2"]
  A["assembly.o<br>__blst_platform_cap, COMMON, 4 bytes"] --> L
  L -->|"both"| E["internal error"]
  L -->|"COMMON only, -D__BLST_NO_CPUID__"| B["allocated, 4 bytes"]
```

## Tests

- simplex-chat CI on Windows (windows-latest, `cabal build --enable-tests`), with this commit pinned.
- simplex-chat's `/Supporter badges/` tests on Windows.
