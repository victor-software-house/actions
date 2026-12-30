#!/bin/sh
#MISE description="Test swift-linux/setup.sh runner reuse, modular overlay install, checksum verification, and fallbacks"
#MISE tags=["check"]
set -eu

repo_root=$(pwd)
script="$repo_root/swift-linux/setup.sh"
tmp=$(mktemp -d)
server_pid=""
cleanup() {
  if [ -n "$server_pid" ]; then
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
  fi
  rm -rf "$tmp"
}
trap cleanup EXIT

srv="$tmp/srv"
repo_prefix="$srv/victor-software-house/swift-linux-toolchain/releases/download/swift-6.4.4-ubuntu26.04"
mkdir -p "$repo_prefix"

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

make_component_arc() {
  comp="$1"
  payload_dir="$tmp/payload-$comp"
  rm -rf "$payload_dir"
  mkdir -p "$payload_dir/usr/bin"
  case "$comp" in
    core)
      cat >"$payload_dir/usr/bin/swift" <<'EOF'
#!/bin/sh
echo "Swift version 6.4.4 (swift-6.4.4-RELEASE)"
EOF
      chmod +x "$payload_dir/usr/bin/swift"
      ;;
    format)
      cat >"$payload_dir/usr/bin/swift-format" <<'EOF'
#!/bin/sh
echo "swift-format 6.4.4"
EOF
      chmod +x "$payload_dir/usr/bin/swift-format"
      ;;
    docc)
      cat >"$payload_dir/usr/bin/docc" <<'EOF'
#!/bin/sh
echo "docc 6.4.4"
EOF
      chmod +x "$payload_dir/usr/bin/docc"
      ;;
  esac
  out_arc="$repo_prefix/swift-6.4.4-ubuntu26.04-x86_64-${comp}.tar.zst"
  tar -C "$payload_dir" -cf - usr | zstd -3 -qq -o "$out_arc"
  printf '%s  %s\n' "$(sha256_of "$out_arc")" "$(basename "$out_arc")" >>"$repo_prefix/swift-6.4.4-ubuntu26.04-x86_64.sha256sums"
}

: >"$repo_prefix/swift-6.4.4-ubuntu26.04-x86_64.sha256sums"
make_component_arc core
make_component_arc format
make_component_arc docc

port_file="$tmp/port"
python3 - "$srv" "$port_file" <<'PY' &
import functools
import http.server
import sys
from pathlib import Path

root = sys.argv[1]
port_file = Path(sys.argv[2])
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=root)
httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
port_file.write_text(str(httpd.server_address[1]), encoding="utf-8")
httpd.serve_forever()
PY
server_pid=$!

wait_tries=0
while [ ! -s "$port_file" ]; do
  wait_tries=$((wait_tries + 1))
  [ "$wait_tries" -lt 50 ] || {
    echo "FAIL: mock HTTP server failed to bind" >&2
    exit 1
  }
  sleep 0.1
done
port=$(cat "$port_file")
base_url="http://127.0.0.1:$port"

cat >"$tmp/os-release" <<'EOF'
ID=ubuntu
VERSION_ID="26.04"
EOF

runner_prefix="$tmp/runner-swift"
mkdir -p "$runner_prefix/usr/bin" "$runner_prefix/usr/lib/swift_static"
cat >"$runner_prefix/usr/bin/swift" <<'EOF'
#!/bin/sh
echo "Swift version 6.4.3 (swift-6.4.3-RELEASE)"
EOF
cat >"$runner_prefix/usr/bin/swift-format" <<'EOF'
#!/bin/sh
echo "runner swift-format"
EOF
chmod +x "$runner_prefix/usr/bin/swift" "$runner_prefix/usr/bin/swift-format"

work="$tmp/repo"
mkdir -p "$work"
cat >"$work/mise.swift.toml" <<'EOF'
[tools]
swift = { version = "6.4.4", os = ["linux"] }
EOF

run_case() {
  case_name="$1"
  shift
  env_file="$tmp/env-$case_name"
  path_file="$tmp/path-$case_name"
  out_file="$tmp/out-$case_name"
  : >"$env_file"
  : >"$path_file"
  : >"$out_file"
  env -i PATH="$runner_prefix/usr/bin:$(dirname "$(command -v zstd)"):/usr/bin:/bin" \
    GITHUB_ENV="$env_file" \
    GITHUB_PATH="$path_file" \
    GITHUB_OUTPUT="$out_file" \
    RUNNER_OS_VAL="Linux" \
    RUNNER_TEMP_VAL="$tmp/rtemp" \
    SWIFT_LINUX_BASE_URL="$base_url" \
    SWIFT_LINUX_OS_RELEASE="$tmp/os-release" \
    SWIFT_LINUX_UNAME_M="x86_64" \
    WORK_DIR="$work" \
    "$@" sh "$script"
}

