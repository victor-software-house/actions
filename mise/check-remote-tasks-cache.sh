#!/bin/sh
# Verifies that every discovered remote include (`git::`, `oci::`, `zip::`) is
# present inside mise's cache before saving. When any catalog is still missing
# after pre-hydration (for example `oci::`, `zip::`, or mutable `git::`), runs
# `mise tasks ls` once so mise populates the remaining catalogs before checking
# again. Prevents saving a partial cache under an immutable key.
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

# Collect unique "<abs_cfg>\t<include>" pairs across ancestor active configs.
pairs_file=$(mktemp)
trap 'rm -f "$pairs_file"' EXIT

remote_config_dirs "$work_dir" "$repo_root" | while IFS= read -r dir; do
  [ -n "$dir" ] || continue
  active_configs_in_dir "$dir" "$os_suffix" "$mise_env_list" | while IFS= read -r cfg; do
    [ -n "$cfg" ] || continue
    cfg_dir=$(CDPATH='' cd -- "$(dirname -- "$cfg")" 2>/dev/null && pwd -P) || continue
    abs_cfg="$cfg_dir/$(basename -- "$cfg")"
    extract_remote_includes_from_file "$cfg" | while IFS= read -r inc; do
      [ -n "$inc" ] || continue
      printf '%s\t%s\n' "$abs_cfg" "$inc"
    done
  done
done | LC_ALL=C sort -u >"$pairs_file"

[ -s "$pairs_file" ] || { emit_result "false"; exit 0; }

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

# Match mise's `config-includes/<sha256(parent_path + "\n" + ref)>.toml`.
has_config_include_cached() {
  _hci_cfg="$1"
  _hci_ref="$2"
  _hci_key=$(printf '%s\n%s' "$_hci_cfg" "$_hci_ref" | hash_stdin)
  [ -f "$cache_dir/config-includes/${_hci_key}.toml" ]
}

all_includes_cached() {
  while IFS="$(printf '\t')" read -r _aic_cfg _aic_inc; do
    [ -n "$_aic_inc" ] || continue
    if has_config_include_cached "$_aic_cfg" "$_aic_inc"; then
      continue
    fi
    case "$_aic_inc" in
      git::*)
        has_git_include_cached "$_aic_inc" || return 1
        ;;
      oci::*)
        _aic_oci_key=$(printf '%s' "${_aic_inc#oci::}" | hash_stdin)
        _aic_oci_dir="$cache_dir/remote-oci-tasks-cache/$_aic_oci_key"
        [ -d "$_aic_oci_dir" ] && [ -n "$(ls -A "$_aic_oci_dir" 2>/dev/null)" ] || return 1
        ;;
      zip::*)
        _aic_zip_key=$(printf '%s' "${_aic_inc#zip::}" | hash_stdin)
        _aic_zip_dir="$cache_dir/remote-zip-tasks-cache/$_aic_zip_key"
        [ -d "$_aic_zip_dir" ] && [ -n "$(ls -A "$_aic_zip_dir" 2>/dev/null)" ] || return 1
        ;;
      *)
        return 1
        ;;
    esac
  done <"$pairs_file"
  return 0
}

if all_includes_cached; then
  emit_result "true"
  exit 0
fi

# Populate remaining catalogs (such as oci::, zip::, mutable git::, or config
# includes) once via mise before the final completeness check.
if command -v mise >/dev/null 2>&1; then
  (cd "$work_dir" && mise tasks ls >/dev/null 2>&1) || true
fi

if all_includes_cached; then
  emit_result "true"
else
  emit_result "false"
fi
