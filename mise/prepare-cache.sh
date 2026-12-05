#!/bin/sh
# Prepares mise cache inputs before victor-software-house/mise-action runs:
# 1. On Linux, when the runner already ships the exact Swift release pinned in
#    mise.linux.toml or mise.toml, disables mise's swift tool so jobs skip
#    downloading and extracting a duplicate ~1.1 GB Swift archive.
# 2. When no explicit cache_key was supplied and matching lockfiles exist,
#    computes VSH_MISE_LOCK_HASH over the active lockfiles and effective tool
#    disable state so edits to mise.toml tasks never bust the tools cache.
set -eu

work_dir="${WORK_DIR:-.}"
if [ -z "$work_dir" ]; then
  work_dir="."
fi
install_mode="${INSTALL_MODE:-true}"
cache_key_input="${CACHE_KEY_INPUT:-}"
use_runner_swift="${USE_RUNNER_SWIFT:-true}"
runner_os="${RUNNER_OS:-}"
mise_env_list="${INPUT_MISE_ENV:-${MISE_ENV:-}}"
disable_tools="${MISE_DISABLE_TOOLS:-}"
sys_tag=""

# Extract a simple string tool pin `name = "X.Y.Z"` from the [tools] section.
read_tool_pin() {
  file="$1"
  tool="$2"
  [ -f "$file" ] || return 0
  awk -v tool="$tool" '
    /^[[:space:]]*\[/ {
      in_tools = ($0 ~ /^[[:space:]]*\[tools\][[:space:]]*(#.*)?$/)
      next
    }
    in_tools {
      line = $0
      sub(/#.*$/, "", line)
      if (line ~ ("^[[:space:]]*" tool "[[:space:]]*=[[:space:]]*[\"\047][0-9][0-9.]*[\"\047][[:space:]]*$")) {
        sub(/^[^"\047]*["\047]/, "", line)
        sub(/["\047].*$/, "", line)
        print line
        exit
      }
    }
  ' "$file"
}

has_csv_token() {
  list="$1"
  needle="$2"
  case ",$list," in
    *,"$needle",*) return 0 ;;
    *) return 1 ;;
  esac
}

hash_stdin() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | awk '{print $1}'
  else
    shasum -a 256 | awk '{print $1}'
  fi
}

if [ "$runner_os" = "Linux" ] && [ "$use_runner_swift" = "true" ] && [ "$install_mode" != "false" ]; then
  if ! has_csv_token "$disable_tools" "swift"; then
    pinned_swift=$(read_tool_pin "$work_dir/mise.linux.toml" "swift")
    if [ -z "$pinned_swift" ]; then
      pinned_swift=$(read_tool_pin "$work_dir/mise.toml" "swift")
    fi
    if [ -n "$pinned_swift" ] && command -v swift >/dev/null 2>&1; then
      sys_swift=$(swift --version 2>/dev/null | sed -n '1s/.*Swift version \([0-9][0-9.]*\).*/\1/p')
      if [ "$sys_swift" = "$pinned_swift" ]; then
        if [ -n "$disable_tools" ]; then
          disable_tools="$disable_tools,swift"
        else
          disable_tools="swift"
        fi
        sys_tag="sys-swift-$pinned_swift"
        if [ -n "${GITHUB_ENV:-}" ]; then
          printf 'MISE_DISABLE_TOOLS=%s\n' "$disable_tools" >>"$GITHUB_ENV"
        fi
        printf 'Reusing runner preinstalled Swift %s (skipping mise swift install and cache)\n' "$pinned_swift"
      fi
    fi
  fi
fi

add_lock_if_present() {
  candidate="$1"
  if [ -f "$candidate" ]; then
    lock_list="${lock_list}${candidate}
"
  fi
}

if [ -z "$cache_key_input" ]; then
  lock_list=""
  for base in "$work_dir" "$work_dir/.config/mise"; do
    add_lock_if_present "$base/mise.lock"
    case "$runner_os" in
      Linux) add_lock_if_present "$base/mise.linux.lock" ;;
      macOS) add_lock_if_present "$base/mise.macos.lock" ;;
      Windows) add_lock_if_present "$base/mise.windows.lock" ;;
    esac
    if [ -n "$mise_env_list" ]; then
      old_ifs="$IFS"
      IFS=','
      for env_name in $mise_env_list; do
        [ -n "$env_name" ] || continue
        add_lock_if_present "$base/mise.${env_name}.lock"
      done
      IFS="$old_ifs"
    fi
  done

  if [ -n "$lock_list" ]; then
    sorted_locks=$(printf '%s' "$lock_list" | LC_ALL=C sort -u)
    lock_hash=$({
      printf 'install=%s\n' "$install_mode"
      printf 'disable=%s\n' "$disable_tools"
      printf 'sys=%s\n' "$sys_tag"
      printf '%s\n' "$sorted_locks" | while IFS= read -r lf; do
        [ -n "$lf" ] || continue
        printf -- '--- %s ---\n' "$lf"
        cat "$lf"
      done
    } | hash_stdin)
    if [ -n "${GITHUB_ENV:-}" ]; then
      printf 'VSH_MISE_LOCK_HASH=%s\n' "$lock_hash" >>"$GITHUB_ENV"
    fi
  fi
fi
