#!/bin/sh
# Resolves the single routing mode for actions/mise (opt_out, local_cache, or
# edge_relay) once per action invocation so route-mirror.sh performs zero
# duplicate probes. Emits mode, start, local-cache-base, issuer, host, hosts,
# hosts-csv, and host-served outputs to GITHUB_OUTPUT.
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=mise/mirror-lib.sh
. "$script_dir/mirror-lib.sh"

emit_output() {
  [ -n "${GITHUB_OUTPUT:-}" ] || return 0
  printf '%s=%s\n' "$1" "$2" >>"$GITHUB_OUTPUT"
}

emit_multiline_output() {
  [ -n "${GITHUB_OUTPUT:-}" ] || return 0
  {
    printf '%s<<__EDGE_RELAY_HOSTS__\n' "$1"
    printf '%s\n' "$2"
    printf '__EDGE_RELAY_HOSTS__\n'
  } >>"$GITHUB_OUTPUT"
}

normalize_mirror_url "${MIRROR_URL:-}" allow_bare
if [ "$MIRROR_STATE" = "invalid" ]; then
  printf '::warning::%s\n' "$MIRROR_WARNING"
fi

mode="opt_out"
local_cache_base=""
if [ "$MIRROR_STATE" = "valid" ]; then
  evaluate_local_http_cache "${VSH_LOCAL_HTTP_CACHE:-}" "${MISE_URL_REPLACEMENTS:-}"
  if [ "$LOCAL_CACHE_MODE" = "active" ]; then
    mode="local_cache"
    local_cache_base="$LOCAL_CACHE_BASE"
  else
    if [ -n "$LOCAL_CACHE_WARNING" ]; then
      printf '::warning::%s\n' "$LOCAL_CACHE_WARNING"
    fi
    mode="edge_relay"
  fi
fi

resolve_relay_hosts "$MIRROR_HOST"

# Only one edge-relay daemon can bind port 443 per runner, so never start a
# second one when EDGE_RELAY_ACTIVE=1. Track whether the active daemon serves
# the requested host so callers fall back instead of routing to an unserved host.
host_served="false"
if [ "${EDGE_RELAY_ACTIVE:-}" = "1" ] && relay_hosts_serve "$MIRROR_HOST" "${EDGE_RELAY_HOSTS:-}"; then
  host_served="true"
fi

start="false"
if [ "$mode" = "edge_relay" ] && [ -n "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ] && [ "${EDGE_RELAY_ACTIVE:-}" != "1" ]; then
  start="true"
fi

emit_output "mode" "$mode"
emit_output "start" "$start"
emit_output "local-cache-base" "$local_cache_base"
emit_output "issuer" "$MIRROR_ISSUER"
emit_output "host" "$MIRROR_HOST"
emit_output "hosts-csv" "$MIRROR_RELAY_HOSTS_CSV"
emit_output "host-served" "$host_served"
if [ -n "$MIRROR_RELAY_HOSTS" ]; then
  emit_multiline_output "hosts" "$MIRROR_RELAY_HOSTS"
else
  emit_output "hosts" ""
fi
