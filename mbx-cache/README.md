# mbx-cache action

Sets up [mbx](https://mr-boxington.jdx.dev) with the organization's remote cache, an R2 bucket.
The release mirror signs short-lived credentials for it, scoped to the calling repository.
Use it in place of `jdx/mr-boxington-action`.

```yaml
permissions:
  contents: read
  id-token: write
steps:
  - uses: victor-software-house/actions/mbx-cache@<commit> # main, <date>
    with:
      endpoint: ${{ secrets.RELEASE_MIRROR_URL }}
      key: ${{ secrets.RELEASE_MIRROR_CI_KEY }}
      ttl-minutes: 120
```

## Steps

1. The [r2-credentials](../r2-credentials/README.md) action exchanges the job's OIDC token at `<endpoint>/mbx/credentials` for credentials to the repository's own prefix in the bucket.
   They are read-write only on a default-branch `push` or `merge_group` run, and read-only on every other event.
2. It exports `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` and the `MBX_REMOTE_*` settings for later steps.
   With `read-write` it also exports `MBX_REMOTE_TRUST_WRITES=true`.
   Otherwise mbx narrows `merge_group` runs to read-only while `GITHUB_REF_PROTECTED` is false.
3. On GitHub-hosted runners, if `MBX_GC_MAX_SIZE` is unset, the action exports `MBX_GC_MAX_SIZE=16GiB` so `mbx`'s speculative remote prefetch ceiling (`gc.max_size / 2`) reaches 8 GiB instead of tripping the 2.5 GiB small-disk floor. Self-hosted runners and explicit caller values are left untouched.
4. `victor-software-house/mr-boxington-action` runs with `summary: off`, `savings: off`, and `empty-volume-fallback: false`.
   With credentials it configures `backend: remote` from those variables and runs `mbx doctor`; without them it configures `backend: local` without falling back to the GitHub Actions cache.

mbx comes from the releases of `victor-software-house/mr-boxington`.
Its S3 backend defaults blobs to zstd level 3 (`Content-Encoding: zstd`) under canonical layout `v1`, probes with `HEAD` before compressing or sending create-only writes so existing objects cost zero Class A writes, and renews lifecycle age after 24 hours.

A job with no OIDC token, an empty `endpoint`, or no complete answer from the mirror gets a warning, and mbx builds with its local store only.
A fork's pull request gets neither secret nor OIDC token, so it builds locally.

The credentials cannot be renewed, so `ttl-minutes` must outlast the job.
mbx reads only `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and `AWS_SESSION_TOKEN`, so the action replaces any AWS credentials an earlier step set.
Run it after the job's AWS steps, or in a job of its own.
Every later step of the job can read them; they reach only the repository's own prefix and expire.

## Inputs

| Input | Default | Meaning |
|:--|:--|:--|
| `endpoint` | required | The release mirror's address, from an organization secret; empty builds locally |
| `key` | empty | The key in the user name of the job's mirror login |
| `ttl-minutes` | required | How long the credentials last, from 10 to 360 |
| `generation` | empty | Optional cache generation appended after the repository id; a new one starts an empty namespace |
| `version` | `2.6.1-vsh.1` | The `victor-software-house/mr-boxington` release mr-boxington-action installs; an upstream mbx version names no release there |
