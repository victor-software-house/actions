#!/usr/bin/env nu
# Build base and head Gungraun benchmark binaries at 1 CGU into target/perf/bundle.

use perf.nu *

def build-side [src_manifest: string, target_dir: string]: nothing -> table<name: string, exe: string> {
    let output = (
        with-env {
            MBX_DISABLE: "1"
            CARGO_PROFILE_RELEASE_CODEGEN_UNITS: "1"
            CARGO_TARGET_DIR: $target_dir
        } {
            ^cargo bench --no-run --locked --manifest-path $src_manifest --message-format=json
        }
    )
    $output
    | lines
    | where {|l| not ($l | str trim | is-empty) }
    | each {|l| try { $l | from json } catch { null } }
    | where {|doc|
        $doc != null
        and ($doc | get -o reason) == "compiler-artifact"
        and ($doc | get -o target.kind | default []) == ["bench"]
        and ($doc | get -o executable) != null
    }
    | each {|doc| { name: $doc.target.name, exe: $doc.executable } }
    | sort-by name
}

def env-or [name: string, fallback: string]: nothing -> string {
    let raw = ($env | get -o $name | default "")
    if ($raw | is-empty) { $fallback } else { $raw }
}

def main [] {
    let manifest = (env-or "PERF_MANIFEST_PATH" "bench/Cargo.toml")
    let base_ref = ($env.PERF_BASE_REF? | default "")
    let work_dir = (env-or "WORK_DIR" ".")
    let shards_raw = (env-or "SHARDS" "1")

    let shard_count = (validate-shards $shards_raw)
    let art_name = (artifact-name $work_dir)
    let shards_json = (1..$shard_count | each {|i| $i } | to json --raw)

    if (which valgrind | is-empty) or (which gungraun-runner | is-empty) {
        print -e "valgrind and gungraun-runner are required; run with MISE_ENV=dev,bench (or ci,bench)"
        exit 1
    }

    if not ($manifest | path exists) {
        print -e $"perf manifest not found: ($manifest)"
        exit 1
    }

    let root_dir = "target/perf"
    let bundle_dir = $"($root_dir)/bundle"
    rm -rf $bundle_dir $"($root_dir)/base-src"
    mkdir $"($bundle_dir)/head" $"($bundle_dir)/base"

    let head_benches = (build-side $manifest $"($root_dir)/head")

    mut has_base = false
    mut base_map = {}

    if (not ($base_ref | is-empty)) and ((^git rev-parse --verify --quiet $"($base_ref)^{commit}" | complete).exit_code == 0) {
        let ls_res = (^git ls-files --full-name $manifest | complete)
        let rel_manifest = if $ls_res.exit_code == 0 and (not ($ls_res.stdout | str trim | is-empty)) {
            $ls_res.stdout | str trim
        } else {
            $manifest
        }
        if (not ($rel_manifest | is-empty)) and ((^git cat-file -e $"($base_ref):($rel_manifest)" | complete).exit_code == 0) {
            $has_base = true
            let base_src = $"($root_dir)/base-src"
            mkdir $base_src
            let top = (^git rev-parse --show-toplevel | str trim)
            ^git -C $top archive $base_ref | ^tar -x -C ($base_src | path expand)
            let base_benches = (build-side $"($base_src)/($rel_manifest)" $"($root_dir)/base")
            for row in $base_benches {
                $base_map = ($base_map | upsert $row.name $row.exe)
            }
        }
    }

    mut manifest_benches = []
    for row in $head_benches {
        if ($row.name | is-empty) or (not ($row.exe | path exists)) {
            continue
        }
        let list_res = (^$row.exe --bench --list --format terse | complete)
        let ids = (parse-bench-ids $list_res.stdout)
        if ($ids | is-empty) {
            continue
        }
        let head_dst = $"($bundle_dir)/head/($row.name)"
        cp $row.exe $head_dst
        ^chmod +x $head_dst
        if $has_base and ($row.name in $base_map) {
            let base_exe = ($base_map | get $row.name)
            if ($base_exe | path exists) {
                let base_dst = $"($bundle_dir)/base/($row.name)"
                cp $base_exe $base_dst
                ^chmod +x $base_dst
            }
        }
        $manifest_benches = ($manifest_benches | append { name: $row.name, ids: $ids })
    }

    let manifest_doc = { has_base: $has_base, benches: $manifest_benches }
    $manifest_doc | to json --indent 2 | save --force $"($bundle_dir)/manifest.json"

    let count = if ($manifest_benches | is-empty) {
        0
    } else {
        $manifest_benches | each {|b| $b.ids | length } | math sum
    }
    let plural = if $count == 1 { "benchmark" } else { "benchmarks" }
    let info = "(" + $"has_base=($has_base)" + ")"
    print $"Built ($count) Gungraun ($plural) ($info) into ($bundle_dir)"

    if not ($env.GITHUB_OUTPUT? | default "" | is-empty) {
        $"shards=($shards_json)\nartifact-name=($art_name)\n" | save --append $env.GITHUB_OUTPUT
    }
}
