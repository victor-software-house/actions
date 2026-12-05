#!/bin/sh
#MISE description="Test mise/prepare-cache.sh lock-hash and runner Swift reuse rules"
set -eu

repo_root=$(pwd)
script="$repo_root/mise/prepare-cache.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

work="$tmp/repo"
bin="$tmp/bin"
mkdir -p "$work" "$bin"

cat >"$work/mise.toml" <<'EOF'
[tools]
verctl = "0.9.2"
EOF
cat >"$work/mise.linux.toml" <<'EOF'
[tools]
swift = "6.4.3"
EOF
printf 'lock-root-v1\n' >"$work/mise.lock"
printf 'lock-linux-v1\n' >"$work/mise.linux.lock"
printf 'lock-dev-v1\n' >"$work/mise.dev.lock"

cat >"$bin/swift" <<'EOF'
#!/bin/sh
echo "Swift version 6.4.3 (swift-6.4.3-RELEASE)"
EOF
chmod +x "$bin/swift"

run_case() {
  env_file="$tmp/env-$1"
  : >"$env_file"
  shift
  env -i PATH="$bin:/usr/bin:/bin" GITHUB_ENV="$env_file" WORK_DIR="$work" "$@" sh "$script" >/dev/null
  cat "$env_file"
}

# 1. Matching system Swift on Linux disables mise swift and records a lock hash.
out1=$(run_case match RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=true USE_RUNNER_SWIFT=true)
printf '%s\n' "$out1" | grep -Fx 'MISE_DISABLE_TOOLS=swift' >/dev/null || { echo "FAIL case 1: expected MISE_DISABLE_TOOLS=swift, got: $out1" >&2; exit 1; }
hash1=$(printf '%s\n' "$out1" | sed -n 's/^VSH_MISE_LOCK_HASH=//p')
[ -n "$hash1" ] || { echo "FAIL case 1: missing VSH_MISE_LOCK_HASH" >&2; exit 1; }

# 2. Editing mise.toml and mise.dev.lock leaves VSH_MISE_LOCK_HASH unchanged.
printf '\n# unrelated comment\n' >>"$work/mise.toml"
printf 'lock-dev-v2\n' >"$work/mise.dev.lock"
out2=$(run_case unchanged RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=true USE_RUNNER_SWIFT=true)
hash2=$(printf '%s\n' "$out2" | sed -n 's/^VSH_MISE_LOCK_HASH=//p')
[ "$hash1" = "$hash2" ] || { echo "FAIL case 2: hash drifted across mise.toml/dev.lock edit ($hash1 vs $hash2)" >&2; exit 1; }

# 3. install=false produces a separate cache key and does not disable swift.
out3=$(run_case noinstall RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=false USE_RUNNER_SWIFT=true)
if printf '%s\n' "$out3" | grep -q '^MISE_DISABLE_TOOLS='; then
  echo "FAIL case 3: install=false should not set MISE_DISABLE_TOOLS" >&2
  exit 1
fi
hash3=$(printf '%s\n' "$out3" | sed -n 's/^VSH_MISE_LOCK_HASH=//p')
[ -n "$hash3" ] && [ "$hash3" != "$hash1" ] || { echo "FAIL case 3: install=false hash collided with full install" >&2; exit 1; }

# 4. Mismatched system Swift leaves MISE_DISABLE_TOOLS unset and uses a distinct hash.
cat >"$bin/swift" <<'EOF'
#!/bin/sh
echo "Swift version 6.4.2 (swift-6.4.2-RELEASE)"
EOF
out4=$(run_case mismatch RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=true USE_RUNNER_SWIFT=true)
if printf '%s\n' "$out4" | grep -q '^MISE_DISABLE_TOOLS='; then
  echo "FAIL case 4: mismatched swift version must not disable mise swift" >&2
  exit 1
fi
hash4=$(printf '%s\n' "$out4" | sed -n 's/^VSH_MISE_LOCK_HASH=//p')
[ -n "$hash4" ] && [ "$hash4" != "$hash1" ] || { echo "FAIL case 4: full-swift hash collided with sys-swift hash" >&2; exit 1; }

# 5. Existing MISE_DISABLE_TOOLS entry is preserved when appending swift.
cat >"$bin/swift" <<'EOF'
#!/bin/sh
echo "Swift version 6.4.3 (swift-6.4.3-RELEASE)"
EOF
out5=$(run_case append RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=true USE_RUNNER_SWIFT=true MISE_DISABLE_TOOLS=rust)
printf '%s\n' "$out5" | grep -Fx 'MISE_DISABLE_TOOLS=rust,swift' >/dev/null || { echo "FAIL case 5: expected rust,swift, got: $out5" >&2; exit 1; }

# 6. Explicit cache_key skips VSH_MISE_LOCK_HASH.
out6=$(run_case customkey RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=true CACHE_KEY_INPUT=custom)
if printf '%s\n' "$out6" | grep -q '^VSH_MISE_LOCK_HASH='; then
  echo "FAIL case 6: explicit cache_key should not set VSH_MISE_LOCK_HASH" >&2
  exit 1
fi

echo "✔ mise/prepare-cache.sh: all 6 cases passed"