out_val() { sed -n "s/^$2=//p" "$tmp/out-$1"; }
env_val() { sed -n "s/^$2=//p" "$tmp/env-$1"; }

mkdir -p "$tmp/rtemp"

# 1. Non-Linux skips immediately.
run_case non_linux RUNNER_OS_VAL=macOS SWIFT_VERSION_INPUT=6.4.4 >/dev/null
[ "$(out_val non_linux source)" = "skipped" ] || {
  echo "FAIL case 1" >&2
  exit 1
}

# 2. Exact matching runner Swift (6.4.3) with available components (core,format,static-stdlib) reuses runner.
run_case runner_ok SWIFT_VERSION_INPUT=6.4.3 SWIFT_COMPONENTS=core,format,static-stdlib USE_RUNNER_SWIFT=true >/dev/null
[ "$(out_val runner_ok source)" = "runner" ] || {
  echo "FAIL case 2 source" >&2
  exit 1
}
[ "$(env_val runner_ok MISE_DISABLE_TOOLS)" = "swift" ] || {
  echo "FAIL case 2 env" >&2
  exit 1
}

# 3. Matching runner Swift (6.4.3) missing requested overlay (docc) must NOT reuse runner; 404 + fallback=true yields fallback.
run_case runner_missing_overlay SWIFT_VERSION_INPUT=6.4.3 SWIFT_COMPONENTS=core,docc FALLBACK_UPSTREAM=true >/dev/null 2>&1
[ "$(out_val runner_missing_overlay source)" = "fallback" ] || {
  echo "FAIL case 3 source" >&2
  exit 1
}
[ -z "$(env_val runner_missing_overlay MISE_DISABLE_TOOLS)" ] || {
  echo "FAIL case 3 env" >&2
  exit 1
}

# 4. Version auto-resolved from mise.swift.toml downloads modular core,format and verifies bins.
install_prefix="$tmp/rtemp/mod"
run_case modular_mise MISE_ENV=ci,swift SWIFT_COMPONENTS=format,core INSTALL_DIR="$install_prefix" >/dev/null
[ "$(out_val modular_mise source)" = "modular" ] || {
  echo "FAIL case 4 source" >&2
  exit 1
}
[ "$(out_val modular_mise version)" = "6.4.4" ] || {
  echo "FAIL case 4 version" >&2
  exit 1
}
[ "$(out_val modular_mise components)" = "core,format" ] || {
  echo "FAIL case 4 components" >&2
  exit 1
}
[ "$(env_val modular_mise MISE_DISABLE_TOOLS)" = "swift" ] || {
  echo "FAIL case 4 env" >&2
  exit 1
}
[ -x "$install_prefix/usr/bin/swift-format" ] || {
  echo "FAIL case 4 bin missing" >&2
  exit 1
}
grep -qx "$install_prefix/usr/bin" "$tmp/path-modular_mise" || {
  echo "FAIL case 4 PATH" >&2
  exit 1
}

# 5. Overlaying docc into same prefix preserves existing markers, replaces stale digests, and preserves MISE_DISABLE_TOOLS=rust.
printf 'stale-digest\n' >"$install_prefix/.components/format"
run_case modular_overlay MISE_ENV=ci,swift SWIFT_COMPONENTS=core,format,docc INSTALL_DIR="$install_prefix" MISE_DISABLE_TOOLS=rust >/dev/null
[ -x "$install_prefix/usr/bin/docc" ] || {
  echo "FAIL case 5 docc" >&2
  exit 1
}
expected_format_sha=$(awk '$2 ~ /-format\.tar\.zst$/ { print $1; exit }' "$repo_prefix/swift-6.4.4-ubuntu26.04-x86_64.sha256sums")
[ "$(cat "$install_prefix/.components/format")" = "$expected_format_sha" ] || {
  echo "FAIL case 5 stale format digest not refreshed" >&2
  exit 1
}
[ "$(env_val modular_overlay MISE_DISABLE_TOOLS)" = "rust,swift" ] || {
  echo "FAIL case 5 env" >&2
  exit 1
}

