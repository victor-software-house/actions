#!/bin/sh
# Shared release mirror and loopback local HTTP cache helpers for actions/mise
# and actions/swift-linux. Sourced by check-relay and route-mirror scripts.

# Strip every trailing slash from $1 into _STRIPPED (pure shell, zero forks)
# while keeping a bare "/" intact.
strip_trailing_slashes() {
  _STRIPPED="${1:-}"
  while [ "${#_STRIPPED}" -gt 1 ]; do
    case "$_STRIPPED" in
      */) _STRIPPED="${_STRIPPED%/}" ;;
      *) break ;;
    esac
  done
}

# Lowercase ASCII letters from $1 into _LOWER without forking when already lowercase.
to_lower_ascii() {
  _LOWER="${1:-}"
  case "$_LOWER" in
    *[A-Z]*) _LOWER=$(printf '%s' "$_LOWER" | tr '[:upper:]' '[:lower:]') ;;
  esac
}

# Validate and normalize a mirror-url input.
# Arguments: $1 = raw value, $2 = "require_https" or "allow_bare"
# Sets: MIRROR_STATE (empty|invalid|valid), MIRROR_ISSUER, MIRROR_HOST,
#       MIRROR_PATH, MIRROR_WARNING.
normalize_mirror_url() {
  _nmu_raw="${1:-}"
  _nmu_scheme_mode="${2:-allow_bare}"
  MIRROR_STATE="empty"
  MIRROR_ISSUER=""
  MIRROR_HOST=""
  MIRROR_PATH=""
  MIRROR_WARNING=""

  [ -n "$_nmu_raw" ] || return 0
  strip_trailing_slashes "$_nmu_raw"
  _nmu_val="$_STRIPPED"
  [ -n "$_nmu_val" ] && [ "$_nmu_val" != "/" ] || {
    MIRROR_STATE="invalid"
    MIRROR_WARNING="The mirror-url input must use a valid https host on port 443; mise downloads from GitHub"
    return 0
  }

  case "$_nmu_val" in
    *[!A-Za-z0-9._~:/-]*)
      MIRROR_STATE="invalid"
      MIRROR_WARNING="The mirror-url input holds characters an address cannot carry; mise downloads from GitHub"
      return 0
      ;;
  esac

  case "$_nmu_val" in
    https://*) ;;
    *://*)
      MIRROR_STATE="invalid"
      MIRROR_WARNING="The mirror-url input must use https; mise downloads from GitHub"
      return 0
      ;;
    *)
      if [ "$_nmu_scheme_mode" = "require_https" ]; then
        MIRROR_STATE="invalid"
        MIRROR_WARNING="The mirror-url input must use https; mise downloads from GitHub"
        return 0
      fi
      _nmu_val="https://$_nmu_val"
      ;;
  esac

  _nmu_rest="${_nmu_val#https://}"
  _nmu_authority="${_nmu_rest%%/*}"
  _nmu_path=""
  case "$_nmu_rest" in
    */*) _nmu_path="/${_nmu_rest#*/}" ;;
  esac

  # edge-relay binds only port 443, so accept bare hosts or :443 and reject any
  # other explicit port instead of routing downloads to an unserved port.
  case "$_nmu_authority" in
    *:443) _nmu_host="${_nmu_authority%:443}" ;;
    *:*) _nmu_host="" ;;
    *) _nmu_host="$_nmu_authority" ;;
  esac
  to_lower_ascii "$_nmu_host"
  _nmu_host="$_LOWER"
  case "$_nmu_host" in
    "" | *[!a-z0-9.-]*)
      MIRROR_STATE="invalid"
      MIRROR_WARNING="The mirror-url input must use a valid https host on port 443; mise downloads from GitHub"
      return 0
      ;;
  esac

  MIRROR_STATE="valid"
  MIRROR_HOST="$_nmu_host"
  MIRROR_PATH="$_nmu_path"
  MIRROR_ISSUER="https://${_nmu_host}${_nmu_path}"
}

# Validate a decimal TCP port in 1..65535 with no leading zeros.
is_valid_tcp_port() {
  _ivp_port="${1:-}"
  case "$_ivp_port" in
    "" | 0* | *[!0-9]*) return 1 ;;
  esac
  [ "${#_ivp_port}" -le 5 ] || return 1
  [ "$_ivp_port" -ge 1 ] && [ "$_ivp_port" -le 65535 ]
}

