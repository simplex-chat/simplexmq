# CI on GitHub's runners

## Builds

`build.yml` runs one of two builds:

| Trigger | Build | Jobs |
|---|---|---|
| a push to a draft pull request<br>a manual run (workflow_dispatch)<br>a push to master or stable in a fork | reduced | build-reduced: 2 entries, ubuntu-24.04 x86-64, GHC 9.6.3, at -O0 (-O2 on pushes), without the standard build |
| a pull request marked ready for review, and later pushes to it<br>a merge queue run (merge_group)<br>a push to master or stable in simplex-chat/simplexmq<br>a push of a v* tag | full | build: 6 entries (GHC 8.10.7 and 9.6.3, x86-64 and aarch64), at -O0 on pull requests and -O2 on pushes |

Both builds also run maybe-release and resolver (python). Tests run on every entry, x86-64 and aarch64, after xftp-web is built with Node.js 22 (`npm install`, `npm run build`) for the XFTP Web Client tests. In both builds, the ubuntu-24.04 x86-64 entry named "PostgreSQL agent store" builds and runs only the tests built with `-fclient_postgres -fslow_servers` (agent with the PostgreSQL store, and XFTP servers that delay responses for the slow-server test, which the other builds skip), in the build directory dist-client-postgres, in step "Test with PostgreSQL agent store", in parallel with the other entries; its build directory has its own cache key. After the tests, step "Check generated files" fails if a test changed a tracked file: the schema dump and query plan tests overwrite their files, so a stale file fails here even when the test passes on retry. The reduced build restores the -O0 build caches saved by master pushes; the Docker image cache is tagged by ISO week, so the first run of a week rebuilds the image.

Jobs sntrup761-c and libntruprime are run in both builds (sections "sntrup761 fixtures in C" and "libntruprime files").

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

## sntrup761 fixtures in C

In job sntrup761-c of build.yml, scripts/ci/sntrup761-c.sh is run in a debian:bookworm container.
The compilers, qemu-user and OpenSSL's libssl-dev for amd64, i386 and armhf are installed from Debian's archive.

tests/cbits/sntrup761_fixtures.c is compiled with `-O2 -fwrapv` and:

- cbits/sntrup761.c, which includes the libntruprime code;
- cbits/sha512.c, linked with OpenSSL's libcrypto;
- SHAKE256 and SHA-256 of libbbs.

The program is built and run for each target:

- x86-64: `gcc`;
- i686: `i686-linux-gnu-gcc`;
- armv7 as Arm code: `arm-linux-gnueabihf-gcc -marm`, run with qemu-arm;
- armv7 as Thumb code: `arm-linux-gnueabihf-gcc -mthumb`, run with qemu-arm.

In the Arm build, the 32-bit Arm assembly of cryptoint is compiled; in the Thumb build, its C code.

On each target, tests/fixtures/sntrup761/hashes.rsp and full.rsp are regenerated and compared byte for byte.
The job fails on a difference.
A run of the Haskell test suite on these targets would require a 32-bit GHC and all Haskell dependencies built for it.

## libntruprime files

Job libntruprime of build.yml has two steps:

- "Check the files against SOURCE": scripts/libntruprime.sh without arguments, offline.
  The SHA-256 of each file of cbits/libntruprime is checked against cbits/libntruprime/SOURCE.
  The step fails unless the directory holds only the files that SOURCE lists, and SOURCE.
- "Compare the files with the tarball when SOURCE or the script changed".
  The base of the run is the pull request's base, the merge queue's base, or the commit before a push.
  The step passes without a comparison when cbits/libntruprime/SOURCE and scripts/libntruprime.sh are unchanged since it.
  Otherwise, and in a run without such a base, as a manual run and a tag push,
  scripts/libntruprime.sh is run with the version and SHA-256 of SOURCE.
  The release tarball is downloaded, its SHA-256 is checked, and the listed files are replaced with its files.
  The step fails when a file differs from the committed one.
