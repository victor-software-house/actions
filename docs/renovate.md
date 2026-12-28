# Renovate

`.github/workflows/renovate.yml` runs [Renovate](https://docs.renovatebot.com/) over the active repositories of one visibility.
It opens draft pull requests and keeps them up to date.
It never merges, and never turns on auto-merge.

## Caller

The caller runs weekly and by hand.
The caller workflow's `schedule` controls when Renovate runs; `renovate/config.yaml` sets no second internal schedule window, so delayed cron dispatches and manual runs are not skipped.
A manual run is a dry run unless its `dry-run` input is off:

```yaml
on:
  schedule:
    - cron: "0 9 * * 1"
  workflow_dispatch:
    inputs:
      dry-run:
        type: boolean
        default: true

concurrency:
  group: renovate-${{ github.ref_name }}
  cancel-in-progress: false

jobs:
  renovate:
    uses: victor-software-house/actions/.github/workflows/renovate.yml@<commit> # main, <date>
    permissions:
      contents: read
      id-token: write
    with:
      visibility: public
      dry-run: ${{ inputs.dry-run || false }}
    secrets:
      RENOVATE_APP_PRIVATE_KEY: ${{ secrets.RENOVATE_APP_PRIVATE_KEY }}
      RELEASE_MIRROR_URL: ${{ secrets.RELEASE_MIRROR_URL }}
      RELEASE_MIRROR_CI_KEY: ${{ secrets.RELEASE_MIRROR_CI_KEY }}
```

## Scope

The Scope job lists the owner's repositories of the given visibility that are not archived, forks or mirrors.
It leaves out each repository whose `mise.toml` names a forkctl manifest, because a downstream follows its upstream's dependencies.

It then ranks the rest by their real commits on the default branch in the last 30 days:

- A real commit is not a merge, and its author is a GitHub account that is not a bot.
- Its headline is not automated work: state mirrors, template updates, releases, organization-wide CI changes or dependency bumps.
  `renovate/repositories.jq` lists the patterns.
- The query returns at most 100 commits per repository.
  A busier repository gets an estimate: its commit count times the share of real commits among those 100.

A repository needs `min-commits` real commits.
With `limit` above 0, only that many of the most active repositories run.
Repositories named in `include` always run regardless of `min-commits` or `limit`, unless also listed in `exclude`.

## Jobs

Each repository in scope gets its own job, so a slow repository reaches the 15-minute ubuntu-slim limit alone.
At most 20 jobs run at once, because they share one App installation's API rate limit.

Every job checks out only `renovate/` from this repository, at the commit the caller pinned.
`renovate/mise.toml` installs Renovate with bun from `package.json` and `bun.lock`, and the tools Renovate calls to refresh lockfiles.
`package.json` overrides `@yarnpkg/libzip` to 3.2.1, its newest release with npm provenance, so the locked install verifies.
Nix flake inputs are off, because the runner has no nix.

## Containerfile and Dockerfile version pins

`renovate/config.yaml` extends `customManagers:dockerfileVersions`, so any repository in scope can track pinned `ARG` or `ENV` `*_VERSION` variables in a `Dockerfile` or `Containerfile` with a `# renovate: datasource=<datasource> depName=<name>` comment (for example `deb` APT repositories or `github-releases`).

For BuildKit `ADD --checksum=sha256:<hex>` downloads from GitHub releases that publish checksum assets, put `# renovate: checksum=sha256 depName=<owner>/<repo>` above `ARG <NAME>_VERSION=<tag>` and `ADD --checksum=sha256:<hex>`.
The shared custom manager uses `github-release-attachments` to update the version and SHA-256 checksum together.

## Supply-chain cooldown and template pins

`renovate/config.yaml` sets `minimumReleaseAge: 3 days` with `internalChecksFilter: strict`, matching Cargo's publish-age cooldown.
First-party packages matched by `victor-software-house/*`, `@victor-software-house/*`, or `github.com/victor-software-house/*` waive the cooldown and set `ignoreUnstable: false`.
An explicit `matchDatasources: [crate]` allowlist covers `any-victor`'s crates.io packages the same way without trusting unverified publisher metadata.

Custom regex managers track template pins in `includes/pins.jinja`, `includes/**/mise.toml.jinja`, `includes/*/package.json.jinja`, `template/**/*mise.dev.toml*.jinja`, and `copier.yml`.
Pins use `{#- renovate: ... -#}` or `# renovate: ...` annotations (`datasource=...`, `tag-commit`, `git-commit`, or `checksum=sha256`).
GitHub Actions commit pins in `includes/pins.jinja` and npm versions in `package.json.jinja` match directly.
A repository that needs narrower version bounds adds a local `renovate.yaml` or `renovate.json` override.

A repository gets no pull request for a pin the Copier template renders:

- the files the template owns whole: `.config/mise/conf.d/`, the `mise.<env>.toml` profiles, `rust-toolchain.toml`, and the `secrets.yml` and `template.yml` workflows;
- `rust` and `mr-boxington` in `mise.toml`;
- verctl's reusable release workflow, whose pin moves with the `ver` tool.

The template's own repository turns these updates back on in its local Renovate config.
Each other repository takes the pins with its next template update.

Public runs load `renovate/public.yaml` through `RENOVATE_ADDITIONAL_CONFIG_FILE` to disable the `copier` manager without a JavaScript config file.
Private runs pass the read-only lookup token through Renovate's built-in `RENOVATE_<HOSTTYPE>_<HOST>_TOKEN` environment variables.
Set `packages-read: true` once the Renovate GitHub App grants `packages: read` to add `npm.pkg.github.com` and `ghcr.io` lookup tokens.

## Token

- The workflow mints installation tokens from a GitHub App.
  Its client ID is the variable `RENOVATE_APP_CLIENT_ID`, and its key is the secret `RENOVATE_APP_PRIVATE_KEY`.
- The App's installation bounds what a run can reach.
  A public caller uses an App installed only on public repositories, so its key reaches no private repository.
- The Scope job's token reads repository contents across that installation.
- Each Renovate job's platform token writes only to the repository it updates.
- In a private run, Renovate looks up GitHub sources, such as tags, releases, release notes and Go modules, with a separate read-only token across the installation.
- A public run leaves Copier templates to each repository's daily Template check, because the templates are private.
- A dry run's tokens can only read.

## Caches

- The Scope job saves the mise tools and bun's packages; the Renovate jobs only restore them.
- Each repository keeps Renovate's repository cache, so a run reuses the dependency list of an unchanged default branch.
  A dry run does not save it.

## Inputs

| Input | Default | Effect |
|:--|:--|:--|
| `mise-version` | empty | The mise release to install; empty reads `min_version` from `renovate/mise.toml` |
| `visibility` | required | `public` or `private`: the repositories to update |
| `min-commits` | `2` | The fewest real commits in 30 days that put a repository in scope |
| `limit` | `0` | The most repositories to update, most active first; `0` updates every one in scope |
| `exclude` | empty | Repository names to leave out, one per line |
| `include` | empty | Repository names to include even below `min-commits` or `limit`, one per line |
| `packages-read` | `false` | Request `packages: read` on the lookup token and add `npm.pkg.github.com` and `ghcr.io` host rules |
| `dry-run` | `false` | Report what Renovate would change, and write nothing |
| `runner` | `ubuntu-slim` | The final runner label for every job |
