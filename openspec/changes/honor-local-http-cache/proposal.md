# Honor `VSH_LOCAL_HTTP_CACHE` in release mirror actions

## Why

Self-hosted runners that host a loopback HTTP pull-through cache export `VSH_LOCAL_HTTP_CACHE` (such as `http://127.0.0.1:31005`) and a matching `MISE_URL_REPLACEMENTS` JSON map covering GitHub downloads, GitHub release and tag metadata API calls, and organization GHCR reads.
Today [`mise/check-relay.sh`][mise-check-sh] and [`mise/route-mirror.sh`][mise-route-sh] ignore `VSH_LOCAL_HTTP_CACHE`.
Every job starts a redundant `edge-relay` daemon and overwrites `MISE_URL_REPLACEMENTS` with only two `releases.vsh.dev` routes (`github.com/` and `ghcr.io/`).

That overwrite causes two failures:

1. Downloads bypass the runner host's local pull-through cache for `github.com` release assets, commit archives, and organization GHCR reads.
2. The runner's authenticated `api.github.com` release and tag metadata route disappears from `MISE_URL_REPLACEMENTS`.
   Later steps that run `mise` (such as sub-directory tasks or lazy tool installs) then send unauthenticated requests to `api.github.com` and fail with HTTP 403 (`0/60` core rate limit).

[`swift-linux/check-relay.sh`][swift-check-sh] and [`swift-linux/setup.sh`][swift-setup-sh] have the same cache-bypass defect on Linux runners because they ignore `VSH_LOCAL_HTTP_CACHE` and start `edge-relay` before fetching modular archives.
In addition, when `edge-relay` starts on runners without a local cache, `actions/mise` currently routes downloads through the mirror without verifying that the mirror's `/healthz` endpoint answers.

## What Changes

1. Define one generic, ultra-low-overhead routing contract in [`mise/mirror-lib.sh`][mise-mirror-lib-sh] and [`mise/mirror-lib.ps1`][mise-mirror-lib-ps1], consumed by [`mise/check-relay.sh`][mise-check-sh], [`mise/check-relay.ps1`][mise-check-ps1], [`mise/route-mirror.sh`][mise-route-sh], [`mise/route-mirror.ps1`][mise-route-ps1], and [`swift-linux/check-relay.sh`][swift-check-sh].
2. When `mirror-url` is non-empty, evaluate three local-cache gates once inside `check-relay`:
   - `VSH_LOCAL_HTTP_CACHE` is a valid loopback `http://` base URL (`127.0.0.1`, `localhost`, or `[::1]` with explicit port `1..65535`).
   - Runner-supplied `MISE_URL_REPLACEMENTS` is a non-empty JSON object whose values are all strings starting with `<base>/` (with zero hardcoded route patterns in `actions`).
   - `GET <base>/healthz` responds HTTP `2xx` within 1 second.
   When all three pass, skip `edge-relay`, emit `mode=local_cache`, and let `route-mirror` exit immediately with zero extra probes and zero writes to `GITHUB_ENV` (leaving both `MISE_URL_REPLACEMENTS` and `EDGE_RELAY_ACTIVE` untouched).
3. When `mirror-url` is empty (`""`), honor the explicit opt-out by skipping `edge-relay` and writing the Astral fallback JSON into `MISE_URL_REPLACEMENTS` in `GITHUB_ENV` (overriding both runner env and system config).
4. When `edge-relay` starts fresh in `actions/mise`, probe `HEAD <issuer>/healthz` once (1 s connect, 2 s total) before writing `MISE_URL_REPLACEMENTS`, falling back to GitHub/Astral with a warning if degraded. Skip redundant health probes when reusing `EDGE_RELAY_ACTIVE=1`.
5. Support IPv6 loopback (`[::1]`) targets in [`mise/remote-tasks-lib.sh`][mise-rt-sh] and [`mise/remote-tasks-lib.ps1`][mise-rt-ps1] so [`mise/hydrate-remote-tasks.sh`][mise-hydrate-sh] and [`mise/hydrate-remote-tasks.ps1`][mise-hydrate-ps1] fetch pinned archives through any valid local cache `"https://github.com/"` target.
6. Honor the same three gates in [`swift-linux/check-relay.sh`][swift-check-sh] and [`swift-linux/setup.sh`][swift-setup-sh]: when `"https://github.com/"` is mapped in `MISE_URL_REPLACEMENTS`, use that target URL directly and skip `edge-relay` (zero hardcoded `/github/` path).
7. Keep [`mise/action.yml`][mise-action] free of new token-persistence inputs and keep [`r2-credentials/action.yml`][r2-action] unchanged so jobs that request short-lived R2 credentials still start `edge-relay` independently when needed.

## Impact

- Affected actions: [`mise/`][mise-dir] and [`swift-linux/`][swift-dir].
- Unchanged actions: [`r2-credentials/`][r2-dir] and [`mbx-cache/`][mbx-dir].
- Affected documentation: [`mise/README.md`][mise-readme] and [`swift-linux/README.md`][swift-readme].
- Affected tests: [`mise/tests/route-mirror.sh`][mise-test-mirror], [`mise/tests/hydrate-remote-tasks.sh`][mise-test-hydrate], and [`.mise-tasks/check/swift-linux.sh`][swift-test].

[mise-action]: ../../../mise/action.yml
[mise-check-ps1]: ../../../mise/check-relay.ps1
[mise-check-sh]: ../../../mise/check-relay.sh
[mise-dir]: ../../../mise/
[mise-hydrate-ps1]: ../../../mise/hydrate-remote-tasks.ps1
[mise-hydrate-sh]: ../../../mise/hydrate-remote-tasks.sh
[mise-mirror-lib-ps1]: ../../../mise/mirror-lib.ps1
[mise-mirror-lib-sh]: ../../../mise/mirror-lib.sh
[mise-readme]: ../../../mise/README.md
[mise-route-ps1]: ../../../mise/route-mirror.ps1
[mise-route-sh]: ../../../mise/route-mirror.sh
[mise-rt-ps1]: ../../../mise/remote-tasks-lib.ps1
[mise-rt-sh]: ../../../mise/remote-tasks-lib.sh
[mise-test-hydrate]: ../../../mise/tests/hydrate-remote-tasks.sh
[mise-test-mirror]: ../../../mise/tests/route-mirror.sh
[mbx-dir]: ../../../mbx-cache/
[r2-action]: ../../../r2-credentials/action.yml
[r2-dir]: ../../../r2-credentials/
[swift-check-sh]: ../../../swift-linux/check-relay.sh
[swift-dir]: ../../../swift-linux/
[swift-readme]: ../../../swift-linux/README.md
[swift-setup-sh]: ../../../swift-linux/setup.sh
[swift-test]: ../../../.mise-tasks/check/swift-linux.sh
