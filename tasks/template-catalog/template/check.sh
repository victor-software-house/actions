#!/usr/bin/env bash
#MISE description="Fails when the newest template tag would change this repository"
#MISE tools = { uv = "0.13.6", python = "3.15.2" }
# A newer tag that renders the same files passes with a notice: the
# repository takes the new _commit with its next real template change.
# TEMPLATE_DRIFT=notice reports a tag that changes the repository as a notice
# instead of a failure, and leaves the update in the working tree. The shared
# workflow sets it everywhere but on an update pull request, so a new tag
# never fails an unrelated one.
set -euo pipefail

answers=.copier-answers.yml
drift=${TEMPLATE_DRIFT:-fail}
case "$drift" in
  fail | notice) ;;
  *)
    echo "::error::TEMPLATE_DRIFT is $drift, expected fail or notice."
    exit 1
    ;;
esac

recorded() { sed -n 's/^_commit: //p' "$answers"; }

current=$(recorded)
src=$(sed -n 's/^_src_path: //p' "$answers")
# Copier takes the newest release tag and skips prereleases, so only vX.Y.Z
# tags count.
tag=$(git ls-remote --tags --refs "$src" 'v*' | sed 's#.*refs/tags/##' | grep -E '^v[0-9]+(\.[0-9]+)*$' | sort -V | tail -n 1)
if [ -z "$tag" ]; then
  echo "::error::No release tag in $src."
  exit 1
fi

template=$(mktemp -d)
trap 'rm -rf "$template"' EXIT
# A shallow clone of an annotated tag warns that the tag is not a commit, so
# the check reads mise.toml from a partial clone instead.
git clone --quiet --filter=blob:none --no-checkout "$src" "$template"
# The template pins the copier that renders it, so the check runs the version
# each tag was tested with and pins none itself.
copier=$(git -C "$template" show "$tag:mise.toml" | sed -n 's/^"pypi:copier" = "\(.*\)"$/\1/p')
if [ -z "$copier" ]; then
  echo "::error::Template $tag pins no copier in mise.toml."
  exit 1
fi

# copier update refuses a dirty tree, so whatever it changes is what the
# newest tag brings.
uvx "copier@$copier" update --quiet --defaults --vcs-ref "$tag"
latest=$(recorded)
changes=$(git status --porcelain --untracked-files=all -- . ":(exclude)$answers")
if [ -n "$changes" ] && [ "$drift" = notice ]; then
  echo "::notice::Template $latest changes this repository, which records $current."
  git status --short -- . ":(exclude)$answers"
  exit 0
fi
if [ -n "$changes" ]; then
  echo "::error::Template $latest changes this repository, which records $current. Run copier update and commit the result."
  git status --short -- . ":(exclude)$answers"
  git diff -- . ":(exclude)$answers"
  exit 1
fi
if [ "$latest" = "$current" ]; then
  echo "On the newest template tag, $current (copier $copier)."
else
  echo "::notice::Template $latest renders no change here; the repository records $current."
fi
