# Tasks: Honor `VSH_LOCAL_HTTP_CACHE`

## 1. OpenSpec validation

- [x] 1.1 Validate this change with `openspec validate --all --strict`.
  2026-12-30 UTC: `openspec validate --all --strict` passed (`1 passed, 0 failed`).

## 2. Shared 3-gate mirror library and `actions/mise` wiring

- [x] 2.1 Implement [`mise/mirror-lib.sh`][mise-mirror-lib-sh] and [`mise/mirror-lib.ps1`][mise-mirror-lib-ps1] with loopback `VSH_LOCAL_HTTP_CACHE` validation, lightweight `MISE_URL_REPLACEMENTS` JSON validation (`jq` / POSIX `awk` / `ConvertFrom-Json`), bounded `/healthz` probes, and `edge_relay`/`fallback` formatting.
  Verify with [`mise/tests/route-mirror.sh`][mise-test-mirror] on POSIX `sh` and `pwsh`.
  2026-12-30 UTC: Implemented with zero-fork pure-shell fast paths; [`mise/tests/route-mirror.sh`][mise-test-mirror] passed all 27 cases on POSIX `sh` and PowerShell 7.7.1.
- [x] 2.2 Refactor [`mise/check-relay.sh`][mise-check-sh], [`mise/check-relay.ps1`][mise-check-ps1], [`mise/route-mirror.sh`][mise-route-sh], [`mise/route-mirror.ps1`][mise-route-ps1], and [`mise/action.yml`][mise-action] so `check-relay` runs all 3 gates once, `route-mirror` exits immediately on `mode=local_cache` with zero `GITHUB_ENV` writes, and fresh `edge-relay` starts verify `HEAD <issuer>/healthz`.
  Verify with `shellcheck -x` and [`mise/tests/route-mirror.sh`][mise-test-mirror].
  2026-12-30 UTC: Refactored with single-pass mode resolution and multi-step `EDGE_RELAY_MIRROR_UNHEALTHY=1` propagation; `mise run lint:shell` and [`mise/tests/route-mirror.sh`][mise-test-mirror] passed.
- [x] 2.3 Allow bracketed IPv6 loopback hosts (`[::1]`) in [`mise/remote-tasks-lib.sh`][mise-rt-sh] and [`mise/remote-tasks-lib.ps1`][mise-rt-ps1], falling back cleanly to upstream `https://github.com/` when unmapped.
  Verify with [`mise/tests/hydrate-remote-tasks.sh`][mise-test-hydrate].
  2026-12-30 UTC: [`mise/tests/hydrate-remote-tasks.sh`][mise-test-hydrate] passed all cases.
- [x] 2.4 Update [`mise/README.md`][mise-readme] to document the 3-gate local HTTP cache contract and fresh `edge-relay` health probe.
  Verify with `mise run lint:md` and `mise run lint:prose`.
  2026-12-30 UTC: `mise run lint:md` and `mise run lint:prose` passed.

## 3. Generalize to `actions/swift-linux`

- [x] 3.1 Update [`swift-linux/check-relay.sh`][swift-check-sh], [`swift-linux/setup.sh`][swift-setup-sh], [`swift-linux/action.yml`][swift-action], and [`swift-linux/README.md`][swift-readme] to share [`mise/mirror-lib.sh`][mise-mirror-lib-sh], reuse the mapped `"https://github.com/"` target directly when active (zero hardcoded `/github/` path), and skip redundant `edge-relay` starts.
  Verify with [`.mise-tasks/check/swift-linux.sh`][swift-test].
  2026-12-30 UTC: Deduplicated URL parsing onto [`mise/mirror-lib.sh`][mise-mirror-lib-sh] and handled `EDGE_RELAY_MIRROR_UNHEALTHY=1`; [`.mise-tasks/check/swift-linux.sh`][swift-test] passed all 15 cases.

## 4. Tests, internal pins, and verification

- [x] 4.1 Expand [`mise/tests/route-mirror.sh`][mise-test-mirror] (POSIX `sh` and `pwsh` against real loopback HTTP servers), [`mise/tests/hydrate-remote-tasks.sh`][mise-test-hydrate], and [`.mise-tasks/check/swift-linux.sh`][swift-test].
  Cover all 3-gate local-cache, empty/`{}` quiet fallback, invalid JSON, unreachable `/healthz`, degraded `edge-relay` `/healthz`, IPv6-loopback, opt-out, and `EDGE_RELAY_ACTIVE` interaction cases.
  Verify with `mise run test:mise` and `mise run check:swift-linux`.
  2026-12-30 UTC: Passed all 27 cases in [`mise/tests/route-mirror.sh`][mise-test-mirror] (sh + pwsh 7.7.1), [`mise/tests/hydrate-remote-tasks.sh`][mise-test-hydrate], and all 15 cases in [`.mise-tasks/check/swift-linux.sh`][swift-test].
- [x] 4.2 Bump internal workflow pins in `.github/workflows/` after the implementation commit, then bump `.github/workflows/template.yml` in the follow-up commit so `mise run check:internal-pins` and `mise run verify` pass cleanly.
  Verify with `mise run verify` and PR CI.
  2026-12-30 UTC: Bumped `mise` pins to `f008c99bb650c2cb3d3ff069197010e9be0bf5d5` and `template-check.yml` to `739c51a9ae883edc7fb062dad1f6fe5b5a708a36`; verified with `mise run verify`.

[mise-action]: ../../../mise/action.yml
[mise-check-ps1]: ../../../mise/check-relay.ps1
[mise-check-sh]: ../../../mise/check-relay.sh
[mise-mirror-lib-ps1]: ../../../mise/mirror-lib.ps1
[mise-mirror-lib-sh]: ../../../mise/mirror-lib.sh
[mise-readme]: ../../../mise/README.md
[mise-route-ps1]: ../../../mise/route-mirror.ps1
[mise-route-sh]: ../../../mise/route-mirror.sh
[mise-rt-ps1]: ../../../mise/remote-tasks-lib.ps1
[mise-rt-sh]: ../../../mise/remote-tasks-lib.sh
[mise-test-hydrate]: ../../../mise/tests/hydrate-remote-tasks.sh
[mise-test-mirror]: ../../../mise/tests/route-mirror.sh
[swift-action]: ../../../swift-linux/action.yml
[swift-check-sh]: ../../../swift-linux/check-relay.sh
[swift-readme]: ../../../swift-linux/README.md
[swift-setup-sh]: ../../../swift-linux/setup.sh
[swift-test]: ../../../.mise-tasks/check/swift-linux.sh
