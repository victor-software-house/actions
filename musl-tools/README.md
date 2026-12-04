# musl-tools

`musl-tools` prepares a native Linux musl C compiler for a `-musl` target triple and exports `CC_<triple>` through `GITHUB_ENV`.

## Caller

Call the action before building a Linux `-musl` target whose dependencies compile C code (such as `aws-lc-sys` or `ring`):

```yaml
- name: Set up musl C toolchain
  if: runner.os == 'Linux' && endsWith(matrix.triple, '-musl')
  uses: victor-software-house/actions/musl-tools@<commit> # main, <date>
  with:
    triple: ${{ matrix.triple }}
```

## Steps

- Checks that `triple` ends in `-musl`, that the runner runs Linux, and that the host architecture matches the triple architecture.
  Non-musl triples, non-Linux runners, and cross-architecture hosts exit 0 without modifying packages or `GITHUB_ENV`.
- When `cc` is absent from `PATH`, `packages` is non-empty, and `apt-get` is available, installs `packages` with `apt-get install --yes --quiet --no-install-recommends`.
  Uses `sudo` only when the runner is not already root.
- When `cc` is on `PATH`, writes `CC_<triple>=<cc>` (replacing `-` with `_`) to `GITHUB_ENV` unless `CC_<triple>` is already set.
- Writes `env-var` and `cc` to `GITHUB_OUTPUT`.

## Inputs

| Input | Default | Effect |
|:--|:--|:--|
| `triple` | required | Rust target triple ending in `-musl`, such as `x86_64-unknown-linux-musl` |
| `cc` | `musl-gcc` | C compiler executable to verify and export in `CC_<triple>` |
| `packages` | `musl-tools` | Space-separated apt packages to install when `cc` is absent; set empty to skip installation |

## Outputs

| Output | Effect |
|:--|:--|
| `env-var` | Environment variable name derived from `triple` (`CC_<triple>`) |
| `cc` | Effective C compiler value (empty when skipped) |
