package workflow_macos_signing_test

import data.workflow_fixtures as f
import data.workflow_macos_signing

denied(workflow) := result if {
	result := workflow_macos_signing.deny_macos_signing with input as workflow with data.conftest.file as f.file
}

valid_signing_workflow := yaml.unmarshal(`
name: Release
on:
  push:
    tags: ["v*"]
permissions:
  contents: read
jobs:
  sign:
    runs-on: xcode-27
    environment: release
    permissions:
      contents: write
      id-token: write
    steps:
      - uses: victor-software-house/actions/macos-signing@25b3b3835d5dd29be9c32049ffac77fc6b9d4949 # main, 2026-12-03
        with:
          workload-id: ${{ vars.OP_WORKLOAD_ID }}
          environment-id: ${{ vars.OP_ENVIRONMENT_ID }}
          integration-key: ${{ secrets.OP_INTEGRATION_KEY }}
      - run: codesign --force --options runtime --timestamp --sign "Developer ID Application" dist/tool
      - run: xcrun notarytool submit dist/tool.zip --key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" --wait
      - if: always()
        uses: victor-software-house/actions/macos-signing/delete@25b3b3835d5dd29be9c32049ffac77fc6b9d4949 # main, 2026-12-03
`)

test_valid_signing_workflow_passes if count(denied(valid_signing_workflow)) == 0

test_valid_base_fixture_passes if count(denied(f.lines(f.workflow))) == 0

test_readonly_codesign_verify_without_signing_action_passes if {
	wf := yaml.unmarshal(`
name: CI
on: pull_request
jobs:
  verify:
    runs-on: macos-15-xlarge
    steps:
      - run: codesign --verify --strict --deep build/App.app
      - run: codesign -dv --verbose=2 build/App.app
      - run: codesign --display -r- build/App.app
`)
	count(denied(wf)) == 0
}

adhoc_commands := [
	"codesign -s - build/tool",
	"codesign -s- build/tool",
	"codesign -fs - build/tool",
	"codesign -fs- build/tool",
	"codesign --force -fvs - build/tool",
	"codesign --force --sign - build/tool",
	"codesign --sign=- build/tool",
	`codesign --sign "-" build/tool`,
	"codesign -s '-' build/tool",
]

test_adhoc_codesign_forms_fail if {
	every cmd in adhoc_commands {
		wf := yaml.unmarshal(sprintf(
			`
name: Release
on: push
jobs:
  sign:
    runs-on: xcode-27
    environment: release
    steps:
      - uses: victor-software-house/actions/macos-signing@25b3b3835d5dd29be9c32049ffac77fc6b9d4949
      - run: %s
      - if: always()
        uses: victor-software-house/actions/macos-signing/delete@25b3b3835d5dd29be9c32049ffac77fc6b9d4949
`,
			[json.marshal(cmd)],
		))
		"job sign, step 2 uses ad-hoc codesign identity '-'; use Developer ID signing" in denied(wf)
	}
}

test_adhoc_code_sign_identity_env_fails if {
	wf := yaml.unmarshal(`
name: CI
on: push
jobs:
  build:
    runs-on: xcode-27
    env:
      CODE_SIGN_IDENTITY: "-"
    steps:
      - run: xcodebuild build
`)
	denied(wf) == {"job build sets CODE_SIGN_IDENTITY=- in env; use Developer ID signing"}
}

test_adhoc_inline_code_sign_identity_fails if {
	wf := yaml.unmarshal(`
name: CI
on: push
jobs:
  build:
    runs-on: xcode-27
    steps:
      - run: CODE_SIGN_IDENTITY=- xcodebuild build
`)
	denied(wf) == {"job build, step 1 sets CODE_SIGN_IDENTITY=-; use Developer ID signing"}
}

intel_runners := [
	"macos-13",
	"macos-13-large",
	"macos-14-large",
	"macos-15-large",
	"macos-latest-large",
	"macos-15-intel",
]

test_intel_macos_runners_fail if {
	every label in intel_runners {
		wf := yaml.unmarshal(sprintf(
			`
name: CI
on: push
jobs:
  build:
    runs-on: %s
    steps:
      - run: echo ok
`,
			[label],
		))
		denied(wf) == {sprintf("job build uses Intel macOS runner %s; macOS builds must target arm64", [label])}
	}
}

arm64_runners := [
	"xcode-27",
	"macos-26",
	"macos-15",
	"macos-15-xlarge",
	"macos-latest",
]

test_arm64_macos_runners_pass if {
	every label in arm64_runners {
		wf := yaml.unmarshal(sprintf(
			`
name: CI
on: push
jobs:
  build:
    runs-on: %s
    steps:
      - run: echo ok
`,
			[label],
		))
		count(denied(wf)) == 0
	}
}

test_intel_target_in_run_and_matrix_fails if {
	wf := yaml.unmarshal(`
name: CI
on: push
jobs:
  build:
    runs-on: xcode-27
    strategy:
      matrix:
        target: [aarch64-apple-darwin, x86_64-apple-darwin]
    steps:
      - run: cargo build --target x86_64-apple-darwin
`)
	denied(wf) == {
		"job build matrix includes Intel target x86_64-apple-darwin; macOS builds must target arm64",
		"job build, step 1 references Intel target x86_64-apple-darwin; macOS builds must target arm64",
	}
}

