# Rust CI

`.github/workflows/rust-ci.yml` builds and tests a Rust repository.
Its jobs report through one `Verify` job, the only check a ruleset requires.

## Caller

A repository's `ci.yml` calls the workflow by commit, with the mise release it pins:

```yaml
jobs:
  verify:
    permissions:
      actions: read
      contents: read
      id-token: write
      pull-requests: read
    uses: victor-software-house/actions/.github/workflows/rust-ci.yml@<commit> # main, <date>
    with:
      mise-version: 2026.11.15
    secrets:
      RELEASE_MIRROR_URL: ${{ secrets.RELEASE_MIRROR_URL }}
      RELEASE_MIRROR_CI_KEY: ${{ secrets.RELEASE_MIRROR_CI_KEY }}
```

A reusable workflow gets no permission its caller withholds:

- `Changes` and `Static checks` read the pull request.
- `Verify` reads the run and its newer runs, with `actions: read`.
- The jobs that install tools or use the remote build cache need `id-token: write`, which the mise and mbx-cache actions exchange for short-lived credentials.

The caller passes the organization secrets `RELEASE_MIRROR_URL` and `RELEASE_MIRROR_CI_KEY`, so those jobs download tools through the release mirror and reach the remote mbx cache.

GitHub refuses to start the workflow when the caller withholds one of them.
So a caller grants `actions: read` and `id-token: write` in the same change that moves its pin to a commit whose jobs need them.

With `id-token: write`, every step of those jobs can request an OIDC token for any audience.
That includes the pull request's build scripts and tests.
A branch in the same repository could grant itself that permission in its own workflow anyway, and a fork's pull request gets no token.
Keep every cloud or federation trust policy off these repositories' `pull_request` subject.

## Jobs

The jobs run in parallel after `Changes`:

| Job | Runner | Runs |
|:--|:--|:--|
| `Build and test` | `build-runner` or `read-only-runner`; light for documentation-only changes | `mise run verify`, or each task in `verify-tasks` as parallel matrix shards |
| `Static checks` | `light-runner` | `mise run verify:static` when defined, else the configured static checks, then advisories |
| `Semver check` | `read-only-runner` | With `semver`: `mise run semver` API check |
| `Package check` | `read-only-runner` | With `semver`: `cargo package` across publishable workspace crates |
| `verify:coverage` | `read-only-runner` | With `coverage`: runs the [rust-coverage](../rust-coverage/README.md) action under `MISE_ENV=ci,coverage` (plus `test-profiles` when set), diffing `HEAD^1` on pull requests and uploading `target/llvm-cov/lcov.info` |
| `Verify` | `light-runner` | Reports the result of the jobs above |

`Verify` fails when a required job failed or was cancelled.
It passes a cancelled run only when a newer run replaced it, for the same event, branch and head commit.

A ruleset requires only `Verify`, as `verify / Verify` from a caller job named `verify`.
So the jobs behind it can change without a ruleset change.
An upstream failure cannot skip a required check into green.

A `schedule` run skips `Build and test`, `Semver check`, `Package check`, and `Release freeze`.
It runs only `Static checks` (including `deny:advisories` when `advisories` is true) and `Verify` on `light-runner`, so daily advisory checks compile nothing.

A step the workflow does not run, such as a release build, goes in a job of the calling workflow beside the call.

## Runners

The caller passes final labels, chosen when the caller is rendered from the template:

- `build-runner` and `read-only-runner`: JSON arrays of labels;
- `light-runner`: one label.

The workflow resolves no visibility, provider or machine size itself.
Public callers carry only their own public configuration.
Choices at run time follow only the event or the changed files, such as read-only cache safety for pull requests.

## The build

`Build and test` checks out the repository with its submodules.
It installs the locked tools with the [mise action](../mise/README.md) and configures mbx's remote cache with the [mbx-cache action](../mbx-cache/README.md).
It runs `mise run verify` with `MISE_ENV=ci`, and git's first branch set to `main`.

### Verify shards

`verify-tasks` takes a JSON array of shard entries and defaults to `["verify"]`.
Each entry is a mise task name (`"verify:lint"`) or a `{name, task, runner, shard}` object with a required non-empty `task` key (`{"name": "Lint", "task": "verify:lint"}`).
An optional `runner` overrides the build runner for OS- or architecture-specific shards.
An optional `shard` string (such as `"1/3"`) is exported as `SHARD` to the task.

The build job runs every entry as a parallel matrix shard with `fail-fast: false`.
A shard displays its `name` when set, `Build and test` for unsharded `verify` or `docs`, or the task name otherwise.
A documentation-only pull request still runs a single light job.

`Verify` aggregates every shard through `needs.build.result`.
The single required check `verify / Verify` stays unchanged.

When a repository defines `verify:static`, `Static checks` runs that task once on `light-runner`.
Parallel build shards then skip zero-compile checks.

### Test profiles

Tools that only the tests start, such as the shells a script test runs, go in a mise profile of their own.
That is `mise.<profile>.toml` with its `mise.<profile>.lock`, and the caller names it in `test-profiles`.

- `test-profiles: test` gives `Build and test` `MISE_ENV=ci,test`.
- The other jobs, and a documentation-only build, keep `MISE_ENV=ci`.
- A repository loads the same profile locally through `.miserc.toml`, with `env = ["dev", "test"]`.

The mise cache key carries `MISE_ENV` and the hash of every `mise*.lock`.
So the build job's cache contains the profile's tools, and no other job restores it.

### Time limits

Each step has its own time limit, and the job has none, so the job ends within their sum.

## Caches

A cache step that fails does not fail the job, since the result comes from the build and tests.
Only the build job writes the build cache.

### Namespace cache volume

