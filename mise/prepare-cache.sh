#!/bin/sh
# Prepares mise inputs before victor-software-house/mise-action runs:
# 1. Resolves the mise version from INPUT_VERSION or min_version in mise.toml.
# 2. On Linux, skips mise Swift when the runner already ships the pinned release.
# 3. When no explicit cache_key is set and active lockfiles exist, writes a
#    cache_key template keyed on those lockfiles and active [tools] sections.
set -eu

input_version="${INPUT_VERSION:-}"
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

resolved_version="$input_version"
if [ -z "$resolved_version" ]; then
  for cfg in \
    "$work_dir/mise.toml" \
    "$work_dir/.config/mise/config.toml" \
    "./mise.toml" \
    "./.config/mise/config.toml"
  do
    resolved_version=$(read_min_version "$cfg")
    if [ -n "$resolved_version" ]; then
      break
    fi
  done
fi

if [ -z "$resolved_version" ]; then
  printf '::error::No mise version input was provided and no top-level min_version was found in mise.toml (checked %s and repository root)\n' "$work_dir" >&2
  exit 1
fi

if ! printf '%s\n' "$resolved_version" | grep -Eq '^[0-9]{4}\.(1[0-2]|[1-9])\.(0|[1-9][0-9]*)$'; then
  printf '::error::Invalid mise version %s (expected CalVer YYYY.M.P such as 2026.12.20)\n' "$resolved_version" >&2
  exit 1
fi

os_suffix=""
case "$runner_os" in
  Linux) os_suffix="linux" ;;
  macOS) os_suffix="macos" ;;
  Windows) os_suffix="windows" ;;
esac

# Inspect a mise TOML file for a tool declaration under [tools] or [tools.<tool>].
# Prints PIN:<version> for a numeric string or a simple `{ version, os }` inline table.
# Prints SKIP when the table's `os` excludes the runner so lower-precedence files apply.
# Prints COMPLEX for any other form, or empty when the tool is absent.
inspect_tool_pin() {
  file="$1"
  tool="$2"
  target_os="${3:-}"
  [ -f "$file" ] || return 0
  awk -v tool="$tool" -v target_os="$target_os" '
    function trim(s) {
      sub(/^[[:space:]]+/, "", s)
      sub(/[[:space:]]+$/, "", s)
      return s
    }
    function parse_inline_table(rhs,    inner, i, c, in_s, q, depth, entry, n, parts, idx, k, v, ver, has_os, os_matched, list_s, os_n, os_items, j, item) {
      inner = trim(substr(rhs, 2, length(rhs) - 2))
      if (inner == "") return "COMPLEX"
      n = 0
      entry = ""
      in_s = 0
      q = ""
      depth = 0
      for (i = 1; i <= length(inner); i++) {
        c = substr(inner, i, 1)
        if (in_s) {
          entry = entry c
          if (c == q) in_s = 0
        } else if (c == "\"" || c == "\047") {
          in_s = 1
          q = c
          entry = entry c
        } else if (c == "[" || c == "{") {
          depth++
          entry = entry c
        } else if (c == "]" || c == "}") {
          depth--
          if (depth < 0) return "COMPLEX"
          entry = entry c
        } else if (c == "," && depth == 0) {
          parts[++n] = entry
          entry = ""
        } else {
          entry = entry c
        }
      }
      if (in_s || depth != 0) return "COMPLEX"
      if (trim(entry) != "") parts[++n] = entry
      ver = ""
      has_os = 0
      os_matched = 0
      for (i = 1; i <= n; i++) {
        entry = trim(parts[i])
        idx = index(entry, "=")
        if (idx == 0) return "COMPLEX"
        k = trim(substr(entry, 1, idx - 1))
        v = trim(substr(entry, idx + 1))
        if (k == "version") {
          if (v ~ /^["\047][0-9][0-9.]*["\047]$/) {
            ver = substr(v, 2, length(v) - 2)
          } else {
            return "COMPLEX"
          }
        } else if (k == "os") {
          if (v ~ /^\[.*\]$/) {
            has_os = 1
            list_s = trim(substr(v, 2, length(v) - 2))
            if (list_s == "") return "COMPLEX"
            os_n = split(list_s, os_items, ",")
            for (j = 1; j <= os_n; j++) {
              item = trim(os_items[j])
              if (item == "" && j == os_n) continue
              if (item ~ /^["\047][A-Za-z0-9_-]+["\047]$/) {
                if (target_os != "" && substr(item, 2, length(item) - 2) == target_os) {
                  os_matched = 1
                }
              } else {
                return "COMPLEX"
              }
            }
          } else {
            return "COMPLEX"
          }
        } else {
          return "COMPLEX"
        }
      }
      if (ver == "") return "COMPLEX"
      if (has_os && target_os != "" && !os_matched) return "SKIP"
      return "PIN:" ver
    }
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
        idx = index(line, "=")
        rhs = trim(substr(line, idx + 1))
        if (rhs ~ /^["\047][0-9][0-9.]*["\047]$/) {
          print "PIN:" substr(rhs, 2, length(rhs) - 2)
        } else if (rhs ~ /^\{.*\}$/) {
          print parse_inline_table(rhs)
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
    status=$(inspect_tool_pin "$cfg" "swift" "$os_suffix")
    case "$status" in
      PIN:*)
        printf '%s\n' "${status#PIN:}"
        break
        ;;
      SKIP)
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
  printf 'version=%s\n' "$resolved_version" >>"$GITHUB_OUTPUT"
  printf 'disable_tools=%s\n' "$disable_tools" >>"$GITHUB_OUTPUT"
  printf 'lock_hash=%s\n' "$lock_hash" >>"$GITHUB_OUTPUT"
  printf 'cache_key=%s\n' "$cache_key_out" >>"$GITHUB_OUTPUT"
fi
