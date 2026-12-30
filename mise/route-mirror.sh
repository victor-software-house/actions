#!/bin/sh
# Finalizes download routing for actions/mise after check-relay.sh and optional
# edge-relay startup:
# - local_cache: 0ms no-op; leaves runner MISE_URL_REPLACEMENTS and EDGE_RELAY_ACTIVE untouched.
# - opt_out / invalid: writes Astral fallback to GITHUB_ENV (overrides runner/system config).
# - edge_relay: exports relay env on fresh start, probes HEAD <issuer>/healthz once,
#   and routes through the mirror or falls back to Astral on failure.
set -eu

# Fast path: check-relay.sh already validated all three local-cache gates.
if [ "${RELAY_MODE:-}" = "local_cache" ]; then
  printf 'Downloads go through %s via local HTTP cache\n' "${LOCAL_CACHE_BASE:-runner local HTTP cache}"
  exit 0
fi

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=mise/mirror-lib.sh
. "$script_dir/mirror-lib.sh"

append_env() {
  [ -n "${GITHUB_ENV:-}" ] || return 0
  printf '%s\n' "$1" >>"$GITHUB_ENV"
}

resolve_ca_cert() {
  relay_ca="${RELAY_CA_CERT:-}"
  os_name="${RELAY_OS:-$(uname -s)}"
  linux_ca="${LINUX_CA_CERT_PATH:-/usr/local/share/ca-certificates/edge-relay.crt}"
  if [ "$os_name" = "Linux" ] && [ -r "$linux_ca" ]; then
    printf '%s' "$linux_ca"
    return 0
  fi
  [ -n "$relay_ca" ] || return 0
  if [ -r "$relay_ca" ]; then
    printf '%s' "$relay_ca"
    return 0
  fi
  public_ca="${RUNNER_TEMP:-/tmp}/edge-relay-ca.crt"
  if sudo install -m 0644 "$relay_ca" "$public_ca" && [ -r "$public_ca" ]; then
    printf '%s' "$public_ca"
  fi
}

merge_ca_bundle() {
  ca_path="$1"
  [ -n "$ca_path" ] || return 0
  existing="${NODE_EXTRA_CA_CERTS:-}"
  if [ -n "$existing" ] && [ "$existing" != "$ca_path" ] && [ -r "$existing" ]; then
    bundle="${RUNNER_TEMP:-/tmp}/edge-relay-ca-bundle.crt"
    tmp_bundle="${bundle}.tmp.$$"
    {
      cat "$existing"
      printf '\n'
      cat "$ca_path"
    } >"$tmp_bundle"
    chmod 0644 "$tmp_bundle"
    mv -f "$tmp_bundle" "$bundle"
    printf '%s' "$bundle"
    return 0
  fi
  printf '%s' "$ca_path"
}

export_started_relay() {
  STARTED_CA_CERT=$(resolve_ca_cert)
  node_ca=$(merge_ca_bundle "$STARTED_CA_CERT")
  append_env "EDGE_RELAY_ACTIVE=1"
  if [ -n "$node_ca" ]; then
    append_env "NODE_EXTRA_CA_CERTS=$node_ca"
  else
    echo "::warning::Could not export a readable edge-relay CA certificate for NODE_EXTRA_CA_CERTS"
  fi
}

normalize_mirror_url "${MIRROR_ISSUER:-}" require_https

if [ "${RELAY_MODE:-}" = "opt_out" ] || [ "$MIRROR_STATE" != "valid" ]; then
  if [ -z "${MIRROR_URL:-}" ]; then
    echo "::notice::No mirror-url, so mise downloads from GitHub"
  fi
  append_env "MISE_URL_REPLACEMENTS=$(format_mise_url_replacements fallback)"
  exit 0
fi

to_lower_ascii "${RELAY_HOSTS_CSV:-$MIRROR_HOST}"
relay_hosts="$_LOWER"
route_mode="fallback"
fallback_reason="relay_failed"
STARTED_CA_CERT=""

if [ "${RELAY_OUTCOME:-}" = "success" ]; then
  export_started_relay
  if ! relay_hosts_serve "$MIRROR_HOST" "$relay_hosts"; then
    if [ -n "$relay_hosts" ]; then
      append_env "EDGE_RELAY_HOSTS=$relay_hosts"
    fi
    fallback_reason="host_mismatch"
  else
    healthz_url="${MIRROR_HEALTHZ_URL:-${MIRROR_ISSUER}/healthz}"
    if probe_http_healthz HEAD "$healthz_url" 2 "$STARTED_CA_CERT"; then
      if [ -n "$relay_hosts" ]; then
        append_env "EDGE_RELAY_HOSTS=$relay_hosts"
      fi
      route_mode="edge_relay"
    else
      # Withhold EDGE_RELAY_HOSTS and flag the unhealthy mirror so later steps
      # in the same job neither rebind port 443 nor route through it.
      append_env "EDGE_RELAY_MIRROR_UNHEALTHY=1"
      fallback_reason="healthz_failed"
    fi
  fi
elif [ "${EDGE_RELAY_ACTIVE:-}" = "1" ]; then
  if [ "${EDGE_RELAY_MIRROR_UNHEALTHY:-}" = "1" ]; then
    fallback_reason="healthz_failed"
  elif relay_hosts_serve "$MIRROR_HOST" "${EDGE_RELAY_HOSTS:-}"; then
    route_mode="edge_relay"
  else
    fallback_reason="host_mismatch"
  fi
elif [ -z "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ]; then
  fallback_reason="no_oidc"
fi

case "$route_mode" in
  edge_relay)
    echo "Downloads go through $MIRROR_ISSUER via edge-relay mTLS"
    append_env "MISE_URL_REPLACEMENTS=$(format_mise_url_replacements edge_relay "$MIRROR_ISSUER")"
    ;;
  *)
    case "$fallback_reason" in
      host_mismatch)
        echo "::warning::edge-relay is active for ${EDGE_RELAY_HOSTS:-unknown hosts}, not $MIRROR_HOST; mise downloads from GitHub"
        ;;
      healthz_failed)
        echo "::warning::Release mirror health check at ${MIRROR_ISSUER}/healthz failed; mise downloads from GitHub"
        ;;
      no_oidc)
        echo "::notice::This job has no OIDC token, so mise downloads from GitHub; grant id-token: write to download through the release mirror"
        ;;
      *)
        echo "::warning::Could not start edge-relay for $MIRROR_ISSUER; mise downloads from GitHub"
        ;;
    esac
    append_env "MISE_URL_REPLACEMENTS=$(format_mise_url_replacements fallback)"
    ;;
esac