# 6. Unknown component exits non-zero.
if run_case bad_comp SWIFT_VERSION_INPUT=6.4.4 SWIFT_COMPONENTS=bogus >/dev/null 2>&1; then
  echo "FAIL case 6: bogus component should fail" >&2
  exit 1
fi

# 7. Missing release with fallback-upstream=false exits non-zero.
if run_case no_fallback SWIFT_VERSION_INPUT=6.4.99 SWIFT_COMPONENTS=core FALLBACK_UPSTREAM=false >/dev/null 2>&1; then
  echo "FAIL case 7: expected failure when fallback=false" >&2
  exit 1
fi

# 8. Active edge-relay mirror serves archives with no Authorization header, while bad mirror SHA falls back to upstream.
mirror_srv="$tmp/mirror-srv"
mirror_prefix="$mirror_srv/victor-software-house/swift-linux-toolchain/releases/download/swift-6.4.4-ubuntu26.04"
mkdir -p "$mirror_prefix"
cp "$repo_prefix/swift-6.4.4-ubuntu26.04-x86_64-core.tar.zst" "$mirror_prefix/"
printf 'corrupt-mirror-archive\n' >"$mirror_prefix/swift-6.4.4-ubuntu26.04-x86_64-format.tar.zst"

mirror_port_file="$tmp/mirror-port"
mirror_log="$tmp/mirror-requests.log"
: >"$mirror_log"
python3 - "$mirror_srv" "$mirror_port_file" "$mirror_log" <<'PY' &
import functools
import http.server
import sys
from pathlib import Path

root = sys.argv[1]
port_file = Path(sys.argv[2])
log_file = Path(sys.argv[3])

class LoggingHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, format, *args):
        pass

    def do_GET(self):
        auth = self.headers.get("Authorization") or ""
        with log_file.open("a", encoding="utf-8") as f:
            f.write(f"{self.path}|{auth}\n")
        super().do_GET()

handler = functools.partial(LoggingHandler, directory=root)
httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
port_file.write_text(str(httpd.server_address[1]), encoding="utf-8")
httpd.serve_forever()
PY
mirror_pid=$!
cleanup_all() {
  kill "$mirror_pid" 2>/dev/null || true
  wait "$mirror_pid" 2>/dev/null || true
  cleanup
}
trap cleanup_all EXIT

wait_tries=0
while [ ! -s "$mirror_port_file" ]; do
  wait_tries=$((wait_tries + 1))
  [ "$wait_tries" -lt 50 ] || {
    echo "FAIL: mock mirror HTTP server failed to bind" >&2
    exit 1
  }
  sleep 0.1
done
mirror_url="http://127.0.0.1:$(cat "$mirror_port_file")"

mirror_install="$tmp/rtemp/mod-mirror"
run_case modular_mirror MISE_ENV=ci,swift SWIFT_COMPONENTS=core,format INSTALL_DIR="$mirror_install" \
  MIRROR_URL="$mirror_url" EDGE_RELAY_ACTIVE=1 EDGE_RELAY_HOSTS=127.0.0.1 >/dev/null 2>&1
[ "$(out_val modular_mirror source)" = "modular" ] || {
  echo "FAIL case 8 source" >&2
  exit 1
}
[ -x "$mirror_install/usr/bin/swift" ] || {
  echo "FAIL case 8 swift bin missing" >&2
  exit 1
}
[ -x "$mirror_install/usr/bin/swift-format" ] || {
  echo "FAIL case 8 format fallback bin missing" >&2
  exit 1
}
grep -q 'swift-6.4.4-ubuntu26.04-x86_64-core.tar.zst|$' "$mirror_log" || {
  echo "FAIL case 8 mirror request missing or carried Authorization header" >&2
  exit 1
}
! grep -q '/token' "$mirror_log" || {
  echo "FAIL case 8 must not call /token" >&2
  exit 1
}

# 9. Active edge-relay for a different host warns and skips the mirror, downloading from upstream.
before_mirror_reqs=$(wc -l <"$mirror_log" | tr -d ' ')
mismatch_install="$tmp/rtemp/mod-mismatch"
mismatch_err=$(run_case modular_mismatch MISE_ENV=ci,swift SWIFT_COMPONENTS=core INSTALL_DIR="$mismatch_install" \
  MIRROR_URL="$mirror_url" EDGE_RELAY_ACTIVE=1 EDGE_RELAY_HOSTS=other.example.com 2>&1 >/dev/null)
