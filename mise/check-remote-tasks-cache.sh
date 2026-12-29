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
case "$cache_dir" in
  /) ;;
  *) cache_dir="${cache_dir%/}" ;;
esac

# Collect unique "<kind>\t<abs_cfg>\t<include>" triples across ancestor configs.
# Persist the missing-target list in RUNNER_TEMP before warm-up starts.
# A retry in the same job then scrubs partial catalogs left by a step timeout.
pairs_file=$(mktemp)
pending_tmp=""
pending_ephemeral=0
if [ -n "${RUNNER_TEMP:-}" ]; then
  mkdir -p "$RUNNER_TEMP"
  cache_id=$(printf '%s' "$cache_dir" | hash_stdin)
  pending_file="$RUNNER_TEMP/mise-remote-tasks-warmup-${cache_id}.pending"
else
  pending_file=$(mktemp)
  pending_ephemeral=1
fi
cleanup() {
  rm -f "$pairs_file" "${pending_tmp:-}"
  if [ "$pending_ephemeral" -eq 1 ]; then
    rm -f "$pending_file"
  fi
}
trap cleanup EXIT

discard_warmup_entries() {
  _dwe_list="$1"
  [ -f "$_dwe_list" ] || return 0
  while IFS= read -r _dwe_path; do
    [ -n "$_dwe_path" ] || continue
    rm -rf -- "$_dwe_path"
  done <"$_dwe_list"
}

if [ "$pending_ephemeral" -eq 0 ] && [ -f "$pending_file" ]; then
  discard_warmup_entries "$pending_file"
  rm -f "$pending_file"
  printf 'Discarded partial remote task cache entries from interrupted warm-up\n' >&2
fi

remote_config_dirs "$work_dir" "$repo_root" | while IFS= read -r dir; do
  [ -n "$dir" ] || continue
  active_configs_in_dir "$dir" "$os_suffix" "$mise_env_list" | while IFS= read -r cfg; do
    [ -n "$cfg" ] || continue
    cfg_dir=$(CDPATH='' cd -- "$(dirname -- "$cfg")" 2>/dev/null && pwd -P) || continue
    abs_cfg="$cfg_dir/$(basename -- "$cfg")"
    extract_typed_remote_includes_from_file "$cfg" | while IFS="$(printf '\t')" read -r kind inc; do
      [ -n "$inc" ] || continue
      printf '%s\t%s\t%s\n' "$kind" "$abs_cfg" "$inc"
    done
  done
done | LC_ALL=C sort -u >"$pairs_file"

[ -s "$pairs_file" ] || { emit_result "false"; exit 0; }

# Resolve a `git::` include into `<repo_dir>\t<target_path>`.
resolve_git_include_cache_paths() {
  _rgic_entry="$1"
  _rgic_rest="${_rgic_entry#git::}"
  case "$_rgic_rest" in
    https://*|http://*|ssh://*)
      _rgic_scheme="${_rgic_rest%%://*}"
      _rgic_after_scheme="${_rgic_rest#*://}"
      _rgic_url="${_rgic_scheme}://${_rgic_after_scheme%%//*}"
      _rgic_tail="${_rgic_after_scheme#*//}"
      ;;
    *//*)
      _rgic_url="${_rgic_rest%%//*}"
      _rgic_tail="${_rgic_rest#*//}"
      ;;
    *)
      return 1
      ;;
  esac
  _rgic_path="${_rgic_tail%%\?*}"
  _rgic_ref=""
  case "$_rgic_tail" in
    *\?ref=*)
      _rgic_q="${_rgic_tail#*\?}"
      _rgic_ref="${_rgic_q#ref=}"
      _rgic_ref="${_rgic_ref%%&*}"
      ;;
  esac
  _rgic_key=$(printf '%s%s' "$_rgic_url" "$_rgic_ref" | hash_stdin)
  _rgic_repo_dir="$cache_dir/remote-git-tasks-cache/$_rgic_key"
  printf '%s\t%s\n' "$_rgic_repo_dir" "$_rgic_repo_dir/$_rgic_path"
}

