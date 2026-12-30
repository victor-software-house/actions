# mise action

Installs the locked mise tools and saves the tools cache.
It sends github.com downloads through the organization's release mirror over `edge-relay` mTLS.
Use it in place of `jdx/mise-action`.
No mirror secrets are required:

```yaml
permissions:
  contents: read
  id-token: write
steps:
  - uses: victor-software-house/actions/mise@<commit> # main, <date>
```

By default the action reads `min_version` from `mise.toml` in `working_directory` (or the repository root); pass `version` to override it.

The job mints an ephemeral mTLS client certificate through `edge-relay`, so it grants `id-token: write`.

## Downloads

- When `mirror-url` is non-empty and the runner exports a loopback `VSH_LOCAL_HTTP_CACHE` URL (`http://127.0.0.1:<port>`, `http://localhost:<port>`, or `http://[::1]:<port>`), `check-relay` validates three gates once:
  1. `VSH_LOCAL_HTTP_CACHE` is a valid loopback `http://` base URL.
  2. Runner-supplied `MISE_URL_REPLACEMENTS` is a non-empty JSON object whose values all start with `<base>/`.
  3. `GET <base>/healthz` responds HTTP `2xx` within 1 second.
  When all three pass, the action skips `edge-relay`, exits `route-mirror` immediately with zero extra probes, and leaves both `MISE_URL_REPLACEMENTS` and `EDGE_RELAY_ACTIVE` untouched (so later steps such as `r2-credentials` can still start `edge-relay` independently when needed).
  When `VSH_LOCAL_HTTP_CACHE` is unset or empty, the check short-circuits in pure shell with zero subprocesses.
- Otherwise, when `mirror-url` is non-empty, `ACTIONS_ID_TOKEN_REQUEST_URL` is set, and `EDGE_RELAY_ACTIVE` is not `1`, the action starts `victor-software-house/edge-relay` for the issuer (`https://releases.vsh.dev` by default, intercepting `releases.vsh.dev` and `nix-cache.vsh.dev`).
- Once `edge-relay` succeeds, the action exports `EDGE_RELAY_ACTIVE=1`, `EDGE_RELAY_HOSTS`, and a runner-readable `NODE_EXTRA_CA_CERTS` path (combining into a PEM bundle if `NODE_EXTRA_CA_CERTS` already names a readable file), then verifies `HEAD <issuer>/healthz` once before writing `MISE_URL_REPLACEMENTS`.
  If the health check fails, it emits a warning and falls back to GitHub with Astral's mirror.
  Later actions reuse the daemon without repeating the health probe when `EDGE_RELAY_HOSTS` includes the requested mirror host; otherwise they warn and fall back to GitHub.
- With the relay active, `MISE_URL_REPLACEMENTS` routes every `github.com` release asset and this organization's GHCR package reads to plain `https://releases.vsh.dev/` with no embedded credentials.
  `mise.lock`'s checksums verify each file.
- `edge-relay`'s post step stops the daemon, revokes the job certificate, removes the local CA, and restores the hosts file.
- A job with no OIDC token, or with `mirror-url: ""`, downloads from GitHub, and the action logs a notice.
  A fork's pull request gets no OIDC token, so it downloads from GitHub.
  A failed relay start downloads from GitHub too, with a warning.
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
- On Windows runners, relay detection, mirror routing, and cache-key preparation run in native PowerShell (`pwsh`) via `check-relay.ps1`, `route-mirror.ps1`, and `prepare-cache.ps1` instead of POSIX `sh`.
- On Linux, `use-runner-swift` checks the runner's `swift --version` against the highest-precedence active Swift pin (including simple `{ version = "...", os = ["linux"] }` inline tables).
  On an exact match, the action appends `swift` to `MISE_DISABLE_TOOLS` and reuses the runner toolchain.
  When the pinned version differs, targets another OS, or uses a more complex table or array form, mise installs the locked archive.

## Inputs

| Input | Default | Effect |
|:--|:--|:--|
| `version` | empty | The mise release to install; empty reads `min_version` from `mise.toml` in `working_directory` or the repository root |
| `mirror-url` | `https://releases.vsh.dev` | Base URL of the edge issuer for the release mirror; set to empty to download from GitHub |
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
