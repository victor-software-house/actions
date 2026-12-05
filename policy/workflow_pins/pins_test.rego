package workflow_pins_test

import data.workflow_fixtures as f
import data.workflow_pins
import rego.v1

# The pins rule reads the text texts.sh writes, beside the parsed workflow.
denied(text) := result if {
	result := workflow_pins.deny_pins with input as f.lines(text)
		with data.conftest.file as f.file
		with data.workflow_texts as {"ci.yml": text}
}

# A local action needs no pin.
test_valid_workflow_passes if count(denied(f.workflow)) == 0

test_tag_fails if {
	denied(f.edited_text("actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1", "actions/checkout@v7")) == {"line 16: uses actions/checkout@v7 must pin a commit SHA and name its release in a comment, such as @<sha> # v1.2.3"}
}

test_sha_without_comment_fails if {
	denied(f.edited_text(" # v7.0.1", "")) == {"line 16: uses actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 must pin a commit SHA and name its release in a comment, such as @<sha> # v1.2.3"}
}

test_prerelease_comment_passes if count(denied(f.edited_text(" # v7.0.1", " # v7.0.1-rc.6"))) == 0

test_hyphenated_prerelease_comment_passes if count(denied(f.edited_text(" # v7.0.1", " # v7.0.1-alpha-1.x-y"))) == 0

test_prerelease_comment_needs_an_identifier if {
	denied(f.edited_text(" # v7.0.1", " # v7.0.1-")) == {"line 16: uses actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1- must pin a commit SHA and name its release in a comment, such as @<sha> # v1.2.3"}
}

test_branch_comment_needs_a_date if {
	denied(f.edited_text(" # main, 2026-11-02", " # main")) == {"line 26: uses org/actions/.github/workflows/rust-ci.yml@0123456789abcdef0123456789abcdef01234567 # main must pin a commit SHA and name its release in a comment, such as @<sha> # v1.2.3"}
}

# A line that ends in a backslash, which panics conftest's ignore parser, is
# read like any other line.
test_backslash_continuation_is_read if {
	denied(replace(f.workflow, "      - uses: ./.github/actions/setup", "      - uses: ./.github/actions/setup\n      - run: |\n          echo one \\\n            two")) == set()
}

test_missing_text_fails if {
	workflow_pins.deny_pins == {"the workflow's text is not loaded; pass policy/texts.sh's output with --data"} with input as f.lines(f.workflow)
		with data.conftest.file as f.file
		with data.workflow_texts as {}
}

# A composite action reads its file the same way, under the name action.yml.
composite := `name: Setup
runs:
  using: composite
  steps:
    - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
`

composite_denied(text) := result if {
	result := workflow_pins.deny_pins with input as f.lines(text)
		with data.conftest.file as {"name": "action.yml", "dir": "mise"}
		with data.workflow_texts as {"action.yml": text}
}

test_composite_pinned_passes if count(composite_denied(composite)) == 0

test_composite_tag_fails if {
	composite_denied(replace(composite, "@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1", "@v7")) == {"line 5: uses actions/checkout@v7 must pin a commit SHA and name its release in a comment, such as @<sha> # v1.2.3"}
}

# A local path in a composite action resolves against the caller's checkout.
test_composite_local_path_fails if {
	composite_denied(replace(composite, "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1", "./setup")) == {"line 5: uses ./setup must pin a commit SHA and name its release in a comment, such as @<sha> # v1.2.3"}
}

# Relative-path keys let several action.yml files coexist in one workflow_texts map.
test_composite_relative_path_keys_do_not_collide if {
	bad := replace(composite, "@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1", "@v7")
	texts := {"actions/a/action.yml": composite, "actions/b/action.yml": bad}
	count(workflow_pins.deny_pins) == 0 with input as f.lines(composite)
		with data.workflow_roots as ["/tmp/repo", "/private/tmp/repo"]
		with data.conftest.file as {"name": "action.yml", "dir": "/tmp/repo/actions/a"}
		with data.workflow_texts as texts
	workflow_pins.deny_pins == {"line 5: uses actions/checkout@v7 must pin a commit SHA and name its release in a comment, such as @<sha> # v1.2.3"} with input as f.lines(bad)
		with data.workflow_roots as ["/tmp/repo", "/private/tmp/repo"]
		with data.conftest.file as {"name": "action.yml", "dir": "/private/tmp/repo/actions/b"}
		with data.workflow_texts as texts
}

# With workflow_roots loaded, a nested action never falls back to a root action.yml text.
test_composite_does_not_fall_back_to_root_action_text if {
	bad := replace(composite, "@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1", "@v7")
	workflow_pins.deny_pins == {"the workflow's text is not loaded; pass policy/texts.sh's output with --data"} with input as f.lines(bad)
		with data.workflow_roots as ["/repo"]
		with data.conftest.file as {"name": "action.yml", "dir": "/repo/actions/nested"}
		with data.workflow_texts as {"action.yml": composite}
}
