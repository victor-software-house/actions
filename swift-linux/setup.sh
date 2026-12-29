#!/bin/sh
# Provisions modular Swift Linux toolchain components (or reuses runner Swift).
set -eu

runner_os="${RUNNER_OS_VAL:-${RUNNER_OS:-}}"
work_dir="${WORK_DIR:-.}"
[ -n "$work_dir" ] || work_dir="."
version_input="${SWIFT_VERSION_INPUT:-}"
components_input="${SWIFT_COMPONENTS:-core}"
distro_input="${SWIFT_DISTRO:-auto}"
arch_input="${SWIFT_ARCH:-auto}"
use_runner_swift="${USE_RUNNER_SWIFT:-true}"
toolchain_repo="${TOOLCHAIN_REPO:-victor-software-house/swift-linux-toolchain}"
mirror_url="${MIRROR_URL:-}"
fallback_upstream="${FALLBACK_UPSTREAM:-true}"
install_dir="${INSTALL_DIR:-}"
disable_mise_swift="${DISABLE_MISE_SWIFT:-true}"
mise_env_list="${INPUT_MISE_ENV:-${MISE_ENV:-}}"
runner_temp="${RUNNER_TEMP_VAL:-${RUNNER_TEMP:-/tmp}}"
base_url_override="${SWIFT_LINUX_BASE_URL:-}"
os_release_file="${SWIFT_LINUX_OS_RELEASE:-/etc/os-release}"
uname_m_override="${SWIFT_LINUX_UNAME_M:-}"

ALL_COMPONENTS="core format docc static-stdlib wasm clangd lsp lldb embedded"

emit_output() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf '%s=%s\n' "$1" "$2" >>"$GITHUB_OUTPUT"
  fi
}

finish_outputs() {
  emit_output "source" "$1"
  emit_output "version" "$2"
  emit_output "prefix" "$3"
  emit_output "bin-dir" "$4"
  emit_output "components" "$5"
}

has_csv_token() {
  list="$1"
  needle="$2"
  case ",$list," in
    *,"$needle",*) return 0 ;;
    *) return 1 ;;
  esac
}

append_disable_swift() {
  [ "$disable_mise_swift" = "true" ] || return 0
  cur="${MISE_DISABLE_TOOLS:-}"
  if ! has_csv_token "$cur" "swift"; then
    if [ -n "$cur" ]; then
      cur="$cur,swift"
    else
      cur="swift"
    fi
  fi
  if [ -n "${GITHUB_ENV:-}" ]; then
    printf 'MISE_DISABLE_TOOLS=%s\n' "$cur" >>"$GITHUB_ENV"
  fi
}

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
  printf '%s\n' "$work_dir/mise.linux.toml"
  printf '%s\n' "$work_dir/.config/mise/config.linux.toml"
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
    [ -f "$cfg" ] || continue
    status=$(inspect_tool_pin "$cfg" "swift" "linux")
    case "$status" in
      PIN:*)
        printf '%s\n' "${status#PIN:}"
        break
        ;;
      SKIP) ;;
      COMPLEX)
        break
        ;;
    esac
  done
}

normalize_components() {
  raw=$(printf '%s' "$1" | tr -d '[:space:]')
  if [ -z "$raw" ]; then
    echo "error: components must not be empty" >&2
    return 1
  fi
  out=""
  old_ifs="$IFS"
  IFS=','
  for tok in $raw; do
    [ -n "$tok" ] || continue
    case "$tok" in
      all)
        for c in $ALL_COMPONENTS; do
          if [ -z "$out" ]; then
            out="$c"
          elif ! has_csv_token "$out" "$c"; then
            out="$out,$c"
          fi
        done
        ;;
      core | format | docc | static-stdlib | wasm | clangd | lsp | lldb | embedded)
        if [ -z "$out" ]; then
          out="$tok"
        elif ! has_csv_token "$out" "$tok"; then
          out="$out,$tok"
        fi
        ;;
      *)
        IFS="$old_ifs"
        echo "error: unknown Swift Linux component '$tok' (expected: core, format, docc, static-stdlib, wasm, clangd, lsp, lldb, embedded, all)" >&2
        return 1
        ;;
    esac
  done
  IFS="$old_ifs"
  if [ -z "$out" ]; then
    echo "error: components must name at least one valid component" >&2
    return 1
  fi
  # Always keep core first.
  if [ "$out" != "core" ] && ! printf '%s' "$out" | grep -q '^core,'; then
    reordered="core"
    IFS=','
    for tok in $out; do
      [ "$tok" = "core" ] && continue
      reordered="$reordered,$tok"
    done
    IFS="$old_ifs"
    out="$reordered"
  fi
  printf '%s' "$out"
}

