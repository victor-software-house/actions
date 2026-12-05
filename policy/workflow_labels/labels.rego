# Every runner label is a GitHub-hosted one or one .github/actionlint.yaml
# lists, so a typo fails here instead of queueing a job until it is
# cancelled. conftest reads actionlint.yaml with --data.
package workflow_labels

import data.workflow_lib as lib

# The hosted runners and the other accepted labels are parameters
# (defaults.yaml); actionlint.yaml's labels are accepted too, and are empty
# when it lists none, as in a public repository.
accepted := {label | some label in array.concat(lib.param("labels", "hosted"), lib.param("labels", "allowed"))}

listed := {label | some label in data["self-hosted-runner"].labels}

unknown_labels(job) := {label |
	some label in lib.job_labels(job)
	not label in accepted
	not label in listed
}

finding contains {
	"msg": $"job {name} runs on {label}; GitHub-hosted Ubuntu runners must be ubuntu-26.04 or ubuntu-26.04-arm",
	"job": name,
} if {
	some name, job in lib.jobs
	some label in unknown_labels(job)
	regex.match(lib.param("labels", "superseded"), label)
}

finding contains {
	"msg": $"job {name} runs on {label}, which is not a GitHub-hosted runner and .github/actionlint.yaml does not list",
	"job": name,
} if {
	some name, job in lib.jobs
	some label in unknown_labels(job)
	not regex.match(lib.param("labels", "superseded"), label)
}

deny_labels contains msg if some msg in lib.deny_all("labels", finding)

warn_labels contains msg if some msg in lib.warned("labels", finding)
