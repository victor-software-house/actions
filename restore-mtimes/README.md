# restore-mtimes action

Restores tracked file modification times from git commit dates so restored build caches (such as SwiftPM `.build`) avoid recompiling unchanged sources on ephemeral runners.

After restoring timestamps, any file whose content differs from the commit SHA recorded inside the cached build directory is touched to the current time.
Touching changed files closes two gaps: two branches committing different content in the same second, and reverting a file to an older commit timestamp.

```yaml
- uses: actions/checkout@<sha>
  with:
    persist-credentials: false
    fetch-depth: 0
    filter: blob:none

- id: cache
  uses: actions/cache/restore@<sha>
  with:
    path: .build
    key: swift-${{ runner.os }}-${{ runner.arch }}-${{ github.run_id }}
    restore-keys: swift-${{ runner.os }}-${{ runner.arch }}-

- uses: victor-software-house/actions/restore-mtimes@<commit> # main, <date>
  with:
    cache-matched: ${{ steps.cache.outputs.cache-matched-key }}
    is-default-branch: ${{ github.ref == format('refs/heads/{0}', github.event.repository.default_branch) }}

- run: swift test

- if: github.ref == format('refs/heads/{0}', github.event.repository.default_branch)
  uses: victor-software-house/actions/restore-mtimes@<commit> # main, <date>
  with:
    save-base: "true"
```

## Inputs

| Input | Default | Effect |
|:--|:--|:--|
| `directory` | `.` | Working directory inside the repository to operate on |
| `cache-base-file` | `.build/.vsh-cache-base-sha` | File inside the build directory that stores the commit SHA the cache was saved from |
| `cache-matched` | `""` | Matched key from `actions/cache/restore`; empty when no cache was restored |
| `is-default-branch` | `"false"` | Set to `"true"` on the default branch so a legacy cache without `cache-base-file` still migrates to git timestamps |
| `save-base` | `"false"` | Set to `"true"` before `actions/cache/save` to write `HEAD` to `cache-base-file` |

## Safety rules

1. If a cache was restored on a non-default branch without `cache-base-file`, the action leaves checkout timestamps intact so a legacy cache never skips a rebuild.
2. If the recorded base SHA is absent from git history (for example after a force push), the action touches all tracked files to the current time.
3. Symlinks and untracked files are skipped.
