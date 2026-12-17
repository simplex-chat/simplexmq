# CI on GitHub's runners

## Builds

`build.yml` runs one of two builds:

| Trigger | Build | Jobs |
|---|---|---|
| a push to a draft pull request<br>a manual run (workflow_dispatch)<br>a push to master or stable in a fork | reduced | build-reduced: 2 entries, ubuntu-24.04 x86-64, GHC 9.14.2, at -O0 (-O2 on pushes), without the standard build |
| a pull request marked ready for review, and later pushes to it<br>a merge queue run (merge_group)<br>a push to master or stable in simplex-chat/simplexmq<br>a push of a v* tag | full | build: 6 entries (9.14.2, x86-64 and aarch64), at -O0 on pull requests and -O2 on pushes |

Both builds also run maybe-release and resolver (python). Tests run on every entry, x86-64 and aarch64, after xftp-web is built with Node.js 22 (`npm install`, `npm run build`) for the XFTP Web Client tests. In both builds, the ubuntu-24.04 x86-64 entry named "PostgreSQL agent store" builds and runs only the tests built with `-fclient_postgres -fslow_servers` (agent with the PostgreSQL store, and XFTP servers that delay responses for the slow-server test, which the other builds skip), in the build directory dist-client-postgres, in step "Test with PostgreSQL agent store", in parallel with the other entries; its build directory has its own cache key. After the tests, step "Check generated files" fails if a test changed a tracked file: the schema dump and query plan tests overwrite their files, so a stale file fails here even when the test passes on retry. The reduced build restores the -O0 build caches saved by master pushes; the Docker image cache is tagged by ISO week, so the first run of a week rebuilds the image.

In the ubuntu-24.04 x86-64 entry without the PostgreSQL agent store, kat_kem.rsp is compared with its package
when it, SOURCE or the script changed (section "sntrup761 fixture files").
In both builds, the sntrup761 fixtures are also checked in C, in the ubuntu-24.04 x86-64 entry
without the PostgreSQL agent store, after step "Check generated files" (section "sntrup761 fixtures in C").
Then libntruprime's own tests are run on the libntruprime code, compiled as in simplexmq.cabal,
if it changed (section "libntruprime's tests").
The libntruprime files are checked in the same entry, after these steps (section "libntruprime files").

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

## sntrup761 fixture files

The ubuntu-24.04 x86-64 entry of build.yml without the PostgreSQL agent store has the step
"Compare the sntrup761 known-answer file with its package when it, SOURCE or the script changed".
The base of the run is the pull request's base, the merge queue's base, or the commit before a push.
In a run without such a base commit, as a manual run and a tag push, the base is master of the run's repository.
Without a change of tests/fixtures/sntrup761/SOURCE, kat_kem.rsp or scripts/sntrup761-kat.sh since the base,
the step passes at once.
Otherwise, scripts/sntrup761-kat.sh is run:

- the package of the URL in SOURCE is downloaded, and its SHA-256 is checked;
- the file of the path in SOURCE is extracted from the package and compared with kat_kem.rsp byte for byte.

In the fixtures test with `SNTRUP761_WRITE_FIXTURES=1`, hashes.rsp and full.rsp are written instead of compared:

```sh
cabal build --enable-tests --ghc-options=-O0 simplexmq-test
SNTRUP761_WRITE_FIXTURES=1 "$(cabal list-bin simplexmq-test --ghc-options=-O0)" \
  -m 'sntrup761/should match the fixtures' --fail-on=empty
```

## sntrup761 fixtures in C

The checks are steps of the ubuntu-24.04 x86-64 entry of build.yml without the PostgreSQL agent store:

- "Install OpenSSL headers and qemu-user-static for the sntrup761 checks in C": both from apt.
- "Check sntrup761 fixtures in C on x86-64": scripts/ci/sntrup761-c.sh on the runner.
- "Check sntrup761 fixtures in C on i686 and armv7 in Debian containers", a debian:bookworm container per platform:
  - i686: linux/386;
  - armv7 as Arm code: linux/arm/v7, with `-marm`;
  - armv7 as Thumb code: linux/arm/v7, with `-mthumb`.

  The linux/arm/v7 containers are run with qemu-user-static.
  In each container, gcc and OpenSSL's libssl-dev are installed from Debian's archive.
  Then scripts/ci/sntrup761-c.sh is run.

tests/cbits/sntrup761_fixtures.c is compiled by gcc with `-O2`, the option of the platform, and:

