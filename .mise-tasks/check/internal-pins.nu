#!/usr/bin/env nu
#MISE description="Each pin of this repository's own actions and workflows names a commit where that code matches HEAD"
#MISE tags=["check"]

# A workflow here that calls one of this repository's actions or workflows
# pins a commit, so a change reaches callers only once the pin moves to it.
# The pinned code is the workflow file, or the action's top directory: an
# action such as rust-perf/build runs scripts from rust-perf/.

const PIN = '^\s*(?:-\s+)?uses:\s*victor-software-house/actions/(?<path>[^@\s]+)@(?<sha>[0-9a-f]{40})'

# Each pin of this repository in one file's text, with its line number.
export def parse-pins [file: string, text: string]: nothing -> list<record> {
    $text
    | lines
    | enumerate
    | each {|row|
        $row.item
        | parse --regex $PIN
        | each {|pin| { file: $file, line: ($row.index + 1), path: $pin.path, sha: $pin.sha, code: (pinned-code $pin.path) } }
    }
    | flatten
}

# The code a pin runs: a workflow file, or the top directory of an action.
export def pinned-code [path: string]: nothing -> string {
    if ($path | str starts-with ".github/workflows/") {
        $path
    } else {
        $path | split row "/" | first
    }
}

# The workflows and composite actions git tracks, without test fixtures.
def pinning-files [repo: string]: nothing -> list<string> {
    (
        ^git -C $repo ls-files -z --
        ':(glob).github/workflows/*.yml'
        ':(glob).github/workflows/*.yaml'
        ':(glob)action.yml'
        ':(glob)action.yaml'
        ':(glob)**/action.yml'
        ':(glob)**/action.yaml'
        ':(exclude)**/tests/fixtures/**'
        ':(exclude)**/testdata/**'
    )
    | split row (char nul)
    | where {|p| not ($p | is-empty) }
}

# A shallow checkout lacks most pinned commits, so fetch one when it is missing.
def ensure-commit [repo: string, sha: string]: nothing -> nothing {
    if (^git -C $repo cat-file -e $"($sha)^{commit}" | complete).exit_code != 0 {
        ^git -C $repo fetch --quiet --no-tags --depth=1 origin $sha
    }
}

# Whether the pinned code differs between the pinned commit and HEAD.
def stale [repo: string, pin: record]: nothing -> bool {
    ensure-commit $repo $pin.sha
    let diff = (^git -C $repo diff --quiet $pin.sha HEAD -- $pin.code | complete)
    match $diff.exit_code {
        0 => false
        1 => true
        _ => { error make { msg: $"git diff ($pin.sha) HEAD -- ($pin.code) failed: ($diff.stderr)" } }
    }
}

# Every pin in the repository whose code at the pinned commit differs from HEAD.
export def stale-pins [repo: string]: nothing -> list<record> {
    pinning-files $repo
    | each {|file| parse-pins $file (open --raw ($repo | path join $file)) }
    | flatten
    | where {|pin| stale $repo $pin }
}

def commit-all [dir: string, message: string]: nothing -> string {
    ^git -C $dir add --all
    (
        ^git -C $dir
        -c user.name=check -c user.email=check@example.invalid
        -c commit.gpgsign=false -c core.hooksPath=/dev/null
        commit --quiet --message $message
    )
    ^git -C $dir rev-parse HEAD | str trim
}

# A repository with one action at two commits, and a workflow that pins the
# action at each: the pin of the first commit is stale, the other current.
def fixture-stale-pins [dir: string]: nothing -> list<record> {
    ^git -C $dir init --quiet --initial-branch main
    mkdir ($dir | path join "act")
    let action = ($dir | path join "act" "action.yml")
    "name: act" | save --force $action
    let old = (commit-all $dir "act v1")
    "name: act two" | save --force $action
    let new = (commit-all $dir "act v2")
    mkdir ($dir | path join ".github" "workflows")
    [
        "on: push"
        "jobs:"
        "  stale:"
        "    runs-on: ubuntu-latest"
        "    steps:"
        $"      - uses: victor-software-house/actions/act@($old) # main"
        "  current:"
        "    runs-on: ubuntu-latest"
        "    steps:"
        $"      - uses: victor-software-house/actions/act@($new) # main"
    ]
    | str join (char nl)
    | save --force ($dir | path join ".github" "workflows" "ci.yml")
    commit-all $dir "pin act" | ignore
    stale-pins $dir | each {|pin| { line: $pin.line, sha: $pin.sha, current: $new, stale: $old } }
}

def self-test []: nothing -> nothing {
    let dir = (^mktemp -d | str trim)
    let found = (fixture-stale-pins $dir)
    rm --recursive $dir
    if ($found | length) != 1 or ($found | first | get sha) != ($found | first | get stale) or ($found | first | get line) != 6 {
        print -e $"✘ the fixture's stale pin, and only it, is reported: ($found | to json --raw)"
        exit 1
    }
    print "✔ the fixture's stale pin is reported, and its current pin is not"
}

def main []: nothing -> nothing {
    self-test
    let stale = (stale-pins (^git rev-parse --show-toplevel | str trim))
    if ($stale | is-empty) {
        print "✔ every pin of this repository's actions and workflows matches HEAD"
        return
    }
    for pin in $stale {
        print -e $"✘ ($pin.file):($pin.line): ($pin.path)@($pin.sha) runs ($pin.code) as it was before HEAD"
    }
    print -e "Pin a commit where that code matches HEAD, such as the one git log -1 --format=%H -- <code> names."
    print -e "A change to an action takes two commits: the change, then the pins that move to it."
    exit 1
}
