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
min_version = "2026.12.20"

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
  case_name="$1"
  shift
  env_file="$tmp/env-$case_name"
  out_file="$tmp/out-$case_name"
  : >"$env_file"
  : >"$out_file"
  env -i PATH="$bin:/usr/bin:/bin" GITHUB_ENV="$env_file" GITHUB_OUTPUT="$out_file" WORK_DIR="$work" "$@" sh "$script" >/dev/null
}

env_val() {
  sed -n "s/^$2=//p" "$tmp/env-$1"
}

out_val() {
  sed -n "s/^$2=//p" "$tmp/out-$1"
}

# 1. Matching system Swift on Linux disables mise swift and emits disable_tools/lock_hash/cache_key outputs.
run_case match RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=true USE_RUNNER_SWIFT=true
[ "$(env_val match MISE_DISABLE_TOOLS)" = "swift" ] || { echo "FAIL case 1: expected MISE_DISABLE_TOOLS=swift" >&2; exit 1; }
[ "$(out_val match disable_tools)" = "swift" ] || { echo "FAIL case 1: expected disable_tools output swift" >&2; exit 1; }
hash1=$(out_val match lock_hash)
key1=$(out_val match cache_key)
[ -n "$hash1" ] || { echo "FAIL case 1: missing lock_hash output" >&2; exit 1; }
case "$key1" in
  *"-lock-$hash1") ;;
  *) echo "FAIL case 1: unexpected cache_key output: $key1" >&2; exit 1 ;;
esac

# 2. Editing comments, [tasks], or mise.dev.lock leaves lock_hash unchanged.
cat >>"$work/mise.toml" <<'EOF'

# unrelated comment
[tasks.hello]
run = "echo hi"
EOF
printf 'lock-dev-v2\n' >"$work/mise.dev.lock"
run_case unchanged RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=true USE_RUNNER_SWIFT=true
hash2=$(out_val unchanged lock_hash)
[ "$hash1" = "$hash2" ] || { echo "FAIL case 2: hash drifted across comment/task/dev.lock edit ($hash1 vs $hash2)" >&2; exit 1; }

# 3. Changing [tools] without updating mise.lock still changes lock_hash.
cat >"$work/mise.toml" <<'EOF'
min_version = "2026.12.20"

[tools]
verctl = "0.9.3"
EOF
run_case tools_edit RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=true USE_RUNNER_SWIFT=true
hash_tools=$(out_val tools_edit lock_hash)
[ -n "$hash_tools" ] && [ "$hash_tools" != "$hash1" ] || { echo "FAIL case 3: [tools] edit did not bust lock_hash" >&2; exit 1; }

# Restore mise.toml for remaining tests.
cat >"$work/mise.toml" <<'EOF'
min_version = "2026.12.20"

[tools]
verctl = "0.9.2"
EOF

# 4. install=false produces a separate cache key and does not disable swift.
run_case noinstall RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=false USE_RUNNER_SWIFT=true
[ -z "$(env_val noinstall MISE_DISABLE_TOOLS)" ] || { echo "FAIL case 4: install=false should not set MISE_DISABLE_TOOLS" >&2; exit 1; }
hash4=$(out_val noinstall lock_hash)
[ -n "$hash4" ] && [ "$hash4" != "$hash1" ] || { echo "FAIL case 4: install=false hash collided with full install" >&2; exit 1; }

# 5. Mismatched system Swift leaves MISE_DISABLE_TOOLS unset and uses a distinct hash.
cat >"$bin/swift" <<'EOF'
#!/bin/sh
echo "Swift version 6.4.2 (swift-6.4.2-RELEASE)"
EOF
run_case mismatch RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=true USE_RUNNER_SWIFT=true
[ -z "$(env_val mismatch MISE_DISABLE_TOOLS)" ] || { echo "FAIL case 5: mismatched swift must not disable mise swift" >&2; exit 1; }
hash5=$(out_val mismatch lock_hash)
[ -n "$hash5" ] && [ "$hash5" != "$hash1" ] || { echo "FAIL case 5: full-swift hash collided with sys-swift hash" >&2; exit 1; }

# 6. Higher-precedence MISE_ENV table/array swift pin blocks fallback to lower-precedence string pin.
cat >"$bin/swift" <<'EOF'
#!/bin/sh
echo "Swift version 6.4.3 (swift-6.4.3-RELEASE)"
EOF
cat >"$work/mise.ci.toml" <<'EOF'
[tools]
swift = { version = "6.4.2" }
EOF
run_case env_complex RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=true USE_RUNNER_SWIFT=true
[ -z "$(env_val env_complex MISE_DISABLE_TOOLS)" ] || { echo "FAIL case 6: table pin in mise.ci.toml must not fall back to mise.linux.toml" >&2; exit 1; }
rm "$work/mise.ci.toml"

