# A workflow that runs mise loads the ci profile. A repository's .miserc.toml
# makes dev the default profile for local work, which adds mise.dev.toml's
# local-only tools (the git hooks and their scanners); a runner without
# MISE_ENV=ci would install them on every job.
package workflow_mise_env

import data.workflow_lib as lib

# Upstream mise-action, the organization's fork, and the organization's mise
# action which wraps it.
mise_action_prefixes := {
	"jdx/mise-action@",
	"victor-software-house/mise-action@",
	"victor-software-house/actions/mise@",
}

runs_mise_action(step) if {
	strings.any_prefix_match(lower(object.get(step, "uses", "")), mise_action_prefixes)
}

runs_mise(step) if runs_mise_action(step)

# Any step whose script names the word mise runs it, wherever it stands: after
# a shell keyword, a wrapper and its flags, a quote, a backtick or a path. A
# shell script cannot be parsed reliably here, so the rule errs toward finding:
# a step that only names a mise folder, such as rm -rf ~/.cache/mise, is found
# too, and MISE_ENV: ci costs it nothing. mise.lock, mise.toml, mise-tasks/,
# .mise/, mise_env and MISE_ENV are other words.
runs_mise(step) if regex.match(`(^|[^\w.-])mise($|[^\w.-])`, object.get(step, "run", ""))

# The accepted profiles (defaults.yaml): each alone, or first among several,
# such as ci,release.
profiles := lib.param("mise_env", "profiles")

profile_prefixes := {$"{profile}," | some profile in profiles}

accepted(value) if value in profiles

accepted(value) if strings.any_prefix_match(value, profile_prefixes)

# An expression resolves at run time, such as a reusable workflow's
# MISE_ENV: ${{ inputs.mise-env }}, so it is not checked here, as the labels
# rule leaves expressions alone.
accepted(value) if contains(value, "${{")

# A workflow the exempt parameter names may also set the values it lists.
accepted(value) if {
	some entry in lib.param("mise_env", "exempt")
	entry.file == data.conftest.file.name
	value in entry.profiles
}

# GitHub resolves an env key from the step, then the job, then the workflow,
# so only the nearest MISE_ENV counts: a step that sets dev under a workflow
# that sets ci loads dev.
effective(job, step) := object.get(step, ["env", "MISE_ENV"], object.get(job, ["env", "MISE_ENV"], object.get(lib.workflow, ["env", "MISE_ENV"], "")))

finding contains {
	"msg": $"job {name}, step {i + 1} runs mise without MISE_ENV={concat(" or ", profiles)} in its own, its job's or the workflow's env",
	"job": name,
	"step": step,
} if {
	some name, job in lib.jobs
	some i, step in lib.job_steps(job)
	runs_mise(step)
	not accepted(effective(job, step))
}

# A mise-action step's with.mise_env overrides any env.MISE_ENV for the step
# and every later step in the job. GitHub Actions treats input names
# case-insensitively, so match any casing of mise_env.
finding contains {
	"msg": $"job {name}, step {i + 1} passes mise_env {value}; pass {concat(" or ", profiles)}",
	"job": name,
	"step": step,
} if {
	some name, job in lib.jobs
	some i, step in lib.job_steps(job)
	runs_mise_action(step)
	some key, value in object.get(step, "with", {})
	lower(key) == "mise_env"
	value != null
	rendered := trim_space($"{value}")
	rendered != ""
	not accepted(rendered)
}

# A job that calls a reusable workflow and passes it a mise-env input, as
# verctl's release workflow takes, hands that workflow its MISE_ENV.
finding contains {
	"msg": $"job {name} passes mise-env {value} to a reusable workflow; pass {concat(" or ", profiles)}",
	"job": name,
} if {
	some name, job in lib.jobs
	"uses" in object.keys(job)

	# A key with no value passes an empty input, which falls back to dev too.
	"mise-env" in object.keys(object.get(job, "with", {}))
	value := object.get(job, ["with", "mise-env"], "")
	not accepted($"{value}")
}

