# build-cache actions

Keep one directory, such as SwiftPM's `.build`, in the organization's R2 build cache, keyed by commit.
A merge queue run saves the directory it built, and every later run restores the archive of the nearest commit before it.

Use it for a build whose cache goes stale with age.
A default branch without push runs only gets a GitHub cache from a scheduled run, which falls behind.

```yaml
permissions:
  contents: read
  id-token: write
steps:
  - uses: actions/checkout@<commit> # <version>
    with:
      persist-credentials: false
      # The restore searches this much history.
      fetch-depth: 50
  - id: credentials
    uses: victor-software-house/actions/r2-credentials@<commit> # main, <date>
    with:
      endpoint: ${{ secrets.RELEASE_MIRROR_URL }}
      key: ${{ secrets.RELEASE_MIRROR_CI_KEY }}
      ttl-minutes: 10
  - if: steps.credentials.outputs.mode != ''
    continue-on-error: true
    uses: victor-software-house/actions/build-cache/restore@<commit> # main, <date>
    with:
      path: .build
      scope: swift-Linux-X64-6.4.3
  - uses: victor-software-house/actions/r2-credentials@<commit> # main, <date>
    with:
      drop: true
  - run: swift build
  - id: write_credentials
    if: steps.credentials.outputs.mode == 'read-write'
    uses: victor-software-house/actions/r2-credentials@<commit> # main, <date>
    with:
      endpoint: ${{ secrets.RELEASE_MIRROR_URL }}
      key: ${{ secrets.RELEASE_MIRROR_CI_KEY }}
      ttl-minutes: 15
  - if: steps.write_credentials.outputs.mode == 'read-write'
    continue-on-error: true
    uses: victor-software-house/actions/build-cache/save@<commit> # main, <date>
    with:
      path: .build
      scope: swift-Linux-X64-6.4.3
```

The build runs between a drop and a second call for credentials, so its environment has none.
The [r2-credentials](../r2-credentials/README.md#drop) action describes what a drop does not prevent.

## Keys

Each archive is a zstd-compressed tar of the directory, at:

```text
<namespace>/build-cache/<scope>/<commit>.tar.zst
```

- The bucket URL and namespace (`<repository_id>`, or `<repository_id>/<generation>` when a generation is set) come from the [r2-credentials](../r2-credentials/README.md) action, as mbx's do.
  mbx keeps its objects under `<namespace>/v1/` in the same bucket.
- `scope` names what the build depends on besides the sources: the OS, the architecture and the toolchain.
  An archive never crosses scopes.
- The commit is `GITHUB_SHA`.
  In a merge group that is the merge group's commit, which the default branch takes when the queue merges it.

The bucket's lifecycle rule deletes each object 7 days after upload.

## restore

1. It lists HEAD and its first parents, up to `depth` commits, from the checkout.
   In a pull request HEAD is the merge commit, whose first parent is the base branch's head.
2. It probes `HEAD` first in one round trip, then checks remaining commits in parallel batches of `8` `HEAD` requests and picks the nearest commit that returns `200`.
3. It downloads that archive with a stall guard and up to `3` clean stream retries, unpacking it in place of the directory.

The `commit` output names the commit restored and `distance` the first parents between it and HEAD.
A miss leaves the directory as it was and writes a notice.
A download that fails removes what it unpacked, so the build starts cold.
Any answer but 200 or 404, such as a refused credential, fails the step.

## save

It archives the directory and uploads it as the archive of `GITHUB_SHA` with `If-None-Match: *`, unless the bucket has that archive already or `MBX_REMOTE_MODE` is `read-only`.
A `412` response from a concurrent save is treated as already saved.
Run it only with read-write credentials, fetched after the build passed.
An archive above 4.9 GiB, under R2's limit for one upload, is not saved, with a warning.

## Inputs

| Action | Input | Default | Meaning |
|:--|:--|:--|:--|
| both | `path` | required | The directory, relative to the workspace |
| both | `scope` | required | What the archive depends on besides the commit; letters, digits, `.`, `-` and `_` |
| restore | `depth` | `50` | How many commits to search, HEAD first |

## Outputs

| Action | Output | Meaning |
|:--|:--|:--|
| restore | `commit` | The commit whose archive was restored; empty on a miss |
| restore | `distance` | How many first parents lie between HEAD and that commit |
| save | `saved` | `true` when the step uploaded an archive |

## Needs

- The credentials of the [r2-credentials](../r2-credentials/README.md) action, run earlier in the job.
- A checkout with `depth` commits of history.
- `curl` with `--aws-sigv4`, `tar` and `zstd` on the runner, as the GitHub-hosted images have.
