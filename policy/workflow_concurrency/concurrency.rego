# One run per pull request or branch: a new push cancels the run it replaces.
package workflow_concurrency

import data.workflow_lib as lib

# The accepted group endings are a parameter (defaults.yaml), which says why
# the draft suffix is among them.
endings := lib.param("concurrency", "endings")

group := trim_space(object.get(lib.workflow, ["concurrency", "group"], ""))

finding contains {"msg": $"concurrency.group must end in one of: {concat(", ", endings)}"} if {
	lib.on_pull_request

	# object.get, because a missing key would leave the comparison undefined.
	# The key comes last, or just before the draft suffix: anything else after
	# it, such as the commit SHA, gives every push its own group, and no push
	# cancels the run it replaces.
	not strings.any_suffix_match(group, endings)
}

cancel_values := lib.param("concurrency", "cancel_in_progress")

finding contains {"msg": $"concurrency must set cancel-in-progress to one of: {concat(", ", [$"{v}" | some v in cancel_values])}"} if {
	lib.on_pull_request
	not object.get(lib.workflow, ["concurrency", "cancel-in-progress"], false) in cancel_values
}

deny_concurrency contains msg if some msg in lib.deny_all("concurrency", finding)

warn_concurrency contains msg if some msg in lib.warned("concurrency", finding)