after_mirror_reqs=$(wc -l <"$mirror_log" | tr -d ' ')
[ "$before_mirror_reqs" = "$after_mirror_reqs" ] || {
  echo "FAIL case 9 must not hit mirror when EDGE_RELAY_HOSTS mismatches" >&2
  exit 1
}
[ "$(out_val modular_mismatch source)" = "modular" ] || {
  echo "FAIL case 9 source" >&2
  exit 1
}
printf '%s' "$mismatch_err" | grep -q '::warning::edge-relay is active for other.example.com, not 127.0.0.1' || {
  echo "FAIL case 9 warning" >&2
  exit 1
}

# 10. export-relay.sh exports EDGE_RELAY_HOSTS and merges pre-existing NODE_EXTRA_CA_CERTS.
exp_env="$tmp/swift-export-env"
: >"$exp_env"
mkdir -p "$tmp/rtemp-swift-merge"
swift_existing_ca="$tmp/swift-existing.crt"
swift_relay_ca="$tmp/swift-relay.crt"
printf 'SWIFT-EXISTING-CA' >"$swift_existing_ca"
printf 'SWIFT-RELAY-CA\n' >"$swift_relay_ca"
env -i PATH="/usr/bin:/bin" \
  GITHUB_ENV="$exp_env" \
  RUNNER_TEMP="$tmp/rtemp-swift-merge" \
  NODE_EXTRA_CA_CERTS="$swift_existing_ca" \
  RELAY_OS="Linux" \
  LINUX_CA_CERT_PATH="$swift_relay_ca" \
  RELAY_CA_CERT="$tmp/private/ca.crt" \
  RELAY_HOSTS_CSV="releases.vsh.dev,nix-cache.vsh.dev" \
  sh "$repo_root/swift-linux/export-relay.sh"
swift_bundle="$tmp/rtemp-swift-merge/edge-relay-ca-bundle.crt"
[ "$(sed -n 's/^EDGE_RELAY_HOSTS=//p' "$exp_env")" = "releases.vsh.dev,nix-cache.vsh.dev" ] || {
  echo "FAIL case 10 EDGE_RELAY_HOSTS" >&2
  exit 1
}
[ "$(sed -n 's/^NODE_EXTRA_CA_CERTS=//p' "$exp_env")" = "$swift_bundle" ] || {
  echo "FAIL case 10 bundle path" >&2
  exit 1
}
grep -qx 'SWIFT-EXISTING-CA' "$swift_bundle" || {
  echo "FAIL case 10 existing CA" >&2
  exit 1
}
grep -qx 'SWIFT-RELAY-CA' "$swift_bundle" || {
  echo "FAIL case 10 relay CA" >&2
  exit 1
}

# 11. check-relay.sh accepts :443 (normalized) and rejects :8443; setup.sh rejects :8443 and falls back to upstream.
swift_chk_443="$tmp/swift-chk-443"
: >"$swift_chk_443"
env -i PATH="/usr/bin:/bin" \
  GITHUB_OUTPUT="$swift_chk_443" \
  MIRROR_URL="https://Releases.VSH.dev:443/" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$repo_root/swift-linux/check-relay.sh"
[ "$(sed -n 's/^start=//p' "$swift_chk_443")" = "true" ] || {
  echo "FAIL case 11a start" >&2; exit 1
}
[ "$(sed -n 's/^issuer=//p' "$swift_chk_443")" = "https://releases.vsh.dev" ] || {
  echo "FAIL case 11b issuer" >&2; exit 1
}
[ "$(sed -n 's/^host=//p' "$swift_chk_443")" = "releases.vsh.dev" ] || {
  echo "FAIL case 11c host" >&2; exit 1
}

swift_chk_8443="$tmp/swift-chk-8443"
: >"$swift_chk_8443"
env -i PATH="/usr/bin:/bin" \
  GITHUB_OUTPUT="$swift_chk_8443" \
  MIRROR_URL="https://mirror.example.com:8443" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$repo_root/swift-linux/check-relay.sh"
