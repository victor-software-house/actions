# mise action

Installs the locked mise tools and saves the tools cache.
It sends github.com downloads through the organization's release mirror.
Use it in place of `jdx/mise-action`.
The organization secrets `RELEASE_MIRROR_URL` and `RELEASE_MIRROR_CI_KEY` hold the mirror's address and the key of a CI job's login:

```yaml
permissions:
  contents: read
  id-token: write
steps:
  - uses: victor-software-house/actions/mise@<commit> # main, <date>
    with:
      mirror-url: ${{ secrets.RELEASE_MIRROR_URL }}
      mirror-key: ${{ secrets.RELEASE_MIRROR_CI_KEY }}
```

By default the action reads `min_version` from `mise.toml` in `working_directory` (or the repository root); pass `version` to override it.

The job exchanges its OIDC token for a session token, so it grants `id-token: write`.

## Downloads

- The action requests the job's OIDC token for the mirror's address.
  It exchanges that token at the mirror's `POST /token` for a session token that lasts six hours.
- With `mirror-key`, the exchange and every download carry the user name `ci.<key>`, which the mirror's edge rule admits from any runner.
  The key opens nothing alone: the mirror also checks the OIDC token on the exchange and the session token on each download.
- With the session token, mise fetches every github.com release asset from the mirror.
  `mise.lock`'s checksums verify each file.
- The login goes in the replacement URL, which mise sends as HTTP Basic credentials.
  mise redacts it from its logs, and the action masks the key and the token in every log.
- Every later step of the job can read both through `MISE_URL_REPLACEMENTS`.
  A second rule there sends this organization's GHCR package reads to the mirror.
  The session token opens only the mirror's downloads and lasts only until it expires.
- The action masks the mirror's address and host in every log, since it comes from a secret.
- A job with no OIDC token, or with no `mirror-url`, downloads from GitHub, and the action logs a notice.
  A fork's pull request gets no secrets, so it downloads from GitHub.
  A failed exchange downloads from GitHub too, with a warning.
  uv and Python then come from Astral's own mirror.

## mise itself

The action runs the organization's fork of `jdx/mise-action`,
[victor-software-house/mise-action](https://github.com/victor-software-house/mise-action).

- The fork applies the same URL replacements to its own downloads of mise.
- It restores the tools cache first, so a cache hit downloads nothing.
- It checks mise against mise's signed checksums, as upstream does.
- When the mirror fails, it warns and downloads from GitHub.

## Cache

The action saves the tools cache after the job.
A run on the default branch saves the cache that pull requests read.

- When `cache_key` is empty and active `mise*.lock` files exist, the action hashes those lockfiles, the active `[tools]` sections, `install`, and `MISE_DISABLE_TOOLS`.
  Edits to tasks, env, settings, comments, or `mise.dev.lock` do not bust the CI tools cache.
- When `remote_tasks_cache` is enabled (the default), the action scans active `mise*.toml` files from the repository root down to `working_directory`.
  If any declare remote includes (`git::`, `oci::`, or `zip::`), it restores and saves `mise`'s remote task cache directories under a content-addressed key.
  Immutable pinned refs (`?ref=<40-hex-sha>` and `@sha256:<64-hex>`) reuse a stable key; mutable refs add the UTC date so they refresh daily.
  On a cache miss, pinned GitHub `git::` checkouts hydrate from immutable commit tarballs (`/<owner>/<repo>/archive/<sha>.tar.gz`) through the release mirror when available.
  If the mirror is unavailable, hydration falls back to GitHub archives and then `mise`'s native clone, eliminating repeated Git Smart HTTP clones across parallel jobs.
- On Windows runners, mirror routing and cache-key preparation run in native PowerShell (`pwsh`) via `route-mirror.ps1` and `prepare-cache.ps1` instead of POSIX `sh`.
- On Linux, `use-runner-swift` checks the runner's `swift --version` against the highest-precedence active Swift pin (including simple `{ version = "...", os = ["linux"] }` inline tables).
  On an exact match, the action appends `swift` to `MISE_DISABLE_TOOLS` and reuses the runner toolchain.
  When the pinned version differs, targets another OS, or uses a more complex table or array form, mise installs the locked archive.

## Inputs

| Input | Default | Effect |
|:--|:--|:--|
| `version` | empty | The mise release to install; empty reads `min_version` from `mise.toml` in `working_directory` or the repository root |
| `mirror-url` | empty | The release mirror's address, and the OIDC token's audience; empty downloads from GitHub |
| `mirror-key` | empty | The key in the user name of the job's mirror login; empty sends none |
| `install` | `true` | `false` only sets mise up |
| `install_args` | empty | Arguments for `mise install`, such as one job's tools |
| `working_directory` | empty | The directory mise runs in |
| `mise_env` | empty | The mise environments to load as `MISE_ENV`; empty leaves `MISE_ENV` unchanged |
| `cache` | `true` | `false` turns the tools cache off |
| `cache_key` | empty | The cache key template; empty hashes active `mise*.lock` files when present, else takes the fork's default |
| `cache_save_post` | `true` | Saves the cache after the job; `false` saves it right after the install |
| `cache_save` | `true` | `false` only reads the cache |
| `cache_key_prefix` | `mise-v1` | The default key's prefix; change it to start a new cache |
| `remote_tasks_cache` | `true` | Restore, pre-hydrate pinned GitHub `git::` task checkouts, and save `mise`'s remote task caches; `false` turns it off |
| `use-runner-swift` | `true` | On Linux, skip `mise`'s Swift install when the runner already ships the exact pinned Swift release |
| `sha256` | empty | The checksum the mise binary must match, beside the signed checksums |

Every input after `install` goes to the fork unchanged.
