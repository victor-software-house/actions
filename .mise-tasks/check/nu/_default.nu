#!/usr/bin/env nu
#MISE description="Every tracked Nushell file type-checks and avoids parent-path traversal or escaped string noise"
#MISE tags=["check"]

const ESCAPED_QUOTE = r#'(?s)(?:^|[^\\])(?:\\\\)*\\"'#
const ESCAPED_NEWLINE = '(?s)(?:^|[^\\])(?:\\\\)*\\n.+'
const ESCAPED_CR = '(?s)(?:^|[^\\])(?:\\\\)*\\r'
const PARENT_SEGMENT = '(?:^|[/\\])\.\.(?:[/\\]|$)'
const PARENT_WITH_SEP = '(?:^|[/\\])\.\.[/\\]|[/\\]\.\.(?:$|[/\\])'

const STRING_SHAPES = [
    shape_string
    shape_externalarg
    shape_filepath
    shape_directory
    shape_globpattern
    shape_match_pattern
]

const PATH_SHAPES = [
    shape_filepath
    shape_directory
    shape_globpattern
]

const PATH_CALLS = [
    "use"
    "source"
    "source-env"
    "overlay use"
    "path join"
    "open"
    "save"
    "cp"
    "mv"
    "rm"
    "mkdir"
    "touch"
    "cd"
    "ls"
    "glob"
]

def line-of [raw: binary, offset: int]: nothing -> int {
    if $offset <= 0 {
        return 1
    }
    $raw | bytes at 0..<$offset | decode utf-8 | split row "\n" | length
}

def strip-quotes [text: string]: nothing -> string {
    let len = $text | str length
    if $len >= 2 and (
        (($text | str starts-with '"') and ($text | str ends-with '"'))
        or (($text | str starts-with "'") and ($text | str ends-with "'"))
    ) {
        $text | str substring 1..-2
    } else {
        $text
    }
}

def check-source [source: string, label: string]: nothing -> list<string> {
    let tokens = ast $source --flatten
    let raw = $source | into binary
    mut interp_stack = []
    mut paren_depth = 0
    mut active_call = ""
    mut findings = []

    for tok in $tokens {
        if $tok.shape == "shape_internalcall" {
            $active_call = $tok.content
            continue
        }

        if $tok.shape in [shape_pipe shape_external] {
            $active_call = ""
            continue
        }

        if $tok.shape == "shape_string_interpolation" {
            if $tok.content == '$"' {
                $interp_stack = ($interp_stack | append { quote: '"', depth: $paren_depth })
            } else if $tok.content == "$'" {
                $interp_stack = ($interp_stack | append { quote: "'", depth: $paren_depth })
            } else if (
                ($interp_stack | is-not-empty)
                and ($tok.content == ($interp_stack | last).quote)
                and (($interp_stack | last).depth == $paren_depth)
            ) {
                $interp_stack = ($interp_stack | drop)
            }
            continue
        }

        if $tok.shape in [shape_block shape_closure] {
            for ch in ($tok.content | split chars) {
                if $ch == '(' {
                    $paren_depth += 1
                } else if $ch == ')' {
                    $paren_depth -= 1
                } else if (
                    ($interp_stack | is-not-empty)
                    and ($ch == ($interp_stack | last).quote)
                    and (($interp_stack | last).depth == $paren_depth)
                ) {
                    $interp_stack = ($interp_stack | drop)
                }
            }
            $active_call = ""
            continue
        }

        if $tok.shape not-in $STRING_SHAPES {
            continue
        }

        let in_interp = (
            ($interp_stack | is-not-empty)
            and (($interp_stack | last).depth == $paren_depth)
        )
        let inner = if $in_interp {
            $tok.content
        } else {
            strip-quotes $tok.content
        }

        let parent_hit = (
            (($tok.shape in $PATH_SHAPES) and ($inner =~ $PARENT_SEGMENT))
            or (($active_call in $PATH_CALLS) and ($inner =~ $PARENT_SEGMENT))
            or ((not ($inner =~ '\s')) and ($inner =~ $PARENT_WITH_SEP))
        )
        if $parent_hit {
            let line = line-of $raw $tok.span.start
            $findings = (
                $findings
                | append $"($label):($line): no-parent-path: avoid parent-directory traversal; import via NU_LIB_DIRS or resolve from the repo root"
            )
        }

        let in_dq_interp = $in_interp and (($interp_stack | last).quote == '"')
        let in_sq_interp = $in_interp and (($interp_stack | last).quote == "'")
        if $in_sq_interp {
            continue
        }

        let is_dq_plain = (
            (not $in_dq_interp)
            and ($tok.content | str starts-with '"')
            and ($tok.content | str ends-with '"')
            and (($tok.content | str length) >= 2)
        )
        if not ($in_dq_interp or $is_dq_plain) {
            continue
        }

        let quote_hit = $inner =~ $ESCAPED_QUOTE
        let nl_hit = ($inner =~ $ESCAPED_NEWLINE) and ($inner !~ $ESCAPED_CR)
        if not ($quote_hit or $nl_hit) {
            continue
        }
        let line = line-of $raw $tok.span.start
        if $quote_hit {
            $findings = (
                $findings
                | append $"($label):($line): no-escaped-quote: avoid escaped double quotes; use '...', $'...', or r#'...'#"
            )
        }
        if $nl_hit {
            $findings = (
                $findings
                | append $"($label):($line): no-escaped-newline: avoid mid-string \\n; join lines or use a multiline raw string"
            )
        }
    }

    $findings
}

def main []: nothing -> nothing {
    let raw_dirs = $env.NU_LIB_DIRS? | default []
    let modules = if ($raw_dirs | describe) == "string" {
        $raw_dirs | split row (char esep) | compact --empty
    } else {
        $raw_dirs
    }
    let tracked = ^git ls-files -z '*.nu'
    let files = $tracked | split row (char nul) | compact --empty | where {|file| $file | path exists }

    let findings = $files | each {|file|
        let file_dir = $file | path dirname | path expand
        let search_dirs = [...$modules $file_dir] | uniq | str join (char record_sep)
        let type_errors = ^nu -I $search_dirs --ide-check 100 $file | lines
            | where {|line| ($line | from json | get --optional type) == "diagnostic" }
            | each {|line| $"($file): ($line)" }
        let lint_errors = check-source (open --raw $file) $file
        [...$type_errors ...$lint_errors]
    } | flatten

    if ($findings | is-not-empty) {
        print --stderr ($findings | str join "\n")
        exit 1
    }
}
