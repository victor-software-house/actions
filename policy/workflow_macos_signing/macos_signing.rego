# macOS signing and architecture policy for workflows. Rejects ad-hoc
# codesign identities, Intel macOS runners and target triples, and unmanaged
# signing or notarization steps that omit actions/macos-signing, a named
# environment, or always() keychain cleanup.
package workflow_macos_signing

import data.workflow_lib as lib
import rego.v1

script(step) := regex.replace(object.get(step, "run", ""), `\\\n`, " ")

# Match codesign command segments up to shell operators so arguments from
# later commands on the same line do not match codesign flags.
codesign_commands(run) := [m[1] |
	some m in regex.find_all_string_submatch_n("(?:^|[\\s;&|(`\"'])(?:[^\\s;&|(]*/)?codesign[\"']?\\b([^;&|\\n)]*)", run, -1)
]

# Ad-hoc signing: codesign with identity `-` via -s -, -s-, short flag
# clusters ending in s (-fs -, -fs-), --sign -, or --sign=-.
adhoc_codesign(run) if {
	some args in codesign_commands(run)
	regex.match(`(?:\s|^)(?:-[A-Za-z]*s\s*["']?-["']?|--sign(?:\s+|=)["']?-["']?)(?:\s|$)`, args)
}

adhoc_env_value(value) if trim_space(sprintf("%v", [value])) == "-"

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

# Runner labels declared on a job or passed as runner / *-runner inputs.
runner_values(job) := [job["runs-on"]] if "runs-on" in object.keys(job)

runner_values(job) := [value |
	some key, value in object.get(job, "with", {})
	regex.match(`^(.+-)?runner$`, key)
] if "uses" in object.keys(job)

as_labels(value) := [value] if {
	is_string(value)
	not startswith(value, "[")
}

as_labels(value) := json.unmarshal(value) if {
	is_string(value)
	startswith(value, "[")
}

as_labels(value) := value if is_array(value)

as_labels(value) := [value.labels] if is_string(value.labels)

as_labels(value) := value.labels if is_array(value.labels)

job_labels(job) := {label |
	some value in runner_values(job)
	some label in as_labels(value)
	not contains(label, "${{")
}

intel_runner_pattern := lib.param("macos_signing", "intel_runner_pattern")

intel_target_pattern := lib.param("macos_signing", "intel_target_pattern")

signing_action := lib.param("macos_signing", "signing_action")

cleanup_action := lib.param("macos_signing", "cleanup_action")

# --- Rule 1: Ad-hoc signing ---

finding contains {"msg": msg, "job": name, "step": step} if {
	some name, job in lib.jobs
	some i, step in object.get(job, "steps", [])
	adhoc_codesign(script(step))
	msg := sprintf("job %s, step %d uses ad-hoc codesign identity '-'; use Developer ID signing", [name, i + 1])
}

finding contains {"msg": msg, "job": name, "step": step} if {
	some name, job in lib.jobs
	some i, step in object.get(job, "steps", [])
	adhoc_inline_env(script(step))
	msg := sprintf("job %s, step %d sets CODE_SIGN_IDENTITY=-; use Developer ID signing", [name, i + 1])
}

finding contains {"msg": msg, "job": name, "step": step} if {
	some name, job in lib.jobs
	some i, step in object.get(job, "steps", [])
	value := object.get(step, ["env", "CODE_SIGN_IDENTITY"], null)
	value != null
	adhoc_env_value(value)
	msg := sprintf("job %s, step %d sets CODE_SIGN_IDENTITY=- in env; use Developer ID signing", [name, i + 1])
}

finding contains {"msg": msg, "job": name} if {
	some name, job in lib.jobs
	value := object.get(job, ["env", "CODE_SIGN_IDENTITY"], null)
	value != null
	adhoc_env_value(value)
	msg := sprintf("job %s sets CODE_SIGN_IDENTITY=- in env; use Developer ID signing", [name])
}

finding contains {"msg": msg} if {
	value := object.get(lib.workflow, ["env", "CODE_SIGN_IDENTITY"], null)
	value != null
	adhoc_env_value(value)
	msg := "workflow sets CODE_SIGN_IDENTITY=- in env; use Developer ID signing"
}

finding contains {"msg": msg, "step": step} if {
	some i, step in lib.composite_steps
	adhoc_codesign(script(step))
	msg := sprintf("composite step %d uses ad-hoc codesign identity '-'; use Developer ID signing", [i + 1])
}

finding contains {"msg": msg, "step": step} if {
	some i, step in lib.composite_steps
	adhoc_inline_env(script(step))
	msg := sprintf("composite step %d sets CODE_SIGN_IDENTITY=-; use Developer ID signing", [i + 1])
}

finding contains {"msg": msg, "step": step} if {
	some i, step in lib.composite_steps
	value := object.get(step, ["env", "CODE_SIGN_IDENTITY"], null)
	value != null
	adhoc_env_value(value)
	msg := sprintf("composite step %d sets CODE_SIGN_IDENTITY=- in env; use Developer ID signing", [i + 1])
}

# --- Rule 2: Intel macOS runners and target triples ---

matrix_without_exclude(job) := object.remove(object.get(job, ["strategy", "matrix"], {}), ["exclude"])

finding contains {"msg": msg, "job": name} if {
	some name, job in lib.jobs
	some label in job_labels(job)
	regex.match(intel_runner_pattern, label)
	msg := sprintf("job %s uses Intel macOS runner %s; macOS builds must target arm64", [name, label])
}

