#!/bin/sh
#MISE description="The workflow policy is formatted, passes its tests under --strict, and checks this repository's workflows and composite actions"
#MISE tags=["check"]
set -eu
conftest fmt --check policy
conftest verify --strict --data policy/defaults.yaml
# rust-ci.yml has lines that end in a backslash, which conftest's ignore
# parser cannot read, so this run proves the rules take the text from data.
# Relative-path keys let workflows and multiple action.yml files run together.
texts=$(git rev-parse --git-path workflow-texts.yaml)
trap 'rm -f "$texts"' EXIT
sh policy/texts.sh >"$texts"
git ls-files -z \
  ':(glob).github/workflows/*.yml' \
  ':(glob).github/workflows/*.yaml' \
  ':(glob)action.yml' \
  ':(glob)action.yaml' \
  ':(glob)**/action.yml' \
  ':(glob)**/action.yaml' \
  ':(exclude)**/tests/fixtures/**' \
  ':(exclude)**/testdata/**' |
  xargs -0 -r conftest test --strict -p policy \
    --namespace workflow_pins \
    --namespace workflow_permissions \
    --namespace workflow_macos_signing \
    --data policy/defaults.yaml --data "$texts"
