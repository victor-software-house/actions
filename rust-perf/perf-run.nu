#!/usr/bin/env nu
# Run a Valgrind Gungraun shard against base binaries and gate instruction regressions.

use perf.nu *

def restore-exec-bits [dir: string] {
    if ($dir | path exists) {
        let files = try { ls $dir | where type == "file" | get name } catch { [] }
        if not ($files | is-empty) {
            ^chmod +x ...$files
        }
    }
}

def detect-parallel []: nothing -> string {
    let existing = ($env.GUNGRAUN_PARALLEL? | default "")
    if not ($existing | is-empty) {
        return $existing
    }
    let res = (^nproc | complete)
    if $res.exit_code == 0 and (not ($res.stdout | str trim | is-empty)) {
        $res.stdout | str trim
    } else {
        "1"
    }
}

def env-or [name: string, fallback: string]: nothing -> string {
    let raw = ($env | get -o $name | default "")
    if ($raw | is-empty) { $fallback } else { $raw }
}

def main [] {
    let repo_root = (^pwd -P | str trim)
    let bundle_dir = $"($repo_root)/target/perf/bundle"
    let manifest_path = $"($bundle_dir)/manifest.json"
    let shard_spec = (env-or "SHARD" "1/1")
    let tolerance = (env-or "PERF_TOLERANCE_PCT" "0.5")
    let cache_sim = ((env-or "PERF_CACHE_SIM" "true") != "false")

    if not ($manifest_path | path exists) {
        print -e $"perf bundle missing: ($manifest_path); run rust-perf/build first"
        exit 1
    }

    restore-exec-bits $"($bundle_dir)/head"
    restore-exec-bits $"($bundle_dir)/base"

    let shard = (parse-shard $shard_spec)
    let manifest = (open $manifest_path)
    let has_base = ($manifest.has_base | into bool)
    let slice = (select-shard $manifest.benches $shard)

    if ($slice | is-empty) {
        print $"Shard ($shard_spec) has no benchmarks to execute."
        exit 0
    }

    let extra_args = if $cache_sim {
        []
    } else {
        ["--callgrind-args=--cache-sim=no"]
    }

    let work_dir = $"($repo_root)/target/perf/run-($shard.index)-of-($shard.total)"
    rm -rf $work_dir
    mkdir $work_dir

    let parallel = (detect-parallel)
    let run_env = {
        MBX_DISABLE: "1"
        GUNGRAUN_PARALLEL: $parallel
        GUNGRAUN_WORKSPACE_ROOT: $repo_root
        GUNGRAUN_HOME: $"($work_dir)/gungraun-home"
        CARGO_TARGET_DIR: $"($work_dir)/gungraun-target"
    }

    mut base_lists = {}
    mut rows = []
    mut failed = false

    for item in $slice {
        let bench = $item.bench
        let id = $item.id
        let head_exe = $"($bundle_dir)/head/($bench)"
        let base_exe = $"($bundle_dir)/base/($bench)"

        mut in_base = false
        if $has_base and ($base_exe | path exists) {
            if not ($bench in $base_lists) {
                let list_res = (^$base_exe --bench --list --format terse | complete)
                $base_lists = ($base_lists | upsert $bench (parse-bench-ids $list_res.stdout))
            }
            $in_base = ($id in ($base_lists | get $bench))
        }

        mut status = "pass"
        mut json_out = ""

        if $in_base {
            let base_res = (
                with-env $run_env {
                    ^$base_exe --bench $id --save-baseline=base ...$extra_args | complete
                }
            )
            if $base_res.exit_code != 0 {
                let rc_tag = "(" + $"rc=($base_res.exit_code)" + ")"
                $status = $"BASE FAIL ($rc_tag)"
                $failed = true
                print -e $"=== ($bench)::($id) base stderr ($rc_tag) ==="
                if not ($base_res.stderr | is-empty) {
                    print -e $base_res.stderr
                }
            } else {
                let head_res = (
                    with-env $run_env {
                        ^$head_exe --bench $id --baseline=base --save-baseline=head $"--callgrind-limits=Ir=($tolerance)%" --output-format=json ...$extra_args | complete
                    }
                )
                $json_out = $head_res.stdout
                if $head_res.exit_code != 0 {
                    let rc_tag = "(" + $"rc=($head_res.exit_code)" + ")"
                    $status = $"FAIL ($rc_tag)"
                    $failed = true
                    print -e $"=== ($bench)::($id) head stderr ($rc_tag) ==="
                    if not ($head_res.stderr | is-empty) {
                        print -e $head_res.stderr
                    } else if not ($head_res.stdout | is-empty) {
                        print -e $head_res.stdout
                    }
                }
            }
        } else {
            let head_res = (
                with-env $run_env {
                    ^$head_exe --bench $id --save-baseline=head --output-format=json ...$extra_args | complete
                }
            )
            $json_out = $head_res.stdout
            if $head_res.exit_code != 0 {
                let rc_tag = "(" + $"rc=($head_res.exit_code)" + ")"
                $status = $"FAIL ($rc_tag)"
                $failed = true
                print -e $"=== ($bench)::($id) head stderr ($rc_tag) ==="
                if not ($head_res.stderr | is-empty) {
                    print -e $head_res.stderr
                } else if not ($head_res.stdout | is-empty) {
                    print -e $head_res.stdout
                }
            } else if $has_base {
                $status = "new"
            }
        }

        let metrics = (extract-metrics $json_out)
        $rows = ($rows | append (format-row $bench $id $metrics $status))
    }

    let summary_md = (render-summary $shard_spec $tolerance $cache_sim $rows)
    print $"\n($summary_md)"
    if not ($env.GITHUB_STEP_SUMMARY? | default "" | is-empty) {
        $"($summary_md)\n" | save --append $env.GITHUB_STEP_SUMMARY
    }

    if $failed {
        exit 1
    }
}
