#!/bin/sh
# Prepares mise cache inputs before victor-software-house/mise-action runs:
# 1. On Linux, skips mise Swift when the runner already ships the pinned release.
# 2. When no explicit cache_key is set and active lockfiles exist, writes a
#    cache_key template keyed on those lockfiles and active [tools] sections.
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

os_suffix=""
case "$runner_os" in
  Linux) os_suffix="linux" ;;
  macOS) os_suffix="macos" ;;
  Windows) os_suffix="windows" ;;
esac

# Inspect a mise TOML file for a tool declaration under [tools] or [tools.<tool>].
# Prints PIN:<version> for a plain numeric string pin, COMPLEX for any other
# form (inline table, array, subsection table, ref), or empty if absent.
inspect_tool_pin() {
  file="$1"
  tool="$2"
  [ -f "$file" ] || return 0
  awk -v tool="$tool" '
    /^[[:space:]]*\[/ {
      hdr = $0
      sub(/#.*$/, "", hdr)
      if (hdr ~ ("^[[:space:]]*\\[tools\\." tool "(\\.|\\])[[:space:]]*$") ||
          hdr ~ ("^[[:space:]]*\\[tools\\.\"" tool "\"(\\.|\\])[[:space:]]*$")) {
        print "COMPLEX"
        exit
      }
      in_tools = (hdr ~ /^[[:space:]]*\[tools\][[:space:]]*$/)
      next
    }
    in_tools {
      line = $0
      sub(/#.*$/, "", line)
      if (line ~ ("^[[:space:]]*\"?" tool "\"?[[:space:]]*=")) {
        if (line ~ ("^[[:space:]]*\"?" tool "\"?[[:space:]]*=[[:space:]]*[\"\047][0-9][0-9.]*[\"\047][[:space:]]*$")) {
          sub(/^[^"\047]*["\047]/, "", line)
          sub(/["\047].*$/, "", line)
          print "PIN:" line
        } else {
          print "COMPLEX"
        }
        exit
      }
    }
  ' "$file"
}

# Print normalized [tools] and [tools.*] sections from a mise TOML file so
# task, env, setting, and comment edits do not change the hash.
extract_tools_section() {
  file="$1"
  [ -f "$file" ] || return 0
  awk '
    /^[[:space:]]*\[/ {
      hdr = $0
      sub(/#.*$/, "", hdr)
      sub(/[[:space:]]+$/, "", hdr)
      in_tools = (hdr ~ /^[[:space:]]*\[tools(\..+)?\]$/)
      if (in_tools) print hdr
      next
    }
    in_tools {
      line = $0
      sub(/^[[:space:]]+/, "", line)
      if (line == "" || line ~ /^#/) next
      print line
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

# Build active config paths in highest-to-lowest mise precedence order.
# Later entries in comma-separated MISE_ENV override earlier entries.
active_configs_high_to_low() {
  if [ -n "$mise_env_list" ]; then
    rev_envs=""
    old_ifs="$IFS"
    IFS=','
    for env_name in $mise_env_list; do
      [ -n "$env_name" ] || continue
      rev_envs="${env_name}
${rev_envs}"
    done
    IFS="$old_ifs"
    printf '%s' "$rev_envs" | while IFS= read -r env_name; do
      [ -n "$env_name" ] || continue
      printf '%s\n' "$work_dir/mise.${env_name}.toml"
      printf '%s\n' "$work_dir/.config/mise/config.${env_name}.toml"
    done
  fi
  if [ -n "$os_suffix" ]; then
    printf '%s\n' "$work_dir/mise.${os_suffix}.toml"
    printf '%s\n' "$work_dir/.config/mise/config.${os_suffix}.toml"
  fi
  printf '%s\n' "$work_dir/mise.toml"
  printf '%s\n' "$work_dir/.config/mise/config.toml"
  if [ -d "$work_dir/.config/mise/conf.d" ]; then
    for cfg in "$work_dir/.config/mise/conf.d"/*.toml; do
      [ -f "$cfg" ] || continue
      printf '%s\n' "$cfg"
    done
  fi
}

resolve_swift_pin() {
  active_configs_high_to_low | while IFS= read -r cfg; do
    [ -n "$cfg" ] || continue
    status=$(inspect_tool_pin "$cfg" "swift")
    case "$status" in
      PIN:*)
        printf '%s\n' "${status#PIN:}"
        break
        ;;
      COMPLEX)
        break
        ;;
    esac
  done
}

if [ "$runner_os" = "Linux" ] && [ "$use_runner_swift" = "true" ] && [ "$install_mode" != "false" ]; then
  if ! has_csv_token "$disable_tools" "swift"; then
    pinned_swift=$(resolve_swift_pin)
    if [ -n "$pinned_swift" ] && command -v swift >/dev/null 2>&1; then
      sys_swift=$(swift --version 2>/dev/null | sed -n '1s/.*Swift version \([0-9][0-9.]*\).*/\1/p')
      if [ "$sys_swift" = "$pinned_swift" ]; then
        if [ -n "$disable_tools" ]; then
          disable_tools="$disable_tools,swift"
        else
          disable_tools="swift"
        fi
        printf 'Reusing runner preinstalled Swift %s (skipping mise swift install and cache)\n' "$pinned_swift"
      fi
    fi
  fi
fi

# Persist any active MISE_DISABLE_TOOLS (caller-supplied or runner-Swift) to
# GITHUB_ENV so later steps such as `mise run` do not auto-install disabled tools.
if [ -n "$disable_tools" ] && [ -n "${GITHUB_ENV:-}" ]; then
  printf 'MISE_DISABLE_TOOLS=%s\n' "$disable_tools" >>"$GITHUB_ENV"
fi

add_lock_if_present() {
  candidate="$1"
  if [ -f "$candidate" ]; then
    lock_list="${lock_list}${candidate}
"
  fi
}

lock_hash=""
cache_key_out=""

if [ -z "$cache_key_input" ]; then
  lock_list=""
  for base in "$work_dir" "$work_dir/.config/mise"; do
    add_lock_if_present "$base/mise.lock"
    if [ -n "$os_suffix" ]; then
      add_lock_if_present "$base/mise.${os_suffix}.lock"
    fi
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
    sorted_configs=$(active_configs_high_to_low | while IFS= read -r cfg; do
      [ -f "$cfg" ] && printf '%s\n' "$cfg"
    done | LC_ALL=C sort -u)
    lock_hash=$({
      printf 'install=%s\n' "$install_mode"
      printf 'disable=%s\n' "$disable_tools"
      printf '%s\n' "$sorted_locks" | while IFS= read -r lf; do
        [ -n "$lf" ] || continue
        printf -- '--- lock %s ---\n' "$lf"
        cat "$lf"
      done
      printf '%s\n' "$sorted_configs" | while IFS= read -r cfg; do
        [ -n "$cfg" ] || continue
        tools_block=$(extract_tools_section "$cfg")
        if [ -n "$tools_block" ]; then
          printf -- '--- tools %s ---\n' "$cfg"
          printf '%s\n' "$tools_block"
        fi
      done
    } | hash_stdin)
    cache_key_out="{{cache_key_prefix}}-{{platform}}{{#if version}}-{{version}}{{/if}}{{#if mise_env}}-{{mise_env}}{{/if}}{{#if install_args_hash}}-{{install_args_hash}}{{/if}}{{#if plugins_hash}}-{{plugins_hash}}{{/if}}-lock-${lock_hash}"
  fi
fi

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  printf 'disable_tools=%s\n' "$disable_tools" >>"$GITHUB_OUTPUT"
  printf 'lock_hash=%s\n' "$lock_hash" >>"$GITHUB_OUTPUT"
  printf 'cache_key=%s\n' "$cache_key_out" >>"$GITHUB_OUTPUT"
fi
