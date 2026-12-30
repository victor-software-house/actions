#!/bin/sh
# Shared POSIX helpers for discovering, keying, and parsing mise remote task
# and config includes (git::, oci::, zip::) across ancestor config directories.
#
# Intended to be sourced by mise/prepare-cache.sh and mise/hydrate-remote-tasks.sh.

hash_stdin() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | awk '{print $1}'
  else
    shasum -a 256 | awk '{print $1}'
  fi
}

# Resolve mise's cache directory matching crates/mise-util/src/env.rs:
# MISE_CACHE_DIR -> XDG_CACHE_HOME/mise -> platform default.
resolve_mise_cache_dir() {
  _rmcd_target_os="${1:-}"
  if [ -n "${MISE_CACHE_DIR:-}" ]; then
    printf '%s\n' "$MISE_CACHE_DIR"
    return 0
  fi
  if [ -n "${XDG_CACHE_HOME:-}" ]; then
    printf '%s/mise\n' "${XDG_CACHE_HOME%/}"
    return 0
  fi
  _rmcd_home="${HOME:-}"
  [ -n "$_rmcd_home" ] || return 0
  case "$_rmcd_target_os" in
    macOS|macos|Darwin)
      printf '%s/Library/Caches/mise\n' "${_rmcd_home%/}"
      ;;
    *)
      printf '%s/.cache/mise\n' "${_rmcd_home%/}"
      ;;
  esac
}

