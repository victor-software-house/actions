# Workflow policy

One Rego package per rule, which conftest runs over a repository's workflows.
A repository picks the rules it runs.

## Rules

| Package | Requires |
|:--|:--|
| `workflow_drafts` | Draft pull requests run no jobs |
| `workflow_concurrency` | A new push cancels the run it replaces |
| `workflow_labels` | Every runner label is known |
| `workflow_permissions` | The top-level token is read-only |
| `workflow_pins` | Every `uses:` names a full commit SHA and a version comment |
| `workflow_mise_env` | Every step that runs mise loads the `ci` profile |
| `workflow_scripts` | Every step runs one command, and its logic lives in a mise task or the tool |
| `workflow_macos_signing` | macOS jobs and composite actions ban ad-hoc signing and Intel targets, and jobs wrap signing or notarization with `actions/macos-signing` |
| `workflow_mise_pins` | Every literal mise version in workflows and composite actions matches `mise.toml` `min_version` |
| `mise_task_layout` | Mise configs and tasks follow the unified layout with no nested `mise run/x/exec` or `&&` chains |

### workflow_drafts

A workflow on `pull_request` lists `opened`, `synchronize`, `reopened` and `ready_for_review`.
Each job skips drafts with `if: ${{ !github.event.pull_request.draft }}`, or needs a job that does.

### workflow_concurrency

A workflow on `pull_request` groups runs by `${{ github.event.pull_request.number || github.ref_name }}`.
The group may end with `${{ github.event.pull_request.draft && '-draft' || '' }}`, so a draft run never cancels the ready one.

A workflow that also runs on `merge_group` may end its group with the queue expression.
That expression gives every merge queue entry one group per base branch, so a newer entry cancels the runs below it.
The queue merges on the head entry's result alone, and that commit contains every entry below it.

Outside the queue the expression gives the pull request group.
It cancels the run a new push replaces, always or for pull request runs only.

### workflow_labels

Every `runs-on` label is a standard GitHub-hosted runner, or one `.github/arbitre.yaml` lists.
So is every `runner` or `*-runner` input to a reusable workflow.
Ubuntu is `ubuntu-26.04` or `ubuntu-26.04-arm`.
`ubuntu-latest` still means 24.04, so it and every older Ubuntu label are refused, and the message names `ubuntu-26.04`.

### workflow_permissions

The top-level `permissions` map each scope to `read` or `none`.
A job that writes maps its own scopes.

### workflow_pins

Every `uses:` names a full commit SHA and a version comment, `# v1.2.3`, a semver prerelease such as `# v1.2.3-rc.1`, or `# main, <date>`.

### workflow_mise_env

Every step that runs mise loads the `ci` profile, so a runner never installs the tools of `mise.dev.toml`.
A step runs mise when it uses `jdx/mise-action`, the organization's fork or `mise` action, or names `mise` in its script.

- The nearest `MISE_ENV` decides: the step's, else the job's, else the workflow's.
  It is `ci`, or starts with `ci,`.
- A non-empty `with.mise_env` on a mise action step must also name an accepted profile.
- A run script may not override it: no inline `MISE_ENV=` or `$GITHUB_ENV` assignment, no `mise -E` or `--env`, no unset.
- `secrets.yml`, the credential scan, may set `dev` (or legacy `dev,hooks`).

### workflow_scripts

A step's `run` is one command, such as `mise run test`, with its settings in `env:`.
The rule counts the command lines of each step in a job's `steps`.
Comment lines and blank lines do not count, and a command continued with a trailing backslash counts once.
As in the shell, a comment line never continues, and a continuation that reaches a comment line ends there.
A script of more lines fails, with its job and step in the message.

The rule is named for scripts, because `workflow_run` is a GitHub Actions trigger.
It reads workflow jobs only; a composite action's steps are not checked.

#### Moving a script into a mise task

The script moves into the repository's `mise.toml`, and the step runs the task:

```toml
[tasks.smoke]
description = "The built binary starts and prints its version"
run = "./target/release/tool --version"
```

```yaml
- run: mise run smoke
  env:
    TOOL_LOG: debug
```

- A task of one command goes inline in `mise.toml`.
  A longer script becomes a file task, such as `mise-tasks/smoke.sh`, which mise runs as `smoke`.
- A plain sequence of commands is a `run` list in one task, and anything more structured is tasks joined by `depends`.
- Values the script read from expressions, such as `${{ inputs.target }}`, reach the task through the step's `env:`.

A reusable workflow runs in the caller's checkout, so its own repository's mise tasks are not there:

- Logic the tool can own moves into the tool, and is tested there.
- A check or a value that every job needs runs once in the first job, and later jobs read it from that job's outputs in `env:`.
- A setting that must act before mise loads the caller's config is computed once in the first job and passed on the same way.

A step that cannot be one command yet takes a step exception that names its job, its step and a reason.

### workflow_macos_signing

Checks macOS signing and architecture rules on workflows and composite actions:

- Rejects ad-hoc `codesign` identities (`-s -`, `-s-`, `-fs -`, `-fs-`, `--sign -`, `--sign=-`) and `CODE_SIGN_IDENTITY=-`.
- Rejects Intel macOS runners (`macos-13`, `macos-*-intel`, `macos-*-large`; `-xlarge` is `arm64`) and `x86_64-apple-darwin` target triples.
- Requires signing or notarization jobs to declare an `environment`, run `victor-software-house/actions/macos-signing@<sha>` first, and run `victor-software-house/actions/macos-signing/delete@<sha>` under `if: always()`.
- Exempts read-only checks (`codesign --verify`, `codesign -d`, `codesign --display`).

### workflow_mise_pins

