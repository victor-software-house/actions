# A step runs one command, such as mise run <task>, and its logic lives in a
# mise task or in the tool it runs, where it can be read, run locally and
# tested. A run value with more command lines is an inline script. Blank
# lines and comment lines do not count, and a command continued with a
# trailing backslash counts once.
package workflow_scripts

import data.workflow_lib as lib
import rego.v1

limit := lib.param("scripts", "commands")

# Comment lines go first: the shell continues no comment, so a comment that
# ends in a backslash must not pull the next command into it.
uncommented(run) := concat("\n", [line |
	some line in split(run, "\n")
	not startswith(trim_space(line), "#")
])

# Each backslash continuation joins the next line, then blank lines drop out.
commands(run) := [line |
	some joined in split(regex.replace(uncommented(run), `\\\r?\n`, " "), "\n")
	line := trim_space(joined)
	line != ""
]

finding contains {"msg": msg, "job": name, "step": step} if {
	some name, job in lib.jobs
	some i, step in object.get(job, "steps", [])
	run := object.get(step, "run", "")
	is_string(run)
	n := count(commands(run))
	n > limit
	msg := sprintf("job %s, step %d runs %d command lines; a step runs at most %d, such as mise run <task>, so move the script into a mise task", [name, i + 1, n, limit])
}

deny_scripts contains msg if some msg in lib.denied("scripts", finding)

deny_scripts contains lib.unloaded_message if lib.unloaded("scripts")

warn_scripts contains msg if some msg in lib.warned("scripts", finding)
