#!/usr/bin/env nu
# Run cargo-llvm-cov workspace and PR diff coverage, write the step summary,
# and enforce configured line, region, and diff floors.

use cov.nu *

def env-or [name: string, fallback: string]: nothing -> string {
    let raw = ($env | get -o $name | default "")
    if ($raw | is-empty) { $fallback } else { $raw }
}

def main [] {
    let work_dir = (env-or "WORK_DIR" ".")
    let test_profiles = ($env.TEST_PROFILES? | default "")
    let art_name = (artifact-name $work_dir $test_profiles)
    if not ($env.GITHUB_OUTPUT? | default "" | is-empty) {
        $"artifact-name=($art_name)\n" | save --append $env.GITHUB_OUTPUT
    }

    if (which cargo-llvm-cov | is-empty) {
        print -e "cargo-llvm-cov is not on PATH; run with MISE_ENV=dev,coverage (or ci,coverage in CI)"
        exit 1
    }

    let min_lines = (env-or "RUST_COVERAGE_MIN_LINES" "80" | into float)
    let min_regions = (env-or "RUST_COVERAGE_MIN_REGIONS" "75" | into float)
    let min_diff = (env-or "RUST_COVERAGE_MIN_DIFF" "85" | into float)
    let run_doctests = ((env-or "RUST_COVERAGE_DOCTESTS" "false") == "true")
    let diff_base = ($env.COVERAGE_DIFF_BASE? | default "")
    let raw_globs = (env-or "RUST_COVERAGE_GENERATED_PATHS" "[]")
    let generated_globs = ($raw_globs | from json)

    let toolchain = if $run_doctests {
        let nightly_input = ($env.RUST_COVERAGE_NIGHTLY? | default "")
        let nightly = if ($nightly_input | is-empty) {
            $env.RUST_NIGHTLY? | default ""
        } else {
            $nightly_input
        }
        if ($nightly | is-empty) {
            print -e "RUST_NIGHTLY (or rust-nightly input) must be set when doctests is true"
            exit 1
        }
        [$"+($nightly)"]
    } else {
        []
    }

    let out_dir = "target/llvm-cov"
    mkdir $out_dir
    let lcov_file = $"($out_dir)/lcov.info"
    let summary_file = $"($out_dir)/summary.json"

    ^cargo ...$toolchain llvm-cov clean --workspace

    if not (which cargo-nextest | is-empty) {
        ^cargo ...$toolchain llvm-cov nextest --locked --workspace --all-features --no-report
    } else {
        ^cargo ...$toolchain llvm-cov test --locked --workspace --all-features --tests --no-report
    }

    if $run_doctests {
        ^cargo ...$toolchain llvm-cov --locked --workspace --all-features --doctests --no-report
    }

    let header_paths = (collect-generated-header-paths)
    let real_pwd = (^pwd -P | str trim)
    let logical_pwd = ($env.PWD? | default $real_pwd)
    let ignore_regex = (build-ignore-regex $generated_globs $header_paths [$real_pwd $logical_pwd])

    if ($ignore_regex | into binary | bytes length) > 65536 {
        print -e "coverage ignore regex exceeds 64 KiB; list generated directories in generated-paths"
        exit 1
    }

    let ignore_args = if ($ignore_regex | is-empty) {
        []
    } else {
        [--ignore-filename-regex $ignore_regex]
    }

    # The first report merges the profile. llvm-cov fails it when no test
    # object maps any code; that is a workspace with no executable code only
    # when the merged profile records no function either.
    let lcov_report = (^cargo ...$toolchain llvm-cov report ...$ignore_args --lcov --output-path $lcov_file | complete)
    print --no-newline $lcov_report.stdout
    print -e --no-newline $lcov_report.stderr
    if $lcov_report.exit_code != 0 {
        let functions = (profile-functions $toolchain)
        if (nothing-to-cover $lcov_report.stderr $functions) {
            print $"::notice title=Rust coverage::(nothing-to-cover-message $functions)"
            let summary = (render-nothing-to-cover $functions)
            print $summary
            if not ($env.GITHUB_STEP_SUMMARY? | default "" | is-empty) {
                $"($summary)\n" | save --append $env.GITHUB_STEP_SUMMARY
            }
            "" | save --force $lcov_file
            return
        }
        exit 1
    }
    ^cargo ...$toolchain llvm-cov report ...$ignore_args --json --summary-only --output-path $summary_file
    ^cargo ...$toolchain llvm-cov report ...$ignore_args --summary-only

    let summary_json = (open $summary_file)
    let raw_totals = ($summary_json.data | first | get totals)
    let totals = {
        lines: {
            covered: ($raw_totals.lines.covered | into int)
            count: ($raw_totals.lines.count | into int)
            percent: ($raw_totals.lines.percent | into float)
        }
        regions: {
            covered: ($raw_totals.regions.covered | into int)
            count: ($raw_totals.regions.count | into int)
            percent: ($raw_totals.regions.percent | into float)
        }
        functions: {
            covered: ($raw_totals.functions.covered | into int)
            count: ($raw_totals.functions.count | into int)
            percent: ($raw_totals.functions.percent | into float)
        }
    }

    let diff_res = if (not ($diff_base | is-empty)) and ((^git rev-parse --verify --quiet $"($diff_base)^{commit}" | complete).exit_code == 0) {
        let exclude_specs = (
            $generated_globs
            | where {|g| not ($g | is-empty) }
            | each {|g| $":\(exclude,glob\)(strip-slashes $g)" }
        )
        let diff_text = (^git diff --no-color --no-ext-diff --src-prefix=a/ --dst-prefix=b/ --relative -U0 $diff_base HEAD -- '*.rs' ...$exclude_specs)
        let diff_file = $"($out_dir)/pr.diff"
        $diff_text | save --force $diff_file
        let lcov_text = (open --raw $lcov_file)
        let parsed = (parse-diff-coverage $lcov_text $diff_text $real_pwd)
        $parsed | insert checked true
    } else {
        { checked: false, covered: 0, total: 0, percent: 100.0, uncovered: [] }
    }

    let floors = { lines: $min_lines, regions: $min_regions, diff: $min_diff }
    let summary_md = (render-summary $totals $floors $diff_res)

    print ""
    print $summary_md
    if not ($env.GITHUB_STEP_SUMMARY? | default "" | is-empty) {
        $"($summary_md)\n" | save --append $env.GITHUB_STEP_SUMMARY
    }

    mut failed = false

    if $min_lines > 0 and $totals.lines.percent < $min_lines {
        print -e $"coverage failure: workspace lines (fmt-fixed $totals.lines.percent 2)% is below minimum (format-floor $min_lines)"
        $failed = true
    }

    if $min_regions > 0 and $totals.regions.percent < $min_regions {
        print -e $"coverage failure: workspace regions (fmt-fixed $totals.regions.percent 2)% is below minimum (format-floor $min_regions)"
        $failed = true
    }

    if $diff_res.checked and $diff_res.total > 0 and $min_diff > 0 and $diff_res.percent < $min_diff {
        let counts = "(" + $"($diff_res.covered)/($diff_res.total)" + ")"
        print -e $"coverage failure: PR changed lines (fmt-fixed $diff_res.percent 2)% ($counts) is below minimum (format-floor $min_diff)"
        if not ($diff_res.uncovered | is-empty) {
            print -e "uncovered changed lines (up to 25):"
            print -e ($diff_res.uncovered | str join "\n")
        }
        $failed = true
    }

    if $failed {
        exit 1
    }
}

