# windows-tools

`windows-tools` prepares a MinGW-w64 cross toolchain on Linux for a `-windows-gnu` target triple and exports Cargo's linker, `CC_<triple>`, and `AR_<triple>` through `GITHUB_ENV`.

## Caller

Call the action before building a `-windows-gnu` target on Linux:

```yaml
- name: Set up Windows cross toolchain
  if: runner.os == 'Linux' && endsWith(matrix.triple, '-windows-gnu')
  uses: victor-software-house/actions/windows-tools@<commit> # main, <date>
  with:
    triple: ${{ matrix.triple }}
```

## Steps

- Checks that `triple` ends in `-windows-gnu` and that the runner runs Linux.
  Non-matching triples and non-Linux runners exit 0 without modifying packages or `GITHUB_ENV`.
- Derives default compiler, archiver, and apt packages from the target architecture (`x86_64` or `i686`).
- When `cc` is absent from `PATH`, `packages` is not `none`, and `apt-get` is available, installs `packages` with `apt-get install --yes --quiet --no-install-recommends`.
  Uses `sudo` only when the runner is not already root.
- When `cc` is on `PATH`, writes `CARGO_TARGET_<TRIPLE>_LINKER`, `CC_<triple>`, and `AR_<triple>` to `GITHUB_ENV` unless already set.
- Writes `linker-var`, `cc-var`, `ar-var`, `cc`, and `ar` to `GITHUB_OUTPUT`.

## Inputs

| Input | Default | Effect |
|:--|:--|:--|
| `triple` | required | Rust target triple ending in `-windows-gnu`, such as `x86_64-pc-windows-gnu` |
| `cc` | from `triple` | C compiler and linker executable, such as `x86_64-w64-mingw32-gcc` |
| `ar` | from `triple` | Archiver executable, such as `x86_64-w64-mingw32-ar` |
| `packages` | from `triple` | Space-separated apt packages to install when `cc` is absent; set `none` to skip installation |

## Outputs

| Output | Effect |
|:--|:--|
| `linker-var` | Cargo linker environment variable name (`CARGO_TARGET_<TRIPLE>_LINKER`) |
| `cc-var` | C compiler environment variable name (`CC_<triple>`) |
| `ar-var` | Archiver environment variable name (`AR_<triple>`) |
| `cc` | Effective C compiler value (empty when skipped) |
| `ar` | Effective archiver value (empty when skipped) |
