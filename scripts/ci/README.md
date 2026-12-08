# CI on GitHub's runners

## Builds

`build.yml` runs one of two builds:

| Trigger | Build | Jobs |
|---|---|---|
| a push to a draft pull request<br>a manual run (workflow_dispatch)<br>a push to master or stable in a fork | reduced | build-reduced: 2 entries, ubuntu-24.04 x86-64, GHC 9.6.3, at -O0 (-O2 on pushes), without the standard build |
| a pull request marked ready for review, and later pushes to it<br>a merge queue run (merge_group)<br>a push to master or stable in simplex-chat/simplexmq<br>a push of a v* tag | full | build: 6 entries (GHC 8.10.7 and 9.6.3, x86-64 and aarch64), at -O0 on pull requests and -O2 on pushes |

Both builds also run maybe-release, resolver (python), sntrup761-c and libntruprime-tarball (section "libntruprime files"). Each entry checks the files of cbits/libntruprime against cbits/libntruprime/SOURCE before it builds, in step "Check libntruprime files" (section "libntruprime files"). Tests run on the x86-64 entries, after xftp-web is built with Node.js 22 (`npm install`, `npm run build`) for the XFTP Web Client tests. The aarch64 entries of the full build run `/Core tests/Encryption tests/sntrup761/` only, in step "Test sntrup761 on aarch64", because the cryptoint headers of libntruprime contain aarch64 assembly. In both builds, the ubuntu-24.04 x86-64 entry named "PostgreSQL agent store" builds and runs only the tests built with `-fclient_postgres -fslow_servers` (agent with the PostgreSQL store, and XFTP servers that delay responses for the slow-server test, which the other builds skip), in the build directory dist-client-postgres, in step "Test with PostgreSQL agent store", in parallel with the other entries; its build directory has its own cache key. After the tests, step "Check generated files" fails if a test changed a tracked file: the schema dump and query plan tests overwrite their files, so a stale file fails here even when the test passes on retry. The reduced build restores the -O0 build caches saved by master pushes; the Docker image cache is tagged by ISO week, so the first run of a week rebuilds the image.

## Required check

all-ok runs last in every run and fails when a job it needs failed or was cancelled; a skipped job passes. It is the one check that branch protection requires, and a protected branch merges pull requests through its merge queue, which runs the full build on the pull request merged with the branch. all-ok needs every job of build.yml, and fails when one is missing from its needs.

## Test selection

- Draft pull request: a fenced block with the info string `ci-tests` in the description, one hspec match pattern per line. The block is read at each push; an edit applies from the next push.
- Manual run: input `tests`, one pattern per line.
- `/` runs all tests. With no pattern, a reduced build runs no tests. A full build runs all tests and ignores the selection.
- Each pattern is passed as `-m <pattern>`. With at least one pattern, `--fail-on=empty` is added, so a pattern that matches nothing fails the run.
- A pattern matches the item path `/group/subgroup/item/` as a substring. Group names are the `describe` names in tests/Test.hs.

Example block:

````
```ci-tests
/Core tests/Encoding tests/
SMP proxy
```
````

## Manual run

```sh
curl -fsS -X POST \
  -H "Authorization: Bearer $GH_TOKEN" \
  -H "Accept: application/vnd.github+json" \
  https://api.github.com/repos/<owner>/simplexmq/actions/workflows/build.yml/dispatches \
  -d '{"ref": "<branch>", "inputs": {"tests": "/Core tests/Encoding tests/\nSMP proxy"}}'
```

A manual run starts on a branch; a release is retried by re-running the jobs of its tag push.

## Local run

scripts/ci/run-tests.sh runs the selection as in CI: it appends the patterns of `TESTS` to the test command.

```sh
cabal build --enable-tests --ghc-options=-O0 simplexmq-test
TESTS='/Core tests/Encoding tests/' scripts/ci/run-tests.sh "$(cabal list-bin simplexmq-test --ghc-options=-O0)"
```

## libntruprime files

scripts/libntruprime.sh without arguments checks the files of cbits/libntruprime against cbits/libntruprime/SOURCE, offline: the SHA-256 of each listed file, and that the directory holds no other file. Each entry of build.yml runs it.

Job libntruprime-tarball of build.yml compares cbits/libntruprime/SOURCE and scripts/libntruprime.sh with the base of the run: the pull request's base, the merge queue's base, or the commit before a push. When either changed, or when the run has no such base, as a manual run and a tag push, it runs scripts/libntruprime.sh with the version and SHA-256 of SOURCE, which downloads the release tarball and replaces the files, and fails when a file differs from the committed one. all-ok requires it.

Job sntrup761-c of build.yml runs scripts/ci/sntrup761-c.sh, which compiles tests/cbits/sntrup761_fixtures.c with cbits/simplex_sntrup761.c, the libntruprime code and libbbs's SHAKE256 and SHA-256, in two entries: x86-64 and i686 (`gcc -m32`, with gcc-multilib), and armv7 as Arm code and as Thumb code (`arm-linux-gnueabihf-gcc -march=armv7-a+fp` with `-marm` and with `-mthumb`, run with qemu-arm), as apt-get does not install gcc-multilib and the Arm cross compiler together. Each program regenerates tests/fixtures/sntrup761/hashes.rsp and full.rsp and fails when a byte differs. The Arm build compiles the 32-bit Arm assembly of cryptoint, the Thumb build its C code. SHA-512 inside the KEM is libntruprime's portable code (`crypto_hash/sha512/ref`, `crypto_hashblocks/sha512/compact`) in place of OpenSSL, through the headers in tests/cbits. A run of the Haskell test suite on these targets would need a 32-bit GHC and all Haskell dependencies built for it.
