# rust-coverage

Composite action that runs `cargo-llvm-cov` over a Rust workspace and computes PR changed-line coverage from `lcov.info` and `git diff`.
It writes a Markdown table to `GITHUB_STEP_SUMMARY` and enforces line, region, and diff floors.

## Inputs

| Input | Default | Purpose |
|:--|:--|:--|
| `working-directory` | `.` | Directory containing the Rust workspace |
| `min-lines` | `"80"` | Minimum share of workspace lines covered (`0` disables) |
| `min-regions` | `"75"` | Minimum share of workspace regions covered (`0` disables) |
| `min-diff` | `"85"` | Minimum PR changed-line coverage percentage (`0` disables) |
| `doctests` | `"false"` | Include nightly doctests in coverage collection |
| `diff-base` | `""` | Base git ref for PR changed-line coverage; empty skips diff coverage |
| `generated-paths` | `"[]"` | JSON array of glob patterns excluded from coverage reports |
| `test-profiles` | `""` | Comma-separated mise test profiles appended to `artifact-name` |
| `rust-nightly` | `""` | Nightly toolchain name when `doctests` is `"true"` (defaults to `RUST_NIGHTLY`) |
| `nushell-version` | `"0.117.0"` | Fallback Nushell version when `nu` is not already on `PATH` |

## Outputs

| Output | Purpose |
|:--|:--|
| `artifact-name` | Normalized artifact name for uploading `target/llvm-cov/lcov.info` |

## Usage

```yaml
- id: coverage
  uses: victor-software-house/actions/rust-coverage@<commit> # main, 2026-12-05
  with:
    working-directory: .
    min-lines: "80"
    min-regions: "75"
    min-diff: "85"
    diff-base: ${{ github.event_name == 'pull_request' && 'HEAD^1' || '' }}
    generated-paths: '["crates/*-api/src/generated/**"]'
```

## Notes

- Files starting with `// @generated` within the first 12 comment lines are excluded automatically alongside `generated-paths`.
- A workspace with no executable code, such as a new crate with only a doc comment, passes with a notice that says there is nothing to cover and names the function count the profile records.
  llvm-cov then finds no coverage mapping, and the profile the tests wrote records no function, which `llvm-profdata show` reads.
  The step writes an empty `target/llvm-cov/lcov.info` in that case, so the `artifact-name` output still names a file.
  Every other llvm-cov failure fails the step, including a profile that records functions the test objects do not map.
- Callers provide `cargo-llvm-cov` (and `cargo-nextest` if preferred) via the job's locked mise environment (`MISE_ENV=ci,coverage`).
- When `nu` is pinned in `mise.coverage.toml`, the action uses it directly.
  Otherwise it falls back to `mise exec nushell@<nushell-version>`.
