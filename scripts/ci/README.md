# CI on GitHub's runners

## Builds

`build.yml` runs one of two builds:

| Trigger | Build | Jobs |
|---|---|---|
| a push to a draft pull request<br>a manual run (workflow_dispatch)<br>a push to master or stable in a fork | reduced | build-reduced: 2 entries, ubuntu-24.04 x86-64, GHC 9.6.3, at -O0 (-O2 on pushes), without the standard build |
| a pull request marked ready for review, and later pushes to it<br>a merge queue run (merge_group)<br>a push to master or stable in simplex-chat/simplexmq<br>a push of a v* tag | full | build: 6 entries (GHC 8.10.7 and 9.6.3, x86-64 and aarch64), at -O0 on pull requests and -O2 on pushes |

Both builds also run maybe-release. Tests run on the x86-64 entries, after xftp-web is built with Node.js 22 (`npm install`, `npm run build`) for the XFTP Web Client tests. In both builds, the ubuntu-24.04 x86-64 entry named "PostgreSQL agent store" builds and runs only the tests built with `-fclient_postgres -fslow_servers` (agent with the PostgreSQL store, and XFTP servers that delay responses for the slow-server test, which the other builds skip), in the build directory dist-client-postgres, in step "Test with PostgreSQL agent store", in parallel with the other entries; its build directory has its own cache key. After the tests, step "Check generated files" fails if a test changed a tracked file: the schema dump and query plan tests overwrite their files, so a stale file fails here even when the test passes on retry. The reduced build restores the -O0 build caches saved by master pushes; the Docker image cache is tagged by ISO week, so the first run of a week rebuilds the image.

The ubuntu-24.04 x86-64 entry without the PostgreSQL agent store also lints and tests the resolver (scripts/resolver/service, steps "Lint resolver", "Build names dev chain" and "Test resolver") in its last steps, which run also after a failed step:
- on a push to master or stable, a pull request, a merge queue run or a manual run that changes scripts/resolver/service or build.yml. A push is compared with the branch's head before it, a pull request with the first parent of its merge commit, the base branch, a merge queue run with the commit its merge group was made on, and a manual run with its merge base with master;
- on a push to master or stable whose earlier head is all zeros (a new branch) or cannot be fetched.

In "Build names dev chain", simplex-network/ens-contracts at the commit set in the step is compiled in a container of the Node.js image set there, after its packages are installed from its lockfile without their install scripts, and Foundry's release asset at the version set in the step is checked against the sha256 set there before anvil is extracted from it. In test_ground_truth.py, anvil is started, the `.simplex` contracts and Multicall3 are deployed from the compiled artifacts and linked as on mainnet, names in each state the tests need are seeded over JSON-RPC, and the resolver's answers for them are checked.

The resolver's answers for known mainnet names are checked (`MainnetTests` in test_ground_truth.py) in "Test resolver", and in the job reproduce of reproduce-schedule.yml, daily and on a manual run, after the release reproduction steps and also when they fail. The RPC is the secret `SNRC_MAINNET_RPC`, or a public endpoint without it, as on a pull request from a fork. A failure in the job reproduce is posted to the status webhook with a link to the run, as a release that did not reproduce is posted.

Local run: scripts/resolver/README.md, "Resolver API reference".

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
