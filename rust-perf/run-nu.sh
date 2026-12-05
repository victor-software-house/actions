#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
script_name="${1:?script name required}"
shift

if command -v nu >/dev/null 2>&1; then
  exec nu "$script_dir/$script_name" "$@"
fi

if command -v mise >/dev/null 2>&1; then
  exec env MISE_LOCKED=0 mise exec "nushell@${NUSHELL_VERSION:-0.117.0}" -- nu "$script_dir/$script_name" "$@"
fi

printf '%s\n' "nu is not on PATH and mise is unavailable to install nushell" >&2
exit 1
