#!/usr/bin/env nu
# Format, clippy, and unit-test an excluded Rust benchmark workspace.

def main [] {
    let manifest = ($env.PERF_MANIFEST_PATH? | default "bench/Cargo.toml")
    if not ($manifest | path exists) {
        print -e $"perf manifest not found: ($manifest)"
        exit 1
    }

    let fmt_input = ($env.PERF_RUSTFMT_TOOLCHAIN? | default "")
    let fmt_tc = if ($fmt_input | is-empty) {
        $env.RUSTFMT_TOOLCHAIN? | default ""
    } else {
        $fmt_input
    }

    if ($fmt_tc | is-empty) {
        ^cargo fmt --manifest-path $manifest -- --check
    } else {
        ^cargo $fmt_tc fmt --manifest-path $manifest -- --check
    }

    ^cargo clippy --locked --manifest-path $manifest --all-targets -- -D warnings
    ^cargo test --locked --manifest-path $manifest --lib
}
