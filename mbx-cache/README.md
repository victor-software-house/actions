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

The composite action forwards its inputs to `victor-software-house/mr-boxington-action` with `remote-credentials-broker: "true"`, `summary: off`, and `savings: off`:

1. The action requests the job's OIDC token for `<endpoint>/mbx/credentials` and posts it there.
   With `key`, it sends the token as the password of the user name `ci.<key>`, which the mirror's edge rule admits.
2. The mirror answers credentials for the repository's own prefix in the bucket.
   They are read-write only on a default-branch `push` or `merge_group` run, and read-only on every other event.
3. The action masks every value of the answer, then exports `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` and the `MBX_REMOTE_*` settings for later steps.
   When the granted mode is `read-write`, it also exports `MBX_REMOTE_TRUST_WRITES=true`.
   Otherwise mbx narrows `merge_group` runs to read-only while `GITHUB_REF_PROTECTED` is false.
4. It configures `backend: remote` and runs `mbx doctor`.

mbx comes from the releases of `victor-software-house/mr-boxington`.
Its S3 backend stores each blob as a zstd frame, about a quarter of the raw size, and decompresses it while downloading.
Before each write it sends a `HEAD`, and skips objects the bucket already holds.
These objects use key layout `v2`, which upstream mbx releases do not read.

A job with no OIDC token, an empty `endpoint`, or no answer from the mirror gets a warning, and mbx builds with its local store only.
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
| `generation` | `v1` | The cache generation; a new one starts an empty namespace |
| `version` | `1.32.1-vsh.1` | The `victor-software-house/mr-boxington` release mr-boxington-action installs; an upstream mbx version names no release there |
