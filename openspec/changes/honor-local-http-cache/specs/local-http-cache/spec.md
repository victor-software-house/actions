# local-http-cache Specification

## Purpose

Define the runner-transparent three-gate contract by which `victor-software-house/actions` honors a runner's loopback HTTP pull-through cache (`VSH_LOCAL_HTTP_CACHE` and `MISE_URL_REPLACEMENTS`) across `actions/mise` and `actions/swift-linux`, and verifies mirror health after fresh `edge-relay` starts.

## ADDED Requirements

### Requirement: Validate `VSH_LOCAL_HTTP_CACHE` as a loopback HTTP base URL

`actions/mise` and `actions/swift-linux` SHALL short-circuit immediately when `VSH_LOCAL_HTTP_CACHE` is unset or empty.
When set, they SHALL accept it only when it uses `http://`, carries no userinfo or invalid characters, and names a loopback host (`127.0.0.1`, `localhost`, or `[::1]`) with a port in `1..65535` and optional path.

#### Scenario: Valid IPv4, localhost, and IPv6 loopback URLs normalize cleanly

- **WHEN** `VSH_LOCAL_HTTP_CACHE` is `http://127.0.0.1:31005/`, `http://LOCALHOST:31005/cache/`, or `http://[::1]:31005`
- **THEN** validation accepts and normalizes the base URL to `http://127.0.0.1:31005`, `http://localhost:31005/cache`, or `http://[::1]:31005`

#### Scenario: Non-loopback, HTTPS, portless, or malformed URL warns and falls through

- **WHEN** `VSH_LOCAL_HTTP_CACHE` is `http://cache.example.com:31005`, `https://127.0.0.1:31005`, `http://127.0.0.1`, `http://127.0.0.1:99999`, or `http://user:pass@127.0.0.1:31005`
- **THEN** `check-relay` emits a `::warning::` annotation and falls cleanly through to `edge-relay`

### Requirement: Validate runner-supplied `MISE_URL_REPLACEMENTS` against the cache base

Before honoring `VSH_LOCAL_HTTP_CACHE`, `check-relay` SHALL verify `MISE_URL_REPLACEMENTS` is a non-empty JSON object whose values are all strings starting with `<base>/`, honoring any route keys configured by the runner without requiring `"https://github.com/"`.
Unset, whitespace, or `{}` SHALL fall through silently to `edge-relay` with no warning.

#### Scenario: Non-empty target-scoped JSON object passes validation

- **WHEN** `VSH_LOCAL_HTTP_CACHE` is `http://127.0.0.1:31005` and `MISE_URL_REPLACEMENTS` maps any non-empty set of keys to strings under `http://127.0.0.1:31005/`
- **THEN** validation passes without requiring hardcoded route patterns

#### Scenario: Empty or `{}` falls through quietly while invalid targets warn

- **WHEN** `MISE_URL_REPLACEMENTS` is unset or `{}`
- **THEN** `check-relay` emits no warning and evaluates `edge-relay`

#### Scenario: Malformed JSON or off-prefix target warns and falls through

- **WHEN** `MISE_URL_REPLACEMENTS` is malformed JSON or maps a key to `https://other.example/`
- **THEN** `check-relay` emits a `::warning::` annotation and falls cleanly through to `edge-relay`

### Requirement: Probe local cache `/healthz` once before honoring local cache mode

After URL and JSON validation pass, `check-relay` SHALL send one `GET <base>/healthz` probe (`--connect-timeout 1 --max-time 1`) and activate `mode=local_cache` only on HTTP `2xx`.
When `mode=local_cache`, `actions/mise` SHALL skip `edge-relay` and `route-mirror` SHALL exit immediately with zero extra probes and zero writes to `GITHUB_ENV`, leaving `MISE_URL_REPLACEMENTS` and `EDGE_RELAY_ACTIVE` untouched.

#### Scenario: Healthy loopback cache activates `local_cache` with zero `GITHUB_ENV` writes

- **WHEN** `MIRROR_URL` is non-empty, `VSH_LOCAL_HTTP_CACHE` and `MISE_URL_REPLACEMENTS` are valid, and `GET <base>/healthz` returns `200`
- **THEN** `check-relay` emits `mode=local_cache` and `start=false`, and `route-mirror` exits `0` without writing `MISE_URL_REPLACEMENTS` or `EDGE_RELAY_ACTIVE` to `GITHUB_ENV`