# 6b. Inline table with extra options returns COMPLEX and blocks fallback.
cat >"$work/mise.ci.toml" <<'EOF'
[tools]
swift = { version = "6.4.3", install_env = { FOO = "1" } }
EOF
run_case env_extra_opts RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=true USE_RUNNER_SWIFT=true
[ -z "$(env_val env_extra_opts MISE_DISABLE_TOOLS)" ] || { echo "FAIL case 6b: extra-option table pin must not reuse runner Swift" >&2; exit 1; }
rm "$work/mise.ci.toml"

# 7. Higher-precedence MISE_ENV string swift pin overrides mise.linux.toml.
cat >"$work/mise.ci.toml" <<'EOF'
[tools]
swift = "6.4.2"
EOF
run_case env_override RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=true USE_RUNNER_SWIFT=true
[ -z "$(env_val env_override MISE_DISABLE_TOOLS)" ] || { echo "FAIL case 7: mise.ci.toml pin 6.4.2 must override mise.linux.toml 6.4.3" >&2; exit 1; }
rm "$work/mise.ci.toml"

# 8. Existing MISE_DISABLE_TOOLS entry is preserved when appending swift.
run_case append RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=true USE_RUNNER_SWIFT=true MISE_DISABLE_TOOLS=rust
[ "$(env_val append MISE_DISABLE_TOOLS)" = "rust,swift" ] || { echo "FAIL case 8: expected rust,swift" >&2; exit 1; }
[ "$(out_val append disable_tools)" = "rust,swift" ] || { echo "FAIL case 8: expected disable_tools output rust,swift" >&2; exit 1; }

# 9. Explicit cache_key emits empty lock_hash/cache_key outputs and leaves GITHUB_ENV free of cache hash vars.
run_case customkey RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=true CACHE_KEY_INPUT=custom
[ -z "$(out_val customkey lock_hash)" ] || { echo "FAIL case 9: expected empty lock_hash" >&2; exit 1; }
[ -z "$(out_val customkey cache_key)" ] || { echo "FAIL case 9: expected empty cache_key" >&2; exit 1; }
if grep -q 'VSH_MISE_LOCK_HASH' "$tmp/env-customkey"; then
  echo "FAIL case 9: GITHUB_ENV should not contain VSH_MISE_LOCK_HASH" >&2
  exit 1
fi

# 10. Explicit MISE_DISABLE_TOOLS=swift shares the exact same cache key as auto-disabled runner Swift
# and persists MISE_DISABLE_TOOLS to GITHUB_ENV for subsequent steps.
run_case explicit_disable RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=true USE_RUNNER_SWIFT=true MISE_DISABLE_TOOLS=swift
[ "$(env_val explicit_disable MISE_DISABLE_TOOLS)" = "swift" ] || { echo "FAIL case 10: explicit MISE_DISABLE_TOOLS must persist to GITHUB_ENV" >&2; exit 1; }
[ "$(out_val explicit_disable disable_tools)" = "swift" ] || { echo "FAIL case 10: expected disable_tools output swift" >&2; exit 1; }
hash10=$(out_val explicit_disable lock_hash)
[ "$hash10" = "$hash1" ] || { echo "FAIL case 10: explicit MISE_DISABLE_TOOLS=swift diverged from auto-disabled runner Swift ($hash10 vs $hash1)" >&2; exit 1; }

# 11. Scoped mise.swift.toml with os = ["linux"] reuses runner Swift when MISE_ENV=ci,swift.
rm "$work/mise.linux.toml" "$work/mise.linux.lock"
cat >"$work/mise.swift.toml" <<'EOF'
[tools]
swift = { version = "6.4.3", os = ["linux"] }
EOF
printf 'lock-swift-v1\n' >"$work/mise.swift.lock"
run_case scoped_linux RUNNER_OS=Linux MISE_ENV=ci,swift INSTALL_MODE=true USE_RUNNER_SWIFT=true
[ "$(env_val scoped_linux MISE_DISABLE_TOOLS)" = "swift" ] || { echo "FAIL case 11: expected MISE_DISABLE_TOOLS=swift for os=[\"linux\"]" >&2; exit 1; }
[ "$(out_val scoped_linux disable_tools)" = "swift" ] || { echo "FAIL case 11: expected disable_tools output swift for os=[\"linux\"]" >&2; exit 1; }

# 12. Scoped mise.swift.toml with os = ["macos"] does not reuse Linux runner Swift.
cat >"$work/mise.swift.toml" <<'EOF'
[tools]
swift = { version = "6.4.3", os = ["macos"] }
EOF
run_case scoped_macos RUNNER_OS=Linux MISE_ENV=ci,swift INSTALL_MODE=true USE_RUNNER_SWIFT=true
[ -z "$(env_val scoped_macos MISE_DISABLE_TOOLS)" ] || { echo "FAIL case 12: os=[\"macos\"] must not match Linux runner Swift" >&2; exit 1; }

