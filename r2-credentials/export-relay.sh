#!/usr/bin/env bash
# Exports EDGE_RELAY_ACTIVE, EDGE_RELAY_HOSTS, and a runner-readable
# NODE_EXTRA_CA_CERTS path (merging any pre-existing PEM file into a bundle)
# to GITHUB_ENV after edge-relay starts successfully.
set -euo pipefail

resolve_ca_cert() {
  local relay_ca="${RELAY_CA_CERT:-}"
  local os_name="${RELAY_OS:-$(uname -s)}"
  local linux_ca="${LINUX_CA_CERT_PATH:-/usr/local/share/ca-certificates/edge-relay.crt}"
  local public_ca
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
  local ca_path="$1"
  local existing="${NODE_EXTRA_CA_CERTS:-}"
  local bundle tmp_bundle
  [ -n "$ca_path" ] || return 0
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

ca_cert=$(resolve_ca_cert)
node_ca=$(merge_ca_bundle "$ca_cert")
relay_hosts=$(printf '%s' "${RELAY_HOSTS_CSV:-}" | tr '[:upper:]' '[:lower:]')
if [ -n "${GITHUB_ENV:-}" ]; then
  {
    echo "EDGE_RELAY_ACTIVE=1"
    if [ -n "$relay_hosts" ]; then
      printf 'EDGE_RELAY_HOSTS=%s\n' "$relay_hosts"
    fi
    if [ -n "$node_ca" ]; then
      printf 'NODE_EXTRA_CA_CERTS=%s\n' "$node_ca"
    fi
  } >>"$GITHUB_ENV"
fi
if [ -z "$node_ca" ]; then
  echo "::warning::Could not export a readable edge-relay CA certificate for NODE_EXTRA_CA_CERTS"
fi