#### Scenario: Unreachable or non-2xx `/healthz` warns and falls through to `edge-relay`

- **WHEN** `GET <base>/healthz` returns HTTP `503` or refuses connection
- **THEN** `check-relay` emits a `::warning::` annotation, sets `mode=edge_relay`, and starts `edge-relay` when OIDC is available

### Requirement: Preserve `mirror-url: ""` opt-outs and verify fresh `edge-relay` health

When `mirror-url` is empty, `actions/mise` SHALL skip `edge-relay` and write the Astral fallback JSON to `MISE_URL_REPLACEMENTS` in `GITHUB_ENV`, overriding runner and system config.
When `edge-relay` starts fresh in `actions/mise`, `route-mirror` SHALL probe `HEAD <issuer>/healthz` once (1 s connect, 2 s total) and fall back to Astral with a warning if degraded, while skipping redundant probes when reusing `EDGE_RELAY_ACTIVE=1`.

#### Scenario: Empty `mirror-url` overrides local HTTP cache

- **WHEN** `MIRROR_URL` is `""` even while `VSH_LOCAL_HTTP_CACHE` and `MISE_URL_REPLACEMENTS` are set
- **THEN** `check-relay` emits `mode=opt_out` and `start=false`, and `route-mirror` writes the Astral fallback JSON to `GITHUB_ENV`

#### Scenario: Degraded mirror on fresh `edge-relay` start falls back with a warning

- **WHEN** `edge-relay` starts fresh and `HEAD <issuer>/healthz` fails or returns non-2xx
- **THEN** `route-mirror` exports `EDGE_RELAY_ACTIVE=1`, emits a `::warning::` annotation, and writes the Astral fallback JSON to `MISE_URL_REPLACEMENTS`

### Requirement: Remote task hydration accepts loopback targets and falls back cleanly

[`mise/remote-tasks-lib.sh`][mise-rt-sh] and [`mise/remote-tasks-lib.ps1`][mise-rt-ps1] SHALL parse `"https://github.com/"` targets pointing at IPv4, `localhost`, or bracketed IPv6 (`[::1]`) local cache URLs, and fall back to upstream `https://github.com/` when `"https://github.com/"` is unmapped.

#### Scenario: Hydrating a pinned git task over IPv4 or IPv6 local cache

- **WHEN** `MISE_URL_REPLACEMENTS` maps `"https://github.com/"` to `http://127.0.0.1:31005/github/` or `http://[::1]:31005/github/`
- **THEN** `parse_github_mirror_from_replacements` and `Get-GitHubMirrorFromReplacements` return `<base>/github` with empty credentials

### Requirement: `actions/swift-linux` reuses mapped `"https://github.com/"` local cache target

When `mirror-url` is non-empty, all three local-cache gates pass, and `"https://github.com/"` is present in `MISE_URL_REPLACEMENTS`, [`swift-linux/check-relay.sh`][swift-check-sh] SHALL skip `edge-relay` and [`swift-linux/setup.sh`][swift-setup-sh] SHALL download modular `.tar.zst` archives directly from that mapped target URL while keeping `.sha256sums` anchored at GitHub.

#### Scenario: Linux Swift setup uses runner-mapped GitHub target without starting `edge-relay`

- **WHEN** `MIRROR_URL` is non-empty, all three local-cache gates pass, and `MISE_URL_REPLACEMENTS` maps `"https://github.com/"` to `http://127.0.0.1:31005/custom-gh/`
- **THEN** `swift-linux/check-relay.sh` emits `start=false` and `local-cache-github-base=http://127.0.0.1:31005/custom-gh`, and `swift-linux/setup.sh` fetches component archives from `http://127.0.0.1:31005/custom-gh/<repo>/releases/download/<tag>/<archive>`

[mise-rt-ps1]: ../../../../../mise/remote-tasks-lib.ps1
[mise-rt-sh]: ../../../../../mise/remote-tasks-lib.sh
[swift-check-sh]: ../../../../../swift-linux/check-relay.sh
[swift-setup-sh]: ../../../../../swift-linux/setup.sh