# Print ancestor directories from the repository root down to work_dir so
# nested workspaces (e.g. working_directory: crates) include root mise.toml
# remote task catalogs as well as subdirectory configs.
remote_config_dirs() {
  wd="${1:-.}"
  repo_root="${2:-}"
  [ -n "$wd" ] || wd="."
  # Trim trailing slashes except bare "/".
  while [ "$wd" != "/" ] && [ "${wd%/}" != "$wd" ]; do
    wd="${wd%/}"
  done
  while [ -n "$repo_root" ] && [ "$repo_root" != "/" ] && [ "${repo_root%/}" != "$repo_root" ]; do
    repo_root="${repo_root%/}"
  done

  case "$wd" in
    /*)
      if [ -n "$repo_root" ] && [ "$wd" = "$repo_root" ]; then
        printf '%s\n' "$wd"
        return 0
      fi
      if [ -n "$repo_root" ]; then
        case "$wd" in
          "$repo_root"/*)
            cur="$wd"
            rev=""
            while :; do
              rev="${cur}
${rev}"
              [ "$cur" = "$repo_root" ] && break
              parent=$(dirname "$cur")
              [ "$parent" = "$cur" ] && break
              cur="$parent"
            done
            printf '%s' "$rev"
            return 0
            ;;
        esac
      fi
      printf '%s\n' "$wd"
      ;;
    *)
      # Normalize leading ./ segments.
      while :; do
        case "$wd" in
          ./*) wd="${wd#./}" ;;
          *) break ;;
        esac
      done
      [ -n "$wd" ] || wd="."
      if [ "$wd" = "." ]; then
        printf '.\n'
        return 0
      fi
      cur="$wd"
      rev=""
      while :; do
        rev="${cur}
${rev}"
        [ "$cur" = "." ] && break
        parent=$(dirname "$cur")
        [ "$parent" = "$cur" ] && break
        cur="$parent"
      done
      printf '%s' "$rev"
      ;;
  esac
}

# List active mise TOML config files in a single directory.
active_configs_in_dir() {
  dir="$1"
  os_suf="${2:-}"
  env_csv="${3:-}"

  for base_cfg in \
    "$dir/mise.toml" \
    "$dir/.mise.toml" \
    "$dir/.config/mise/config.toml" \
    "$dir/.mise/config.toml"; do
    [ -f "$base_cfg" ] && printf '%s\n' "$base_cfg"
  done

  if [ -d "$dir/.config/mise/conf.d" ]; then
    for cfg in "$dir/.config/mise/conf.d"/*.toml; do
      [ -f "$cfg" ] && printf '%s\n' "$cfg"
    done
  fi

  if [ -n "$os_suf" ]; then
    for os_cfg in \
      "$dir/mise.${os_suf}.toml" \
      "$dir/.mise.${os_suf}.toml" \
      "$dir/.config/mise/config.${os_suf}.toml"; do
      [ -f "$os_cfg" ] && printf '%s\n' "$os_cfg"
    done
  fi

  if [ -n "$env_csv" ]; then
    old_ifs="$IFS"
    IFS=','
    for env_name in $env_csv; do
      [ -n "$env_name" ] || continue
      for env_cfg in \
        "$dir/mise.${env_name}.toml" \
        "$dir/.mise.${env_name}.toml" \
        "$dir/.config/mise/config.${env_name}.toml"; do
        [ -f "$env_cfg" ] && printf '%s\n' "$env_cfg"
      done
    done
    IFS="$old_ifs"
  fi
}

# Extract typed remote include string literals (`git::`, `oci::`, `zip::`) from
# a TOML file as `<kind>\t<url>`, where `<kind>` is `config` for top-level
# `include = ...` entries and `task` for all other entries (including
# `task_config.includes`, `[task_config]`, and `[tasks.*]`). Supports comments,
# single and double quoted strings, and multiline `"""`/`'''` strings with
# line-ending backslash continuation trimming.
extract_typed_remote_includes_from_file() {
  file="$1"
  [ -f "$file" ] || return 0
  awk '
    function emit(val) {
      if (val ~ /\n/ || val ~ /\r/ || val ~ /[[:space:]]/) return
      if (val ~ /^git::.*\/\// || val ~ /^oci::/ || val ~ /^zip::https?:\/\//) {
        printf "%s\t%s\n", (in_config_include ? "config" : "task"), val
      }
    }
    BEGIN {
      state = "normal"
      buf = ""
      trim_ws = 0
      in_table = 0
      in_config_include = 0
      bracket_depth = 0
      brace_depth = 0
      sq = sprintf("%c", 39)
    }
    {
      line = $0
      sub(/\r$/, "", line)
      if (state == "normal" && bracket_depth == 0 && brace_depth == 0) {
        if (line ~ /^[ \t]*\[/) {
          in_table = 1
          in_config_include = 0
        } else if (!in_table && (line ~ /^[ \t]*("include"|include)[ \t]*=/ || line ~ ("^[ \t]*" sq "include" sq "[ \t]*="))) {
          in_config_include = 1
        } else if (line !~ /^[ \t]*(#.*)?$/) {
          in_config_include = 0
        }
      }
      n = length(line)
      i = 1
      if (state == "ml_basic" || state == "ml_literal") {
        if (first_nl) {
          first_nl = 0
        } else if (!trim_ws) {
          buf = buf "\n"
        }
      }
      while (i <= n) {
        c = substr(line, i, 1)
        if (state == "normal") {
          if (c == "#") {
            break
          } else if (c == "[") {
            bracket_depth++
            i++
            continue
          } else if (c == "]") {
            if (bracket_depth > 0) bracket_depth--
            i++
            continue
          } else if (c == "{") {
            brace_depth++
            i++
            continue
          } else if (c == "}") {
            if (brace_depth > 0) brace_depth--
            i++
            continue
          } else if (substr(line, i, 3) == "\"\"\"") {
            state = "ml_basic"
            buf = ""
            trim_ws = 0
            first_nl = (i + 3 > n) ? 1 : 0
            i += 3
            continue
          } else if (substr(line, i, 3) == sq sq sq) {
            state = "ml_literal"
            buf = ""
            trim_ws = 0
            first_nl = (i + 3 > n) ? 1 : 0
            i += 3
            continue
          } else if (c == "\"") {
            state = "basic"
            buf = ""
            i++
            continue
          } else if (c == sq) {
            state = "literal"
            buf = ""
            i++
            continue
          }
          i++
        } else if (state == "basic") {
          if (c == "\\" && i < n) {
            nxt = substr(line, i + 1, 1)
            if (nxt == "\"" || nxt == "\\") buf = buf nxt
            else if (nxt == "n") buf = buf "\n"
            else if (nxt == "t") buf = buf "\t"
            else buf = buf nxt
            i += 2
            continue
          } else if (c == "\"") {
            emit(buf)
            state = "normal"
            i++
            continue
          }
          buf = buf c
          i++
        } else if (state == "literal") {
          if (c == sq) {
            emit(buf)
            state = "normal"
            i++
            continue
          }
          buf = buf c
          i++
        } else if (state == "ml_basic") {
          if (trim_ws) {
            if (c == " " || c == "\t") {
              i++
              continue
            }
            trim_ws = 0
          }
          if (substr(line, i, 3) == "\"\"\"") {
            emit(buf)
            state = "normal"
            i += 3
            continue
          } else if (c == "\\") {
            rest = substr(line, i + 1)
            if (rest ~ /^[ \t]*$/) {
              trim_ws = 1
              break
            } else if (i < n) {
              nxt = substr(line, i + 1, 1)
              if (nxt == "\"" || nxt == "\\") buf = buf nxt
              else if (nxt == "n") buf = buf "\n"
              else if (nxt == "t") buf = buf "\t"
              else buf = buf nxt
              i += 2
              continue
            }
          }
          buf = buf c
          i++
        } else if (state == "ml_literal") {
          if (substr(line, i, 3) == sq sq sq) {
            emit(buf)
            state = "normal"
            i += 3
            continue
          }
          buf = buf c
          i++
        }
      }
      if (state == "basic" || state == "literal") {
        state = "normal"
      }
    }
  ' "$file"
}

extract_remote_includes_from_file() {
  extract_typed_remote_includes_from_file "$1" | cut -f2-
}

# Collect sorted, deduplicated remote task/config includes across ancestor configs.
collect_remote_includes() {
  wd="$1"
  repo_root="$2"
  os_suf="$3"
  env_csv="$4"
  remote_config_dirs "$wd" "$repo_root" | while IFS= read -r dir; do
    [ -n "$dir" ] || continue
    active_configs_in_dir "$dir" "$os_suf" "$env_csv" | while IFS= read -r cfg; do
      [ -n "$cfg" ] || continue
      extract_remote_includes_from_file "$cfg"
    done
  done | LC_ALL=C sort -u
}

# Collect sorted, deduplicated task-only remote includes across ancestor configs.
collect_remote_task_includes() {
  wd="$1"
  repo_root="$2"
  os_suf="$3"
  env_csv="$4"
  remote_config_dirs "$wd" "$repo_root" | while IFS= read -r dir; do
    [ -n "$dir" ] || continue
    active_configs_in_dir "$dir" "$os_suf" "$env_csv" | while IFS= read -r cfg; do
      [ -n "$cfg" ] || continue
      extract_typed_remote_includes_from_file "$cfg" | awk -F '\t' '$1 == "task" { print $2 }'
    done
  done | LC_ALL=C sort -u
}

# Match mise's RemoteSource::parse_git path safety checks: reject backslashes,
# Windows drive prefixes, empty segments, "." and "..".
is_valid_remote_git_path() {
  p="$1"
  [ -n "$p" ] || return 1
  case "$p" in
    *\\*) return 1 ;;
    [A-Za-z]:*) return 1 ;;
    /*|*/|*//*) return 1 ;;
  esac
  old_ifs="$IFS"
  IFS='/'
  for seg in $p; do
    case "$seg" in
      ""|"."|"..")
        IFS="$old_ifs"
        return 1
        ;;
    esac
  done
  IFS="$old_ifs"
  return 0
}

