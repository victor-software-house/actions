#!/bin/sh
# Pre-hydrates pinned GitHub `git::` mise task checkouts into mise's
# `remote-git-tasks-cache` directory using immutable commit tarballs
# (`/<owner>/<repo>/archive/<sha>.tar.gz`). Routes downloads through the
# release mirror when configured, falling back to GitHub archive downloads.
#
# Best-effort by design: if a repository cannot be fetched as a tarball (for
# example a private repository without mirror access), it logs a plain notice
# and leaves mise to fall back to its normal git clone path.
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

cache_dir=$(resolve_mise_cache_dir "$runner_os")
[ -n "$cache_dir" ] || exit 0
git_cache_root="$cache_dir/remote-git-tasks-cache"

includes=$(collect_remote_task_includes "$work_dir" "$repo_root" "$os_suffix" "$mise_env_list")
[ -n "$includes" ] || exit 0

mirror_info=$(parse_github_mirror_from_replacements "${MISE_URL_REPLACEMENTS:-}")
mirror_base=""
mirror_auth=""
if [ -n "$mirror_info" ]; then
  mirror_base=$(printf '%s' "$mirror_info" | cut -f1)
  mirror_auth=$(printf '%s' "$mirror_info" | cut -f2)
fi

github_base="${MISE_HYDRATE_GITHUB_BASE:-https://github.com}"
github_base="${github_base%/}"

# Verify $2 inside $1 exists (regular file or directory) and resolves within $1.
validate_extracted_path() {
  root="$1"
  rel="$2"
  full="$root/$rel"
  [ -e "$full" ] || return 1
  if [ -L "$full" ]; then
    return 1
  fi
  if [ ! -f "$full" ] && [ ! -d "$full" ]; then
    return 1
  fi
  root_real=$(CDPATH='' cd -- "$root" 2>/dev/null && pwd -P) || return 1
  if [ -d "$full" ]; then
    target_real=$(CDPATH='' cd -- "$full" 2>/dev/null && pwd -P) || return 1
  else
    parent_real=$(CDPATH='' cd -- "$(dirname -- "$full")" 2>/dev/null && pwd -P) || return 1
    target_real="$parent_real/$(basename -- "$full")"
  fi
  case "$target_real" in
    "$root_real"|"$root_real"/*) ;;
    *) return 1 ;;
  esac
  if [ -f "$full" ]; then
    chmod +x "$full"
  fi
  return 0
}

download_tarball() {
  owner="$1"
  repo="$2"
  sha="$3"
  out_file="$4"
  archive_rel="$owner/$repo/archive/$sha.tar.gz"

  if [ -n "$mirror_base" ]; then
    cfg=$(printf 'url = "%s/%s"\n' "$mirror_base" "$archive_rel")
    if [ -n "$mirror_auth" ]; then
      cfg=$(printf '%s\nuser = "%s"\n' "$cfg" "$mirror_auth")
    fi
    if printf '%s\n' "$cfg" | curl -fsSL --connect-timeout 5 --max-time 20 --retry 2 --retry-max-time 30 --config - -o "$out_file" 2>/dev/null; then
      printf 'mirror\n'
      return 0
    fi
    rm -f "$out_file"
  fi

  if curl -fsSL --connect-timeout 5 --max-time 20 --retry 2 --retry-max-time 30 -o "$out_file" "$github_base/$archive_rel" 2>/dev/null; then
    printf 'github\n'
    return 0
  fi
  rm -f "$out_file"
  return 1
}

# Collect valid pinned GitHub git:: includes.
parsed_file=$(mktemp)
trap 'rm -f "$parsed_file"' EXIT

while IFS= read -r inc; do
  [ -n "$inc" ] || continue
  if parsed=$(parse_pinned_github_git_include "$inc"); then
    printf '%s\n' "$parsed" >>"$parsed_file"
  fi
done <<EOF
$includes
EOF

[ -s "$parsed_file" ] || exit 0
mkdir -p "$git_cache_root"

# Deduplicate by (url, owner, repo, sha) so multiple included paths from one
# repository commit download and extract once.
unique_repos=$(awk -F '\t' '!seen[$1 "\t" $5]++ { print $1 "\t" $2 "\t" $3 "\t" $5 }' "$parsed_file")

printf '%s\n' "$unique_repos" | while IFS="$(printf '\t')" read -r url owner repo sha; do
  [ -n "$url" ] || continue
  cache_key=$(printf '%s%s' "$url" "$sha" | hash_stdin)
  dest="$git_cache_root/$cache_key"
  short_sha=$(printf '%s' "$sha" | cut -c1-12)

  # Check if every referenced path for this (url, sha) is already cached.
  all_present="true"
  paths=$(awk -F '\t' -v u="$url" -v s="$sha" '$1 == u && $5 == s { print $4 }' "$parsed_file")
  while IFS= read -r rel_path; do
    [ -n "$rel_path" ] || continue
    if ! validate_extracted_path "$dest" "$rel_path"; then
      all_present="false"
      break
    fi
  done <<EOF
$paths
EOF
  if [ "$all_present" = "true" ]; then
    continue
  fi

  tmp_archive=$(mktemp "$git_cache_root/.hydrate-${cache_key}.tar.gz.XXXXXX")
  tmp_dir=$(mktemp -d "$git_cache_root/.hydrate-${cache_key}.XXXXXX")

  source_label=""
  if ! source_label=$(download_tarball "$owner" "$repo" "$sha" "$tmp_archive"); then
    rm -rf "$tmp_archive" "$tmp_dir"
    printf 'Could not hydrate remote git task cache for %s/%s@%s; leaving mise to clone it\n' "$owner" "$repo" "$short_sha"
    continue
  fi

  if ! tar -xzf "$tmp_archive" --strip-components=1 -C "$tmp_dir" 2>/dev/null; then
    rm -rf "$tmp_archive" "$tmp_dir"
    printf 'Could not extract remote git task tarball for %s/%s@%s; leaving mise to clone it\n' "$owner" "$repo" "$short_sha"
    continue
  fi
  rm -f "$tmp_archive"

  valid="true"
  while IFS= read -r rel_path; do
    [ -n "$rel_path" ] || continue
    if ! validate_extracted_path "$tmp_dir" "$rel_path"; then
      valid="false"
      break
    fi
  done <<EOF
$paths
EOF

  if [ "$valid" != "true" ]; then
    rm -rf "$tmp_dir"
    printf 'Extracted archive for %s/%s@%s lacked expected task path; leaving mise to clone it\n' "$owner" "$repo" "$short_sha"
    continue
  fi

  if [ -e "$dest" ]; then
    rm -rf "$dest"
  fi
  if mv "$tmp_dir" "$dest" 2>/dev/null; then
    if [ "$source_label" = "mirror" ]; then
      printf 'Hydrated remote git task cache for %s/%s@%s via release mirror\n' "$owner" "$repo" "$short_sha"
    else
      printf 'Hydrated remote git task cache for %s/%s@%s via GitHub archive\n' "$owner" "$repo" "$short_sha"
    fi
  else
    rm -rf "$tmp_dir"
  fi
done
