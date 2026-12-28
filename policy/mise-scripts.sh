#!/bin/sh
# Writes every tracked executable non-TOML script under any native mise task
# directory (mise-tasks, .mise-tasks, mise/tasks, .mise/tasks, .config/mise/tasks)
# as YAML data for conftest --data.
# Run it from the repository root.
# mise_scripts.<relative path> stores each script's raw text in a block scalar
# with explicit indentation so no line can close the block early.
set -eu
if [ "$#" -eq 0 ]; then
  scripts=$(git -c core.quotePath=false ls-files -s -- mise-tasks .mise-tasks mise/tasks .mise/tasks .config/mise/tasks | awk -F '\t' '$1 ~ /^100755 / && $2 !~ /\.toml$/ { print $2 }')
  if [ -z "$scripts" ]; then
    printf 'mise_scripts: {}\n'
    exit 0
  fi
  printf 'mise_scripts:\n'
  printf '%s\n' "$scripts" | while IFS= read -r path; do
    sh "$0" "$path"
  done
  exit 0
fi
for file in "$@"; do
  escaped=$(printf '%s' "$file" | sed 's/[\\"]/\\&/g')
  printf '  "%s": |2-\n' "$escaped"
  awk '{ print "    " $0 }' "$file"
done
