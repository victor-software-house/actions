# A step runs one command, such as mise run <task>, and its logic lives in a
# mise task or in the tool it runs, where it can be read, run locally and
# tested. A run value with more command lines is an inline script. Blank
# lines and comment lines do not count, and a command continued with a
# trailing backslash counts once.
package workflow_scripts

import data.workflow_lib as lib
import rego.v1

limit := lib.param("scripts", "commands")

comment(line) if startswith(trim_space(line), "#")

# A line continues into the next when it ends in an odd run of backslashes:
# an even run is escaped backslashes. The shell continues no comment line.
continues(lines, i) if {
	not comment(lines[i])
	regex.match(`(^|[^\\])(\\\\)*\\\r?$`, lines[i])
}

# A command starts on each line that is neither blank nor a comment, and that
# no continuation reaches. A continuation that reaches a comment line ends
# there, so the next line starts a command.
command_count(run) := count([i |
	lines := split(run, "\n")
	some i, line in lines
	trim_space(line) != ""
	not comment(line)
	not continues(lines, i - 1)
])

finding contains {"msg": msg, "job": name, "step": step} if {
	some name, job in lib.jobs
	some i, step in object.get(job, "steps", [])
	run := object.get(step, "run", "")
	is_string(run)
	n := command_count(run)
	n > limit
	msg := sprintf("job %s, step %d runs %d command lines; a step runs at most %d, such as mise run <task>, so move the script into a mise task", [name, i + 1, n, limit])
}

deny_scripts contains msg if some msg in lib.denied("scripts", finding)

deny_scripts contains lib.unloaded_message if lib.unloaded("scripts")

warn_scripts contains msg if some msg in lib.warned("scripts", finding)
