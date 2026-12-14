#!/usr/bin/env bash
# Restores or saves one directory as a zstd tar archive in the organization's
# R2 build cache, keyed by commit:
#
#   <repository prefix>/<generation>/build-cache/<scope>/<commit>.tar.zst
#
# The r2-credentials action, run earlier in the job, exports the credentials
# and the location of this repository's prefix.
#
#   build-cache.sh restore  restores the archive of the nearest commit: the
#                           first of HEAD and its first parents, up to DEPTH
#                           commits, that has one.
#   build-cache.sh save     saves the directory as the archive of GITHUB_SHA,
#                           unless that archive exists.
#
# An archive the bucket lacks, or a failed download, leaves the directory
# absent, and the build then starts cold. Any other answer from the bucket,
# such as a refused credential, fails the step.
set -euo pipefail

# R2 refuses a single upload above 5 GiB.
readonly MAX_ARCHIVE_BYTES=$((4900 * 1024 * 1024))

fail() {
  echo "::error::build-cache: $1" >&2
  exit 1
}

check_environment() {
  local name
  for name in AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN MBX_REMOTE_URL MBX_REMOTE_NAMESPACE MBX_REMOTE_S3_ENDPOINT; do
    if [ -z "${!name:-}" ]; then
      fail "$name is empty; run the r2-credentials action first and skip this step when its mode output is empty"
    fi
  done
  if ! [[ "$CACHE_SCOPE" =~ ^[A-Za-z0-9._-]{1,200}$ ]]; then
    fail "scope must match ^[A-Za-z0-9._-]{1,200}$, got '$CACHE_SCOPE'"
  fi
  case "$CACHE_PATH" in
    "" | / | . | .. | */.. | ../* | */../*) fail "path must name a directory below the workspace, got '$CACHE_PATH'" ;;
  esac
  case "${CACHE_DEPTH:-1}" in
    "" | 0 | *[!0-9]*) fail "depth must be a whole number above 0, got '$CACHE_DEPTH'" ;;
  esac
}

# The URL of the archive of commit $1, path-style under the bucket.
object_url() {
  printf '%s/%s/%s/build-cache/%s/%s.tar.zst' "${MBX_REMOTE_S3_ENDPOINT%/}" \
    "${MBX_REMOTE_URL#s3://}" "$MBX_REMOTE_NAMESPACE" "$CACHE_SCOPE" "$1"
}

# curl with the request signed by the job's credentials, which it reads from
# a config on stdin so that none appears in a process's arguments.
s3() {
  printf 'user = "%s:%s"\nheader = "x-amz-security-token: %s"\n' \
    "$AWS_ACCESS_KEY_ID" "$AWS_SECRET_ACCESS_KEY" "$AWS_SESSION_TOKEN" |
    curl --config - --aws-sigv4 "aws:amz:${MBX_REMOTE_S3_REGION:-auto}:s3" \
      --silent --show-error --connect-timeout 5 "$@"
}

# The HTTP status of the archive of commit $1: 200 when it exists, 404 when
# it does not.
archive_status() {
  s3 --head --max-time 10 --retry 2 --output /dev/null --write-out '%{http_code}' "$(object_url "$1")" || true
}

# The absolute directory to cache and its parent.
resolve_path() {
  case "$CACHE_PATH" in
    /*) dir="$CACHE_PATH" ;;
    *) dir="$GITHUB_WORKSPACE/$CACHE_PATH" ;;
  esac
  dir="${dir%/}"
  parent=$(dirname "$dir")
  base=$(basename "$dir")
}

# Downloads the archive of commit $1 and unpacks it beside the directory it
# replaces. A failure removes what it unpacked.
fetch() {
  rm -rf "$dir"
  mkdir -p "$parent"
  if ! s3 --fail --retry 2 --max-time 600 "$(object_url "$1")" | zstd -d -q | tar -xf - -C "$parent"; then
    rm -rf "$dir"
    echo "::warning::Could not download the build cache of $1, so the build starts cold"
    return 1
  fi
}

restore() {
  local commit commits status distance=0 started
  resolve_path
  if ! commits=$(git -C "$GITHUB_WORKSPACE" rev-list --first-parent --max-count="$CACHE_DEPTH" HEAD 2>/dev/null); then
    echo "::warning::The workspace is not a git checkout, so no build cache is restored"
    return 0
  fi
  for commit in $commits; do
    status=$(archive_status "$commit")
    case "$status" in
      200)
        started=$(date +%s)
        if fetch "$commit"; then
          echo "Restored $base from $commit, $distance commits behind HEAD, in $(($(date +%s) - started)) s"
          {
            echo "commit=$commit"
            echo "distance=$distance"
          } >>"$GITHUB_OUTPUT"
        fi
        return 0
        ;;
      404) distance=$((distance + 1)) ;;
      *) fail "the bucket answered $status for the build cache of $commit" ;;
    esac
  done
  echo "::notice::None of the $distance commits searched has a build cache in scope $CACHE_SCOPE, so the build starts cold"
}

save() {
  local status archive bytes started
  resolve_path
  if [ ! -d "$dir" ]; then
    echo "::notice::$base does not exist, so no build cache is saved"
    return 0
  fi
  status=$(archive_status "$GITHUB_SHA")
  case "$status" in
    200)
      echo "The build cache of $GITHUB_SHA exists already"
      return 0
      ;;
    404) ;;
    *) fail "the bucket answered $status for the build cache of $GITHUB_SHA" ;;
  esac
  started=$(date +%s)
  archive="$RUNNER_TEMP/build-cache-$GITHUB_SHA.tar.zst"
  tar -cf - -C "$parent" "$base" | zstd -T0 -3 -q -c >"$archive"
  bytes=$(wc -c <"$archive" | tr -d ' ')
  if [ "$bytes" -gt "$MAX_ARCHIVE_BYTES" ]; then
    rm -f "$archive"
    echo "::warning::The archive of $base holds $((bytes / 1048576)) MiB, above what one upload takes, so no build cache is saved"
    return 0
  fi
  s3 --fail --retry 2 --max-time 900 --upload-file "$archive" --output /dev/null "$(object_url "$GITHUB_SHA")"
  rm -f "$archive"
  echo "Saved $base as the build cache of $GITHUB_SHA, $((bytes / 1048576)) MiB, in $(($(date +%s) - started)) s"
  echo "saved=true" >>"$GITHUB_OUTPUT"
}

main() {
  check_environment
  case "${1:-}" in
    restore) restore ;;
    save) save ;;
    *) fail "usage: build-cache.sh restore|save" ;;
  esac
}

main "$@"
