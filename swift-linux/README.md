# swift-linux

`swift-linux` provisions only the declared modular Swift Linux toolchain components on Linux runners (from [`victor-software-house/swift-linux-toolchain`](https://github.com/victor-software-house/swift-linux-toolchain)), or reuses an exact matching runner Swift installation when all requested components are already present.

## Caller

Call the action before `victor-software-house/actions/mise` in Linux jobs that run Swift (grant `id-token: write` to download archives through the release mirror over `edge-relay` mTLS; no mirror secrets are required):

```yaml
- name: Install Swift toolchain
  if: runner.os == 'Linux'
  uses: victor-software-house/actions/swift-linux@<commit> # main, <date>
  with:
    version: "6.4.4"
    components: core
```

## Components

Every archive matches the upstream `swiftlang/swift` split and extracts into one shared prefix (`usr/...`):

- `core` (always installed first): compiler, SwiftPM, Swift Testing, XCTest, `clang`, `lld`, `swift-symbolgraph-extract`, `swift-api-digester`, `swift sdk`, runtime shared libraries
- `format`: `swift-format`
- `docc`: `docc` + render template bundle
- `static-stdlib`: `usr/lib/swift_static` (needed only for glibc `--static-swift-stdlib`)
- `wasm`: `wasmkit`
- `clangd`: `clangd`
- `lsp`: `sourcekit-lsp` + `libsourcekitdInProc.so`
- `lldb`: `lldb*`, `repl_swift`, `liblldb*`, bundled Python
- `embedded`: `usr/lib/swift/embedded`

Passing `all` expands to all 9 components.

## Behavior

- Non-Linux runners exit 0 immediately with `source=skipped`.
- On Linux, when `mirror-url` is non-empty, `check-relay.sh` evaluates three local HTTP cache gates (`VSH_LOCAL_HTTP_CACHE` loopback URL, valid runner `MISE_URL_REPLACEMENTS` targeting `<base>/`, and `GET <base>/healthz` HTTP `2xx`).
  When all three pass with a `"https://github.com/"` mapping, the action skips `edge-relay` and downloads modular `.tar.zst` archives directly from that mapped target while keeping `.sha256sums` anchored at GitHub.
- Otherwise, the action starts `victor-software-house/edge-relay` for `mirror-url` (`https://releases.vsh.dev` by default) when `mirror-url` is non-empty, `ACTIONS_ID_TOKEN_REQUEST_URL` is set, and `EDGE_RELAY_ACTIVE` is not `1`.
  It then exports `EDGE_RELAY_ACTIVE=1`, `EDGE_RELAY_HOSTS`, and a runner-readable `NODE_EXTRA_CA_CERTS` path (merging any existing readable PEM file into a bundle).
  When `EDGE_RELAY_ACTIVE` is `1` for a different host, it warns and downloads from GitHub.
- Empty `version` reads the active `mise` configuration (`MISE_ENV`, `mise.linux.toml`, `mise.toml`, `.config/mise/conf.d/*.toml`) using the same precedence and `os = ["linux"]` rules as `actions/mise`.
- With `use-runner-swift: true`, if `swift` on `PATH` matches `version` and every requested component exists in its toolchain prefix, sets `MISE_DISABLE_TOOLS=swift` and exits 0 with `source=runner`.
- Otherwise it downloads `<stem>.sha256sums` from GitHub and each missing `<stem>-<component>.tar.zst` through `mirror-url` over `edge-relay` mTLS when active, falling back to GitHub on error or digest mismatch.
  It verifies SHA-256 digests, extracts into `install-dir`, prepends `<install-dir>/usr/bin` to `GITHUB_PATH`, verifies `swift --version`, and appends `swift` to `MISE_DISABLE_TOOLS`.
- If a modular release tag does not exist (`HTTP 404`) and `fallback-upstream: true`, warns and exits 0 with `source=fallback` so `mise` installs the upstream toolchain as usual.

## Inputs

| Input | Default | Effect |
|:--|:--|:--|
| `version` | empty | Swift version (`6.4.4`); empty resolves from active `mise*.toml` |
| `components` | `core` | Comma-separated list of components (or `all`) |
| `distro` | `auto` | Distro slug (`ubuntu26.04`) |
| `arch` | `auto` | Target arch (`x86_64` or `aarch64`) |
| `use-runner-swift` | `true` | Reuse runner Swift when version and components match |
| `toolchain-repo` | `victor-software-house/swift-linux-toolchain` | GitHub owner/repo serving modular releases |
| `mirror-url` | `https://releases.vsh.dev` | Base URL of the edge issuer for the release mirror; empty downloads from GitHub |
| `fallback-upstream` | `true` | Fall back to `mise` upstream Swift when a modular tag is absent |
| `install-dir` | empty | Prefix directory (`${RUNNER_TEMP}/swift-<ver>-<distro>-<arch>`) |
| `disable-mise-swift` | `true` | Append `swift` to `MISE_DISABLE_TOOLS` when provisioned |
| `working_directory` | empty | Working directory for `mise` pin discovery |
| `mise_env` | empty | Active `MISE_ENV` list for pin discovery |

## Outputs

| Output | Effect |
|:--|:--|
| `source` | `runner`, `modular`, `fallback`, or `skipped` |
| `version` | Resolved Swift version |
| `prefix` | Active toolchain root containing `usr/` |
| `bin-dir` | Active `usr/bin` directory |
| `components` | Normalized component CSV |
