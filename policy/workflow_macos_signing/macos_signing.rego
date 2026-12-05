# macOS signing and architecture policy for workflows. Rejects ad-hoc
# codesign identities, Intel macOS runners and target triples, and unmanaged
# signing or notarization steps that omit actions/macos-signing, a named
# environment, or always() keychain cleanup.
package workflow_macos_signing

import data.workflow_lib as lib

# Match codesign command segments up to shell operators so arguments from
# later commands on the same line do not match codesign flags.
codesign_commands(run) := [m[1] |
	some m in regex.find_all_string_submatch_n(`(?:^|[\s;&|(\x60"'])(?:[^\s;&|(]*/)?codesign["']?\b([^;&|\n)]*)`, run, -1)
]

# Ad-hoc signing: codesign with identity `-` via -s -, -s-, short flag
# clusters ending in s (-fs -, -fs-), --sign -, or --sign=-.
adhoc_codesign(run) if {
	some args in codesign_commands(run)
	regex.match(`(?:\s|^)(?:-[A-Za-z]*s\s*["']?-["']?|--sign(?:\s+|=)["']?-["']?)(?:\s|$)`, args)
}

adhoc_env_value(value) if trim_space($"{value}") == "-"

adhoc_inline_env(run) if {
	regex.match(`(^|[^A-Za-z0-9_])CODE_SIGN_IDENTITY=["']?-["']?(\s|[;&|)]|$)`, run)
}

# Signing or notarization operations that require actions/macos-signing.
# Read-only codesign --verify, -v, -d, and --display are excluded.
signs_with_codesign(run) if {
	some args in codesign_commands(run)
	regex.match(`(?:\s|^)(?:-[A-Za-z]*s|--sign(?:\s|=))`, args)
}

signs_or_notarizes(run) if signs_with_codesign(run)

signs_or_notarizes(run) if regex.match(`(?:^|[\s;&|(])(?:[^\s;&|(]*\/)?(?:productbuild|pkgbuild)\b[^;&|\n)]*(?:\s--sign(?:\s|=))`, run)

signs_or_notarizes(run) if regex.match(`(?:^|[\s;&|(])(?:[^\s;&|(]*\/)?notarytool\s+submit\b`, run)

signs_or_notarizes(run) if regex.match(`(?:^|[\s;&|(])(?:[^\s;&|(]*\/)?xcodebuild\b[^;&|\n)]*(?:\s-exportArchive\b)`, run)

intel_runner_pattern := lib.param("macos_signing", "intel_runner_pattern")

intel_target_pattern := lib.param("macos_signing", "intel_target_pattern")

signing_action := lib.param("macos_signing", "signing_action")

cleanup_action := lib.param("macos_signing", "cleanup_action")

# Scopes collect every step, env map, and with map across workflows, jobs, and
# composite actions alongside the label prefix and exception metadata each needs.
step_scopes contains {"prefix": $"job {name}, step {i + 1}", "step": step, "meta": {"job": name, "step": step}} if {
	some name, job in lib.jobs
	some i, step in lib.job_steps(job)
}

step_scopes contains {"prefix": $"composite step {i + 1}", "step": step, "meta": {"step": step}} if {
	some i, step in lib.composite_steps
}

env_scopes contains {"prefix": "workflow", "env": object.get(lib.workflow, "env", {}), "meta": {}}

env_scopes contains {"prefix": $"job {name}", "env": object.get(job, "env", {}), "meta": {"job": name}} if {
	some name, job in lib.jobs
}

env_scopes contains {"prefix": scope.prefix, "env": object.get(scope.step, "env", {}), "meta": scope.meta} if {
	some scope in step_scopes
}

with_scopes contains {"prefix": $"job {name}", "with": object.get(job, "with", {}), "meta": {"job": name}} if {
	some name, job in lib.jobs
}

with_scopes contains {"prefix": scope.prefix, "with": object.get(scope.step, "with", {}), "meta": scope.meta} if {
	some scope in step_scopes
}

# --- Rule 1: Ad-hoc signing ---

finding contains object.union(scope.meta, {"msg": $"{scope.prefix} uses ad-hoc codesign identity '-'; use Developer ID signing"}) if {
	some scope in step_scopes
	adhoc_codesign(lib.script(scope.step))
}