# Validate and normalize a loopback http:// base URL (pure shell, zero forks).
# Sets: LOCAL_CACHE_STATE (empty|invalid|valid), LOCAL_CACHE_BASE, LOCAL_CACHE_WARNING.
normalize_local_http_cache() {
  _nlc_raw="${1:-}"
  LOCAL_CACHE_STATE="empty"
  LOCAL_CACHE_BASE=""
  LOCAL_CACHE_WARNING=""

  [ -n "$_nlc_raw" ] || return 0
  strip_trailing_slashes "$_nlc_raw"
  _nlc_val="$_STRIPPED"
  _nlc_bad_msg="VSH_LOCAL_HTTP_CACHE must be a loopback http:// URL with an explicit port (127.0.0.1, localhost, or [::1]); ignoring local cache"

  case "$_nlc_val" in
    *[!A-Za-z0-9._~:/\[\]-]*)
      LOCAL_CACHE_STATE="invalid"
      LOCAL_CACHE_WARNING="$_nlc_bad_msg"
      return 0
      ;;
    http://*) ;;
    *)
      LOCAL_CACHE_STATE="invalid"
      LOCAL_CACHE_WARNING="$_nlc_bad_msg"
      return 0
      ;;
  esac

  _nlc_rest="${_nlc_val#http://}"
  _nlc_authority="${_nlc_rest%%/*}"
  _nlc_path=""
  case "$_nlc_rest" in
    */*) _nlc_path="/${_nlc_rest#*/}" ;;
  esac

  case "$_nlc_path" in
    *\[* | *\]*)
      LOCAL_CACHE_STATE="invalid"
      LOCAL_CACHE_WARNING="$_nlc_bad_msg"
      return 0
      ;;
  esac

  case "$_nlc_authority" in
    "[::1]:"*:*)
      LOCAL_CACHE_STATE="invalid"
      LOCAL_CACHE_WARNING="$_nlc_bad_msg"
      return 0
      ;;
    "[::1]:"*)
      _nlc_host="[::1]"
      _nlc_port="${_nlc_authority##*:}"
      ;;
    *:*)
      to_lower_ascii "${_nlc_authority%:*}"
      _nlc_host="$_LOWER"
      _nlc_port="${_nlc_authority##*:}"
      ;;
    *)
      LOCAL_CACHE_STATE="invalid"
      LOCAL_CACHE_WARNING="$_nlc_bad_msg"
      return 0
      ;;
  esac

  case "$_nlc_host" in
    127.0.0.1 | localhost | "[::1]") ;;
    *)
      LOCAL_CACHE_STATE="invalid"
      LOCAL_CACHE_WARNING="$_nlc_bad_msg"
      return 0
      ;;
  esac

  if ! is_valid_tcp_port "$_nlc_port"; then
    LOCAL_CACHE_STATE="invalid"
    LOCAL_CACHE_WARNING="$_nlc_bad_msg"
    return 0
  fi

  LOCAL_CACHE_STATE="valid"
  LOCAL_CACHE_BASE="http://${_nlc_host}:${_nlc_port}${_nlc_path}"
}

# Pure POSIX awk fallback validating a flat JSON object whose string values all
# start with prefix. Prints the mapped `"https://github.com/"` value on stdout
# and exits 0 when valid; exits non-zero on any syntax or prefix violation.
validate_replacements_awk() {
  _vra_prefix="$1"
  awk -v prefix="$_vra_prefix" '
    function skip_ws() {
      while (pos <= len && substr(s, pos, 1) ~ /[ \t\r\n]/) pos++
    }
    function parse_str(    out, ch, nxt) {
      if (substr(s, pos, 1) != "\"") return 0
      pos++
      out = ""
      while (pos <= len) {
        ch = substr(s, pos, 1)
        if (ch == "\"") {
          pos++
          str_val = out
          return 1
        }
        if (ch == "\\") {
          pos++
          if (pos > len) return 0
          nxt = substr(s, pos, 1)
          if (nxt == "\"" || nxt == "\\" || nxt == "/") out = out nxt
          else if (nxt == "b") out = out "\b"
          else if (nxt == "f") out = out "\f"
          else if (nxt == "n") out = out "\n"
          else if (nxt == "r") out = out "\r"
          else if (nxt == "t") out = out "\t"
          else return 0
          pos++
          continue
        }
        if (ch < " ") return 0
        out = out ch
        pos++
      }
      return 0
    }
    BEGIN {
      s = ""
    }
    {
      s = (NR == 1 ? $0 : s "\n" $0)
    }
    END {
      len = length(s)
      pos = 1
      skip_ws()
      if (substr(s, pos, 1) != "{") exit 1
      pos++
      skip_ws()
      count = 0
      gh_target = ""
      if (substr(s, pos, 1) == "}") exit 1
      while (1) {
        skip_ws()
        if (!parse_str()) exit 1
        key = str_val
        skip_ws()
        if (substr(s, pos, 1) != ":") exit 1
        pos++
        skip_ws()
        if (!parse_str()) exit 1
        val = str_val
        if (index(val, prefix) != 1) exit 1
        count++
        if (key == "https://github.com/") gh_target = val
        skip_ws()
        ch = substr(s, pos, 1)
        if (ch == ",") {
          pos++
          continue
        }
        if (ch == "}") {
          pos++
          break
        }
        exit 1
      }
      skip_ws()
      if (pos <= len || count == 0) exit 1
      printf "%s", gh_target
    }
  '
}

