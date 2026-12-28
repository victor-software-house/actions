#!/bin/sh
# Resolves and validates the mise CalVer release to install.
#
# Can be sourced for its functions (read_min_version, validate_mise_version,
# resolve_mise_version) or executed directly as a GitHub Actions step script.
set -eu

# Exact jdx/mise CalVer pattern: YYYY.M.P with no leading zeros on month/patch.
MISE_CALVER_REGEX='^[0-9]{4}\.(1[0-2]|[1-9])\.(0|[1-9][0-9]*)$'

# Extract the top-level min_version string from a mise.toml file (before the
# first [table] header). Prints nothing when absent.
read_min_version() {
  file="$1"
  [ -f "$file" ] || return 0
  awk -v sq="'" '
    /^[[:space:]]*\[/ { exit }
    /^[[:space:]]*min_version[[:space:]]*=/ {
      sub(/^[[:space:]]*min_version[[:space:]]*=[[:space:]]*/, "")
      if (substr($0, 1, 1) == "\"") {
        rest = substr($0, 2)
        idx = index(rest, "\"")
        if (idx > 1) { print substr(rest, 1, idx - 1); exit }
      } else if (substr($0, 1, 1) == sq) {
        rest = substr($0, 2)
        idx = index(rest, sq)
        if (idx > 1) { print substr(rest, 1, idx - 1); exit }
      }
    }
  ' "$file"
}

# Succeeds iff $1 is a single-line string matching MISE_CALVER_REGEX.
# The case guard rejects newlines and any non-[0-9.] character before grep -Eq
# runs, preventing line-by-line bypass or GITHUB_OUTPUT injection.
validate_mise_version() {
  case "$1" in
    "" | *[!0-9.]*) return 1 ;;
  esac
  printf '%s\n' "$1" | grep -Eq "$MISE_CALVER_REGEX"
}

# Search mise.toml, .config/mise/config.toml, and .config/mise/conf.d/*.toml
# inside $1 for the first top-level min_version.
find_min_version_in_dir() {
  dir="$1"
  for cfg in "$dir/mise.toml" "$dir/.config/mise/config.toml"; do
    found=$(read_min_version "$cfg")
    if [ -n "$found" ]; then
      printf '%s\n' "$found"
      return 0
    fi
  done
  if [ -d "$dir/.config/mise/conf.d" ]; then
    for cfg in "$dir/.config/mise/conf.d"/*.toml; do
      [ -f "$cfg" ] || continue
      found=$(read_min_version "$cfg")
      if [ -n "$found" ]; then
        printf '%s\n' "$found"
        return 0
      fi
    done
  fi
}

# Resolve the mise version from $1 (explicit override) or mise config under
# $2 (working directory, falling back to repository root). Prints the version
# on stdout or writes a ::error:: diagnostic to stderr and returns 1.
resolve_mise_version() {
  explicit="${1:-}"
  work_dir="${2:-.}"
  [ -n "$work_dir" ] || work_dir="."

  resolved="$explicit"
  if [ -z "$resolved" ]; then
    resolved=$(find_min_version_in_dir "$work_dir")
  fi
  if [ -z "$resolved" ] && [ "$work_dir" != "." ]; then
    resolved=$(find_min_version_in_dir ".")
  fi

  if [ -z "$resolved" ]; then
    printf '::error::No mise version input was provided and no top-level min_version was found in mise.toml or .config/mise/conf.d/*.toml (checked %s and repository root)\n' "$work_dir" >&2
    return 1
  fi

  if ! validate_mise_version "$resolved"; then
    printf '::error::Invalid mise version %s (expected CalVer YYYY.M.P such as 2026.12.20)\n' "$resolved" >&2
    return 1
  fi

  printf '%s\n' "$resolved"
}

# Execute directly when not sourced (MISE_RESOLVE_SOURCE_ONLY=1 skips main).
if [ "${MISE_RESOLVE_SOURCE_ONLY:-0}" != "1" ]; then
  version=$(resolve_mise_version "${INPUT_VERSION:-}" "${WORK_DIR:-.}")
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf 'version=%s\n' "$version" >>"$GITHUB_OUTPUT"
  else
    printf '%s\n' "$version"
  fi
fi