[ "$(sed -n 's/^start=//p' "$swift_chk_8443")" = "false" ] || {
  echo "FAIL case 11d start" >&2; exit 1
}
[ -z "$(sed -n 's/^issuer=//p' "$swift_chk_8443")" ] || {
  echo "FAIL case 11e issuer" >&2; exit 1
}
[ -z "$(sed -n 's/^host=//p' "$swift_chk_8443")" ] || {
  echo "FAIL case 11f host" >&2; exit 1
}

port_install="$tmp/rtemp/mod-port8443"
port_err=$(run_case modular_port8443 MISE_ENV=ci,swift SWIFT_COMPONENTS=core INSTALL_DIR="$port_install" \
  MIRROR_URL="https://mirror.example.com:8443" EDGE_RELAY_ACTIVE=1 EDGE_RELAY_HOSTS=mirror.example.com 2>&1 >/dev/null)
[ "$(out_val modular_port8443 source)" = "modular" ] || {
  echo "FAIL case 11g source" >&2; exit 1
}
printf '%s' "$port_err" | grep -q 'port 443' || {
  echo "FAIL case 11h warning" >&2; exit 1
}

# 12. SHA-256 mismatch exits non-zero.
printf '0000000000000000000000000000000000000000000000000000000000000000  swift-6.4.4-ubuntu26.04-x86_64-docc.tar.zst\n' \
  >"$repo_prefix/swift-6.4.4-ubuntu26.04-x86_64.sha256sums"
rm -rf "$tmp/rtemp/badsha"
if run_case bad_sha MISE_ENV=ci,swift SWIFT_COMPONENTS=docc INSTALL_DIR="$tmp/rtemp/badsha" >/dev/null 2>&1; then
  echo "FAIL case 12: SHA mismatch should fail" >&2
  exit 1
fi

# 13. Local HTTP cache 3-gate check in swift-linux/check-relay.sh and direct mapped-target download in setup.sh.
# Serve /healthz (200) and /custom-gh/<archive> from a fresh local cache directory (no hardcoded /github/ path).
local_srv="$tmp/local-cache-srv"
mkdir -p "$local_srv/custom-gh/victor-software-house/swift-linux-toolchain/releases/download/swift-6.4.4-ubuntu26.04"
printf 'ok\n' >"$local_srv/healthz"
cp "$repo_prefix/swift-6.4.4-ubuntu26.04-x86_64-core.tar.zst" \
  "$local_srv/custom-gh/victor-software-house/swift-linux-toolchain/releases/download/swift-6.4.4-ubuntu26.04/"
local_port_file="$tmp/local-port"
local_log="$tmp/local-cache.log"
: >"$local_log"
python3 - "$local_srv" "$local_port_file" "$local_log" <<'PY' &
import http.server
import sys
from pathlib import Path

root = sys.argv[1]
port_file = Path(sys.argv[2])
log_file = Path(sys.argv[3])

class LoggingHandler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=root, **kwargs)
    def log_message(self, fmt, *args):
        with log_file.open("a", encoding="utf-8") as f:
            f.write(self.path + "\n")

httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), LoggingHandler)
port_file.write_text(str(httpd.server_address[1]), encoding="utf-8")
httpd.serve_forever()
PY
local_pid=$!
local_tries=0
while [ ! -s "$local_port_file" ]; do
  local_tries=$((local_tries + 1))
  [ "$local_tries" -lt 50 ] || {
    kill "$local_pid" 2>/dev/null || true
    echo "FAIL case 13 server bind" >&2; exit 1
  }
  sleep 0.1
done
local_port=$(cat "$local_port_file")
local_base="http://127.0.0.1:${local_port}"
local_repl=$(printf '{"https://github.com/": "%s/custom-gh/"}' "$local_base")

swift_local_out="$tmp/swift-local-out"
: >"$swift_local_out"
env -i PATH="/usr/bin:/bin" \
  GITHUB_OUTPUT="$swift_local_out" \
  MIRROR_URL="https://releases.vsh.dev" \
  VSH_LOCAL_HTTP_CACHE="$local_base" \
  MISE_URL_REPLACEMENTS="$local_repl" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$repo_root/swift-linux/check-relay.sh"
[ "$(sed -n 's/^start=//p' "$swift_local_out")" = "false" ] || {
  kill "$local_pid" 2>/dev/null || true
  echo "FAIL case 13a start" >&2; exit 1
}
mapped_gh=$(sed -n 's/^local-cache-github-base=//p' "$swift_local_out")
[ "$mapped_gh" = "${local_base}/custom-gh" ] || {
  kill "$local_pid" 2>/dev/null || true
  echo "FAIL case 13b mapped target: $mapped_gh" >&2; exit 1
}