# Validate runner-supplied MISE_URL_REPLACEMENTS against a validated local cache
# base URL. Empty or "{}" resolves as "empty" (no warning); any malformed JSON
# or target outside "<base>/" resolves as "invalid".
# Sets: LOCAL_REPLACEMENTS_STATE (empty|invalid|valid), LOCAL_CACHE_GITHUB_TARGET.
validate_local_cache_replacements() {
  _vlcr_raw="${1:-}"
  _vlcr_base="${2:-}"
  LOCAL_REPLACEMENTS_STATE="empty"
  LOCAL_CACHE_GITHUB_TARGET=""

  # Pure-shell 0-fork fast path for unset, empty, and "{}" values; active JSON
  # objects always carry a quoted key and bypass the whitespace-only tr check.
  if [ -z "$_vlcr_raw" ] || [ "$_vlcr_raw" = "{}" ]; then
    LOCAL_REPLACEMENTS_STATE="empty"
    return 0
  fi
  case "$_vlcr_raw" in
    *'"'*) ;;
    *)
      _vlcr_compact=$(printf '%s' "$_vlcr_raw" | tr -d ' \t\r\n')
      if [ -z "$_vlcr_compact" ] || [ "$_vlcr_compact" = "{}" ]; then
        LOCAL_REPLACEMENTS_STATE="empty"
        return 0
      fi
      LOCAL_REPLACEMENTS_STATE="invalid"
      return 0
      ;;
  esac

  _vlcr_prefix="${_vlcr_base}/"
  if command -v jq >/dev/null 2>&1; then
    if ! _vlcr_gh=$(printf '%s' "$_vlcr_raw" | jq -e -r --arg prefix "$_vlcr_prefix" '
      if (type == "object")
        and (length > 0)
        and (to_entries | all((.value | type == "string") and (.value | startswith($prefix))))
      then (.["https://github.com/"] // "")
      else error("invalid")
      end
    ' 2>/dev/null); then
      LOCAL_REPLACEMENTS_STATE="invalid"
      return 0
    fi
  else
    if ! _vlcr_gh=$(printf '%s' "$_vlcr_raw" | validate_replacements_awk "$_vlcr_prefix" 2>/dev/null); then
      LOCAL_REPLACEMENTS_STATE="invalid"
      return 0
    fi
  fi

  LOCAL_REPLACEMENTS_STATE="valid"
  if [ -n "$_vlcr_gh" ]; then
    strip_trailing_slashes "$_vlcr_gh"
    LOCAL_CACHE_GITHUB_TARGET="$_STRIPPED"
  fi
}

# Probe an HTTP(S) healthz endpoint with bounded connect and total timeouts.
# Arguments: $1 = GET|HEAD, $2 = url, $3 = max_time_seconds, $4 = optional ca_cert path.
probe_http_healthz() {
  _phh_method="$1"
  _phh_url="$2"
  _phh_max="${3:-1}"
  _phh_ca="${4:-}"

  command -v curl >/dev/null 2>&1 || return 1
  if [ "$_phh_method" = "HEAD" ]; then
    if [ -n "$_phh_ca" ] && [ -r "$_phh_ca" ]; then
      curl -g -fsS -I -o /dev/null --connect-timeout 1 --max-time "$_phh_max" --cacert "$_phh_ca" "$_phh_url" 2>/dev/null
    else
      curl -g -fsS -I -o /dev/null --connect-timeout 1 --max-time "$_phh_max" "$_phh_url" 2>/dev/null
    fi
  else
    if [ -n "$_phh_ca" ] && [ -r "$_phh_ca" ]; then
      curl -g -fsS -o /dev/null --connect-timeout 1 --max-time "$_phh_max" --cacert "$_phh_ca" "$_phh_url" 2>/dev/null
    else
      curl -g -fsS -o /dev/null --connect-timeout 1 --max-time "$_phh_max" "$_phh_url" 2>/dev/null
    fi
  fi
}

# Run all 3 local HTTP cache gates in optimal order (0 forks when unset):
# 1. Valid loopback http:// VSH_LOCAL_HTTP_CACHE URL.
# 2. Valid non-empty MISE_URL_REPLACEMENTS JSON targeting <base>/.
# 3. Fast live GET <base>/healthz returning HTTP 2xx within 1 second.
# Sets: LOCAL_CACHE_MODE (none|fallback|active), LOCAL_CACHE_BASE,
#       LOCAL_CACHE_GITHUB_TARGET, LOCAL_CACHE_WARNING.
evaluate_local_http_cache() {
  _elc_raw_url="${1:-}"
  _elc_raw_repl="${2:-}"
  LOCAL_CACHE_MODE="none"
  LOCAL_CACHE_BASE=""
  LOCAL_CACHE_GITHUB_TARGET=""
  LOCAL_CACHE_WARNING=""

  [ -n "$_elc_raw_url" ] || return 0

  normalize_local_http_cache "$_elc_raw_url"
  if [ "$LOCAL_CACHE_STATE" != "valid" ]; then
    LOCAL_CACHE_MODE="fallback"
    return 0
  fi

  validate_local_cache_replacements "$_elc_raw_repl" "$LOCAL_CACHE_BASE"
  case "$LOCAL_REPLACEMENTS_STATE" in
    empty)
      LOCAL_CACHE_MODE="fallback"
      LOCAL_CACHE_BASE=""
      return 0
      ;;
    invalid)
      LOCAL_CACHE_MODE="fallback"
      LOCAL_CACHE_WARNING="MISE_URL_REPLACEMENTS must be a non-empty JSON object targeting ${LOCAL_CACHE_BASE}/; ignoring local cache"
      LOCAL_CACHE_BASE=""
      return 0
      ;;
  esac

  if ! probe_http_healthz GET "${LOCAL_CACHE_BASE}/healthz" 1; then
    LOCAL_CACHE_MODE="fallback"
    LOCAL_CACHE_WARNING="Local HTTP cache at ${LOCAL_CACHE_BASE}/healthz is unreachable; falling back to release mirror"
    LOCAL_CACHE_BASE=""
    LOCAL_CACHE_GITHUB_TARGET=""
    return 0
  fi

  LOCAL_CACHE_MODE="active"
}

