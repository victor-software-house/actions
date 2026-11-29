package workflow_scripts_test

import data.workflow_fixtures as f
import data.workflow_scripts
import rego.v1

# The fixture with a step appended to the build job's steps, as step 2.
with_step(step) := f.edited("      - uses: ./.github/actions/setup", concat("", ["      - uses: ./.github/actions/setup\n", step]))

result(lines, config) := {"deny": d, "warn": w} if {
	d := workflow_scripts.deny_scripts with input as lines with data.conftest.file as f.file with data.workflow_policy as config
	w := workflow_scripts.warn_scripts with input as lines with data.conftest.file as f.file with data.workflow_policy as config
}

denied(lines) := result(lines, {}).deny

two_lines := "job build, step 2 runs 2 command lines; a step runs at most 1, such as mise run <task>, so move the script into a mise task"

test_valid_workflow_passes if count(denied(f.lines(f.workflow))) == 0

test_one_line_run_passes if count(denied(with_step("      - run: mise run test"))) == 0

test_multi_line_block_fails if {
	denied(with_step("      - run: |\n          echo start\n          mise run test")) == {two_lines}
}

test_backslash_continuation_passes if {
	count(denied(with_step("      - run: |\n          mise run test \\\n            --verbose"))) == 0
}

# The shell joins the comment to echo start as a trailing comment, so mise
# run test is a second command.
test_continuation_into_a_comment_ends_the_command if {
	denied(with_step("      - run: |\n          echo start \\\n          # The tests read the fixtures.\n          mise run test")) == {two_lines}
}

# A comment line never continues, so it hides no command after it.
test_comment_ending_in_a_backslash_does_not_continue if {
	denied(with_step("      - run: |\n          echo start\n          # The tests read the fixtures. \\\n          mise run test")) == {two_lines}
}

# Two backslashes are one escaped backslash, which continues nothing.
test_escaped_backslash_does_not_continue if {
	denied(with_step("      - run: |\n          echo start \\\\\n          mise run test")) == {two_lines}
}

test_comment_and_blank_lines_pass if {
	count(denied(with_step("      - run: |\n          # The tests read the fixtures.\n\n          mise run test\n"))) == 0
}

probe := with_step("      - id: probe\n        run: |\n          echo start\n          mise run test")

test_excepted_step_with_a_reason_passes if {
	result(probe, {"exceptions": [{"rule": "scripts", "file": "ci.yml", "job": "build", "step": "probe", "reason": "measures the install"}]}) == {"deny": set(), "warn": {concat("", ["excepted (measures the install): ", two_lines])}}
}

test_excepted_step_without_a_reason_fails if {
	result(probe, {"exceptions": [{"rule": "scripts", "file": "ci.yml", "job": "build", "step": "probe"}]}).deny == {two_lines}
}