Checks that every literal mise version in workflows and composite actions matches `min_version` in `mise.toml`:

- `victor-software-house/actions/mise@*` `with.version` in workflow or composite steps;
- `with.mise-version` on reusable workflow job calls;
- `workflow_call.inputs.mise-version.default`.

`policy/texts.sh` emits `mise_toml_present` and `mise_min_version` alongside `workflow_texts`.
When `mise.toml` is absent the rule passes; when `mise.toml` exists without a string `min_version` it fails.

### mise_task_layout

Checks `mise.toml`, `mise.*.toml`, `.config/mise/conf.d/*.toml`, `mise-tasks/**/*.toml`, and executable scripts under `mise-tasks/` with `conftest test --combine --namespace mise_task_layout`:

- Executable scripts under `mise-tasks/` contain at least two command lines; shorter tasks live in `mise-tasks/<group>.toml` or `.config/mise/conf.d/<group>.toml`.
- TOML `run` strings contain no multi-line inline scripts, shebangs, or `&&` chains.
- TOML tasks and executable `mise-tasks/` scripts invoke no nested `mise run`, `mise x`, or `mise exec`; compose tasks with `depends` or structured `run = [{ task = "..." }]` steps, or mark an intentional probe script with `# allow-nested-mise`.
- `.config/mise/conf.d/` uses grouped domain files (`lint.toml`, `hooks.toml`, `specs.toml`, `template.toml`) instead of flat prefixed files.
- No `tools` declarations appear in `mise-tasks/` files or env-scoped `conf.d/*.<env>.toml` files.
- TOML tasks do not invoke scripts under `mise-tasks/` via a shell, interpreter, or path; place file tasks at their namespace path or compose with `run = [{ task = "..." }]`.
- TOML `run` strings do not use deprecated Tera `arg()`, `option()`, or `flag()` macros; declare arguments with `usage` or `#USAGE` specs.
- TOML `run` strings do not set `MISE_ENV=` inline.
- TOML `run` strings do not invoke script files (`.sh`, `.bash`, `.zsh`, `.nu`, `.py`, `.rb`) through a shell, interpreter, or direct path; set `file = "<path>"` on the task instead.
- Executable scripts under `mise-tasks/` do not repeat their extension in the file name (such as `nu.nu`); place them at `<ext>/_default.<ext>` to keep the same task name.

Run `policy/mise-scripts.sh` from the repository root to pass tracked executable scripts as YAML `--data`.

## Usage

A repository needs no copy.
conftest pulls the policy by commit into the git directory and runs the chosen namespaces:

```sh
policy=$(git rev-parse --git-path workflow-policy)
texts=$(git rev-parse --git-path workflow-texts.yaml)
conftest pull --absolute-paths -p "$policy" 'git::https://github.com/victor-software-house/actions.git//policy?ref=<commit>'
sh "$policy/texts.sh" >"$texts"
git ls-files -z ':(glob).github/workflows/*.yml' ':(glob).github/workflows/*.yaml' |
  xargs -0 -r conftest test -p "$policy" -p .github/workflow-policy \
  --data "$policy/defaults.yaml" --data "$texts" \
  --data .github/workflow-policy/config.yaml --data .github/arbitre.yaml \
  --namespace workflow_drafts --namespace workflow_pins
```

- `--absolute-paths` keeps the path whole.
  A linked worktree's git directory is absolute, and conftest would otherwise read it as relative.
- The run takes as data the policy's `defaults.yaml`, the workflows' text, the repository's config and its `arbitre.yaml`.

### Workflow text

`workflow_lib` contains what the rules share.
conftest parses each workflow as YAML, which drops its comments.
So the pins rule reads each file's text from data instead.
`policy/texts.sh`, run from the repository root, writes every workflow's text as YAML under `workflow_texts`.
The pins rule fails when that data is not loaded.

conftest's own ignore parser cannot do this job.
It stops with a panic on any line that ends in a backslash, such as a continued shell command.

## Configuration

Every value a rule compares against is a parameter in `policy/defaults.yaml`, under `workflow_policy_defaults.<rule>.<name>`:

- the draft types and condition;
- the accepted concurrency group endings and `cancel-in-progress` values;
- the hosted and other accepted runner labels, and the Ubuntu labels refused by name;
- the allowed top-level permission levels;
- the pin pattern;
- the accepted mise profiles, and the workflows exempt from them;
- the most command lines a step's `run` may contain.

A repository replaces one under `workflow_policy.<rule>.<name>` in `.github/workflow-policy/config.yaml`.
The value replaces the default whole, so a list is restated in full.
A rule fails when the defaults are not loaded, instead of passing everything.

### Exceptions

The same file contains the repository's exceptions:

```yaml
workflow_policy:
  mise_env:
    profiles: [ci, release]
  labels:
    allowed: [corp-runner-large]
  exceptions:
    - rule: permissions
      file: release.yml
      reason: publishes the release with the workflow token
    - rule: mise_env
      file: ci.yml
      job: bench
      step: probe
      reason: measures the dev profile's install
```

- Each entry names the rule, the workflow file and a reason.
  An entry with no reason excepts nothing.
- An entry may name a job, and within that job a step by its `id` or `name`.
  A step without its job covers nothing.
- An entry with no job covers the whole file.
- An entry with a job covers only what the rule reports for that job, never a finding about the whole file.
- The pins rule reads lines, so it takes file entries only.
- An excepted finding is reported as a warning that names the reason.

### Repository rules

A repository adds rules as Rego packages beside its config, in `.github/workflow-policy/`.
It names each with another `--namespace`.
They may import `data.workflow_lib` for the parsed workflow, `param` and the exceptions.
