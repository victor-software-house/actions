#!/bin/sh
# Provision the configured musl C toolchain on a matching native Linux host and
# export CC_<triple> through GITHUB_ENV unless already set.
set -eu

triple="${MUSL_TRIPLE:?set MUSL_TRIPLE to a target triple ending in -musl}"
cc="${MUSL_CC:-musl-gcc}"
packages="${MUSL_PACKAGES-musl-tools}"

case "$triple" in
  *-musl) ;;
  *)
    printf 'musl-tools: skipping non-musl triple %s\n' "$triple" >&2
    exit 0
    ;;
esac

case "$triple" in
  *[!A-Za-z0-9_-]*)
    printf 'musl-tools: invalid target triple %s\n' "$triple" >&2
    exit 1
    ;;
esac

case "$cc" in
  '' | *[!A-Za-z0-9._/+-]*)
    printf 'musl-tools: invalid compiler name %s\n' "$cc" >&2
    exit 1
    ;;
esac

host_os=$(uname -s)
if [ "$host_os" != "Linux" ]; then
  printf 'musl-tools: skipping on non-Linux host (%s)\n' "$host_os" >&2
  exit 0
fi

host_arch=$(uname -m)
case "$host_arch" in
  arm64) host_arch="aarch64" ;;
  amd64) host_arch="x86_64" ;;
esac

triple_arch="${triple%%-*}"
if [ "$host_arch" != "$triple_arch" ]; then
  printf 'musl-tools: skipping native setup on %s host for %s target\n' "$host_arch" "$triple" >&2
  exit 0
fi

if ! command -v "$cc" > /dev/null 2>&1 && [ -n "$packages" ] && command -v apt-get > /dev/null 2>&1; then
  case "$packages" in
    *[!A-Za-z0-9.+_\ -]*)
      printf 'musl-tools: invalid package list %s\n' "$packages" >&2
      exit 1
      ;;
  esac
  set -f
  # shellcheck disable=SC2086 # validated space-separated package list with globbing disabled
  set -- $packages
  set +f
  if [ "$#" -gt 0 ]; then
    if [ "$(id -u)" -eq 0 ]; then
      apt-get update --quiet
      apt-get install --yes --quiet --no-install-recommends "$@"
    elif command -v sudo > /dev/null 2>&1; then
      sudo apt-get update --quiet
      sudo apt-get install --yes --quiet --no-install-recommends "$@"
    else
      printf 'musl-tools: cannot install packages without root or sudo\n' >&2
    fi
  fi
fi

env_var="CC_$(printf %s "$triple" | tr '-' '_')"

if ! command -v "$cc" > /dev/null 2>&1; then
  printf 'musl-tools: %s not found on PATH; leaving %s unset\n' "$cc" "$env_var" >&2
  exit 0
fi

eval "existing=\${${env_var}:-}"
if [ -z "$existing" ]; then
  if [ -n "${GITHUB_ENV:-}" ]; then
    printf '%s=%s\n' "$env_var" "$cc" >> "$GITHUB_ENV"
  fi
  effective="$cc"
else
  effective="$existing"
fi

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    printf 'env-var=%s\n' "$env_var"
    printf 'cc=%s\n' "$effective"
  } >> "$GITHUB_OUTPUT"
fi
