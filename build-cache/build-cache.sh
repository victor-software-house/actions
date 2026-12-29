#!/usr/bin/env bash
# Restores or saves one directory as a zstd tar archive in the organization's
# R2 build cache, keyed by commit:
#
#   <namespace>/build-cache/<scope>/<commit>.tar.zst
#
# The r2-credentials action, run earlier in the job, exports the credentials
# and the namespace (`<repository_id>`, or `<repository_id>/<generation>` when
# a generation is set).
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
  s3 --head --max-time 10 --retry 2 --retry-all-errors --output /dev/null --write-out '%{http_code}' "$(object_url "$1")" || true
}

# Probes a batch of commits in parallel with HEAD requests and prints one
# "<http_code> <url_effective>" line per URL.
probe_batch() {
  local config commit
  config=$(printf 'user = "%s:%s"\nheader = "x-amz-security-token: %s"\n' \
    "$AWS_ACCESS_KEY_ID" "$AWS_SECRET_ACCESS_KEY" "$AWS_SESSION_TOKEN")
  for commit in "$@"; do
    config="${config}"$'\n'"url = \"$(object_url "$commit")\""
  done
  printf '%s\n' "$config" |
    curl --config - --aws-sigv4 "aws:amz:${MBX_REMOTE_S3_REGION:-auto}:s3" \
      --silent --show-error --connect-timeout 5 --parallel --parallel-max 8 \
      --head --max-time 10 --retry 2 --retry-all-errors \
      --output /dev/null --write-out '%{http_code} %{url_effective}\n' || true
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
# replaces. Retries the entire pipeline cleanly so mid-stream drops never
# corrupt the tar stream; a final failure removes what it unpacked.
fetch() {
  local attempt=1 max_attempts=3
  while [ "$attempt" -le "$max_attempts" ]; do
    rm -rf "$dir"
    mkdir -p "$parent"
    if s3 --fail --speed-limit 65536 --speed-time 30 --max-time 600 "$(object_url "$1")" | zstd -d -q -T0 | tar --no-same-owner -xf - -C "$parent"; then
      return 0
    fi
    rm -rf "$dir"
    if [ "$attempt" -lt "$max_attempts" ]; then
      echo "::warning::Download of the build cache of $1 failed on attempt $attempt/$max_attempts; retrying"
      sleep $((attempt * 2))
    fi
    attempt=$((attempt + 1))
  done
  echo "::warning::Could not download the build cache of $1 after $max_attempts attempts, so the build starts cold"
  return 1
}

restore() {
  local commit status distance=0 started index end line matched
  local commits=() batch=() results=()
  resolve_path
  if ! git -C "$GITHUB_WORKSPACE" rev-list --first-parent --max-count="$CACHE_DEPTH" HEAD >/dev/null 2>&1; then
    echo "::warning::The workspace is not a git checkout, so no build cache is restored"
    return 0
  fi
  while IFS= read -r commit; do
    if [ -n "$commit" ]; then
      commits+=("$commit")
    fi
  done < <(git -C "$GITHUB_WORKSPACE" rev-list --first-parent --max-count="$CACHE_DEPTH" HEAD)
  if [ "${#commits[@]}" -eq 0 ]; then
    echo "::notice::No commits found to search in scope $CACHE_SCOPE, so the build starts cold"
    return 0
  fi

  # Fast path: check HEAD (distance 0) with a single HEAD request.
  commit="${commits[0]}"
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
    404) distance=1 ;;
    *) fail "the bucket answered ${status:-000} for the build cache of $commit" ;;
  esac

  # Probe older first-parent commits in parallel batches of 8, selecting the
  # nearest hit in exact first-parent order.
  index=1
  while [ "$index" -lt "${#commits[@]}" ]; do
    batch=()
    end=$((index + 8))
    if [ "$end" -gt "${#commits[@]}" ]; then
      end="${#commits[@]}"
    fi
    while [ "$index" -lt "$end" ]; do
      batch+=("${commits[$index]}")
      index=$((index + 1))
    done
    results=()
    while IFS= read -r line; do
      if [ -n "$line" ]; then
        results+=("$line")
      fi
    done < <(probe_batch "${batch[@]}")
    for commit in "${batch[@]}"; do
      status="000"
      for matched in "${results[@]}"; do
        case "$matched" in
          *"/${commit}.tar.zst")
            status="${matched%% *}"
            break
            ;;
        esac
      done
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
        *) fail "the bucket answered ${status:-000} for the build cache of $commit" ;;
      esac
    done
  done
  echo "::notice::None of the $distance commits searched has a build cache in scope $CACHE_SCOPE, so the build starts cold"
}

save() {
  local status archive bytes started
  if [ "${MBX_REMOTE_MODE:-}" = "read-only" ]; then
    echo "::notice::The build cache credentials are read-only, so no build cache is saved"
    return 0
  fi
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
  # Cleared as it runs, or it would run again when main returns, where archive is unset.
  trap 'rm -f "$archive"; trap - RETURN' RETURN
  tar -cf - -C "$parent" "$base" | zstd -T0 -3 -q -c >"$archive"
  bytes=$(wc -c <"$archive" | tr -d ' ')
  if [ "$bytes" -gt "$MAX_ARCHIVE_BYTES" ]; then
    echo "::warning::The archive of $base holds $((bytes / 1048576)) MiB, above what one upload takes, so no build cache is saved"
    return 0
  fi
  local put_status
  put_status=$(s3 --header "Content-Type: application/zstd" --header "If-None-Match: *" --retry 2 --retry-all-errors \
    --speed-limit 65536 --speed-time 30 --max-time 900 \
    --upload-file "$archive" --output /dev/null --write-out '%{http_code}' \
    "$(object_url "$GITHUB_SHA")" || true)
  case "$put_status" in
    200 | 201 | 204)
      echo "Saved $base as the build cache of $GITHUB_SHA, $((bytes / 1048576)) MiB, in $(($(date +%s) - started)) s"
      echo "saved=true" >>"$GITHUB_OUTPUT"
      ;;
    412)
      echo "::notice::The build cache of $GITHUB_SHA was saved concurrently (HTTP 412), so this upload was skipped"
      ;;
    *)
      fail "the bucket answered ${put_status:-000} when saving the build cache of $GITHUB_SHA"
      ;;
  esac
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
