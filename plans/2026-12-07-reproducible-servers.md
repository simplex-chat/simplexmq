# Server binaries identical across machines with GHC 9.14

## Problem

Built with GHC 9.14.1 by the release method (build.yml, Dockerfile.build), smp-server and xftp-server differ between machines whose file systems list directories in different orders: on a machine other than the release runner, scripts/simplexmq-reproduce-builds.sh, the procedure of docs/REPRODUCE.md of simplex-chat, prints "sha256sum hash doesn't match" for them.

GHC 9.14.1 links the packages of an executable in the order of the unique numbers of their unit ids (`nonDetKeysUniqMap`, compiler/GHC/Unit/State.hs:1682). A unique number is the next value of a counter when GHC first interns a name (compiler/GHC/Data/FastString.hs:477-492), and GHC interns unit ids as it converts the units read from package.cache (compiler/GHC/Unit/State.hs:792, compiler/GHC/Unit/Info.hs:84). `ghc-pkg recache`, which GHC's installation and cabal's store registrations run, writes package.cache in the order of `getDirectoryContents` (utils/ghc-pkg/Main.hs:877, 940, 950, 1519-1524); on ext4 this order depends on the directory hash seed of the file system. GHC 9.6.3 sorts these packages by name (`Map Unit` with `stableUnitCmp`, compiler/GHC/Unit/State.hs:1667, compiler/GHC/Unit/Types.hs:336-350); GHC master sorts them again (ghc/ghc@a8aa18688d2a, GHC #26838), without a 9.14 backport.

## Decisions

- Dockerfile.build compiles readdir-sorted.so before GHC is installed and sets `LD_PRELOAD` to it: in every process of the image, `readdir` returns the entries of a directory in name order.
- `readdir` reads the whole directory at its first call, sorts the entries by name and returns them one by one; `closedir` and `rewinddir` discard them.
- GHC's installation and cabal's store registrations write package.cache in name order on every machine.
- build.yml, scripts/simplexmq-reproduce-builds.sh, the code, cabal.project and the build commands: unchanged.

```mermaid
flowchart LR
  D["Dockerfile.build<br>LD_PRELOAD=readdir-sorted.so"] --> I["ghcup installs GHC<br>ghc-pkg recache --global"]
  D --> B["cabal build<br>ghc-pkg recache --package-db=store"]
  I --> C["package.cache in name order"]
  B --> C
  C --> L["GHC: same link order on every machine"]
```

## Tests

- The release steps of build.yml once per file system, with Docker's storage, the cabal directory and the project on ext4 with hash seed A or B, or on the runner's own disk, on separate runners: the six release binaries of GHC 9.14.1 before and after this change, and of GHC 9.6.3 (master), for Ubuntu 24.04 on x86-64; after this change also for Ubuntu 22.04 on x86-64 and for both on aarch64.
- The reduced build of this branch.
