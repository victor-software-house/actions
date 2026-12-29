#!/usr/bin/env bash
# Requests R2 credentials scoped to this repository's prefix from the release
# mirror's POST /mbx/credentials over edge-relay mTLS. It masks the credentials
# and bucket endpoints, then exports the answer for the later steps of the job.
#
# The mirror grants read-write only to a push to the default branch and to a
# merge group of its queue. Every other event reads.
#
# A job without an endpoint, an active edge-relay daemon or a complete answer
# gets a warning and no credentials, and the step still passes: a cache only
# speeds a job up.
#
# With DROP=true it clears every variable it exports instead, so the steps
# after it do not find the credentials in their environment. edge-relay and the
# job's OIDC request variables stay until the job ends.
#
# Each curl request ends within 30 seconds.
set -euo pipefail

# Every variable the exchange exports, which a drop clears.
exported=(
  AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
  MBX_REMOTE_URL MBX_REMOTE_NAMESPACE MBX_REMOTE_S3_ENDPOINT MBX_REMOTE_S3_REGION
  MBX_REMOTE_MODE MBX_REMOTE_TRUST_WRITES
)

drop() {
  local name
  for name in "${exported[@]}"; do
    echo "$name="
  done >>"$GITHUB_ENV"
  echo "The later steps of the job have no build cache credentials in their environment"
}

# The address with a scheme, normalized host on port 443 (or local HTTP
# loopback for tests), and no trailing slash, or nothing.
endpoint_url() {
  # shellcheck disable=SC2153 # ENDPOINT is passed in the environment by action.yml
  local url="${ENDPOINT%/}"
  local rest authority path host
  case "$url" in
    "") return 0 ;;
    *[!A-Za-z0-9._~:/-]*)
      echo "::warning::The endpoint input holds characters an address cannot carry; the job gets no build cache credentials" >&2
      return 0
      ;;
    http://127.0.0.1:[0-9]*)
      printf '%s' "$url"
      return 0
      ;;
    https://*) ;;
    *://*)
      echo "::warning::The endpoint input must use https on port 443; the job gets no build cache credentials" >&2
      return 0
      ;;
    *) url="https://$url" ;;
  esac
  rest="${url#https://}"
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
      echo "::warning::The endpoint input must use a valid https host on port 443; the job gets no build cache credentials" >&2
      return 0
      ;;
  esac
  printf 'https://%s%s' "$host" "$path"
}

endpoint_host() {
  local rest="${1#*://}"
  local authority="${rest%%/*}"
  printf '%s' "${authority%%:*}" | tr '[:upper:]' '[:lower:]'
}

check_inputs() {
  case "$TTL_MINUTES" in
    "" | *[!0-9]*) fail "ttl-minutes must be a whole number from 10 to 360, got '$TTL_MINUTES'" ;;
  esac
  if [ "$TTL_MINUTES" -lt 10 ] || [ "$TTL_MINUTES" -gt 360 ]; then
    fail "ttl-minutes must be a whole number from 10 to 360, got $TTL_MINUTES"
  fi
  if [ -n "$GENERATION" ]; then
    if ! [[ "$GENERATION" =~ ^[a-z0-9-]{1,32}$ ]]; then
      fail "generation must match ^[a-z0-9-]{1,32}$, got '$GENERATION'"
    fi
    case "$GENERATION" in
      v1 | build-cache) fail "generation '$GENERATION' is a reserved layout segment" ;;
    esac
  fi
}

fail() {
  echo "::error::r2-credentials: $1" >&2
  exit 1
}

# The mirror's answer at route $1 over edge-relay mTLS, or nothing.
exchange() {
  local payload
  if [ -n "$GENERATION" ]; then
    payload="{\"ttl_minutes\": $TTL_MINUTES, \"generation\": \"$GENERATION\"}"
  else
    payload="{\"ttl_minutes\": $TTL_MINUTES}"
  fi
  curl -fsS --connect-timeout 5 --max-time 10 --retry 2 --retry-max-time 20 \
    -X POST -H "Content-Type: application/json" --data "$payload" "$1" ||
    true
}

