#!/bin/sh
# Checks whether edge-relay should be started for the release mirror.
# Emits start, issuer, host, hosts, hosts-csv, and host-served outputs to GITHUB_OUTPUT.
set -eu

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

mirror="${MIRROR_URL:-}"
mirror="${mirror%/}"
host=""

case "$mirror" in
  *[!A-Za-z0-9._~:/-]*)
    echo "::warning::The mirror-url input holds characters an address cannot carry; mise downloads from GitHub"
    mirror=""
    ;;
esac

if [ -n "$mirror" ]; then
  case "$mirror" in
    https://*) ;;
    *://*)
      echo "::warning::The mirror-url input must use https; mise downloads from GitHub"
      mirror=""
      ;;
    *) mirror="https://$mirror" ;;
  esac
fi

if [ -n "$mirror" ]; then
  rest="${mirror#https://}"
  authority="${rest%%/*}"
  path=""
  case "$rest" in
    */*) path="/${rest#*/}" ;;
  esac
  # edge-relay binds only port 443, so accept bare hosts or :443 and reject any
  # other explicit port instead of routing downloads to an unserved port.
  case "$authority" in
    *:443) host="${authority%:443}" ;;
    *:*) host="" ;;
    *) host="$authority" ;;
  esac
  host=$(printf '%s' "$host" | tr '[:upper:]' '[:lower:]')
  case "$host" in
    "" | *[!a-z0-9.-]*)
      echo "::warning::The mirror-url input must use a valid https host on port 443; mise downloads from GitHub"
      mirror=""
      host=""
      ;;
    *) mirror="https://${host}${path}" ;;
  esac
fi

hosts="$host"
hosts_csv="$host"
if [ "$host" = "releases.vsh.dev" ] || [ "$host" = "nix-cache.vsh.dev" ]; then
  hosts="releases.vsh.dev
nix-cache.vsh.dev"
  hosts_csv="releases.vsh.dev,nix-cache.vsh.dev"
fi

# Only one edge-relay daemon can bind port 443 per runner, so never start a
# second one when EDGE_RELAY_ACTIVE=1. Track whether the active daemon serves
# the requested host so callers fall back instead of routing to an unserved host.
host_served="false"
if [ -n "$host" ] && [ "${EDGE_RELAY_ACTIVE:-}" = "1" ]; then
  active_hosts=$(printf '%s' "${EDGE_RELAY_HOSTS:-}" | tr '[:upper:]' '[:lower:]')
  case ",$active_hosts," in
    *",${host},"*) host_served="true" ;;
  esac
fi

start="false"
if [ -n "$mirror" ] && [ -n "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ] && [ "${EDGE_RELAY_ACTIVE:-}" != "1" ]; then
  start="true"
fi

emit_output "start" "$start"
emit_output "issuer" "$mirror"
emit_output "host" "$host"
emit_output "hosts-csv" "$hosts_csv"
emit_output "host-served" "$host_served"
if [ -n "$hosts" ]; then
  emit_multiline_output "hosts" "$hosts"
else
  emit_output "hosts" ""
fi
