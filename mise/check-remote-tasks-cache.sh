#!/bin/sh
# Verifies that every discovered remote task include (`git::`, `oci::`, `zip::`)
# is present on disk inside mise's remote task cache before saving the cache.
# Prevents saving a partial cache under an immutable key when one catalog
# failed to hydrate or was not yet fetched.
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=mise/remote-tasks-lib.sh
. "$script_dir/remote-tasks-lib.sh"

work_dir="${WORK_DIR:-.}"
[ -n "$work_dir" ] || work_dir="."
repo_root="${GITHUB_WORKSPACE:-}"
runner_os="${RUNNER_OS:-}"
mise_env_list="${INPUT_MISE_ENV:-${MISE_ENV:-}}"

os_suffix=""
case "$runner_os" in
  Linux) os_suffix="linux" ;;
  macOS) os_suffix="macos" ;;
  Windows) os_suffix="windows" ;;
esac

cache_dir="${REMOTE_CACHE_DIR:-$(resolve_mise_cache_dir "$runner_os")}"

emit_result() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf 'has_files=%s\n' "$1" >>"$GITHUB_OUTPUT"
  else
    printf '%s\n' "$1"
  fi
}

[ -n "$cache_dir" ] || { emit_result "false"; exit 0; }
includes=$(collect_remote_includes "$work_dir" "$repo_root" "$os_suffix" "$mise_env_list")
[ -n "$includes" ] || { emit_result "false"; exit 0; }

# Check a single `git::` include at `remote-git-tasks-cache/<sha256>/<path>`.
has_git_include_cached() {
  _hgi_entry="$1"
  _hgi_rest="${_hgi_entry#git::}"
  case "$_hgi_rest" in
    https://*|http://*|ssh://*)
      _hgi_scheme="${_hgi_rest%%://*}"
      _hgi_after_scheme="${_hgi_rest#*://}"
      _hgi_url="${_hgi_scheme}://${_hgi_after_scheme%%//*}"
      _hgi_tail="${_hgi_after_scheme#*//}"
      ;;
    *//*)
      _hgi_url="${_hgi_rest%%//*}"
      _hgi_tail="${_hgi_rest#*//}"
      ;;
    *)
      return 1
      ;;
  esac
  _hgi_path="${_hgi_tail%%\?*}"
  _hgi_ref=""
  case "$_hgi_tail" in
    *\?ref=*)
      _hgi_q="${_hgi_tail#*\?}"
      _hgi_ref="${_hgi_q#ref=}"
      _hgi_ref="${_hgi_ref%%&*}"
      ;;
  esac
  _hgi_key=$(printf '%s%s' "$_hgi_url" "$_hgi_ref" | hash_stdin)
  [ -e "$cache_dir/remote-git-tasks-cache/$_hgi_key/$_hgi_path" ]
}

all_present="true"
while IFS= read -r inc; do
  [ -n "$inc" ] || continue
  case "$inc" in
    git::*)
      if ! has_git_include_cached "$inc"; then
        all_present="false"
        break
      fi
      ;;
    oci::*)
      oci_ref="${inc#oci::}"
      oci_key=$(printf '%s' "$oci_ref" | hash_stdin)
      oci_dir="$cache_dir/remote-oci-tasks-cache/$oci_key"
      if [ ! -d "$oci_dir" ] || [ -z "$(ls -A "$oci_dir" 2>/dev/null)" ]; then
        all_present="false"
        break
      fi
      ;;
    zip::*)
      zip_url="${inc#zip::}"
      zip_key=$(printf '%s' "$zip_url" | hash_stdin)
      zip_dir="$cache_dir/remote-zip-tasks-cache/$zip_key"
      if [ ! -d "$zip_dir" ] || [ -z "$(ls -A "$zip_dir" 2>/dev/null)" ]; then
        all_present="false"
        break
      fi
      ;;
    *)
      all_present="false"
      break
      ;;
  esac
done <<EOF
$includes
EOF

emit_result "$all_present"