# Field $2 of the JSON answer $1, or nothing when it is absent or has a
# control character, which GITHUB_ENV cannot carry.
field() {
  local value
  value=$(printf '%s' "$1" | jq -r --arg name "$2" '.[$name] // empty | strings' 2>/dev/null || true)
  case "$value" in
    *[[:cntrl:]]*) return 0 ;;
  esac
  printf '%s' "$value"
}

main() {
  local endpoint host active_hosts route reply name value mode
  case "${DROP:-false}" in
    true)
      drop
      return 0
      ;;
    false) ;;
    *) fail "drop must be true or false, got '$DROP'" ;;
  esac
  check_inputs
  endpoint=$(endpoint_url)
  if [ -z "$endpoint" ]; then
    echo "::warning::No endpoint, so the job gets no build cache credentials"
    return 0
  fi
  if [ "${EDGE_RELAY_ACTIVE:-}" != "1" ]; then
    if [ -z "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ]; then
      echo "::warning::This job has no OIDC token, so it gets no build cache credentials; grant id-token: write to use the remote cache"
    else
      echo "::warning::edge-relay is not active, so the job gets no build cache credentials"
    fi
    return 0
  fi
  host=$(endpoint_host "$endpoint")
  active_hosts=$(printf '%s' "${EDGE_RELAY_HOSTS:-}" | tr '[:upper:]' '[:lower:]')
  case ",$active_hosts," in
    *",${host},"*)
      if [ -z "$host" ]; then
        echo "::warning::edge-relay is active for ${EDGE_RELAY_HOSTS:-unknown hosts}, not $endpoint, so the job gets no build cache credentials"
        return 0
      fi
      ;;
    *)
      echo "::warning::edge-relay is active for ${EDGE_RELAY_HOSTS:-unknown hosts}, not $host, so the job gets no build cache credentials"
      return 0
      ;;
  esac
  route="$endpoint/mbx/credentials"
  reply=$(exchange "$route")
  # A partial answer would leave a broken remote configuration.
  for name in remote_url namespace access_key_id secret_access_key session_token s3_endpoint; do
    if [ -z "$(field "$reply" "$name")" ]; then
      echo "::warning::The release mirror gave no complete answer, so the job gets no build cache credentials"
      return 0
    fi
  done
  # Do not mask `namespace`: it is the repository id (plus an optional
  # generation), which is non-secret, and masking short values would censor
  # unrelated strings in job logs.
  for name in remote_url s3_endpoint access_key_id secret_access_key session_token; do
    value=$(field "$reply" "$name")
    if [ -n "$value" ]; then
      echo "::add-mask::$value"
    fi
  done
  mode=$(field "$reply" mode)
  case "$mode" in
    read-write | read-only) ;;
    *)
      echo "::warning::The release mirror granted no known mode, so the job gets no build cache credentials"
      return 0
      ;;
  esac
  {
    echo "AWS_ACCESS_KEY_ID=$(field "$reply" access_key_id)"
    echo "AWS_SECRET_ACCESS_KEY=$(field "$reply" secret_access_key)"
    echo "AWS_SESSION_TOKEN=$(field "$reply" session_token)"
    echo "MBX_REMOTE_URL=$(field "$reply" remote_url)"
    echo "MBX_REMOTE_NAMESPACE=$(field "$reply" namespace)"
    echo "MBX_REMOTE_S3_ENDPOINT=$(field "$reply" s3_endpoint)"
    echo "MBX_REMOTE_S3_REGION=$(field "$reply" s3_region)"
    echo "MBX_REMOTE_MODE=$mode"
    # The mirror verified the job's mTLS client certificate and grants
    # read-write only to trusted refs, so mbx need not narrow a merge group to
    # read-only.
    if [ "$mode" = read-write ]; then
      echo "MBX_REMOTE_TRUST_WRITES=true"
    fi
  } >>"$GITHUB_ENV"
  echo "mode=$mode" >>"$GITHUB_OUTPUT"
  echo "The build cache is $mode until $(field "$reply" expires_at)"
}

main