detect_distro() {
  if [ "$distro_input" != "auto" ] && [ -n "$distro_input" ]; then
    printf '%s' "$distro_input"
    return 0
  fi
  if [ ! -f "$os_release_file" ]; then
    echo "error: cannot detect distro because $os_release_file does not exist" >&2
    return 1
  fi
  os_id=$(awk -F= '/^ID=/{gsub(/["\047]/, "", $2); print $2; exit}' "$os_release_file")
  os_ver=$(awk -F= '/^VERSION_ID=/{gsub(/["\047]/, "", $2); print $2; exit}' "$os_release_file")
  if [ -z "$os_id" ] || [ -z "$os_ver" ]; then
    echo "error: missing ID or VERSION_ID in $os_release_file" >&2
    return 1
  fi
  printf '%s%s' "$os_id" "$os_ver"
}

detect_arch() {
  raw="${arch_input}"
  if [ "$raw" = "auto" ] || [ -z "$raw" ]; then
    raw="${uname_m_override:-$(uname -m)}"
  fi
  case "$raw" in
    x86_64 | amd64) printf 'x86_64' ;;
    aarch64 | arm64) printf 'aarch64' ;;
    *)
      echo "error: unsupported Linux architecture '$raw'" >&2
      return 1
      ;;
  esac
}

real_path_file() {
  if command -v realpath >/dev/null 2>&1; then
    realpath "$1"
  elif command -v readlink >/dev/null 2>&1; then
    readlink -f "$1" 2>/dev/null || printf '%s' "$1"
  else
    printf '%s' "$1"
  fi
}

runner_has_component() {
  prefix="$1"
  comp="$2"
  case "$comp" in
    core) [ -x "$prefix/usr/bin/swift" ] ;;
    format) [ -x "$prefix/usr/bin/swift-format" ] ;;
    docc) [ -x "$prefix/usr/bin/docc" ] ;;
    static-stdlib) [ -d "$prefix/usr/lib/swift_static" ] ;;
    wasm) [ -x "$prefix/usr/bin/wasmkit" ] ;;
    clangd) [ -x "$prefix/usr/bin/clangd" ] ;;
    lsp) [ -x "$prefix/usr/bin/sourcekit-lsp" ] ;;
    lldb) [ -x "$prefix/usr/bin/lldb" ] ;;
    embedded) [ -d "$prefix/usr/lib/swift/embedded" ] ;;
    *) return 1 ;;
  esac
}

sha256_of_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

resolve_mirror_base() {
  [ "${EDGE_RELAY_ACTIVE:-}" = "1" ] || return 1
  mirror="${mirror_url%/}"
  [ -n "$mirror" ] || return 1
  case "$mirror" in
    *[!A-Za-z0-9._~:/-]*)
      echo "::warning::mirror-url contains invalid characters; falling back to GitHub" >&2
      return 1
      ;;
  esac
  case "$mirror" in
    http://127.0.0.1:[0-9]*)
      host="127.0.0.1"
      ;;
    https://*)
      rest="${mirror#https://}"
      authority="${rest%%/*}"
      path=""
      case "$rest" in
        */*) path="/${rest#*/}" ;;
      esac
      case "$authority" in
        *:443) host="${authority%:443}" ;;
        *:*) host="" ;;
        *) host="$authority" ;;
      esac
      host=$(printf '%s' "$host" | tr '[:upper:]' '[:lower:]')
      case "$host" in
        "" | *[!a-z0-9.-]*)
          echo "::warning::mirror-url must use a valid https host on port 443; falling back to GitHub" >&2
          return 1
          ;;
      esac
      mirror="https://${host}${path}"
      ;;
    *://*)
      echo "::warning::mirror-url must use https on port 443; falling back to GitHub" >&2
      return 1
      ;;
    *)
      rest="$mirror"
      authority="${rest%%/*}"
      path=""
      case "$rest" in
        */*) path="/${rest#*/}" ;;
      esac
      case "$authority" in
        *:443) host="${authority%:443}" ;;
        *:*) host="" ;;
        *) host="$authority" ;;
      esac
      host=$(printf '%s' "$host" | tr '[:upper:]' '[:lower:]')
      case "$host" in
        "" | *[!a-z0-9.-]*)
          echo "::warning::mirror-url must use a valid https host on port 443; falling back to GitHub" >&2
          return 1
          ;;
      esac
      mirror="https://${host}${path}"
      ;;
  esac
  active_hosts=$(printf '%s' "${EDGE_RELAY_HOSTS:-}" | tr '[:upper:]' '[:lower:]')
  case ",$active_hosts," in
    *",${host},"*) ;;
    *)
      echo "::warning::edge-relay is active for ${EDGE_RELAY_HOSTS:-unknown hosts}, not $host; falling back to GitHub" >&2
      return 1
      ;;
  esac
  MIRROR_RESOLVED_BASE="$mirror"
  return 0
}

