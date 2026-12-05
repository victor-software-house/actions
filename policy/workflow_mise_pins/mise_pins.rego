# Every mise version a workflow or composite action names as a literal equals
# min_version in mise.toml, so a pin bump that misses one copy fails here
# instead of in CI or a release run. policy/texts.sh writes mise_toml_present
# and mise_min_version as data beside the workflow texts.
package workflow_mise_pins

import data.workflow_lib as lib
import rego.v1

literal(v) if {
	is_string(v)
	not contains(v, "${{")
}

mise_toml_loaded if is_boolean(data.mise_toml_present)

has_min_version if is_string(data.mise_min_version)

finding contains {"msg": "mise.toml: no string min_version, so workflow mise pins cannot be checked"} if {
	data.mise_toml_present == true
	not has_min_version
}

finding contains {"msg": msg, "job": name, "step": step} if {
	data.mise_toml_present == true
	has_min_version
	some name, job in lib.jobs
	some step in object.get(job, "steps", [])
	startswith(object.get(step, "uses", ""), "victor-software-house/actions/mise@")
	v := object.get(step, ["with", "version"], null)
	literal(v)
	v != data.mise_min_version
	msg := sprintf("job %s installs mise %s, but mise.toml min_version is %s", [name, v, data.mise_min_version])
}

finding contains {"msg": msg, "job": name} if {
	data.mise_toml_present == true
	has_min_version
	some name, job in lib.jobs
	v := object.get(job, ["with", "mise-version"], null)
	literal(v)
	v != data.mise_min_version
	msg := sprintf("job %s passes mise-version %s, but mise.toml min_version is %s", [name, v, data.mise_min_version])
}

finding contains {"msg": msg} if {
	data.mise_toml_present == true
	has_min_version
	is_object(lib.triggers)
	v := object.get(lib.triggers, ["workflow_call", "inputs", "mise-version", "default"], null)
	literal(v)
	v != data.mise_min_version
	msg := sprintf("workflow_call input mise-version defaults to %s, but mise.toml min_version is %s", [v, data.mise_min_version])
}

finding contains {"msg": msg, "step": step} if {
	data.mise_toml_present == true
	has_min_version
	some i, step in lib.composite_steps
	startswith(object.get(step, "uses", ""), "victor-software-house/actions/mise@")
	v := object.get(step, ["with", "version"], null)
	literal(v)
	v != data.mise_min_version
	msg := sprintf("composite step %d installs mise %s, but mise.toml min_version is %s", [i + 1, v, data.mise_min_version])
}

deny_mise_pins contains msg if some msg in lib.denied("mise_pins", finding)

deny_mise_pins contains lib.unloaded_message if lib.unloaded("mise_pins")

deny_mise_pins contains "mise.toml metadata is not loaded; pass policy/texts.sh's output with --data" if not mise_toml_loaded

warn_mise_pins contains msg if some msg in lib.warned("mise_pins", finding)
