# r2-credentials action

Requests short-lived credentials to the organization's build cache, an R2 bucket, from the release mirror over `edge-relay` mTLS.
The credentials reach only the calling repository's prefix in the bucket.
The [mbx-cache](../mbx-cache/README.md) and [build-cache](../build-cache/README.md) actions read them.
No mirror secrets are required:

```yaml
permissions:
  contents: read
  id-token: write
steps:
  - id: credentials
    uses: victor-software-house/actions/r2-credentials@<commit> # main, <date>
    with:
      ttl-minutes: 60
```

## Steps

1. When `drop` is not `true`, `endpoint` is non-empty, `ACTIONS_ID_TOKEN_REQUEST_URL` is set, and `EDGE_RELAY_ACTIVE` is not `1`, the action starts `victor-software-house/edge-relay` for `endpoint` (`https://releases.vsh.dev` by default).
   It then exports `EDGE_RELAY_ACTIVE=1`, `EDGE_RELAY_HOSTS`, and a runner-readable `NODE_EXTRA_CA_CERTS` path (merging any existing readable PEM file into a bundle).
2. When `EDGE_RELAY_ACTIVE` is `1` and `EDGE_RELAY_HOSTS` includes `endpoint`'s host, the action posts `ttl_minutes` (and optional `generation`) to `<endpoint>/mbx/credentials` over mTLS with no `Authorization` header.
3. The mirror answers credentials for the repository's own prefix in the bucket.
   They are read-write only on a default-branch `push` or `merge_group` run, and read-only on every other event.
4. The action masks the credentials and bucket endpoints (leaving the public cache namespace unmasked), then exports `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` and the `MBX_REMOTE_*` settings for later steps.
   When the granted mode is `read-write`, it also exports `MBX_REMOTE_TRUST_WRITES=true`.
   Otherwise mbx narrows `merge_group` runs to read-only while `GITHUB_REF_PROTECTED` is false.
5. It sets the `mode` output to the granted mode.

A job with no OIDC token, an empty `endpoint`, an inactive relay, or no complete answer from the mirror gets a warning, an empty `mode` and no credentials, and the step passes.
A fork's pull request gets no OIDC token, so it runs without remote credentials.

The credentials cannot be renewed, so `ttl-minutes` must outlast the steps that use them.
The action replaces any AWS credentials an earlier step set, so run it after the job's AWS steps, or in a job of its own.
Every later step of the job can read them; they reach only the repository's own prefix and expire.

## Drop

With `drop: true`, the action clears every variable an earlier call exported, and asks the mirror nothing.
Run a build after a drop, and call the action again after the build to save.
The build's environment then has no credentials, so a dependency's build plugin does not get them by reading it.

A drop is not isolation.
`edge-relay` and the job's OIDC request variables stay until the job ends, so a later step can still ask the mirror itself, and it can rewrite the files of the actions that run after it.
Code that must never reach the bucket runs in a job without `id-token: write`.

## Inputs

| Input | Default | Meaning |
|:--|:--|:--|
| `endpoint` | `https://releases.vsh.dev` | Base URL of the edge issuer for the release mirror; set to empty to skip remote credentials |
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
