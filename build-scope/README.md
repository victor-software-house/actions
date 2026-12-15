# build-scope action

Classifies a pull request or merge group as `docs`, `version`, or `code` so documentation-only changes and pure release version bumps skip redundant builds.

```yaml
changes:
  name: Changes
  if: ${{ github.event_name == 'pull_request' || github.event_name == 'merge_group' }}
  runs-on: ubuntu-26.04
  permissions:
    contents: read
    pull-requests: read
  outputs:
    scope: ${{ steps.scope.outputs.scope }}
    build: ${{ steps.scope.outputs.build }}
  steps:
    - uses: actions/checkout@<commit> # <version>
      with:
        persist-credentials: false
        fetch-depth: ${{ github.event_name == 'merge_group' && '0' || '2' }}
    - id: scope
      uses: victor-software-house/actions/build-scope@<commit> # main, <date>
      with:
        rust: true
        published: true
```

## Inputs

| Input | Default | Effect |
|:--|:--|:--|
| `go` | `false` | `true` makes a documentation file a code input when a Go source names it or may embed it |
| `swift` | `false` | `true` makes a documentation file a code input when a Swift source names it |
| `rust` | `false` | `true` makes a documentation file a code input when a Rust source names it |
| `bun` | `false` | `true` makes a documentation file a code input when a TypeScript or JavaScript source names it |
| `published` | `false` | `true` with `rust` keeps packaged documentation (`README.md`, `THIRD-PARTY-NOTICES.md`, `CHANGELOG.md`, and files named in `Cargo.toml`) as code inputs |

## Outputs

| Output | Values | Meaning |
|:--|:--|:--|
| `scope` | `docs`, `version`, `code` | The narrowest check tier required by the diff |
| `build` | `true`, `false` | `true` when `scope` is `code`, else `false` |

### Rules

- **`docs`**: every changed path is documentation (`*.md`, `docs/**`, `openspec/**`, `tasks.yaml`, `.changeset/*.md`) and no enabled source or published manifest reads it.
- **`version`**: every changed path is release version metadata (`.changeset/*.md`, `CHANGELOG.md`, `**/CHANGELOG.md`, `Cargo.toml`, `**/Cargo.toml`, `Cargo.lock`, `**/Cargo.lock`, `package.json`, `**/package.json`, `bun.lock`, `VERSION`, `project.yml`, `**/project.yml`) and every changed manifest or lockfile alters only local package versions.
  A `VERSION` file may change only its version number, and an XcodeGen `project.yml` only its `MARKETING_VERSION` value.
  On `pull_request`, the branch must also be a same-repository `verctl/release/<default>` branch targeting the default branch.
  External dependency bumps, added or deleted manifests, and served files outside that list stay `code`.
- **`code`**: everything else, including non-PR and non-merge-group events such as `push` or `workflow_dispatch`.
- An input other than `true` or `false` fails the step.

## Needs

- A checkout of the repository, since sources are searched with `git grep` and manifest diffs are inspected with `git diff`.
  Pass `fetch-depth: 2` on `pull_request` (so `HEAD^1` exists for manifest diffs) and `fetch-depth: 0` on `merge_group`.
- `pull-requests: read`, for the path filter on a pull request.
- `jq` and `awk` on the runner, as the GitHub-hosted images have.