fetch_upstream_file() {
  rel_path="$1"
  dest="$2"
  if [ -n "$base_url_override" ]; then
    url="${base_url_override%/}/$rel_path"
  else
    url="https://github.com/${rel_path}"
  fi
  code=$(curl -sS -L --connect-timeout 10 --max-time 120 --retry 2 --retry-max-time 30 -w '%{http_code}' -o "$dest" "$url" || printf '000')
  [ "$code" = "200" ] && return 0
  [ "$code" = "404" ] && return 2
  echo "error: failed to fetch $url (HTTP $code)" >&2
  return 1
}

fetch_file() {
  rel_path="$1"
  dest="$2"
  if [ -n "${MIRROR_RESOLVED_BASE:-}" ]; then
    url="${MIRROR_RESOLVED_BASE}/${rel_path}"
    code=$(curl -sS -L --connect-timeout 10 --max-time 120 --retry 2 --retry-max-time 30 -w '%{http_code}' -o "$dest" "$url" || printf '000')
    if [ "$code" = "200" ]; then
      return 0
    fi
    echo "::warning::Release mirror returned HTTP $code for $rel_path; falling back to GitHub" >&2
  fi

  fetch_upstream_file "$rel_path" "$dest"
}

if [ "$runner_os" != "Linux" ]; then
  finish_outputs "skipped" "" "" "" ""
  exit 0
fi

components=$(normalize_components "$components_input")

version="$version_input"
if [ -z "$version" ]; then
  version=$(resolve_swift_pin)
fi
if [ -z "$version" ]; then
  finish_outputs "skipped" "" "" "" ""
  exit 0
fi
case "$version" in
  *[!0-9.]* | .* | *. | *..*)
    echo "error: invalid Swift version '$version'" >&2
    exit 1
    ;;
esac

if [ "$use_runner_swift" = "true" ] && command -v swift >/dev/null 2>&1; then
  swift_bin=$(real_path_file "$(command -v swift)")
  sys_ver=$("$swift_bin" --version 2>/dev/null | sed -n '1s/.*Swift version \([0-9][0-9.]*\).*/\1/p')
  if [ "$sys_ver" = "$version" ]; then
    runner_bin_dir=$(dirname "$swift_bin")
    runner_prefix="${runner_bin_dir%/usr/bin}"
    if [ "$runner_prefix" = "$runner_bin_dir" ]; then
      runner_prefix="${runner_bin_dir%/bin}"
    fi
    all_present=true
    old_ifs="$IFS"
    IFS=','
    for c in $components; do
      if ! runner_has_component "$runner_prefix" "$c"; then
        all_present=false
        break
      fi
    done
    IFS="$old_ifs"
    if [ "$all_present" = "true" ]; then
      append_disable_swift
      printf 'Reusing runner Swift %s at %s for components: %s\n' "$version" "$runner_prefix" "$components"
      finish_outputs "runner" "$version" "$runner_prefix" "$runner_bin_dir" "$components"
      exit 0
    fi
  fi
fi

distro=$(detect_distro)
arch=$(detect_arch)
tag="swift-${version}-${distro}"
stem="swift-${version}-${distro}-${arch}"

if [ -z "$install_dir" ]; then
  install_dir="${runner_temp}/${stem}"
fi

