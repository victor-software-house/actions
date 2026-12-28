# Every mise version a workflow or composite action names as a literal equals
# min_version in mise.toml, so a pin bump that misses one copy fails here
# instead of in CI or a release run. policy/texts.sh writes mise_toml_present
# and mise_min_version as data beside the workflow texts.
package workflow_mise_pins

import data.workflow_lib as lib

mise_toml_loaded if is_boolean(data.mise_toml_present)

has_min_version if is_string(data.mise_min_version)

valid_mise_version(v) if regex.match(`^[0-9]{4}\.(1[0-2]|[1-9])\.(0|[1-9][0-9]*)$`, v)

is_mise_action(uses) if startswith(uses, "victor-software-house/actions/mise@")
is_mise_action("./mise")

mismatched(v) if {
	data.mise_toml_present == true
	has_min_version
	lib.literal(v)
	v != ""
	v != data.mise_min_version
}

finding contains {"msg": "mise.toml: no string min_version, so workflow mise pins cannot be checked"} if {
	data.mise_toml_present == true
	not has_min_version
}

finding contains {"msg": $"mise.toml: min_version {data.mise_min_version} is not a valid mise CalVer release (YYYY.M.P)"} if {
	data.mise_toml_present == true
	has_min_version
	not valid_mise_version(data.mise_min_version)
}

finding contains {
	"msg": $"job {name} sets empty mise version; omit version to read mise.toml min_version",
	"job": name,
	"step": step,
} if {
	some name, job in lib.jobs
	some step in lib.job_steps(job)
	is_mise_action(object.get(step, "uses", ""))
	object.get(step, ["with", "version"], null) == ""
}

finding contains {
	"msg": $"job {name} passes empty mise-version; omit mise-version to read mise.toml min_version",
	"job": name,
} if {
	some name, job in lib.jobs
	object.get(job, ["with", "mise-version"], null) == ""
}

finding contains {"msg": "workflow_call input mise-version sets empty default; omit default and use required: false"} if {
	is_object(lib.triggers)
	object.get(lib.triggers, ["workflow_call", "inputs", "mise-version", "default"], null) == ""
}

finding contains {
	"msg": $"composite step {i + 1} sets empty mise version; omit version to read mise.toml min_version",
	"step": step,
} if {
	some i, step in lib.composite_steps
	is_mise_action(object.get(step, "uses", ""))
	object.get(step, ["with", "version"], null) == ""
}

finding contains {
	"msg": $"job {name} installs mise {v}, but mise.toml min_version is {data.mise_min_version}",
	"job": name,
	"step": step,
} if {
	some name, job in lib.jobs
	some step in lib.job_steps(job)
	is_mise_action(object.get(step, "uses", ""))
	v := object.get(step, ["with", "version"], null)
	mismatched(v)
}

finding contains {
	"msg": $"job {name} passes mise-version {v}, but mise.toml min_version is {data.mise_min_version}",
	"job": name,
} if {
	some name, job in lib.jobs
	v := object.get(job, ["with", "mise-version"], null)
	mismatched(v)
}

finding contains {"msg": $"workflow_call input mise-version defaults to {v}, but mise.toml min_version is {data.mise_min_version}"} if {
	is_object(lib.triggers)
	v := object.get(lib.triggers, ["workflow_call", "inputs", "mise-version", "default"], null)
	mismatched(v)
}

finding contains {
	"msg": $"composite step {i + 1} installs mise {v}, but mise.toml min_version is {data.mise_min_version}",
	"step": step,
} if {
	some i, step in lib.composite_steps
	is_mise_action(object.get(step, "uses", ""))
	v := object.get(step, ["with", "version"], null)
	mismatched(v)
}

deny_mise_pins contains msg if some msg in lib.deny_all("mise_pins", finding)

deny_mise_pins contains "mise.toml metadata is not loaded; pass policy/texts.sh's output with --data" if not mise_toml_loaded

warn_mise_pins contains msg if some msg in lib.warned("mise_pins", finding)