# Parse a pinned GitHub `git::` include:
#   `git::https://github.com/<owner>/<repo>.git//<path>?ref=<40-hex-sha>[&...]`
# Prints tab-separated: `<url_without_path>\t<owner>\t<repo>\t<path>\t<sha>`.
# Returns 0 on match, 1 otherwise.
parse_pinned_github_git_include() {
  entry="$1"
  case "$entry" in
    git::https://github.com/*/*.git//*\?ref=*) ;;
    *) return 1 ;;
  esac
  slug_and_rest="${entry#git::https://github.com/}"
  repo_part="${slug_and_rest%%//*}"
  after_slashes="${slug_and_rest#*//}"
  url_part="https://github.com/${repo_part}"
  path_part="${after_slashes%%\?*}"
  query_part="${after_slashes#*\?}"

  case "$repo_part" in
    */*.git) ;;
    *) return 1 ;;
  esac
  slug="${repo_part%.git}"
  owner="${slug%%/*}"
  repo="${slug#*/}"
  case "$owner" in
    ""|*[!A-Za-z0-9._-]*) return 1 ;;
  esac
  case "$repo" in
    ""|*/*|*[!A-Za-z0-9._-]*) return 1 ;;
  esac

  ref_part="${query_part#ref=}"
  ref_val="${ref_part%%&*}"
  if [ "${#ref_val}" -ne 40 ]; then
    return 1
  fi
  case "$ref_val" in
    *[!0-9a-f]*) return 1 ;;
  esac

  if ! is_valid_remote_git_path "$path_part"; then
    return 1
  fi

  printf '%s\t%s\t%s\t%s\t%s\n' "$url_part" "$owner" "$repo" "$path_part" "$ref_val"
}

# Returns 0 iff a single remote include is pinned to an immutable digest/commit.
is_remote_include_immutable() {
  _iri_entry="$1"
  case "$_iri_entry" in
    git::*)
      case "$_iri_entry" in
        *\?ref=*)
          _iri_q="${_iri_entry#*\?}"
          _iri_ref="${_iri_q#ref=}"
          _iri_ref="${_iri_ref%%&*}"
          [ "${#_iri_ref}" -eq 40 ] || return 1
          case "$_iri_ref" in
            *[!0-9a-f]*) return 1 ;;
          esac
          return 0
          ;;
        *) return 1 ;;
      esac
      ;;
    oci::*@sha256:*)
      _iri_digest="${_iri_entry##*@sha256:}"
      [ "${#_iri_digest}" -eq 64 ] || return 1
      case "$_iri_digest" in
        *[!0-9a-f]*) return 1 ;;
      esac
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

# Compute the remote tasks cache key for a newline-separated list of includes.
# Emits empty string when the list is empty.
remote_tasks_cache_key_for_includes() {
  _rtck_os_suf="$1"
  _rtck_includes="$2"
  _rtck_utc_day="${3:-$(date -u +%Y-%m-%d)}"

  [ -n "$_rtck_includes" ] || return 0

  _rtck_key_os="${_rtck_os_suf:-unix}"
  _rtck_digest=$(printf '%s\n' "$_rtck_includes" | hash_stdin)
  _rtck_immutable="true"
  while IFS= read -r _rtck_inc; do
    [ -n "$_rtck_inc" ] || continue
    if ! is_remote_include_immutable "$_rtck_inc"; then
      _rtck_immutable="false"
      break
    fi
  done <<EOF
$_rtck_includes
EOF

  if [ "$_rtck_immutable" = "true" ]; then
    printf 'mise-remote-tasks-v1-%s-%s\n' "$_rtck_key_os" "$_rtck_digest"
  else
    printf 'mise-remote-tasks-v1-%s-%s-%s\n' "$_rtck_key_os" "$_rtck_digest" "$_rtck_utc_day"
  fi
}

# Extract mirror base URL and Basic auth (`user:pass`) for the GitHub host rule
# in `MISE_URL_REPLACEMENTS` JSON. Prints `<base>\t<user:pass>` or nothing.
parse_github_mirror_from_replacements() {
  raw="${1:-}"
  [ -n "$raw" ] || return 0
  target=$(printf '%s' "$raw" | awk '
    {
      if (match($0, /"https:\/\/github\.com\/"[[:space:]]*:[[:space:]]*"[^"]+"/)) {
        s = substr($0, RSTART, RLENGTH)
        sub(/^"https:\/\/github\.com\/"[[:space:]]*:[[:space:]]*"/, "", s)
        sub(/"$/, "", s)
        print s
      }
    }
  ')
  [ -n "$target" ] || return 0
  # Reject control characters / quotes / whitespace before writing to curl --config.
  case "$target" in
    *[!A-Za-z0-9._~:/@\[\]-]*) return 0 ;;
  esac
  scheme="${target%%://*}"
  case "$scheme" in
    http|https) ;;
    *) return 0 ;;
  esac
  rest="${target#*://}"
  case "$rest" in
    *@*)
      auth="${rest%%@*}"
      host_and_path="${rest#*@}"
      ;;
    *)
      auth=""
      host_and_path="$rest"
      ;;
  esac
  host_and_path="${host_and_path%/}"
  [ -n "$host_and_path" ] || return 0
  printf '%s://%s\t%s\n' "$scheme" "$host_and_path" "$auth"
}

# Print the per-cache-dir pending warm-up marker path under RUNNER_TEMP, or
# nothing when RUNNER_TEMP or cache_dir is empty.
remote_tasks_warmup_pending_file() {
  _rtwp_dir="${1:-}"
  [ -n "${RUNNER_TEMP:-}" ] && [ -n "$_rtwp_dir" ] || return 0
  case "$_rtwp_dir" in
    /) ;;
    *) _rtwp_dir="${_rtwp_dir%/}" ;;
  esac
  _rtwp_id=$(printf '%s' "$_rtwp_dir" | hash_stdin)
  printf '%s/mise-remote-tasks-warmup-%s.pending\n' "${RUNNER_TEMP%/}" "$_rtwp_id"
}

# Remove every path listed in a pending warm-up file; return 1 if any survives.
discard_warmup_entries() {
  _dwe_list="${1:-}"
  [ -n "$_dwe_list" ] && [ -f "$_dwe_list" ] || return 0
  _dwe_failed=0
  while IFS= read -r _dwe_path; do
    [ -n "$_dwe_path" ] || continue
    rm -rf -- "$_dwe_path" 2>/dev/null || true
    if [ -e "$_dwe_path" ] || [ -L "$_dwe_path" ]; then
      _dwe_failed=1
    fi
  done <"$_dwe_list"
  return "$_dwe_failed"
}

# Remove every path listed in a pending warm-up file. Deletes the marker when
# all entries are removed; otherwise rewrites the marker atomically with only
# the surviving paths and returns 1 so later steps cannot evict entries
# recreated in the meantime.
discard_and_prune_pending_file() {
  _dapp_pending="${1:-}"
  [ -n "$_dapp_pending" ] && [ -f "$_dapp_pending" ] || return 0
  if discard_warmup_entries "$_dapp_pending"; then
    rm -f "$_dapp_pending"
    return 0
  fi
  if _dapp_tmp=$(mktemp "${_dapp_pending}.tmp.XXXXXX"); then
    _dapp_ok=1
    while IFS= read -r _dapp_path; do
      [ -n "$_dapp_path" ] || continue
      if [ -e "$_dapp_path" ] || [ -L "$_dapp_path" ]; then
        printf '%s\n' "$_dapp_path" || { _dapp_ok=0; break; }
      fi
    done <"$_dapp_pending" >"$_dapp_tmp" || _dapp_ok=0
    if [ "$_dapp_ok" -ne 1 ] || ! mv -f "$_dapp_tmp" "$_dapp_pending"; then
      rm -f "$_dapp_tmp"
    fi
  fi
  return 1
}

# Scrub partial catalogs left by an interrupted warm-up in this job. Keeps only
# surviving targets in the marker and returns 1 if any target cannot be removed.
scrub_interrupted_warmup_entries() {
  _siwe_dir="${1:-}"
  _siwe_pending=$(remote_tasks_warmup_pending_file "$_siwe_dir")
  [ -n "$_siwe_pending" ] && [ -f "$_siwe_pending" ] || return 0
  if discard_and_prune_pending_file "$_siwe_pending"; then
    printf 'Discarded partial remote task cache entries from interrupted warm-up\n' >&2
    return 0
  fi
  printf 'Could not discard partial remote task cache entries; keeping cleanup marker\n' >&2
  return 1
}