test_unmanaged_signing_missing_environment_action_and_cleanup_fails if {
	wf := yaml.unmarshal(`
name: Release
on: push
jobs:
  sign:
    runs-on: xcode-27
    steps:
      - run: productbuild --sign "Developer ID Installer" --package app.pkg out.pkg
`)
	denied(wf) == {
		"job sign runs macOS signing or notarization without a declared environment",
		"job sign, step 1 runs macOS signing or notarization without victor-software-house/actions/macos-signing@ first",
		"job sign runs macOS signing or notarization without victor-software-house/actions/macos-signing/delete@ under if: always()",
	}
}

test_cleanup_without_always_fails if {
	wf := yaml.unmarshal(`
name: Release
on: push
jobs:
  sign:
    runs-on: xcode-27
    environment: release
    steps:
      - uses: victor-software-house/actions/macos-signing@25b3b3835d5dd29be9c32049ffac77fc6b9d4949
      - run: xcodebuild -exportArchive -archivePath app.xcarchive -exportPath out
      - uses: victor-software-house/actions/macos-signing/delete@25b3b3835d5dd29be9c32049ffac77fc6b9d4949
`)
	denied(wf) == {"job sign runs macOS signing or notarization without victor-software-house/actions/macos-signing/delete@ under if: always()"}
}

test_cleanup_before_signing_fails if {
	wf := yaml.unmarshal(`
name: Release
on: push
jobs:
  sign:
    runs-on: xcode-27
    environment: release
    steps:
      - uses: victor-software-house/actions/macos-signing@25b3b3835d5dd29be9c32049ffac77fc6b9d4949
      - if: always()
        uses: victor-software-house/actions/macos-signing/delete@25b3b3835d5dd29be9c32049ffac77fc6b9d4949
      - run: pkgbuild --sign "Developer ID Installer" --root payload out.pkg
`)
	denied(wf) == {"job sign runs macOS signing or notarization without victor-software-house/actions/macos-signing/delete@ under if: always()"}
}

test_intel_target_in_env_fails if {
	wf := yaml.unmarshal(`
name: CI
on: push
env:
  RUST_TARGET: x86_64-apple-darwin
jobs:
  build:
    runs-on: xcode-27
    steps:
      - run: echo ok
`)
	denied(wf) == {"workflow env references Intel target x86_64-apple-darwin; macOS builds must target arm64"}
}

test_intel_runner_in_matrix_fails if {
	wf := yaml.unmarshal(`
name: CI
on: push
jobs:
  build:
    runs-on: ${{ matrix.os }}
    strategy:
      matrix:
        os: [macos-15-xlarge, macos-15-large]
    steps:
      - run: echo ok
`)
	denied(wf) == {"job build matrix includes Intel macOS runner macos-15-large; macOS builds must target arm64"}
}

test_intel_runner_only_in_matrix_exclude_passes if {
	wf := yaml.unmarshal(`
name: CI
on: push
jobs:
  build:
    runs-on: ${{ matrix.os }}
    strategy:
      matrix:
        os: [macos-15-xlarge]
        exclude:
          - os: macos-15-large
    steps:
      - run: echo ok
`)
	count(denied(wf)) == 0
}

test_intel_target_in_step_with_fails if {
	wf := yaml.unmarshal(`
name: CI
on: push
jobs:
  build:
    runs-on: xcode-27
    steps:
      - uses: dtolnay/rust-toolchain@e97e2d8cc328f1b50210efc529dca0028893a2d9
        with:
          targets: x86_64-apple-darwin
`)
	denied(wf) == {"job build, step 1 with input references Intel target x86_64-apple-darwin; macOS builds must target arm64"}
}

test_exception_converts_finding_to_warning if {
	wf := yaml.unmarshal(`
name: CI
on: push
jobs:
  build:
    runs-on: macos-15-large
    steps:
      - run: echo ok
`)
	cfg := {"exceptions": [{"rule": "macos_signing", "file": "ci.yml", "job": "build", "reason": "legacy probe"}]}
	d := workflow_macos_signing.deny_macos_signing with input as wf with data.conftest.file as f.file with data.workflow_policy as cfg
	w := workflow_macos_signing.warn_macos_signing with input as wf with data.conftest.file as f.file with data.workflow_policy as cfg
	count(d) == 0
	w == {"excepted (legacy probe): job build uses Intel macOS runner macos-15-large; macOS builds must target arm64"}
}

test_composite_action_adhoc_signing_and_intel_target_fail if {
	action := yaml.unmarshal(`
name: Build
runs:
  using: composite
  steps:
    - shell: bash
      run: codesign -s - app
    - shell: bash
      run: rustup target add x86_64-apple-darwin
`)
	denied(action) == {
		"composite step 1 uses ad-hoc codesign identity '-'; use Developer ID signing",
		"composite step 2 references Intel target x86_64-apple-darwin; macOS builds must target arm64",
	}
}

test_clean_composite_action_passes if {
	action := yaml.unmarshal(`
name: Build
runs:
  using: composite
  steps:
    - shell: bash
      run: rustup target add aarch64-apple-darwin
`)
	count(denied(action)) == 0
}