finding contains {"msg": msg, "job": name} if {
	some name, job in lib.jobs
	some _, value in walk(matrix_without_exclude(job))
	is_string(value)
	regex.match(intel_runner_pattern, value)
	msg := sprintf("job %s matrix includes Intel macOS runner %s; macOS builds must target arm64", [name, value])
}

finding contains {"msg": msg, "job": name, "step": step} if {
	some name, job in lib.jobs
	some i, step in object.get(job, "steps", [])
	regex.match(intel_target_pattern, script(step))
	msg := sprintf("job %s, step %d references Intel target x86_64-apple-darwin; macOS builds must target arm64", [name, i + 1])
}

finding contains {"msg": msg, "job": name} if {
	some name, job in lib.jobs
	some _, value in walk(matrix_without_exclude(job))
	is_string(value)
	regex.match(intel_target_pattern, value)
	msg := sprintf("job %s matrix includes Intel target x86_64-apple-darwin; macOS builds must target arm64", [name])
}

finding contains {"msg": msg, "job": name} if {
	some name, job in lib.jobs
	some _, value in walk(object.get(job, "with", {}))
	is_string(value)
	regex.match(intel_target_pattern, value)
	msg := sprintf("job %s with input references Intel target x86_64-apple-darwin; macOS builds must target arm64", [name])
}

finding contains {"msg": msg, "job": name, "step": step} if {
	some name, job in lib.jobs
	some i, step in object.get(job, "steps", [])
	some _, value in walk(object.get(step, "with", {}))
	is_string(value)
	regex.match(intel_target_pattern, value)
	msg := sprintf("job %s, step %d with input references Intel target x86_64-apple-darwin; macOS builds must target arm64", [name, i + 1])
}

finding contains {"msg": msg} if {
	some _, value in object.get(lib.workflow, "env", {})
	is_string(value)
	regex.match(intel_target_pattern, value)
	msg := "workflow env references Intel target x86_64-apple-darwin; macOS builds must target arm64"
}

finding contains {"msg": msg, "job": name} if {
	some name, job in lib.jobs
	some _, value in object.get(job, "env", {})
	is_string(value)
	regex.match(intel_target_pattern, value)
	msg := sprintf("job %s env references Intel target x86_64-apple-darwin; macOS builds must target arm64", [name])
}

finding contains {"msg": msg, "job": name, "step": step} if {
	some name, job in lib.jobs
	some i, step in object.get(job, "steps", [])
	some _, value in object.get(step, "env", {})
	is_string(value)
	regex.match(intel_target_pattern, value)
	msg := sprintf("job %s, step %d env references Intel target x86_64-apple-darwin; macOS builds must target arm64", [name, i + 1])
}

finding contains {"msg": msg, "step": step} if {
	some i, step in lib.composite_steps
	regex.match(intel_target_pattern, script(step))
	msg := sprintf("composite step %d references Intel target x86_64-apple-darwin; macOS builds must target arm64", [i + 1])
}

finding contains {"msg": msg, "step": step} if {
	some i, step in lib.composite_steps
	some _, value in walk(object.get(step, "with", {}))
	is_string(value)
	regex.match(intel_target_pattern, value)
	msg := sprintf("composite step %d with input references Intel target x86_64-apple-darwin; macOS builds must target arm64", [i + 1])
}

finding contains {"msg": msg, "step": step} if {
	some i, step in lib.composite_steps
	some _, value in object.get(step, "env", {})
	is_string(value)
	regex.match(intel_target_pattern, value)
	msg := sprintf("composite step %d env references Intel target x86_64-apple-darwin; macOS builds must target arm64", [i + 1])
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
	some i, step in object.get(job, "steps", [])
	signs_or_notarizes(script(step))
}

has_signing_action_before(job, sign_idx) if {
	some i, step in object.get(job, "steps", [])
	i < sign_idx
	startswith(object.get(step, "uses", ""), signing_action)
}

has_always_cleanup_after(job, last_sign_idx) if {
	some i, step in object.get(job, "steps", [])
	i > last_sign_idx
	startswith(object.get(step, "uses", ""), cleanup_action)
	regex.match(`\balways\(\)`, sprintf("%v", [object.get(step, "if", "")]))
}

finding contains {"msg": msg, "job": name} if {
	some name, job in lib.jobs
	count(signing_step_indices(job)) > 0
	not has_environment(job)
	msg := sprintf("job %s runs macOS signing or notarization without a declared environment", [name])
}

finding contains {"msg": msg, "job": name, "step": step} if {
	some name, job in lib.jobs
	some i in signing_step_indices(job)
	step := job.steps[i]
	not has_signing_action_before(job, i)
	msg := sprintf("job %s, step %d runs macOS signing or notarization without %s first", [name, i + 1, signing_action])
}

finding contains {"msg": msg, "job": name} if {
	some name, job in lib.jobs
	indices := signing_step_indices(job)
	count(indices) > 0
	not has_always_cleanup_after(job, max(indices))
	msg := sprintf("job %s runs macOS signing or notarization without %s under if: always()", [name, cleanup_action])
}

deny_macos_signing contains msg if some msg in lib.denied("macos_signing", finding)

deny_macos_signing contains lib.unloaded_message if lib.unloaded("macos_signing")

warn_macos_signing contains msg if some msg in lib.warned("macos_signing", finding)
