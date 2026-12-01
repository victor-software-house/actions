#!/usr/bin/env bash
#MISE description="Turns template pieces on with the answers they need and locks their tools, with conflict markers where the repository keeps its own file"
#MISE tools = { uv = "0.13.6", python = "3.15.2", yq = "4.54.1" }
#USAGE arg "<piece>" var=#true help="A piece to turn on, from the choices of the pieces or pieces_extra question"
#USAGE flag "--data <answer>" var=#true help="An answer for a piece being turned on, as key=value; repeat for each"
# copier update renders the pieces' files over the repository's. A file the
# repository kept after template:off comes back with inline conflict markers
# between its copy and the template's, which git diff --check reports.
# The update takes the answers the repository records, and the template's
# default for every other question. A piece whose answers have no valid
# default needs --data key=value, such as go_xcframework's
# xcframework_module. So does any answer that must differ from the default,
# such as repository in a worktree, which defaults to the worktree's folder
# name.
set -euo pipefail

answers=.copier-answers.yml
read -ra on <<<"${usage_piece:?}"
# mise quotes each --data value for the shell, so eval only splits them into
# words: it runs no value, and the array keeps its spaces.
eval "data=(${usage_data:-})"
data_args=()
for answer in "${data[@]+"${data[@]}"}"; do
  case $answer in
    *=*) ;;
    *)
      echo "template:on: --data $answer is not key=value" >&2
      exit 1
      ;;
  esac
  case ${answer%%=*} in
    pieces | pieces_extra)
      echo "template:on: --data cannot set ${answer%%=*}, which the piece arguments set" >&2
      exit 1
      ;;
  esac
  data_args+=(--data "$answer")
done

src=$(yq '._src_path' "$answers")
commit=$(yq '._commit' "$answers")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git clone --quiet --filter=blob:none "$src" "$work/template"
copier=$(git -C "$work/template" show "$commit:mise.toml" | sed -n 's/^"pypi:copier" = "\(.*\)"$/\1/p')
# The template's own questions say which list each piece belongs to.
git -C "$work/template" show "$commit:copier.yml" >"$work/copier.yml"
cp "$answers" "$work/answers.yml"
for piece in "${on[@]}"; do
  if yq -e ".pieces.choices[] | (.value // .) | select(. == \"$piece\")" "$work/copier.yml" >/dev/null 2>&1; then
    key=pieces
  elif yq -e ".pieces_extra.choices[] | (.value // .) | select(. == \"$piece\")" "$work/copier.yml" >/dev/null 2>&1; then
    key=pieces_extra
  else
    echo "template:on: the template at $commit has no piece $piece" >&2
    exit 1
  fi
  yq -i ".$key = (((.$key // []) + [\"$piece\"]) | unique)" "$work/answers.yml"
done

uvx "copier@$copier" update --quiet --defaults --vcs-ref=:current: \
  --data "pieces=$(yq -o json -I0 '.pieces // []' "$work/answers.yml")" \
  --data "pieces_extra=$(yq -o json -I0 '.pieces_extra // []' "$work/answers.yml")" \
  ${data_args[@]+"${data_args[@]}"}

if ! git diff --check; then
  echo "template:on: resolve the conflict markers above, where the repository kept its own file" >&2
  exit 1
fi

# A piece's tasks can declare tools the locks do not hold yet, which the
# pre-push lock check and a locked install reject. Lock exactly the tools a
# dry run lists: once in the default profiles .miserc.toml loads, which also
# covers mise.lock in a repository with no profile file, then once per
# mise.<profile>.toml, tracked or just rendered by copier and not ignored, as
# the pre-push check runs, since a dry run sees only the locks of the profiles
# MISE_ENV loads. The hooks profile's lock is never written, and mise.local.toml
# is a machine's own. mise lock takes the platforms from lockfile_platforms.
lock_missing() {
  local pending missing
  pending=$("$@" mise lock --dry-run --json | yq -p json -o tsv '[.[].name] | unique')
  read -ra missing <<<"$pending"
  if [ -n "$pending" ]; then
    "$@" mise lock "${missing[@]}"
  fi
}

lock_missing env -u MISE_ENV
configs=$(git ls-files --cached --others --exclude-standard -- 'mise.*.toml')
for config in $configs; do
  # The index still lists a profile file deleted from the working tree.
  [ -f "$config" ] || continue
  profile=${config#mise.}
  profile=${profile%.toml}
  case $profile in
    hooks | local | *.local) continue ;;
  esac
  lock_missing env MISE_ENV="$profile"
done

echo "Turned on ${on[*]}."
