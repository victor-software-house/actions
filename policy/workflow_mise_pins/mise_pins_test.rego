package workflow_mise_pins_test

import data.workflow_fixtures as f
import data.workflow_mise_pins

denied_with_min(wf, min_ver) := result if {
	result := workflow_mise_pins.deny_mise_pins with input as wf
		with data.conftest.file as f.file
		with data.mise_toml_present as true
		with data.mise_min_version as min_ver
}

test_matching_mise_pins_pass if {
	wf := yaml.unmarshal(`
name: Release
on:
  workflow_call:
    inputs:
      mise-version:
        type: string
        default: "2026.12.2"
jobs:
  build:
    runs-on: ubuntu-26.04
    steps:
      - uses: victor-software-house/actions/mise@dbf0dd5a88740349d22a50d72fbc8ef022f62d46
        with:
          version: "2026.12.2"
  call:
    uses: victor-software-house/actions/.github/workflows/rust-ci.yml@dbf0dd5a88740349d22a50d72fbc8ef022f62d46
    with:
      mise-version: "2026.12.2"
`)
	count(denied_with_min(wf, "2026.12.2")) == 0
}

test_expression_pins_pass if {
	wf := yaml.unmarshal(`
name: Release
on:
  workflow_call:
    inputs:
      mise-version:
        type: string
        default: "2026.12.2"
jobs:
  build:
    runs-on: ubuntu-26.04
    steps:
      - uses: victor-software-house/actions/mise@dbf0dd5a88740349d22a50d72fbc8ef022f62d46
        with:
          version: ${{ inputs.mise-version }}
`)
	count(denied_with_min(wf, "2026.12.2")) == 0
}

test_mismatched_action_step_version_fails if {
	wf := yaml.unmarshal(`
name: CI
on: push
jobs:
  build:
    runs-on: ubuntu-26.04
    steps:
      - uses: victor-software-house/actions/mise@dbf0dd5a88740349d22a50d72fbc8ef022f62d46
        with:
          version: "2026.11.15"
`)
	denied_with_min(wf, "2026.12.2") == {"job build installs mise 2026.11.15, but mise.toml min_version is 2026.12.2"}
}

test_mismatched_reusable_input_and_default_fail if {
	wf := yaml.unmarshal(`
name: Release
on:
  workflow_call:
    inputs:
      mise-version:
        type: string
        default: "2026.11.15"
jobs:
  ci:
    uses: victor-software-house/actions/.github/workflows/rust-ci.yml@dbf0dd5a88740349d22a50d72fbc8ef022f62d46
    with:
      mise-version: "2026.11.15"
`)
	denied_with_min(wf, "2026.12.2") == {
		"job ci passes mise-version 2026.11.15, but mise.toml min_version is 2026.12.2",
		"workflow_call input mise-version defaults to 2026.11.15, but mise.toml min_version is 2026.12.2",
	}
}

test_composite_action_mise_pin_mismatch_fails if {
	action := yaml.unmarshal(`
name: Setup
runs:
  using: composite
  steps:
    - uses: victor-software-house/actions/mise@dbf0dd5a88740349d22a50d72fbc8ef022f62d46
      with:
        version: "2026.11.15"
`)
	denied_with_min(action, "2026.12.2") == {"composite step 1 installs mise 2026.11.15, but mise.toml min_version is 2026.12.2"}
}

test_missing_min_version_in_present_mise_toml_fails if {
	result := workflow_mise_pins.deny_mise_pins with input as f.lines(f.workflow)
		with data.conftest.file as f.file
		with data.mise_toml_present as true
	result == {"mise.toml: no string min_version, so workflow mise pins cannot be checked"}
}

test_no_mise_toml_passes if {
	result := workflow_mise_pins.deny_mise_pins with input as f.lines(f.workflow)
		with data.conftest.file as f.file
		with data.mise_toml_present as false
	count(result) == 0
}

test_unloaded_mise_metadata_fails if {
	result := workflow_mise_pins.deny_mise_pins with input as f.lines(f.workflow)
		with data.conftest.file as f.file
	result == {"mise.toml metadata is not loaded; pass policy/texts.sh's output with --data"}
}

test_omitted_mise_version_passes if {
	wf := yaml.unmarshal(`
name: CI
on:
  workflow_call:
    inputs:
      mise-version:
        type: string
        required: false
jobs:
  build:
    runs-on: ubuntu-26.04
    steps:
      - uses: victor-software-house/actions/mise@dbf0dd5a88740349d22a50d72fbc8ef022f62d46
      - uses: ./mise
  call:
    uses: victor-software-house/actions/.github/workflows/rust-ci.yml@dbf0dd5a88740349d22a50d72fbc8ef022f62d46
`)
	count(denied_with_min(wf, "2026.12.20")) == 0
}

test_explicit_empty_mise_version_fails if {
	wf := yaml.unmarshal(`
name: CI
on:
  workflow_call:
    inputs:
      mise-version:
        type: string
        default: ""
jobs:
  build:
    runs-on: ubuntu-26.04
    steps:
      - uses: ./mise
        with:
          version: ""
  call:
    uses: victor-software-house/actions/.github/workflows/rust-ci.yml@dbf0dd5a88740349d22a50d72fbc8ef022f62d46
    with:
      mise-version: ""
`)
	denied_with_min(wf, "2026.12.20") == {
		"workflow_call input mise-version sets empty default; omit default and use required: false",
		"job build sets empty mise version; omit version to read mise.toml min_version",
		"job call passes empty mise-version; omit mise-version to read mise.toml min_version",
	}
}

test_local_mise_action_mismatch_fails if {
	wf := yaml.unmarshal(`
name: CI
on: push
jobs:
  build:
    runs-on: ubuntu-26.04
    steps:
      - uses: ./mise
        with:
          version: "2026.12.18"
`)
	denied_with_min(wf, "2026.12.20") == {"job build installs mise 2026.12.18, but mise.toml min_version is 2026.12.20"}
}

test_invalid_calver_min_version_fails if {
	wf := yaml.unmarshal(`
name: CI
on: push
jobs:
  build:
    runs-on: ubuntu-26.04
    steps:
      - uses: ./mise
`)
	denied_with_min(wf, "2026.01.0") == {"mise.toml: min_version 2026.01.0 is not a valid mise CalVer release (YYYY.M.P)"}
	denied_with_min(wf, "latest") == {"mise.toml: min_version latest is not a valid mise CalVer release (YYYY.M.P)"}
}