# Match mise's `config-includes/<sha256(parent_path + "\n" + ref)>.toml`.
config_include_cache_path() {
  _cicp_cfg="$1"
  _cicp_ref="$2"
  _cicp_key=$(printf '%s\n%s' "$_cicp_cfg" "$_cicp_ref" | hash_stdin)
  printf '%s\n' "$cache_dir/config-includes/${_cicp_key}.toml"
}

is_non_empty_dir() {
  [ -d "$1" ] && [ -n "$(ls -A "$1" 2>/dev/null)" ]
}

all_includes_cached() {
  _aic_tab=$(printf '\t')
  while IFS="$_aic_tab" read -r _aic_kind _aic_cfg _aic_inc; do
    [ -n "$_aic_inc" ] || continue
    if [ "$_aic_kind" = "config" ]; then
      _aic_cfg_path=$(config_include_cache_path "$_aic_cfg" "$_aic_inc")
      [ -f "$_aic_cfg_path" ] || return 1
      continue
    fi
    case "$_aic_inc" in
      git::*)
        _aic_git=$(resolve_git_include_cache_paths "$_aic_inc") || return 1
        _aic_git_target="${_aic_git#*"$_aic_tab"}"
        [ -e "$_aic_git_target" ] || return 1
        ;;
      oci::*)
        _aic_oci_key=$(printf '%s' "${_aic_inc#oci::}" | hash_stdin)
        is_non_empty_dir "$cache_dir/remote-oci-tasks-cache/$_aic_oci_key" || return 1
        ;;
      zip::*)
        _aic_zip_key=$(printf '%s' "${_aic_inc#zip::}" | hash_stdin)
        is_non_empty_dir "$cache_dir/remote-zip-tasks-cache/$_aic_zip_key" || return 1
        ;;
      *)
        return 1
        ;;
    esac
  done <"$pairs_file"
  return 0
}

# Record cache paths missing before warm-up so a failed, timed-out, or
# interrupted run can clean partial writes without removing already-hydrated
# catalogs. Write atomically into pending_file before starting mise.
record_missing_warmup_targets() {
  if [ "$pending_ephemeral" -eq 0 ]; then
    pending_tmp=$(mktemp "$RUNNER_TEMP/mise-remote-tasks-warmup-${cache_id}.tmp.XXXXXX")
  else
    pending_tmp=$(mktemp)
  fi
  _rmwt_tab=$(printf '\t')
  while IFS="$_rmwt_tab" read -r _rmwt_kind _rmwt_cfg _rmwt_inc; do
    [ -n "$_rmwt_inc" ] || continue
    if [ "$_rmwt_kind" = "config" ]; then
      _rmwt_cfg_path=$(config_include_cache_path "$_rmwt_cfg" "$_rmwt_inc")
      [ -f "$_rmwt_cfg_path" ] || printf '%s\n' "$_rmwt_cfg_path"
      continue
    fi
    case "$_rmwt_inc" in
      git::*)
        _rmwt_git=$(resolve_git_include_cache_paths "$_rmwt_inc") || continue
        _rmwt_repo_dir="${_rmwt_git%%"$_rmwt_tab"*}"
        [ -e "$_rmwt_repo_dir" ] || printf '%s\n' "$_rmwt_repo_dir"
        ;;
      oci::*)
        _rmwt_oci_key=$(printf '%s' "${_rmwt_inc#oci::}" | hash_stdin)
        _rmwt_oci_dir="$cache_dir/remote-oci-tasks-cache/$_rmwt_oci_key"
        is_non_empty_dir "$_rmwt_oci_dir" || printf '%s\n' "$_rmwt_oci_dir"
        ;;
      zip::*)
        _rmwt_zip_key=$(printf '%s' "${_rmwt_inc#zip::}" | hash_stdin)
        _rmwt_zip_dir="$cache_dir/remote-zip-tasks-cache/$_rmwt_zip_key"
        is_non_empty_dir "$_rmwt_zip_dir" || printf '%s\n' "$_rmwt_zip_dir"
        ;;
    esac
  done <"$pairs_file" | LC_ALL=C sort -u >"$pending_tmp"
  mv -f "$pending_tmp" "$pending_file"
  pending_tmp=""
}