finding contains object.union(scope.meta, {"msg": $"{scope.prefix} sets CODE_SIGN_IDENTITY=-; use Developer ID signing"}) if {
	some scope in step_scopes
	adhoc_inline_env(lib.script(scope.step))
}

finding contains object.union(scope.meta, {"msg": $"{scope.prefix} sets CODE_SIGN_IDENTITY=- in env; use Developer ID signing"}) if {
	some scope in env_scopes
	value := object.get(scope.env, "CODE_SIGN_IDENTITY", null)
	value != null
	adhoc_env_value(value)
}

# --- Rule 2: Intel macOS runners and target triples ---

matrix_without_exclude(job) := object.remove(object.get(job, ["strategy", "matrix"], {}), ["exclude"])

finding contains {"msg": $"job {name} uses Intel macOS runner {label}; macOS builds must target arm64", "job": name} if {
	some name, job in lib.jobs
	some label in lib.job_labels(job)
	regex.match(intel_runner_pattern, label)
}

finding contains {"msg": $"job {name} matrix includes Intel macOS runner {value}; macOS builds must target arm64", "job": name} if {
	some name, job in lib.jobs
	some _, value in walk(matrix_without_exclude(job))
	is_string(value)
	regex.match(intel_runner_pattern, value)
}

finding contains {"msg": $"job {name} matrix includes Intel target x86_64-apple-darwin; macOS builds must target arm64", "job": name} if {
	some name, job in lib.jobs
	some _, value in walk(matrix_without_exclude(job))
	is_string(value)
	regex.match(intel_target_pattern, value)
}

finding contains object.union(scope.meta, {"msg": $"{scope.prefix} references Intel target x86_64-apple-darwin; macOS builds must target arm64"}) if {
	some scope in step_scopes
	regex.match(intel_target_pattern, lib.script(scope.step))
}

finding contains object.union(scope.meta, {"msg": $"{scope.prefix} with input references Intel target x86_64-apple-darwin; macOS builds must target arm64"}) if {
	some scope in with_scopes
	some _, value in walk(scope["with"])
	is_string(value)
	regex.match(intel_target_pattern, value)
}

finding contains object.union(scope.meta, {"msg": $"{scope.prefix} env references Intel target x86_64-apple-darwin; macOS builds must target arm64"}) if {
	some scope in env_scopes
	some _, value in scope.env
	is_string(value)
	regex.match(intel_target_pattern, value)
}

# --- Rule 3: Managed signing action, environment, and always() cleanup ---

has_environment(job) if {
	env := object.get(job, "environment", null)
	is_string(env)
	trim_space(env) != ""
}

has_environment(job) if {
	env := object.get(job, "environment", null)
	is_object(env)
	trim_space(object.get(env, "name", "")) != ""
}

signing_step_indices(job) := {i |
	some i, step in lib.job_steps(job)
	signs_or_notarizes(lib.script(step))
}

has_signing_action_before(job, sign_idx) if {
	some i, step in lib.job_steps(job)
	i < sign_idx
	startswith(object.get(step, "uses", ""), signing_action)
}

has_always_cleanup_after(job, last_sign_idx) if {
	some i, step in lib.job_steps(job)
	i > last_sign_idx
	startswith(object.get(step, "uses", ""), cleanup_action)
	regex.match(`\balways\(\)`, $"{object.get(step, "if", "")}")
}

finding contains {"msg": $"job {name} runs macOS signing or notarization without a declared environment", "job": name} if {
	some name, job in lib.jobs
	count(signing_step_indices(job)) > 0
	not has_environment(job)
}

finding contains {"msg": $"job {name}, step {i + 1} runs macOS signing or notarization without {signing_action} first", "job": name, "step": step} if {
	some name, job in lib.jobs
	some i in signing_step_indices(job)
	step := job.steps[i]
	not has_signing_action_before(job, i)
}

finding contains {"msg": $"job {name} runs macOS signing or notarization without {cleanup_action} under if: always()", "job": name} if {
	some name, job in lib.jobs
	indices := signing_step_indices(job)
	count(indices) > 0
	not has_always_cleanup_after(job, max(indices))
}

deny_macos_signing contains msg if some msg in lib.deny_all("macos_signing", finding)

warn_macos_signing contains msg if some msg in lib.warned("macos_signing", finding)