# A run script overrides every env: map above it when it assigns MISE_ENV
# inline or writes it to $GITHUB_ENV, passes mise -E or --env, or unsets
# MISE_ENV or clears the environment, which falls back to .miserc.toml's dev.
# Backslash line continuations are joined first, so a command split over
# lines reads as one. OPA's RE2 has no lookahead, so each value is matched
# and then checked.
inline_values(run) := [m[2] | some m in regex.find_all_string_submatch_n(`(^|[^A-Za-z0-9_])MISE_ENV=["']?([^\s"';&|)]*)`, run, -1)]

# A mise command's words, mise named by any path as runs_mise reads it, up to
# the end of the command or a bare --, after which the words belong to the
# program mise starts, as in mise exec -- grep -E foo.
mise_words(run) := [m[2] | some m in regex.find_all_string_submatch_n(`(^|[^\w.-])mise["']?((?:[ \t]+(?:--[^\s;&|]+|-(?:[^\s;&|-][^\s;&|]*)?|[^\s;&|-][^\s;&|]*))*)`, run, -1)]

# Every -E or --env among them, also at the end of a short-flag group such as
# -qE, and also one a task's own arguments carry, as in
# mise run deploy --env prod: the rule errs toward finding, and a step
# exception covers such a step.
flag_values(run) := [m[1] |
	some words in mise_words(run)
	some m in regex.find_all_string_submatch_n(`(?:^|\s)(?:-[A-Za-z]*E(?:=|\s+)?|--env(?:=|\s+))["']?([^\s"';&|]*)`, words, -1)
]

unsets(run) if regex.match(`(^|[\s;&|(])unset\s(?:[^;&|\n]*\s)?MISE_ENV([\s;&|]|$)|(^|\s)(?:-u\s*|--unset[\s=]+)MISE_ENV([\s;&|]|$)`, run)

# env -i, env - and env --ignore-environment start a program with an empty
# environment, so MISE_ENV is gone too, unless env assigns it again among
# the NAME=VALUE words right after its flags, as in
# env -i MISE_ENV=ci mise install; inline_values checks that value. An
# assignment among the started program's arguments does not count.
unsets(run) if {
	some m in regex.find_all_string_submatch_n(`(?:^|[\s;&|(])env(?:\s+-[^\s]*(?:\s+[^\s-][^\s]*)?)*\s+(?:-i|--ignore-environment|-)((?:[ \t]+(?:"[A-Za-z_][A-Za-z0-9_]*=[^"]*"|'[A-Za-z_][A-Za-z0-9_]*=[^']*'|[A-Za-z_][A-Za-z0-9_]*=(?:"[^"]*"|'[^']*'|[^\s;&|)"']+)*))*)(?:[\s;&|)]|$)`, run, -1)
	not regex.match(`(^|\s)["']?MISE_ENV=`, m[1])
}

finding contains {
	"msg": $"job {name}, step {i + 1} sets MISE_ENV={value} in its run script",
	"job": name,
	"step": step,
} if {
	some name, job in lib.jobs
	some i, step in lib.job_steps(job)
	some value in inline_values(lib.script(step))
	not accepted(value)
}

finding contains {
	"msg": $"job {name}, step {i + 1} runs mise --env {value}",
	"job": name,
	"step": step,
} if {
	some name, job in lib.jobs
	some i, step in lib.job_steps(job)
	some value in flag_values(lib.script(step))
	not accepted(value)
}

finding contains {
	"msg": $"job {name}, step {i + 1} unsets MISE_ENV in its run script",
	"job": name,
	"step": step,
} if {
	some name, job in lib.jobs
	some i, step in lib.job_steps(job)
	unsets(lib.script(step))
}

deny_mise_env contains msg if some msg in lib.deny_all("mise_env", finding)

warn_mise_env contains msg if some msg in lib.warned("mise_env", finding)
