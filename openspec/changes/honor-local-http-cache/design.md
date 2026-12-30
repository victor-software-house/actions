# Design: Honor `VSH_LOCAL_HTTP_CACHE`

## Context

A runner host can provide a local loopback HTTP pull-through cache (exported as `VSH_LOCAL_HTTP_CACHE`, for example `http://127.0.0.1:31005`) together with its own declarative `MISE_URL_REPLACEMENTS` JSON map.
When the host disables the cache service, the runner clears `VSH_LOCAL_HTTP_CACHE=""` and sets `MISE_URL_REPLACEMENTS="{}"`.
On runners without a local cache (such as GitHub-hosted runners), `VSH_LOCAL_HTTP_CACHE` is unset.

Because `victor-software-house/actions` is a public repository and runner images own their cache routes, `actions` must stay runner-transparent: zero hardcoded local route paths, zero hardcoded org hostnames in the local-cache check, and zero extra overhead when `VSH_LOCAL_HTTP_CACHE` is unset.

## Decisions

### 1. Honor runner-owned `MISE_URL_REPLACEMENTS` untouched instead of synthesizing routes in `actions`

When all three local-cache gates pass, [`mise/check-relay.sh`][mise-check-sh] and [`mise/check-relay.ps1`][mise-check-ps1] emit `mode=local_cache` and `start=false`.
[`mise/route-mirror.sh`][mise-route-sh] and [`mise/route-mirror.ps1`][mise-route-ps1] see `RELAY_MODE=local_cache`, print one line, and exit `0` immediately with zero writes to `GITHUB_ENV`.
The runner's `MISE_URL_REPLACEMENTS` remains intact for [`victor-software-house/mise-action`][mise-action-repo], [`mise/hydrate-remote-tasks.sh`][mise-hydrate-sh], and every subsequent `mise` invocation, while `EDGE_RELAY_ACTIVE` stays unset so later steps (such as [`r2-credentials/action.yml`][r2-action]) can start `edge-relay` if needed.

**Alternative considered:** Hardcode `/github/`, `/github-api/`, and `/ghcr/` route templates inside `actions/mise` and rewrite `MISE_URL_REPLACEMENTS`.

**Why the alternative lost:** Duplicating runner route regexes in `actions` creates split-brain drift whenever a runner adds or changes cache routes and leaks runner implementation details into a public action repository.

### 2. Enforce three fast gates once in `check-relay` with zero duplicate probes

When `mirror-url` is non-empty and `VSH_LOCAL_HTTP_CACHE` is unset or empty, `check-relay` short-circuits in pure shell with zero subprocesses and zero network calls.
When `VSH_LOCAL_HTTP_CACHE` is non-empty, `check-relay` evaluates three gates in optimal order:

1. **Loopback URL validation (0 subprocesses):** Require `http://` scheme, safe URL characters (`[A-Za-z0-9._~:/\[\]-]`, no userinfo, query, fragment, or control chars), explicit TCP port `1..65535`, and host in `{127.0.0.1, localhost, [::1]}`.
2. **Runner `MISE_URL_REPLACEMENTS` validation (CPU-only, before network):** Treat unset, whitespace, or `{}` as `empty` (quiet fallback for unrolled images or disabled cache, zero warnings). Otherwise validate with one lightweight `jq` pass (or pure POSIX `awk` fallback when `jq` is absent, failing closed; built-in `ConvertFrom-Json` on PowerShell; never Node, Bun, or Python). Validation requires a non-empty JSON object whose values are all strings starting with `<base>/`. Any route set is honored without requiring `"https://github.com/"`.
3. **Live loopback health probe (`<2 ms`):** Send `GET <base>/healthz` (`--connect-timeout 1 --max-time 1`) and require HTTP `2xx`. This is required because `mise` does not auto-fallback on `ECONNREFUSED`.

If Gate 1, Gate 2 (non-empty invalid JSON or off-prefix target), or Gate 3 fails, `check-relay` emits one `::warning::` annotation and falls cleanly through to `edge-relay`.
Because `check-relay` passes `mode=local_cache` to `route-mirror`, the second step runs zero probes and zero JSON parses.

### 3. Preserve explicit `mirror-url: ""` opt-outs and verify fresh `edge-relay` health

