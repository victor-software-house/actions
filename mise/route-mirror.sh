#!/bin/sh
# Exports edge-relay environment variables when the relay started in this step,
# then writes MISE_URL_REPLACEMENTS to GITHUB_ENV.
set -eu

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

mirror="${MIRROR_ISSUER:-}"
mirror="${mirror%/}"
host=""
case "$mirror" in
  "" | *[!A-Za-z0-9._~:/-]*) mirror="" ;;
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
        mirror=""
        host=""
        ;;
      *) mirror="https://${host}${path}" ;;
    esac
    ;;
  *) mirror="" ;;
esac

relay_hosts="${RELAY_HOSTS_CSV:-$host}"
relay_hosts=$(printf '%s' "$relay_hosts" | tr '[:upper:]' '[:lower:]')

relay_serves_host=0
host_mismatch=0
if [ "${RELAY_OUTCOME:-}" = "success" ]; then
  ca_cert=$(resolve_ca_cert)
  node_ca=$(merge_ca_bundle "$ca_cert")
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
  if [ -n "$host" ]; then
    case ",$relay_hosts," in
      *",${host},"*) relay_serves_host=1 ;;
      *) host_mismatch=1 ;;
    esac
  fi
elif [ "${EDGE_RELAY_ACTIVE:-}" = "1" ] && [ -n "$host" ]; then
  active_hosts=$(printf '%s' "${EDGE_RELAY_HOSTS:-}" | tr '[:upper:]' '[:lower:]')
  case ",$active_hosts," in
    *",${host},"*) relay_serves_host=1 ;;
    *) host_mismatch=1 ;;
  esac
fi

if [ -z "$mirror" ]; then
  if [ -z "${MIRROR_URL:-}" ]; then
    echo "::notice::No mirror-url, so mise downloads from GitHub"
  fi
  if [ -n "${GITHUB_ENV:-}" ]; then
    echo 'MISE_URL_REPLACEMENTS={"https://github.com/astral-sh/": "https://releases.astral.sh/github/"}' >>"$GITHUB_ENV"
  fi
elif [ "$relay_serves_host" = "1" ]; then
  target="${mirror}/"
  echo "Downloads go through $mirror via edge-relay mTLS"
  if [ -n "${GITHUB_ENV:-}" ]; then
    # The second rule sends this organization's GHCR package reads to the mirror.
    printf 'MISE_URL_REPLACEMENTS={"https://github.com/": "%s", "regex:^https://ghcr\\\\.io/(token\\\\?.*scope=repository%%3Avictor-software-house%%2F.*|v2/victor-software-house/.*)%s": "%s%s1"}\n' "$target" '$' "$target" '$' >>"$GITHUB_ENV"
  fi
else
  if [ "$host_mismatch" = "1" ]; then
    echo "::warning::edge-relay is active for ${EDGE_RELAY_HOSTS:-unknown hosts}, not $host; mise downloads from GitHub"
  elif [ -z "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ]; then
    echo "::notice::This job has no OIDC token, so mise downloads from GitHub; grant id-token: write to download through the release mirror"
  else
    echo "::warning::Could not start edge-relay for $mirror; mise downloads from GitHub"
  fi
  if [ -n "${GITHUB_ENV:-}" ]; then
    echo 'MISE_URL_REPLACEMENTS={"https://github.com/astral-sh/": "https://releases.astral.sh/github/"}' >>"$GITHUB_ENV"
  fi
fi
