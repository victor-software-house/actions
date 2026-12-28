# Bun CI

`.github/workflows/bun-ci.yml` builds and tests a Bun repository with its `mise run verify`.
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
      packages: read
      pull-requests: read
    uses: victor-software-house/actions/.github/workflows/bun-ci.yml@<commit> # main, <date>
    secrets:
      RELEASE_MIRROR_URL: ${{ secrets.RELEASE_MIRROR_URL }}
      RELEASE_MIRROR_CI_KEY: ${{ secrets.RELEASE_MIRROR_CI_KEY }}
```

The permissions follow [Rust CI](rust-ci.md#caller): `Changes` and `Build and test` read the pull request, `Verify` reads the run with `actions: read`, and the build job's mise action needs `id-token: write`.
The build job also reads the organization's packages, so the caller grants `packages: read`.

## Inputs

| Input | Default | Use |
|:--|:--|:--|
| `mise-version` | empty | The mise release the job installs; empty reads `min_version` from `mise.toml` |
| `working-directory` | `.` | The directory that contains `mise.toml` and `bun.lock` |
| `timeout-minutes` | `8` | The limit of the Verify step |
| `verify-tasks` | `["verify"]` | JSON array of mise task shards to run in parallel (`"verify:test"` or `{"name": "Unit tests", "task": "verify:test", "runner": "macos-26", "shard": "1/2"}`) |
| `build-runner` | `["ubuntu-26.04"]` | The build job's final labels, as a JSON array |
| `light-runner` | `ubuntu-26.04` | The label of the `Changes` and `Verify` jobs, and of a documentation-only build |

## Jobs

| Job | Runner | Runs |
|:--|:--|:--|
| `Changes` | `light-runner` | On pull requests and merge groups, classifies the diff as `docs`, `version`, or `code` via [build-scope](../build-scope/README.md) |
| `Build and test` | `build-runner`; light for `docs` and `version` changes | `mise run verify` for `code`, light docs checks for `docs`, or light docs checks plus `check:versions` for `version` |
| `Verify` | `light-runner` | Reports the build's result through [verify-jobs](../verify-jobs/README.md) |

`Changes` uses [build-scope](../build-scope/README.md) with `bun: true`.
`docs` runs whichever of `lint:md`, `lint:typos`, `lint:prose`, and `specs` the repository defines.
`version` runs those checks plus `check:versions` when defined, skipping the full build and test suite on pure `verctl` Version PRs.

## Dependencies

The repository's `[deps.bun]` provider runs `bun install --frozen-lockfile` before each `mise run`, so `verify` finds `node_modules` in place, and a stale `bun.lock` fails the run.
`bunfig.toml` takes the GitHub Packages token from `GITHUB_TOKEN`, which only the two steps that run mise carry.

Bun's package cache, `~/.bun/install/cache`, is keyed on `bun.lock` and restored on every run.
Only a push to the default branch or a dispatch saves it, so a pull request never writes an entry another run restores.
A repository that lands through a merge queue has no push run; its daily refresh dispatches CI on the default branch.