The caller selects a persistent cache volume with `cache-volume`.
It must then supply its read-only safety label and a positive `cache-size` that matches its runner labels.
The render fragment derives the size label and the trim limit from one value, and render tests check they match.
The workflow refuses a run that lacks this configuration.

- The job runs with a cache volume tagged `rust-<repository>`, sized by `cache-size`.
- The volume keeps mise's installs, rustup's toolchains, Cargo's home, `target/` and mbx's store.
- The job commits the volume when it exits cleanly, and the next job forks the newest commit.
- Only a merge queue run, or a push or dispatch run on the default branch, commits the volume.
  So only reviewed code writes the toolchains and the store every later build runs.
- A pull request, or a run on another branch, reads the volume and never commits it.
- A last step keeps the volume under its size.
  After a passing build, `mbx gc` keeps the store to a third of it, and `target/` is emptied once it passes half.
  The same collection drops cached results for a compiler version unused for 14 days, so a toolchain bump does not leave the old compiler's results on the volume.

Parallel jobs that commit one cache tag overwrite each other: the last write wins, with no merge step
([Cache Volumes](https://namespace.so/docs/architecture/storage/cache-volumes)).
So `Semver check` and `Package check` mount the volume read-only.

### GitHub-hosted runners

The job restores the mise install cache from GitHub Actions and configures mbx with the [mbx-cache action](../mbx-cache/README.md) against the organization's remote R2 cache.
Default-branch `push` and default-branch `merge_group` runs receive read-write credentials; pull requests and `workflow_dispatch` runs receive read-only credentials.
`Semver check` and `Package check` set `MBX_REMOTE_MODE=read-only` on their build steps so they never write to the remote cache.
Without `RELEASE_MIRROR_URL` or an OIDC token, mbx falls back to its local store.

## Test selection

A pull request runs only the tests its diff can reach.
A merge queue run, a push and a dispatch run every test.

- Each changed file belongs to the deepest workspace package whose directory contains it.
- The selection is those packages, and every package that depends on them through a path dependency.
- A file that belongs to no package, such as `Cargo.lock` or a workflow, selects every test.

The selection reaches the repository's `test` task as a nextest filterset in `TEST_FILTERSET`, such as `package(=a) | package(=b)`.
A task that runs `cargo nextest run --workspace` passes it with `-E` and `--no-tests=pass`.
The catalog's `cargo test` ignores it and runs everything.

The whole workspace still builds.
Building fewer packages would resolve features per package, and rebuild dependencies the full build already has.

## Scope classification

`Changes` runs the shared [build-scope](../build-scope/README.md) action on pull requests and merge groups, classifying each diff as `docs`, `version`, or `code`.

- **`docs`**: every changed path is documentation (`*.md`, `docs/`, `openspec/`, `tasks.yaml`, `.changeset/*.md`) that no Rust source or published `Cargo.toml` reads.
  For published crates (`semver: true`), packaged documentation (`README.md`, `THIRD-PARTY-NOTICES.md`, `CHANGELOG.md`, and files named in `Cargo.toml`) stays `code`.
  `Build and test` runs a single light job without Rust for `lint:md`, `lint:typos`, `lint:prose`, and `specs`.
  `Static checks`, `Semver check`, and `Package check` are skipped; `Release freeze` still runs.
- **`version`**: a pure `verctl` Version PR (or matching merge group) touching only `.changeset/*.md`, `CHANGELOG.md`, and local version fields in `Cargo.toml` and `Cargo.lock`.
  `Build and test` is skipped.
  `Static checks` (including `check:versions` and advisories), `Semver check`, `Package check`, and `Release freeze` still run.
- **`code`**: everything else runs all configured jobs and `verify-tasks` shards.

The `Verify` check reports a result in all three modes.

## Inputs

| Input | Default | Effect |
|:--|:--|:--|
| `mise-version` | required | The mise release to install |
| `working-directory` | `.` | The directory that contains the crate's `mise.toml` |
| `advisories` | `true` | Runs `mise run deny:advisories` in `Static checks` |
| `semver` | `false` | Runs `mise run semver` and `cargo package`, for a published crate |
| `coverage` | `false` | Runs the `rust-coverage` action with `MISE_ENV=ci,coverage` on code changes |
| `coverage-min-lines` | `"80"` | Minimum share of workspace lines covered (`0` disables) |
| `coverage-min-regions` | `"75"` | Minimum share of workspace regions covered (`0` disables) |
| `coverage-min-diff` | `"85"` | Minimum share of PR changed lines covered (`0` disables) |
| `coverage-doctests` | `false` | Includes nightly doctests in coverage collection |
| `coverage-generated-paths` | `'[]'` | JSON array of glob patterns excluded from coverage reports |
| `timeout-minutes` | `8` | Cancels a hung `Verify`, `Coverage`, `Semver` or `Package` step |
| `build-runner` | `["ubuntu-26.04"]` | JSON array of build labels |
| `read-only-runner` | `["ubuntu-26.04"]` | JSON array of labels for builds that cannot commit cache state |
| `light-runner` | `ubuntu-26.04` | The label for light jobs |
| `cache-volume` | `false` | Uses the supplied persistent build cache volume |
| `read-only-label` | empty | The safety label a persistent volume requires |
| `cache-size-label` | empty | The capacity label present in both runner arrays |
| `cache-size` | `0` | The volume size in GB, matching the capacity label |
| `test-profiles` | empty | Comma-separated mise profiles `Build and test` loads after `ci`, such as `test` |
| `verify-tasks` | `["verify"]` | JSON array of mise task names or `{name, task, runner, shard}` shard objects run in parallel |
| `version-check-compiles` | `false` | Configures read-only `mbx-cache` and `timeout-minutes` in `Static checks` when `check:versions` compiles the workspace |