- the unconditional `include-dirs` and `cc-options` of the library stanza of simplexmq.cabal;
- the unconditional `c-sources` of that stanza outside the submodules of .gitmodules other than cbits/libntruprime,
  such as cbits/sntrup761.c;
- OpenSSL's libcrypto, for AES-256 and SHA-512.

The program compares two texts with files of tests/fixtures/sntrup761, byte for byte:

- full.rsp: the values of its cases, computed from their random inputs;
- kat_kem.rsp: the known-answer tests, regenerated with the NIST AES-256 CTR DRBG.

The step fails on a difference.
In the Arm container, the 32-bit Arm assembly of cryptoint is compiled; in the Thumb container, its C code.

## libntruprime's tests

After the steps of section "sntrup761 fixtures in C", step "Find changes of the libntruprime files since the base"
of the same entry compares the base of the run with the run's commit.
The base of the run is the pull request's base, the merge queue's base, or the commit before a push.
In a run without such a base commit, as a manual run and a tag push, the base is master of the run's repository.
With a change of `cbits/sntrup761.*`, `cbits/sha512.*`, `cbits/crypto_*.h`, `cbits/randombytes.h`,
the commit of the submodule `cbits/libntruprime`, `cbits/libntruprime-SOURCE`,
`scripts/ci/libntruprime-test.sh` or a line of simplexmq.cabal that starts with `c-sources:`, `include-dirs:`,
`cc-options:` or `cbits/` after its indentation, since the base,
two steps run scripts/ci/libntruprime-test.sh on the same platforms and on aarch64; otherwise they are skipped:

- "Check the libntruprime code with its own tests on x86-64", on the runner;
- "Check the libntruprime code with its own tests on i686, armv7 and aarch64 in Debian containers",
  in a container per platform and compiler, as in that section; aarch64: linux/arm64, run with qemu-user-static.
  The image of each container is pulled for its platform.

The library and the tests are compiled by the compiler in `CC`, gcc by default.
With `CC=clang`, the script is also run on the platforms where the inline assembly of cryptoint is compiled:
x86-64, armv7 as Arm code and aarch64. In the containers of the clang runs, clang is installed in place of gcc.
gcc and clang are the two compilers of `compilers/default` of the release.

The script compiles the library as scripts/ci/sntrup761-c.sh does, without the fixtures program,
and links it with these tests of the release folder:

- `command/ntruprime-test.c`: `main`, the checksum functions, the known random bytes and the test of `crypto_verify`;
- `command/ntruprime-test_<operation>_<primitive>.c` of each primitive of cbits/libntruprime/simplex_libntruprime
  other than `crypto_verify`, and of `crypto_kem/sntrup761`, with the expected checksums of the release.

The tests include `ntruprime.h`, written by the script:

- a primitive of cbits/libntruprime/simplex_libntruprime: its header there, with the prefix `crypto_` as `ntruprime_`;
- `crypto_kem/sntrup761`: the functions of sntrup761.h, with the randomness of a call drawn by the test's `randombytes`;
- each other primitive of the `api` file: no implementation, and its test is skipped.

The test of each primitive is run in its own process, as many at once as there are processors.
The compiled library is tested as the selected implementation, at the buffer offsets of the release.
The step fails:

- when simplexmq.cabal lists no `c-sources` in cbits/libntruprime/simplex_libntruprime;
- when a test of the release fails, as when a checksum or a precomputed test vector differs;
- when the output of a process lacks the line `<operation>_<primitive> selected implementation` of its test.

## libntruprime files

The libntruprime files are checked in two steps of the ubuntu-24.04 x86-64 entry of build.yml
without the PostgreSQL agent store:

- "Regenerate the files of cbits/libntruprime/simplex_libntruprime", in every run.
  generate.py of the submodule is run in cbits/libntruprime,
  and the step fails when git shows a changed, new or deleted file in its simplex_libntruprime.
- "Compare the libntruprime release folder with the tarball when it, SOURCE or the script changed".
  The changes since the base are found in step "Find changes of the libntruprime files since the base"
  (section "libntruprime's tests").
  Without a change of the commit of cbits/libntruprime, of cbits/libntruprime-SOURCE or of scripts/libntruprime.sh,
  the step is skipped.
  Otherwise, scripts/libntruprime.sh is run:
  - the tarball of the URL in cbits/libntruprime-SOURCE is downloaded, and its SHA-256 is checked;
  - the tarball is extracted to a temporary folder;
  - the folder is compared with the release folder of cbits/libntruprime by `diff -r --no-dereference`.

  The step fails on a difference of contents or of the file list, symbolic links included.
  File modes are not compared.
