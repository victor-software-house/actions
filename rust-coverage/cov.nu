# Pure helpers for Rust workspace and PR diff coverage reporting.

export def fmt-fixed [val: float, digits: int = 2]: nothing -> string {
    let factor = (10 ** $digits)
    let scaled = (($val * $factor) | math round | into int)
    let sign = if $scaled < 0 { "-" } else { "" }
    let abs_val = ($scaled | math abs)
    let whole = ($abs_val // $factor)
    let frac = ($abs_val mod $factor | into string | fill -a right -c "0" -w $digits)
    $"($sign)($whole).($frac)"
}

def sanitize-segment [raw: string]: nothing -> string {
    $raw
    | str replace -a -r '[^A-Za-z0-9._-]' '-'
    | str replace -r '^-+' ''
    | str replace -r '-+$' ''
}

export def artifact-name [work_dir: string, test_profiles: string]: nothing -> string {
    let norm = ($work_dir | str replace -r '^\./' '' | str replace -r '/+$' '')
    let base = if ($norm | is-empty) or $norm == "." {
        "lcov"
    } else {
        let safe = (sanitize-segment $norm)
        let suffix = if ($safe | is-empty) { "root" } else { $safe }
        $"lcov-($suffix)"
    }
    if ($test_profiles | is-empty) {
        $base
    } else {
        let safe_profiles = (sanitize-segment $test_profiles)
        if ($safe_profiles | is-empty) { $base } else { $"($base)-($safe_profiles)" }
    }
}

export def has-generated-header [content: string]: nothing -> bool {
    mut count = 0
    for line in ($content | lines) {
        if ($line | str starts-with "// @generated") {
            return true
        }
        if not ($line | str starts-with "//") {
            return false
        }
        $count += 1
        if $count >= 12 {
            return false
        }
    }
    false
}

export def ere-escape [text: string]: nothing -> string {
    let specials = ['\' '.' '^' '$' '*' '+' '?' '(' ')' '[' ']' '{' '}' '|']
    $text
    | split chars
    | each {|ch|
        if $ch in $specials {
            "\\" + $ch
        } else {
            $ch
        }
    }
    | str join
}

export def strip-slashes [path: string]: nothing -> string {
    $path
    | str replace -r '^(\./)+' ''
    | str replace -r '^/+' ''
    | str replace -r '/+$' ''
}

export def expand-braces [pattern: string]: nothing -> list<string> {
    let matched = ($pattern | parse -r '^(?<pre>.*?)\{(?<body>[^{}]+)\}(?<post>.*)$')
    if ($matched | is-empty) {
        return [$pattern]
    }
    let part = ($matched | first)
    $part.body
    | split row ","
    | each {|alt| expand-braces $"($part.pre)($alt)($part.post)" }
    | flatten
}

export def glob-to-ere [pattern: string]: nothing -> list<string> {
    let cleaned = (strip-slashes $pattern)
    if ($cleaned | is-empty) {
        return []
    }
    expand-braces $cleaned
    | each {|expanded|
        let ch = ($expanded | split chars)
        let len = ($ch | length)
        mut i = 0
        mut out = ""
        while $i < $len {
            if ($i + 2 < $len) and ($ch | get $i) == "*" and ($ch | get ($i + 1)) == "*" and ($ch | get ($i + 2)) == "/" {
                $out = ($out + "(.*/)?")
                $i += 3
            } else if ($i + 1 < $len) and ($ch | get $i) == "*" and ($ch | get ($i + 1)) == "*" {
                $out = $"($out).*"
                $i += 2
            } else if ($ch | get $i) == "*" {
                $out = $"($out)[^/]*"
                $i += 1
            } else if ($ch | get $i) == "?" {
                $out = $"($out)[^/]"
                $i += 1
            } else {
                $out = $"($out)(ere-escape ($ch | get $i))"
                $i += 1
            }
        }
        $out
    }
}

export def build-ignore-regex [
    globs: list<string>
    header_paths: list<string>
    roots: list<string>
]: nothing -> string {
    let glob_res = (
        $globs
        | where {|g| not ($g | is-empty) }
        | each {|g| glob-to-ere $g }
        | flatten
    )
    let glob_checks = ($glob_res | each {|re| "^(" + $re + ")$" })
    let header_res = (
        $header_paths
        | where {|p| not ($p | is-empty) }
        | each {|p| strip-slashes $p }
        | where {|p|
            not ($glob_checks | any {|re| $p =~ $re })
        }
        | each {|p| ere-escape $p }
    )
    let all_patterns = ($glob_res | append $header_res | uniq)
    if ($all_patterns | is-empty) {
        return ""
    }
    let root_prefix = (
        $roots
        | each {|r| $r | str replace -r '/+$' '' }
        | where {|r| not ($r | is-empty) }
        | uniq
        | each {|r| (ere-escape $r) + "/" }
        | str join "|"
    )
    let joined = ($all_patterns | str join "|")
    if ($root_prefix | is-empty) {
        "^(" + $joined + ")$"
    } else {
        "^(" + $root_prefix + ")?(" + $joined + ")$"
    }
}

export def parse-diff-coverage [
    lcov_text: string
    diff_text: string
    repo_root: string
]: nothing -> record<covered: int, total: int, percent: float, uncovered: list<string>> {
    # Split by file sections (`+++ b/`) so each hunk records a `{start, end}`
    # range instead of materializing one string per changed line.
    let nl = (char nl)
    let hunk_rows = (
        $"($nl)($diff_text)"
        | split row $"($nl)+++ b/"
        | skip 1
        | each {|section|
            let section_lines = ($section | lines)
            if ($section_lines | is-empty) {
                []
            } else {
                let cur_file = ($section_lines | first)
                $section_lines
                | skip 1
                | where {|line| $line | str starts-with "@@ " }
                | each {|line|
                    let parsed = ($line | parse -r '\+(?<start>[0-9]+)(?:,(?<count>[0-9]+))?')
                    if ($parsed | is-empty) {
                        null
                    } else {
                        let hunk = ($parsed | first)
                        let start = ($hunk.start | into int)
                        let count = if ($hunk.count | is-empty) { 1 } else { $hunk.count | into int }
                        if $count > 0 {
                            { file: $cur_file, start: $start, end: ($start + $count) }
                        } else {
                            null
                        }
                    }
                }
                | compact
            }
        }
        | flatten
    )

    if ($hunk_rows | is-empty) {
        return { covered: 0, total: 0, percent: 100.0, uncovered: [] }
    }

    let changed_ranges = ($hunk_rows | group-by file)

    let root_prefix = if ($repo_root | is-empty) {
        ""
    } else {
        $"($repo_root | str replace -r '/+$' '')/"
    }

    # Split LCOV by `end_of_record` so unchanged files are skipped in O(1).
    let matched_da = (
        $lcov_text
        | split row "end_of_record"
        | each {|record|
            let rec_lines = ($record | lines)
            let sf_line = ($rec_lines | where {|line| $line | str starts-with "SF:" } | get -o 0)
            if ($sf_line | is-empty) {
                []
            } else {
                let raw_sf = ($sf_line | str substring 3..)
                let sf = if (not ($root_prefix | is-empty)) and ($raw_sf | str starts-with $root_prefix) {
                    $raw_sf | str substring ($root_prefix | str length)..
                } else {
                    $raw_sf
                }
                let ranges = ($changed_ranges | get -o $sf | default [])
                if ($ranges | is-empty) {
                    []
                } else {
                    $rec_lines
                    | where {|line| $line | str starts-with "DA:" }
                    | each {|line|
                        let parts = ($line | str substring 3.. | split row ",")
                        if ($parts | length) >= 2 {
                            let line_num = ($parts | get 0 | into int)
                            if ($ranges | any {|r| $line_num >= $r.start and $line_num < $r.end }) {
                                { key: $"($sf):($line_num)", hits: ($parts | get 1 | into int) }
                            } else {
                                null
                            }
                        } else {
                            null
                        }
                    }
                    | compact
                }
            }
        }
        | flatten
    )

    if ($matched_da | is-empty) {
        return { covered: 0, total: 0, percent: 100.0, uncovered: [] }
    }

    let per_line = (
        $matched_da
        | group-by key
        | items {|key, entries|
            { key: $key, hits: ($entries | get hits | math sum) }
        }
    )

    let total = ($per_line | length)
    let covered = ($per_line | where hits > 0 | length)
    let uncovered = ($per_line | where hits == 0 | get key | first 25)
    let percent = if $total > 0 {
        ($covered * 100.0) / $total
    } else {
        100.0
    }
    { covered: $covered, total: $total, percent: $percent, uncovered: $uncovered }
}

# The function count `llvm-profdata show` prints for a profile, or null when
# the text names none.
export def parse-profile-functions [show: string]: nothing -> any {
    let found = ($show | parse --regex '(?m)^Total functions: (?<count>[0-9]+)$')
    if ($found | is-empty) {
        null
    } else {
        $found | first | get count | into int
    }
}

# The host triple `rustc -vV` prints, or null when the text names none.
export def parse-rustc-host [version: string]: nothing -> any {
    let found = ($version | parse --regex '(?m)^host: (?<host>\S+)$')
    if ($found | is-empty) { null } else { $found | first | get host }
}

# Whether a failed llvm-cov report means the workspace has no executable code:
# llvm-cov found no coverage mapping in the test objects, and the profile the
# tests wrote records no function. Every other failure is a real one, such as
# a profile that records functions the objects do not map, or no profile.
export def nothing-to-cover [report_error: string, profile_functions: any]: nothing -> bool {
    $profile_functions == 0 and ($report_error | str contains "no coverage data found")
}

# What the step reports for a workspace with no executable code, with the
# function count it read from the merged profile.
export def nothing-to-cover-message [functions: int]: nothing -> string {
    $"nothing to cover: the workspace has no executable code, and the merged profile records ($functions) functions"
}

# The step summary of a workspace with no executable code.
export def render-nothing-to-cover [functions: int]: nothing -> string {
    ["### Rust Coverage Summary" "" $"(nothing-to-cover-message $functions | str capitalize)."] | str join "\n"
}

export def format-floor [floor: float]: nothing -> string {
    if $floor > 0 {
        let rounded = ($floor | math round | into int)
        if ($rounded | into float) == $floor {
            $"($rounded)%"
        } else {
            $"($floor)%"
        }
    } else {
        "off"
    }
}

export def render-summary [
    totals: record
    floors: record<lines: float, regions: float, diff: float>
    diff: record
]: nothing -> string {
    mut rows = [
        {
            Metric: "Workspace lines"
            Covered: $totals.lines.covered
            Total: $totals.lines.count
            Coverage: $"(fmt-fixed $totals.lines.percent 2)%"
            Floor: (format-floor $floors.lines)
        }
        {
            Metric: "Workspace regions"
            Covered: $totals.regions.covered
            Total: $totals.regions.count
            Coverage: $"(fmt-fixed $totals.regions.percent 2)%"
            Floor: (format-floor $floors.regions)
        }
        {
            Metric: "Workspace functions"
            Covered: $totals.functions.covered
            Total: $totals.functions.count
            Coverage: $"(fmt-fixed $totals.functions.percent 2)%"
            Floor: "info"
        }
    ]

    if $diff.checked {
        let diff_cov_str = if $diff.total > 0 {
            $"(fmt-fixed $diff.percent 2)%"
        } else {
            "n/a"
        }
        $rows = ($rows | append {
            Metric: "PR changed lines"
            Covered: $diff.covered
            Total: $diff.total
            Coverage: $diff_cov_str
            Floor: (format-floor $floors.diff)
        })
    }

    let table = ($rows | to md --pretty)
    mut parts = ["### Rust Coverage Summary" "" $table]

    if not ($diff.uncovered | is-empty) {
        $parts = (
            $parts
            | append [
                ""
                "<details><summary>Uncovered changed lines (up to 25)</summary>"
                ""
                "~~~"
                ($diff.uncovered | str join "\n")
                "~~~"
                "</details>"
            ]
        )
    }

    $parts | str join "\n"
}
