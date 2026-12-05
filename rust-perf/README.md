# rust-perf

Three composite actions that compile, run, and lint sharded Gungraun and Valgrind Rust performance suites in Nushell.

## Actions

| Path | Role |
|:--|:--|
| `rust-perf/build` | Compiles base and head benchmark binaries at `CODEGEN_UNITS=1` into `target/perf/bundle` and outputs `shards` and `artifact-name` |
| `rust-perf/run` | Runs one shard (`i/N`) under Valgrind against base binaries, writes a Markdown table to `GITHUB_STEP_SUMMARY`, and fails on regressions |
| `rust-perf/check` | Runs `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, and `cargo test --lib` on the excluded benchmark workspace |

## Inputs

### `rust-perf/build`

| Input | Default | Purpose |
|:--|:--|:--|
| `working-directory` | `.` | Directory containing the Rust workspace |
| `manifest-path` | `bench/Cargo.toml` | Path to the benchmark workspace manifest |
| `base-ref` | `""` | Base commit or ref for base compilation; empty skips base build |
| `shards` | `"1"` | Number of parallel Valgrind shards (`1` to `16`) |
| `nushell-version` | `"0.117.0"` | Fallback Nushell version when `nu` is not already on `PATH` |

Outputs: `shards` (JSON array of 1-based shard numbers), `artifact-name`.

### `rust-perf/run`

| Input | Default | Purpose |
|:--|:--|:--|
| `working-directory` | `.` | Directory containing the Rust workspace |
| `shard` | `1/1` | Shard slice formatted as `i/N` |
| `tolerance-pct` | `"0.5"` | Maximum allowed regression in instruction count (percent) |
| `cache-sim` | `"true"` | Enable Callgrind cache simulation |
| `nushell-version` | `"0.117.0"` | Fallback Nushell version when `nu` is not already on `PATH` |

### `rust-perf/check`

| Input | Default | Purpose |
|:--|:--|:--|
| `working-directory` | `.` | Directory containing the Rust workspace |
| `manifest-path` | `bench/Cargo.toml` | Path to the benchmark workspace manifest |
| `rustfmt-toolchain` | `""` | Optional rustfmt toolchain flag; defaults to `RUSTFMT_TOOLCHAIN` |
| `nushell-version` | `"0.117.0"` | Fallback Nushell version when `nu` is not already on `PATH` |

## Notes

- Callers provide `valgrind` and `gungraun-runner` via `MISE_ENV=ci,bench` for `build` and `run`.
- When `nu` is pinned in `mise.bench.toml`, the actions use it directly.
  Otherwise they fall back to `mise exec nushell@<nushell-version>`.