# Compute edge-relay host list and CSV for a normalized mirror host.
# Sets: MIRROR_RELAY_HOSTS, MIRROR_RELAY_HOSTS_CSV.
resolve_relay_hosts() {
  _rrh_host="${1:-}"
  if [ "$_rrh_host" = "releases.vsh.dev" ] || [ "$_rrh_host" = "nix-cache.vsh.dev" ]; then
    MIRROR_RELAY_HOSTS="releases.vsh.dev
nix-cache.vsh.dev"
    MIRROR_RELAY_HOSTS_CSV="releases.vsh.dev,nix-cache.vsh.dev"
    return 0
  fi
  MIRROR_RELAY_HOSTS="$_rrh_host"
  MIRROR_RELAY_HOSTS_CSV="$_rrh_host"
}

# Return 0 when normalized host $1 is present in comma-separated list $2.
relay_hosts_serve() {
  _rhs_host="${1:-}"
  to_lower_ascii "${2:-}"
  _rhs_csv="$_LOWER"
  [ -n "$_rhs_host" ] || return 1
  case ",$_rhs_csv," in
    *",${_rhs_host},"*) return 0 ;;
    *) return 1 ;;
  esac
}

# Print MISE_URL_REPLACEMENTS JSON for edge-relay or Astral fallback modes.
# Local HTTP cache mode keeps the runner's MISE_URL_REPLACEMENTS untouched.
format_mise_url_replacements() {
  _fmr_mode="$1"
  _fmr_base="${2:-}"
  case "$_fmr_mode" in
    edge_relay)
      printf '{"https://github.com/": "%s/", "regex:^https://ghcr\\\\.io/(token\\\\?.*scope=repository%%3Avictor-software-house%%2F.*|v2/victor-software-house/.*)%s": "%s/%s1"}' \
        "$_fmr_base" '$' "$_fmr_base" '$'
      ;;
    *)
      printf '{"https://github.com/astral-sh/": "https://releases.astral.sh/github/"}'
      ;;
  esac
}