Routing resolves through one deterministic state machine:

```text
MIRROR_URL empty
  -> mode = opt_out (skip relay, write Astral fallback to GITHUB_ENV)
MIRROR_URL invalid
  -> mode = opt_out (warn, skip relay, write Astral fallback to GITHUB_ENV)
MIRROR_URL valid AND all 3 local-cache gates pass
  -> mode = local_cache (skip relay, 0 writes to GITHUB_ENV, keep MISE_URL_REPLACEMENTS & EDGE_RELAY_ACTIVE untouched)
otherwise
  -> mode = edge_relay (start relay when OIDC present and EDGE_RELAY_ACTIVE != 1;
     on fresh relay start, probe HEAD <issuer>/healthz once with 1s connect / 2s total;
     fallback to Astral with ::warning:: if start or healthz fails;
     skip redundant probe when reusing EDGE_RELAY_ACTIVE=1)
```

Writing the Astral fallback JSON on `mirror-url: ""` overrides both runner env and `/etc/mise/config.toml` so explicit opt-outs work identically on every runner.
Probing `HEAD <issuer>/healthz` on a fresh `edge-relay` start catches degraded edge-to-mirror bindings before `mise` begins downloading tools, without adding round-trips when later steps reuse `EDGE_RELAY_ACTIVE=1`.

### 4. Keep token isolation intact with zero new `action.yml` inputs

Runners with a local HTTP cache authenticate `api.github.com` release and tag metadata requests on the host through their own `/github-api/` replacement rule, exposing zero tokens in `GITHUB_ENV`.
[`mise/action.yml`][mise-action] adds no `persist_github_token` input and preserves zero job-level differences between runner classes.

### 5. Share `mise/mirror-lib.sh` with `actions/swift-linux` and support IPv6 in remote-task hydration

[`swift-linux/check-relay.sh`][swift-check-sh] sources [`mise/mirror-lib.sh`][mise-mirror-lib-sh] and runs the same three-gate check once.
When all three gates pass and `"https://github.com/"` is mapped in `MISE_URL_REPLACEMENTS`, `swift-linux/check-relay.sh` skips `edge-relay` and passes that mapped target URL via `local-cache-github-base` to [`swift-linux/setup.sh`][swift-setup-sh].
[`swift-linux/setup.sh`][swift-setup-sh] fetches modular `.tar.zst` archives directly from that target (zero hardcoded `/github/` path) while keeping `.sha256sums` anchored at GitHub.
When `"https://github.com/"` is unmapped or any gate fails, `swift-linux` falls cleanly through to `edge-relay`.
[`mise/remote-tasks-lib.sh`][mise-rt-sh] and [`mise/remote-tasks-lib.ps1`][mise-rt-ps1] allow bracketed IPv6 loopback hosts (`[::1]`) when reading `"https://github.com/"` from `MISE_URL_REPLACEMENTS`, falling back cleanly to upstream `https://github.com/` when unmapped.

## Risks / Trade-offs

- **Unrolled runner images without `MISE_URL_REPLACEMENTS`:** Gate 2 treats empty or `{}` as a quiet fallback to `edge-relay`, avoiding false warnings during image rollout while keeping CI green.
- **Public repository constraints:** All code, docs, tests, and OpenSpec prose remain generic to `VSH_LOCAL_HTTP_CACHE` and never reference private repositories, hosts, or addresses.

[mise-action]: ../../../mise/action.yml
[mise-action-repo]: https://github.com/victor-software-house/mise-action
[mise-check-ps1]: ../../../mise/check-relay.ps1
[mise-check-sh]: ../../../mise/check-relay.sh
[mise-hydrate-sh]: ../../../mise/hydrate-remote-tasks.sh
[mise-mirror-lib-sh]: ../../../mise/mirror-lib.sh
[mise-route-ps1]: ../../../mise/route-mirror.ps1
[mise-route-sh]: ../../../mise/route-mirror.sh
[mise-rt-ps1]: ../../../mise/remote-tasks-lib.ps1
[mise-rt-sh]: ../../../mise/remote-tasks-lib.sh
[r2-action]: ../../../r2-credentials/action.yml
[swift-check-sh]: ../../../swift-linux/check-relay.sh
[swift-setup-sh]: ../../../swift-linux/setup.sh
