# What every workflow and composite-action rule reads. conftest parses each
# file as YAML, so `input` is the workflow or action document. The pins rule
# reads the file as written, comments included, from data.workflow_texts,
# which policy/texts.sh writes: conftest's ignore parser would keep the
# comments, but it panics on any line that ends in a backslash (go-ignore
# 0.3.1), so it never reads a workflow.
package workflow_lib

import rego.v1

workflow := input

is_composite_action if {
	is_object(object.get(workflow, "runs", null))
	not "jobs" in object.keys(workflow)
}

is_workflow if not is_composite_action

composite_steps := object.get(workflow, ["runs", "steps"], []) if is_composite_action

composite_steps := [] if not is_composite_action

full_path := concat("/", [data.conftest.file.dir, data.conftest.file.name]) if {
	dir := object.get(data.conftest.file, "dir", "")
	dir != ""
	dir != "."
}

full_path := data.conftest.file.name if {
	dir := object.get(data.conftest.file, "dir", "")
	dir in {"", "."}
}

roots contains root if {
	some root in data.workflow_roots
	is_string(root)
}

roots contains data.workflow_root if is_string(data.workflow_root)

has_roots if count(roots) > 0

matched_relative_paths contains trim_prefix(full_path, concat("", [root, "/"])) if {
	some root in roots
	startswith(full_path, concat("", [root, "/"]))
}

file_path := min(matched_relative_paths) if {
	count(matched_relative_paths) > 0
} else := full_path

raw_text := data.workflow_texts[file_path] if {
	data.workflow_texts[file_path]
} else := data.workflow_texts[data.conftest.file.name] if {
	not has_roots
	data.workflow_texts[data.conftest.file.name]
}

lines := [{"number": i + 1, "text": line} | some i, line in split(raw_text, "\n")]

text_loaded if is_string(raw_text)

jobs := object.get(workflow, "jobs", {})

# YAML 1.1 reads the key `on` as true.
triggers := object.get(workflow, "on", object.get(workflow, "true", {}))

# `on` is a map, one event name, or a list of event names.
on_pull_request if "pull_request" in object.keys(triggers)

on_pull_request if triggers == "pull_request"

on_pull_request if {
	is_array(triggers)
	"pull_request" in triggers
}

# The repository's config, from conftest --data: workflow_policy holds
# parameters and exceptions. It is optional.
default config := {}

config := data.workflow_policy

# A rule's parameter: the repository's workflow_policy.<rule>.<name>, which
# replaces the default whole, else workflow_policy_defaults.<rule>.<name> from
# the shared defaults.yaml.
param(rule, name) := object.get(config, [rule, name], data.workflow_policy_defaults[rule][name])

# Without the defaults a rule would read no parameter and pass everything, so
# it fails instead.
unloaded(rule) if not data.workflow_policy_defaults[rule]

unloaded_message := "the workflow policy's defaults are not loaded; pass its defaults.yaml with --data"

# A repository's exceptions: entries in workflow_policy.exceptions, each with a
# rule, a workflow file name (or repo-relative path for composite actions) and
# a reason, and optionally a job, and within that job a step by its id or name.
# An entry with neither covers the whole file; one with a job covers only what
# the rule reports for that job; a step without its job covers nothing. An entry
# without a reason excepts nothing.
exceptions := object.get(config, "exceptions", [])

step_names(finding) := {name |
	some key in ["id", "name"]
	name := object.get(finding, ["step", key], null)
	name != null
}

covers(entry, finding) if {
	not "job" in object.keys(entry)
	not "step" in object.keys(entry)
}

covers(entry, finding) if {
	entry.job == finding.job
	not "step" in object.keys(entry)
}

covers(entry, finding) if {
	entry.job == finding.job
	entry.step in step_names(finding)
}

exception_matches_file(entry) if entry.file == file_path

exception_matches_file(entry) if {
	is_workflow
	entry.file == data.conftest.file.name
}

reasons(rule, finding) := {trim_space(entry.reason) |
	some entry in exceptions
	entry.rule == rule
	exception_matches_file(entry)
	trim_space(object.get(entry, "reason", "")) != ""
	covers(entry, finding)
}

# A rule reports each finding as {"msg": …}, with "job" and "step" (the step
# object) where it has them. What no exception covers fails; what one covers
# is a warning that names the reason.
denied(rule, findings) := {finding.msg |
	some finding in findings
	count(reasons(rule, finding)) == 0
}

warned(rule, findings) := {sprintf("excepted (%s): %s", [concat("; ", reasons(rule, finding)), finding.msg]) |
	some finding in findings
	count(reasons(rule, finding)) > 0
}
