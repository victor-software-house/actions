# r2-credentials action

Exchanges the job's OIDC token at the release mirror for short-lived credentials to the organization's build cache, an R2 bucket.
The credentials reach only the calling repository's prefix in the bucket.
The [mbx-cache](../mbx-cache/README.md) and [build-cache](../build-cache/README.md) actions read them.

```yaml
permissions:
  contents: read
  id-token: write
steps:
  - id: credentials
    uses: victor-software-house/actions/r2-credentials@<commit> # main, <date>
    with:
      endpoint: ${{ secrets.RELEASE_MIRROR_URL }}
      key: ${{ secrets.RELEASE_MIRROR_CI_KEY }}
      ttl-minutes: 60
```

## Steps

1. The action requests the job's OIDC token for `<endpoint>/mbx/credentials` and posts it there.
   With `key`, it sends the token as the password of the user name `ci.<key>`, which the mirror's edge rule admits.
2. The mirror answers credentials for the repository's own prefix in the bucket.
   They are read-write only on a default-branch `push` or `merge_group` run, and read-only on every other event.
3. The action masks the credentials and bucket endpoints (leaving the public cache namespace unmasked), then exports `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` and the `MBX_REMOTE_*` settings for later steps.
   When the granted mode is `read-write`, it also exports `MBX_REMOTE_TRUST_WRITES=true`.
   Otherwise mbx narrows `merge_group` runs to read-only while `GITHUB_REF_PROTECTED` is false.
4. It sets the `mode` output to the granted mode.

A job with no OIDC token, an empty `endpoint`, or no complete answer from the mirror gets a warning, an empty `mode` and no credentials, and the step passes.
A fork's pull request gets neither secret nor OIDC token.

The credentials cannot be renewed, so `ttl-minutes` must outlast the steps that use them.
The action replaces any AWS credentials an earlier step set, so run it after the job's AWS steps, or in a job of its own.
Every later step of the job can read them; they reach only the repository's own prefix and expire.

## Drop

With `drop: true`, the action clears every variable an earlier call exported, and asks the mirror nothing.
Run a build after a drop, and call the action again after the build to save.
The build's environment then has no credentials, so a dependency's build plugin does not get them by reading it.

A drop is not isolation.
The job's OIDC request variables stay, so a later step can still ask the mirror itself, and it can rewrite the files of the actions that run after it.
Code that must never reach the bucket runs in a job without `id-token: write`.

## Inputs

| Input | Default | Meaning |
|:--|:--|:--|
| `endpoint` | empty | The release mirror's address, from an organization secret; empty exports no credentials |
| `key` | empty | The key in the user name of the job's mirror login |
| `ttl-minutes` | empty | How long the credentials last, from 10 to 360; needed unless `drop` is `true` |
| `generation` | empty | Optional cache generation appended after the repository id; a new one starts an empty namespace |
| `drop` | `false` | `true` clears the credentials an earlier call exported |

## Outputs

| Output | Meaning |
|:--|:--|
| `mode` | `read-write` or `read-only`; empty when the job got no credentials |

## Needs

- `id-token: write`.
- `curl` and `jq` on the runner, as the GitHub-hosted images have.