if all_includes_cached; then
  emit_result "true"
  exit 0
fi

# Populate remaining catalogs (such as oci::, zip::, mutable git::, or config
# includes) once via mise within a bounded timeout before the final check.
warmup_timeout="${MISE_REMOTE_TASKS_WARMUP_TIMEOUT:-60}"
case "$warmup_timeout" in
  ''|*[!0-9]*|0*) warmup_timeout=60 ;;
esac
[ "$warmup_timeout" -le 3600 ] 2>/dev/null || warmup_timeout=60

if ! command -v mise >/dev/null 2>&1; then
  printf 'mise unavailable; skipping remote task cache warm-up\n' >&2
  emit_result "false"
  exit 0
fi

record_missing_warmup_targets

warm_status=0
if command -v timeout >/dev/null 2>&1; then
  (cd "$work_dir" && timeout -k 1 "$warmup_timeout" mise tasks ls >/dev/null 2>&1) || warm_status=$?
elif command -v gtimeout >/dev/null 2>&1; then
  (cd "$work_dir" && gtimeout -k 1 "$warmup_timeout" mise tasks ls >/dev/null 2>&1) || warm_status=$?
elif command -v perl >/dev/null 2>&1; then
  (cd "$work_dir" && perl -e '
    use Errno qw(EINTR);
    use POSIX qw(SIGALRM SIGINT SIGTERM sigaction);
    my $secs = shift;
    my $pid = fork();
    exit 1 unless defined $pid;
    if ($pid == 0) {
      setpgrp(0, 0);
      exec @ARGV;
      exit 127;
    }
    eval { setpgrp($pid, $pid); };
    my $timed_out = 0;
    my $killed_sig = 0;
    my $terminating = 0;
    my $terminate = sub {
      alarm 0;
      return if $terminating;
      $terminating = 1;
      kill "TERM", -$pid;
      select(undef, undef, undef, 0.5);
      kill "KILL", -$pid;
    };
    sigaction SIGALRM, POSIX::SigAction->new(sub {
      $timed_out = 1;
      $terminate->();
    }, undef, 0);
    sigaction SIGTERM, POSIX::SigAction->new(sub {
      $killed_sig = SIGTERM;
      $terminate->();
    }, undef, 0);
    sigaction SIGINT, POSIX::SigAction->new(sub {
      $killed_sig = SIGINT;
      $terminate->();
    }, undef, 0);
    alarm $secs;
    my $reaped;
    do { $reaped = waitpid($pid, 0); } while $reaped < 0 && $! == EINTR;
    alarm 0;
    exit 124 if $timed_out;
    exit(128 + $killed_sig) if $killed_sig;
    exit 1 if $reaped != $pid;
    exit(($? & 127) ? 128 + ($? & 127) : ($? >> 8));
  ' "$warmup_timeout" mise tasks ls >/dev/null 2>&1) || warm_status=$?
else
  rm -f "$pending_file"
  printf 'No timeout utility available; skipping remote task cache warm-up\n' >&2
  emit_result "false"
  exit 0
fi

if [ "$warm_status" -ne 0 ]; then
  discard_warmup_entries "$pending_file"
  rm -f "$pending_file"
  if [ "$warm_status" -eq 124 ]; then
    printf 'Remote task cache warm-up timed out; skipping cache save\n' >&2
  else
    printf 'Remote task cache warm-up failed (exit %s); skipping cache save\n' "$warm_status" >&2
  fi
  emit_result "false"
  exit 0
fi

if all_includes_cached; then
  rm -f "$pending_file"
  emit_result "true"
else
  discard_warmup_entries "$pending_file"
  rm -f "$pending_file"
  printf 'Remote task catalogs remain incomplete after warm-up; skipping cache save\n' >&2
  emit_result "false"
fi
