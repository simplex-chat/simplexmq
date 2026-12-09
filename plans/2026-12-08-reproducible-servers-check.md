# Release binaries built twice in CI

## Problem

A change of Dockerfile.build, cabal.project, build.yml, GHC or a dependency can make the release binaries differ between machines again, as GHC 9.14.1 did before the preload of Dockerfile.build. Each CI run builds them once, so a difference shows only when a release is reproduced on another machine.

## Decisions

- Job `release-binaries` of build.yml builds the six release binaries for Ubuntu 24.04 x86-64 twice, each on its own runner, with the steps of a tag: the Docker image without cache, no cabal caches, the build directory dist-newstyle, the GHC options of a push.
  - `first`: on the runner's disk, as a release.
  - `again`: Docker's storage, the cabal directory and the project on ext4 with the directory hash seed 5e1f0c2a-7d3b-4f6e-9a81-2c4b6d8e0f13.
- The steps "Start container", the PostgreSQL build and the standard build run the commands of the job `build`, through YAML anchors.
- Job `reproducible` compares the two builds and fails when a binary differs.
- Both jobs run:
  - on a push of master, master-914 or stable in simplex-chat/simplexmq, and of a tag;
  - in the merge queue;
  - on a pull request ready for review that changes Dockerfile.build, cabal.project or build.yml;
  - on a manual run with the input `reproduce`.
- Other changes, simplexmq.cabal included, are checked in the merge queue or at the push of the branch they are merged into.
- A push of master-914 in simplex-chat/simplexmq runs these jobs without the job `build`.
- all-ok needs both jobs.

```mermaid
flowchart LR
  E["push of master, master-914 or stable<br>tag, merge queue<br>ready pull request changing the build files<br>manual run with reproduce"] --> M["maybe-release<br>reproducible: changed files"]
  M --> F["release-binaries, first<br>runner's disk"]
  M --> A["release-binaries, again<br>ext4, hash seed 5e1f0c2a"]
  F --> R["reproducible<br>sha256 of the six binaries"]
  A --> R
  R --> OK["all-ok"]
```

## Tests

- A manual run with `reproduce` on this branch: the job `reproducible` passes.
- The same jobs without the preload of Dockerfile.build: the job `reproducible` fails with GHC 9.14.1 and passes with GHC 9.14.2.
- The reduced build of this branch.