# Restore clean sha256sums for core install test through the mapped local-cache target (without EDGE_RELAY_ACTIVE).
: >"$repo_prefix/swift-6.4.4-ubuntu26.04-x86_64.sha256sums"
printf '%s  %s\n' "$(sha256_of "$repo_prefix/swift-6.4.4-ubuntu26.04-x86_64-core.tar.zst")" "swift-6.4.4-ubuntu26.04-x86_64-core.tar.zst" \
  >>"$repo_prefix/swift-6.4.4-ubuntu26.04-x86_64.sha256sums"
local_install="$tmp/rtemp/mod-local"
run_case modular_local MISE_ENV=ci,swift SWIFT_COMPONENTS=core INSTALL_DIR="$local_install" \
  MIRROR_URL="https://releases.vsh.dev" LOCAL_CACHE_GITHUB_BASE="$mapped_gh" >/dev/null
[ "$(out_val modular_local source)" = "modular" ] || {
  kill "$local_pid" 2>/dev/null || true
  echo "FAIL case 13c source" >&2; exit 1
}
grep -q '/custom-gh/victor-software-house/swift-linux-toolchain/releases/download/swift-6.4.4-ubuntu26.04/swift-6.4.4-ubuntu26.04-x86_64-core.tar.zst' "$local_log" || {
  kill "$local_pid" 2>/dev/null || true
  echo "FAIL case 13d expected archive fetch via mapped custom-gh local cache" >&2
  exit 1
}

# 14. When `MISE_URL_REPLACEMENTS` omits `"https://github.com/"`, `swift-linux/check-relay.sh` falls through to `edge-relay`.
swift_nogh_out="$tmp/swift-nogh-out"
: >"$swift_nogh_out"
env -i PATH="/usr/bin:/bin" \
  GITHUB_OUTPUT="$swift_nogh_out" \
  MIRROR_URL="https://releases.vsh.dev" \
  VSH_LOCAL_HTTP_CACHE="$local_base" \
  MISE_URL_REPLACEMENTS="$(printf '{"https://api.github.com/": "%s/github-api/"}' "$local_base")" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$repo_root/swift-linux/check-relay.sh"
[ "$(sed -n 's/^start=//p' "$swift_nogh_out")" = "true" ] || {
  kill "$local_pid" 2>/dev/null || true
  echo "FAIL case 14a start" >&2; exit 1
}
[ -z "$(sed -n 's/^local-cache-github-base=//p' "$swift_nogh_out")" ] || {
  kill "$local_pid" 2>/dev/null || true
  echo "FAIL case 14b empty target" >&2; exit 1
}

# 15. When EDGE_RELAY_MIRROR_UNHEALTHY=1 from an earlier step, swift-linux/setup.sh skips the mirror and downloads from upstream.
before_unhealthy_reqs=$(wc -l <"$mirror_log" | tr -d ' ')
unhealthy_install="$tmp/rtemp/mod-unhealthy"
unhealthy_err=$(run_case modular_unhealthy MISE_ENV=ci,swift SWIFT_COMPONENTS=core INSTALL_DIR="$unhealthy_install" \
  MIRROR_URL="$mirror_url" EDGE_RELAY_ACTIVE=1 EDGE_RELAY_MIRROR_UNHEALTHY=1 2>&1 >/dev/null)
after_unhealthy_reqs=$(wc -l <"$mirror_log" | tr -d ' ')
[ "$before_unhealthy_reqs" = "$after_unhealthy_reqs" ] || {
  kill "$local_pid" 2>/dev/null || true
  echo "FAIL case 15 must not hit unhealthy mirror" >&2; exit 1
}
[ "$(out_val modular_unhealthy source)" = "modular" ] || {
  kill "$local_pid" 2>/dev/null || true
  echo "FAIL case 15 source" >&2; exit 1
}
printf '%s' "$unhealthy_err" | grep -q '::warning::Release mirror health check failed earlier' || {
  kill "$local_pid" 2>/dev/null || true
  echo "FAIL case 15 warning" >&2; exit 1
}

kill "$local_pid" 2>/dev/null || true
wait "$local_pid" 2>/dev/null || true

echo "✔ swift-linux/setup.sh: all 15 cases passed"