# The functions the merged profile under CARGO_TARGET_DIR records, read with
# the toolchain's llvm-profdata, or null when there is not exactly one profile
# or llvm-profdata cannot read it.
def profile-functions [toolchain: list<string>]: nothing -> any {
    let target = ($env.CARGO_TARGET_DIR? | default "target")
    let profiles = (glob $"($target)/**/*.profdata")
    if ($profiles | length) != 1 {
        print -e $"expected one merged coverage profile under ($target), found ($profiles | length)"
        return null
    }
    let host = (parse-rustc-host (^rustc ...$toolchain -vV))
    if $host == null {
        print -e "rustc -vV names no host triple"
        return null
    }
    let sysroot = (^rustc ...$toolchain --print sysroot | str trim)
    let profdata = ($sysroot | path join lib rustlib $host bin llvm-profdata)
    let show = (^$profdata show ($profiles | first) | complete)
    if $show.exit_code != 0 {
        print -e $show.stderr
        return null
    }
    parse-profile-functions $show.stdout
}

def collect-generated-header-paths []: nothing -> list<string> {
    if (^git rev-parse --is-inside-work-tree | complete).exit_code != 0 {
        return []
    }
    let grep = (^git grep -z --untracked -l '^// @generated' -- '*.rs' | complete)
    if $grep.exit_code != 0 {
        return []
    }
    $grep.stdout
    | split row (char nul)
    | where {|p| not ($p | is-empty) and ($p | path type) == "file" }
    | where {|p| has-generated-header (open --raw $p) }
}
