# Rust Perf

`.github/workflows/rust-perf.yml` builds Gungraun performance benchmark binaries once and fans Valgrind execution out across parallel shards.
Its jobs report through one `Perf` job.

## Caller

A repository's `perf.yml` calls the workflow by commit on pull requests labelled `bench` and on `workflow_dispatch`:

```yaml
jobs:
  perf:
    if: >-
      ${{ !github.event.pull_request.draft
      && (github.event_name == 'workflow_dispatch'
      || contains(github.event.pull_request.labels.*.name, 'bench')) }}
    permissions:
      actions: read
      contents: read
      id-token: write
    uses: victor-software-house/actions/.github/workflows/rust-perf.yml@<commit> # main, <date>
    with:
      shards: 1
    secrets:
      RELEASE_MIRROR_URL: ${{ secrets.RELEASE_MIRROR_URL }}
      RELEASE_MIRROR_CI_KEY: ${{ secrets.RELEASE_MIRROR_CI_KEY }}
```

## Jobs

| Job | Runner | Runs |
|:--|:--|:--|
| `Build perf binaries` | `build-runner` | Runs `rust-perf/build` under `MISE_ENV=ci,bench` with `MBX_DISABLE=1`, compiling base and head once at 1 codegen unit and uploading `target/perf/bundle` |
| `Perf shard i/N` | `build-runner` | Downloads `target/perf/bundle` and runs `rust-perf/run` with `shard: i/N` under `MISE_ENV=ci,bench` |
| `Bench workspace checks` | `build-runner` | Runs `rust-perf/check` under `MISE_ENV=ci` (format, clippy, and unit checks on the excluded bench workspace) |
| `Perf` | `light-runner` | Aggregates `build`, `run`, and `check` through `verify-jobs` |

## Inputs

| Input | Default | Effect |
|:--|:--|:--|
| `mise-version` | empty | The mise release to install; empty reads `min_version` from `mise.toml` |
| `working-directory` | `.` | The directory that contains the crate's `mise.toml` |
| `manifest-path` | `bench/Cargo.toml` | Path to the benchmark workspace manifest relative to `working-directory` |
| `shards` | `1` | Number of parallel Valgrind shards (`1` to `16`) |
| `tolerance-pct` | `"0.5"` | Maximum allowed instruction regression percentage (`PERF_TOLERANCE_PCT`) |
| `cache-sim` | `true` | Enables Callgrind cache simulation (`PERF_CACHE_SIM`) for cycles and L1/LL/RAM metrics |
| `timeout-minutes` | `20` | Cancels a hung perf build, shard run, or bench check step |
| `build-runner` | `["ubuntu-26.04"]` | JSON array of Linux x64 runner labels |
| `light-runner` | `ubuntu-26.04` | Runner label for the aggregate `Perf` job |
