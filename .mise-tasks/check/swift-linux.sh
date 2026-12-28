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

# 8. SHA-256 mismatch exits non-zero.
printf '0000000000000000000000000000000000000000000000000000000000000000  swift-6.4.4-ubuntu26.04-x86_64-docc.tar.zst\n' \
  >"$repo_prefix/swift-6.4.4-ubuntu26.04-x86_64.sha256sums"
rm -rf "$tmp/rtemp/badsha"
if run_case bad_sha MISE_ENV=ci,swift SWIFT_COMPONENTS=docc INSTALL_DIR="$tmp/rtemp/badsha" >/dev/null 2>&1; then
  echo "FAIL case 8: SHA mismatch should fail" >&2
  exit 1
fi

echo "✔ swift-linux/setup.sh: all 8 cases passed"
