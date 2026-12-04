# Ranks the repositories on every page of repositories.graphql by their real
# commits, and prints the owner/name of each one Renovate should check.
#
# A real commit is not a merge, has a GitHub account as its author, is not
# from a bot, and is not automated work. A repository with more commits than
# the query returns gets an estimate: its commit count times the share of
# real commits among those returned.
#
# $min: the fewest real commits a repository needs.
# $limit: the most repositories to print, most active first; 0 prints all.
# $exclude: repositories to leave out, one name per line.
# $include: repositories to always include even below $min or $limit, one name per line.

# Headlines of automated work: state mirrors, template updates, releases,
# organization-wide CI changes and dependency bumps.
def automated: [
  "^chore: sync .* state",
  "(update|take|move to|update to) (the )?template", "chore/templa",
  "^chore\\(release\\)", "version packages", "move (to )?verctl", "verctl/relea", "chore/verctl",
  "skip (ci on )?draft", "ci/skip-draf",
  "merge queue", "merge_group", "ci/merge-gro",
  "pin the rewritten actions",
  "remove CLAUDE\\.md", "chore/remove",
  "materialized repo",
  "\\bbump", "^build: take ", "^chore\\(deps\\)"
];

def real:
  (.parents.totalCount < 2)
  and (.author.user != null)
  and (.author.user.login | endswith("[bot]") | not)
  and (.messageHeadline as $h | any(automated[]; . as $re | $h | test($re; "i")) | not);

def score:
  .defaultBranchRef.target.history as $history
  | ($history.nodes | length) as $seen
  | ([$history.nodes[] | select(real)] | length) as $real
  | if $history.totalCount > $seen
    then ($history.totalCount * $real / $seen | round)
    else $real
    end;

($exclude | split("\n") | map(select(length > 0))) as $skip
| ($include | split("\n") | map(select(length > 0))) as $pin
| [ .[].data.organization.repositories.nodes[]
    | select(.isMirror | not)
    | select(.defaultBranchRef != null)
    | (.nameWithOwner | split("/")[1]) as $short
    | select($short | IN($skip[]) | not)
    | ($short | IN($pin[])) as $always
    # A forkctl downstream follows its upstream's dependencies unless pinned in $include.
    | select($always or ((.mise.text // "") | contains("FORKCTL_MANIFEST") | not))
    | {name: .nameWithOwner, score: score, always: $always} ] as $all
| (
    [ $all[] | select(.score >= $min) ]
    | sort_by(-.score, .name)
    | if $limit > 0 then .[:$limit] else . end
    | map(.name)
  ) as $ranked
| (
    [ $all[] | select(.always) | .name ]
    | map(select(IN($ranked[]) | not))
    | sort
  ) as $extra
| ($ranked + $extra)[]
