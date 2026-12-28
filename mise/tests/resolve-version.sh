#!/bin/sh
# Unit tests for mise/resolve-version.sh extraction, fallback, and CalVer validation.
set -eu

repo_root=$(pwd)
script="$repo_root/mise/resolve-version.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

work="$tmp/repo"
mkdir -p "$work"

cat >"$work/mise.toml" <<'EOF'
min_version = "2026.12.20"

[tools]
verctl = "0.9.2"
EOF

run_case() {
  case_name="$1"
  shift
  out_file="$tmp/out-$case_name"
  : >"$out_file"
  env -i PATH="/usr/bin:/bin" GITHUB_OUTPUT="$out_file" WORK_DIR="$work" "$@" sh "$script"
}

out_val() {
  sed -n "s/^$2=//p" "$tmp/out-$1"
}

# 1. Empty INPUT_VERSION resolves min_version from WORK_DIR/mise.toml.
run_case from_config
[ "$(out_val from_config version)" = "2026.12.20" ] || { echo "FAIL case 1: expected 2026.12.20" >&2; exit 1; }

# 2. Explicit INPUT_VERSION overrides mise.toml min_version.
run_case override INPUT_VERSION=2026.12.19
[ "$(out_val override version)" = "2026.12.19" ] || { echo "FAIL case 2: expected override 2026.12.19" >&2; exit 1; }

# 3. Single-quoted min_version works and table-scoped min_version is ignored.
sub_single="$tmp/single"
mkdir -p "$sub_single"
cat >"$sub_single/mise.toml" <<'EOF'
min_version = '2026.12.17'

[settings]
min_version = "9999.0.0"
EOF
env -i PATH="/usr/bin:/bin" GITHUB_OUTPUT="$tmp/out-single" WORK_DIR="$sub_single" sh "$script"
[ "$(out_val single version)" = "2026.12.17" ] || { echo "FAIL case 3: expected single-quoted 2026.12.17" >&2; exit 1; }

# 4. Subdirectory WORK_DIR without min_version falls back to repository root mise.toml.
mkdir -p "$work/subpkg"
cat >"$work/subpkg/mise.toml" <<'EOF'
[tools]
verctl = "0.9.3"
EOF
(
  cd "$work"
  env -i PATH="/usr/bin:/bin" GITHUB_OUTPUT="$tmp/out-fallback" WORK_DIR="subpkg" sh "$script"
)
[ "$(out_val fallback version)" = "2026.12.20" ] || { echo "FAIL case 4: expected fallback 2026.12.20" >&2; exit 1; }

# 4b. Repository-layer monorepo with min_version in root .config/mise/conf.d/repo.toml
# resolves from component WORK_DIR.
mono="$tmp/monorepo"
mkdir -p "$mono/.config/mise/conf.d" "$mono/crates/app"
cat >"$mono/.config/mise/conf.d/repo.toml" <<'EOF'
min_version = "2026.12.18"
EOF
cat >"$mono/crates/app/mise.toml" <<'EOF'
[tools]
rust = "1.101.0"
EOF
(
  cd "$mono"
  env -i PATH="/usr/bin:/bin" GITHUB_OUTPUT="$tmp/out-mono" WORK_DIR="crates/app" sh "$script"
)
[ "$(out_val mono version)" = "2026.12.18" ] || { echo "FAIL case 4b: expected conf.d/repo.toml version 2026.12.18" >&2; exit 1; }

# 5. Missing both INPUT_VERSION and mise.toml min_version fails cleanly.
empty_dir="$tmp/empty"
mkdir -p "$empty_dir"
if (
  cd "$empty_dir"
  env -i PATH="/usr/bin:/bin" GITHUB_OUTPUT="$tmp/out-missing" WORK_DIR="." sh "$script" >/dev/null 2>&1
); then
  echo "FAIL case 5: expected missing version to exit non-zero" >&2
  exit 1
fi

# 6. Exact jdx/mise CalVer boundary releases pass; non-CalVer values fail.
for valid_ver in "2026.1.0" "2026.12.0" "2026.12.20"; do
  run_case "valid_${valid_ver}" INPUT_VERSION="$valid_ver"
  [ "$(out_val "valid_${valid_ver}" version)" = "$valid_ver" ] || { echo "FAIL case 6: expected valid $valid_ver" >&2; exit 1; }
done
for bad_ver in "latest" "2026.12" "2026.01.0" "2026.13.0" "2026.0.1" "2026.12.01" "v2026.12.20" "2026.12.20-rc1" "2026.12.20 bad"; do
  if env -i PATH="/usr/bin:/bin" GITHUB_OUTPUT="$tmp/out-bad" WORK_DIR="$work" INPUT_VERSION="$bad_ver" sh "$script" >/dev/null 2>&1; then
    echo "FAIL case 6: expected invalid version '$bad_ver' to exit non-zero" >&2
    exit 1
  fi
done

# 7. Embedded or trailing newlines cannot bypass CalVer validation.
newline_val=$(printf '2026.12.20\ninjected=1')
if env -i PATH="/usr/bin:/bin" GITHUB_OUTPUT="$tmp/out-nl" WORK_DIR="$work" INPUT_VERSION="$newline_val" sh "$script" >/dev/null 2>&1; then
  echo "FAIL case 7: expected multiline INPUT_VERSION to exit non-zero" >&2
  exit 1
fi

# 8. Sourcing with MISE_RESOLVE_SOURCE_ONLY=1 exposes helpers cleanly.
MISE_RESOLVE_SOURCE_ONLY=1 . "$script"
validate_mise_version "2026.12.0" || { echo "FAIL case 8: sourced validate_mise_version rejected 2026.12.0" >&2; exit 1; }
if validate_mise_version "2026.01.0" || validate_mise_version "$newline_val"; then
  echo "FAIL case 8: sourced validate_mise_version accepted invalid input" >&2
  exit 1
fi

echo "✔ mise/resolve-version.sh: all 8 cases passed"
