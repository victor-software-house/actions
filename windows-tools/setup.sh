#!/bin/sh
# Provision the MinGW-w64 cross toolchain on Linux for a -windows-gnu target
# triple and export Cargo's linker, CC_<triple>, and AR_<triple> through
# GITHUB_ENV unless already set.
set -eu

triple="${WIN_TRIPLE:?set WIN_TRIPLE to a target triple ending in -windows-gnu}"

case "$triple" in
  *-windows-gnu) ;;
  *)
    printf 'windows-tools: skipping non-windows-gnu triple %s\n' "$triple" >&2
    exit 0
    ;;
esac

case "$triple" in
  *[!A-Za-z0-9_-]*)
    printf 'windows-tools: invalid target triple %s\n' "$triple" >&2
    exit 1
    ;;
esac

host_os=$(uname -s)
if [ "$host_os" != "Linux" ]; then
  printf 'windows-tools: skipping on non-Linux host (%s)\n' "$host_os" >&2
  exit 0
fi

triple_arch="${triple%%-*}"
case "$triple_arch" in
  x86_64)
    default_cc="x86_64-w64-mingw32-gcc"
    default_ar="x86_64-w64-mingw32-ar"
    default_packages="gcc-mingw-w64-x86-64"
    ;;
  i686)
    default_cc="i686-w64-mingw32-gcc"
    default_ar="i686-w64-mingw32-ar"
    default_packages="gcc-mingw-w64-i686"
    ;;
  *)
    printf 'windows-tools: unsupported windows-gnu architecture %s\n' "$triple_arch" >&2
    exit 1
    ;;
esac

cc="${WIN_CC:-$default_cc}"
ar="${WIN_AR:-$default_ar}"
if [ "${WIN_PACKAGES:-}" = "none" ]; then
  packages=""
elif [ -n "${WIN_PACKAGES:-}" ]; then
  packages="$WIN_PACKAGES"
else
  packages="$default_packages"
fi

case "$cc" in
  '' | *[!A-Za-z0-9._/+-]*)
    printf 'windows-tools: invalid compiler name %s\n' "$cc" >&2
    exit 1
    ;;
esac

case "$ar" in
  '' | *[!A-Za-z0-9._/+-]*)
    printf 'windows-tools: invalid archiver name %s\n' "$ar" >&2
    exit 1
    ;;
esac

if ! command -v "$cc" > /dev/null 2>&1 && [ -n "$packages" ] && command -v apt-get > /dev/null 2>&1; then
  case "$packages" in
    *[!A-Za-z0-9.+_\ -]*)
      printf 'windows-tools: invalid package list %s\n' "$packages" >&2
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
      printf 'windows-tools: cannot install packages without root or sudo\n' >&2
    fi
  fi
fi

triple_under=$(printf %s "$triple" | tr '-' '_')
triple_upper=$(printf %s "$triple_under" | tr '[:lower:]' '[:upper:]')
linker_var="CARGO_TARGET_${triple_upper}_LINKER"
cc_var="CC_${triple_under}"
ar_var="AR_${triple_under}"

if ! command -v "$cc" > /dev/null 2>&1; then
  printf 'windows-tools: %s not found on PATH; leaving toolchain variables unset\n' "$cc" >&2
  exit 0
fi

export_if_unset() {
  var_name="$1"
  var_value="$2"
  eval "existing=\${${var_name}:-}"
  if [ -z "$existing" ]; then
    if [ -n "${GITHUB_ENV:-}" ]; then
      printf '%s=%s\n' "$var_name" "$var_value" >> "$GITHUB_ENV"
    fi
    printf '%s' "$var_value"
  else
    printf '%s' "$existing"
  fi
}

effective_cc=$(export_if_unset "$cc_var" "$cc")
export_if_unset "$linker_var" "$cc" > /dev/null

effective_ar=""
if command -v "$ar" > /dev/null 2>&1; then
  effective_ar=$(export_if_unset "$ar_var" "$ar")
fi

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    printf 'linker-var=%s\n' "$linker_var"
    printf 'cc-var=%s\n' "$cc_var"
    printf 'ar-var=%s\n' "$ar_var"
    printf 'cc=%s\n' "$effective_cc"
    printf 'ar=%s\n' "$effective_ar"
  } >> "$GITHUB_OUTPUT"
fi
