#!/bin/sh
# Writes the text of the repository's workflows and composite actions, plus
# mise.toml's min_version when present, as YAML data for conftest --data to
# stdout; run it from the repository root. workflow_texts.<relative path>
# contains each tracked .github/workflows/*.{yml,yaml} and tracked composite
# action.yml/action.yaml whole. The pins rule reads comments from it, because
# conftest parses each YAML file and drops them. Each file goes into a block
# scalar with an explicit indentation, so no line, whatever it contains, ends
# it early.
set -eu
if [ "$#" -eq 0 ]; then
  logical_root=$(pwd | sed 's/[\\"]/\\&/g')
  physical_root=$(pwd -P | sed 's/[\\"]/\\&/g')
  printf 'workflow_roots:\n'
  printf '  - "%s"\n' "$logical_root"
  if [ "$physical_root" != "$logical_root" ]; then
    printf '  - "%s"\n' "$physical_root"
  fi
  read_min_ver() {
    awk -v sq="'" '
      /^[[:space:]]*\[/ { exit }
      /^[[:space:]]*min_version[[:space:]]*=/ {
        sub(/^[[:space:]]*min_version[[:space:]]*=[[:space:]]*/, "")
        if (substr($0, 1, 1) == "\"") {
          rest = substr($0, 2)
          idx = index(rest, "\"")
          if (idx > 1) { print substr(rest, 1, idx - 1); exit }
        } else if (substr($0, 1, 1) == sq) {
          rest = substr($0, 2)
          idx = index(rest, sq)
          if (idx > 1) { print substr(rest, 1, idx - 1); exit }
        }
      }
    ' "$1"
  }
  has_mise_cfg=false
  min_ver=""
  for cfg in mise.toml .config/mise/config.toml .config/mise/conf.d/*.toml; do
    [ -f "$cfg" ] || continue
    has_mise_cfg=true
    if [ -z "$min_ver" ]; then
      min_ver=$(read_min_ver "$cfg")
    fi
  done
  if [ "$has_mise_cfg" = true ]; then
    printf 'mise_toml_present: true\n'
    if [ -n "$min_ver" ]; then
      escaped_ver=$(printf '%s' "$min_ver" | sed 's/[\\"]/\\&/g')
      printf 'mise_min_version: "%s"\n' "$escaped_ver"
    fi
  else
    printf 'mise_toml_present: false\n'
  fi
  # The header comes once, here: xargs may split the files over several runs
  # of this script, each of which writes only entries.
  printf 'workflow_texts:\n'
  git ls-files -z \
    ':(glob).github/workflows/*.yml' \
    ':(glob).github/workflows/*.yaml' \
    ':(glob)action.yml' \
    ':(glob)action.yaml' \
    ':(glob)**/action.yml' \
    ':(glob)**/action.yaml' \
    ':(exclude)**/tests/fixtures/**' \
    ':(exclude)**/testdata/**' | xargs -0 -r sh "$0"
  exit
fi
for file in "$@"; do
  key=$(printf '%s' "$file" | sed 's#^\./##; s/[\\"]/\\&/g')
  printf '  "%s": |2-\n' "$key"
  # awk ends every line with a newline, the last one too, so a file without
  # a final newline cannot pull the next file's header into its block.
  awk '{ print "    " $0 }' "$file"
done
