#!/bin/sh
#MISE description="GitHub Actions workflow lint"
#MISE tools = { jactionlint = "2.7.0", "aqua:koalaman/shellcheck" = "0.11.0" }
# jactionlint runs shellcheck on every run: script, from the search path. The
# task pins it, so each machine and CI check the scripts with the same version.
# GitHub runs only the workflows at the repository root.
# The task lints those from the root, even in a render below it, such as cli/.
#
# jactionlint exits 3 when a repository has no `.github/workflows` directory.
# When tracked workflows exist, invoke jactionlint with no path arguments so it
# lints the full repository: `.github/workflows/*.{yml,yaml}`, composite
# `action.{yml,yaml}` files, `.github/dependabot.{yml,yaml}`, and
# `.github/workflows/actions.lock`.
#
# :(glob) keeps * in .github/workflows itself, the files GitHub runs. A failing
# git ls-files fails the task.
cd "$(git rev-parse --show-toplevel)" || exit 1
files=$(git ls-files ':(glob).github/workflows/*.yml' ':(glob).github/workflows/*.yaml') || exit 1
[ -n "$files" ] || exit 0
jactionlint