tmp_dir=$(mktemp -d "${runner_temp}/swift-linux-dl.XXXXXX")
trap 'rm -rf "$tmp_dir"' EXIT

if [ -n "$mirror_url" ]; then
  resolve_mirror_base || true
fi

sha_file="$tmp_dir/${stem}.sha256sums"
rc=0
# Fetch checksums directly from upstream GitHub (never the mirror) so archive hashes remain anchored at GitHub.
fetch_upstream_file "${toolchain_repo}/releases/download/${tag}/${stem}.sha256sums" "$sha_file" || rc=$?
if [ "$rc" -eq 2 ]; then
  if [ "$fallback_upstream" = "true" ]; then
    echo "::warning::Modular Swift release ${tag} (${arch}) not found; leaving upstream Swift enabled for mise"
    finish_outputs "fallback" "$version" "" "" ""
    exit 0
  fi
  echo "error: modular Swift release ${tag} (${arch}) not found and fallback-upstream=false" >&2
  exit 1
elif [ "$rc" -ne 0 ]; then
  exit "$rc"
fi

if ! command -v zstd >/dev/null 2>&1; then
  echo "error: zstd is required to extract modular Swift archives" >&2
  exit 1
fi

mkdir -p "$install_dir/.components"

old_ifs="$IFS"
IFS=','
for comp in $components; do
  arc_name="${stem}-${comp}.tar.zst"
  expected_sha=$(awk -v fname="$arc_name" '$2 == fname { print $1; exit }' "$sha_file")
  if [ -z "$expected_sha" ]; then
    echo "error: checksum entry for $arc_name missing in ${stem}.sha256sums" >&2
    exit 1
  fi
  if [ -f "$install_dir/.components/$comp" ] && [ "$(cat "$install_dir/.components/$comp" 2>/dev/null || true)" = "$expected_sha" ]; then
    printf 'Swift component already present: %s\n' "$comp"
    continue
  fi
  arc_path="$tmp_dir/$arc_name"
  printf 'Installing Swift %s component: %s\n' "$version" "$comp"
  rc=0
  fetch_file "${toolchain_repo}/releases/download/${tag}/${arc_name}" "$arc_path" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "error: failed to fetch archive $arc_name (rc=$rc)" >&2
    exit 1
  fi
  actual_sha=$(sha256_of_file "$arc_path")
  if [ "$actual_sha" != "$expected_sha" ] && [ -n "${MIRROR_RESOLVED_BASE:-}" ]; then
    echo "::warning::Mirror archive $arc_name failed SHA-256 check; retrying from GitHub" >&2
    rc=0
    fetch_upstream_file "${toolchain_repo}/releases/download/${tag}/${arc_name}" "$arc_path" || rc=$?
    if [ "$rc" -ne 0 ]; then
      echo "error: failed to fetch archive $arc_name from GitHub (rc=$rc)" >&2
      exit 1
    fi
    actual_sha=$(sha256_of_file "$arc_path")
  fi
  if [ "$actual_sha" != "$expected_sha" ]; then
    echo "error: SHA-256 mismatch for $arc_name (expected $expected_sha, got $actual_sha)" >&2
    exit 1
  fi
  zstd -dc "$arc_path" | tar -xf - -C "$install_dir"
  rm -f "$arc_path"
  marker_tmp="$install_dir/.components/${comp}.tmp.$$"
  printf '%s\n' "$actual_sha" >"$marker_tmp"
  mv -f "$marker_tmp" "$install_dir/.components/$comp"
done
IFS="$old_ifs"

bin_dir="$install_dir/usr/bin"
if [ ! -x "$bin_dir/swift" ]; then
  echo "error: expected $bin_dir/swift after modular installation" >&2
  exit 1
fi
installed_ver=$("$bin_dir/swift" --version 2>/dev/null | sed -n '1s/.*Swift version \([0-9][0-9.]*\).*/\1/p')
if [ "$installed_ver" != "$version" ]; then
  echo "error: installed swift reports '$installed_ver', expected '$version'" >&2
  exit 1
fi

if [ -n "${GITHUB_PATH:-}" ]; then
  printf '%s\n' "$bin_dir" >>"$GITHUB_PATH"
fi
append_disable_swift
finish_outputs "modular" "$version" "$install_dir" "$bin_dir" "$components"
