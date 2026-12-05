# The workflow token reads only; a job that writes grants that scope itself.
package workflow_permissions

import data.workflow_lib as lib

top_level := lib.param("permissions", "top_level")

finding contains {"msg": $"top-level permissions must map each scope to one of: {concat(", ", top_level)}"} if {
	lib.is_workflow

	# object.get, because a missing key outside `not` would skip the rule.
	not is_object(object.get(lib.workflow, "permissions", null))
}

finding contains {"msg": $"top-level permission {scope} is {level}; grant it on the job that needs it"} if {
	lib.is_workflow
	some scope, level in object.get(lib.workflow, "permissions", {})
	not level in top_level
}

finding contains {
	"msg": $"job {name} must map each permission scope, not {job.permissions}",
	"job": name,
} if {
	some name, job in lib.jobs
	"permissions" in object.keys(job)
	not is_object(job.permissions)
}

deny_permissions contains msg if some msg in lib.deny_all("permissions", finding)

warn_permissions contains msg if some msg in lib.warned("permissions", finding)