# 12b. Higher-precedence os = ["macos"] entry skips cleanly so lower-precedence Linux pin still applies.
cat >"$work/mise.swift.toml" <<'EOF'
[tools]
swift = { version = "6.4.3", os = ["linux"] }
EOF
cat >"$work/mise.ci.toml" <<'EOF'
[tools]
swift = { version = "6.4.2", os = ["macos"] }
EOF
run_case scoped_fallthrough RUNNER_OS=Linux MISE_ENV=swift,ci INSTALL_MODE=true USE_RUNNER_SWIFT=true
[ "$(env_val scoped_fallthrough MISE_DISABLE_TOOLS)" = "swift" ] || { echo "FAIL case 12b: expected os=[\"macos\"] override to skip and match mise.swift.toml" >&2; exit 1; }
rm "$work/mise.ci.toml"

# 13. Empty INPUT_VERSION reads min_version from WORK_DIR/mise.toml.
[ "$(out_val match version)" = "2026.12.20" ] || { echo "FAIL case 13: expected version 2026.12.20 from mise.toml" >&2; exit 1; }

# 14. Explicit INPUT_VERSION overrides mise.toml min_version.
run_case override_ver RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=true INPUT_VERSION=2026.12.19
[ "$(out_val override_ver version)" = "2026.12.19" ] || { echo "FAIL case 14: expected explicit override 2026.12.19" >&2; exit 1; }

# 15. Single-quoted min_version works and table-scoped min_version is ignored.
sub_single="$tmp/single"
mkdir -p "$sub_single"
cat >"$sub_single/mise.toml" <<'EOF'
min_version = '2026.12.17'

[settings]
min_version = "9999.0.0"
EOF
env -i PATH="$bin:/usr/bin:/bin" GITHUB_OUTPUT="$tmp/out-single" WORK_DIR="$sub_single" RUNNER_OS=Linux sh "$script" >/dev/null
[ "$(out_val single version)" = "2026.12.17" ] || { echo "FAIL case 15: expected single-quoted 2026.12.17" >&2; exit 1; }

# 16. Subdirectory WORK_DIR without min_version falls back to repository root mise.toml.
mkdir -p "$work/subpkg"
cat >"$work/subpkg/mise.toml" <<'EOF'
[tools]
verctl = "0.9.3"
EOF
(
  cd "$work"
  env -i PATH="$bin:/usr/bin:/bin" GITHUB_OUTPUT="$tmp/out-fallback" WORK_DIR="subpkg" RUNNER_OS=Linux sh "$script" >/dev/null
)
[ "$(out_val fallback version)" = "2026.12.20" ] || { echo "FAIL case 16: expected fallback root version 2026.12.20" >&2; exit 1; }

# 17. Missing both INPUT_VERSION and mise.toml min_version fails cleanly.
empty_dir="$tmp/empty"
mkdir -p "$empty_dir"
if (
  cd "$empty_dir"
  env -i PATH="$bin:/usr/bin:/bin" GITHUB_OUTPUT="$tmp/out-missing" WORK_DIR="." RUNNER_OS=Linux sh "$script" >/dev/null 2>&1
); then
  echo "FAIL case 17: expected missing version to exit non-zero" >&2
  exit 1
fi

# 18. Non-CalVer mise versions fail cleanly, while boundary CalVer releases pass.
for valid_ver in "2026.1.0" "2026.12.0" "2026.12.20"; do
  run_case "valid_${valid_ver}" RUNNER_OS=Linux MISE_ENV=ci INSTALL_MODE=true INPUT_VERSION="$valid_ver"
  [ "$(out_val "valid_${valid_ver}" version)" = "$valid_ver" ] || { echo "FAIL case 18: expected valid version $valid_ver" >&2; exit 1; }
done
for bad_ver in "latest" "2026.12" "2026.01.0" "2026.13.0" "2026.0.1" "2026.12.01" "v2026.12.20" "2026.12.20-rc1" "2026.12.20 bad"; do
  if env -i PATH="$bin:/usr/bin:/bin" GITHUB_OUTPUT="$tmp/out-bad" WORK_DIR="$work" RUNNER_OS=Linux INPUT_VERSION="$bad_ver" sh "$script" >/dev/null 2>&1; then
    echo "FAIL case 18: expected invalid version '$bad_ver' to exit non-zero" >&2
    exit 1
  fi
done

echo "✔ mise/prepare-cache.sh: all 19 cases passed"
