package mise_task_layout

import rego.v1

test_clean_repository_passes if {
	msgs := deny with input as [
		{
			"path": "mise.toml",
			"contents": {"tasks": {
				"verify": {"depends": ["lint", "test"]},
				"check:registry": {"run": [{"task": "ver check registry"}]},
				"build": {"run": ["cargo build", "cargo test"]},
			}},
		},
		{
			"path": ".config/mise/conf.d/lint.toml",
			"contents": {"tasks": {
				"lint:typos": {"run": "typos --force-exclude", "tools": {"typos": "1.52.2"}},
			}},
		},
		{
			"path": "mise-tasks/check.toml",
			"contents": {
				"check:fmt": {"run": "cargo fmt --check"},
			},
		},
	] with data.mise_scripts as {
		"mise-tasks/check/verify.sh": "#!/bin/sh\nset -eu\necho \"run mise run foo\"\ncargo test\n",
	}
	count(msgs) == 0
}

test_denies_one_line_script if {
	msgs := deny with input as [] with data.mise_scripts as {
		"mise-tasks/check/short.sh": "#!/bin/sh\necho ok\n",
	}
	count(msgs) == 1
	some msg in msgs
	contains(msg, "1 command line(s)")
}

test_denies_multiline_inline_toml_run if {
	msgs := deny with input as [{
		"path": "mise.toml",
		"contents": {"tasks": {
			"bad": {"run": "echo a\necho b"},
		}},
	}] with data.mise_scripts as {}
	count(msgs) == 1
	some msg in msgs
	contains(msg, "multi-line or shebang")
}

test_denies_shebang_inline_toml_run if {
	msgs := deny with input as [{
		"path": "mise-tasks/check.toml",
		"contents": {
			"bad": {"run": "#!/bin/sh"},
		},
	}] with data.mise_scripts as {}
	count(msgs) == 1
	some msg in msgs
	contains(msg, "multi-line or shebang")
}

test_denies_and_and_chain_in_toml_run if {
	msgs := deny with input as [{
		"path": "mise.toml",
		"contents": {"tasks": {
			"chained": {"run": "cargo fmt --check && cargo clippy"},
		}},
	}] with data.mise_scripts as {}
	count(msgs) == 1
	some msg in msgs
	contains(msg, "chains commands with &&")
}

test_denies_nested_mise_run_in_toml_but_allows_structured_task_step if {
	bad := deny with input as [{
		"path": "mise.toml",
		"contents": {"tasks": {
			"check:registry": {"run": "mise run ver check registry"},
			"alias": {"run": "mise r check"},
			"short_flag": {"run": "mise -q run check"},
			"short_flag_arg": {"run": "mise -E ci r check"},
			"backtick": {"run": "echo `mise x -- tool`"},
			"quoted_sh": {"run": "sh -c \"mise run check\""},
			"single_quoted_sh": {"run": "sh -c 'mise x -- tool'"},
			"brace_group": {"run": "{ mise run check; }"},
		}},
	}] with data.mise_scripts as {}
	count(bad) == 8

	good := deny with input as [{
		"path": "mise.toml",
		"contents": {"tasks": {
			"check:registry": {"run": [{"task": "ver check registry"}]},
			"lock": {"run": "mise lock --platform linux-x64"},
		}},
	}] with data.mise_scripts as {}
	count(good) == 0
}

test_denies_nested_mise_x_in_script_unless_allowed if {
	bad := deny with input as [] with data.mise_scripts as {
		"mise-tasks/check/run.sh": "#!/bin/sh\nset -eu\nmise x -- cargo check\n",
	}
	count(bad) == 1

	allowed := deny with input as [] with data.mise_scripts as {
		"mise-tasks/check/probe.sh": "#!/bin/sh\n# allow-nested-mise\nset -eu\nmise run smoke\n",
	}
	count(allowed) == 0
}

test_denies_flat_conf_d_prefix if {
	msgs := deny with input as [{
		"path": ".config/mise/conf.d/lint-typos.toml",
		"contents": {"tasks": {"lint:typos": {"run": "typos"}}},
	}] with data.mise_scripts as {}
	count(msgs) == 1
	some msg in msgs
	contains(msg, "flat prefix")
}

test_denies_tools_in_mise_tasks_toml_and_script_and_env_conf_d if {
	msgs := deny with input as [
		{
			"path": "mise-tasks/check.toml",
			"contents": {"check:x": {"run": "foo", "tools": {"foo": "1.0.0"}}},
		},
		{
			"path": ".config/mise/conf.d/lint.ci.toml",
			"contents": {"tools": {"typos": "1.52.2"}},
		},
	] with data.mise_scripts as {
		"mise-tasks/check/tools.sh": "#!/bin/sh\n#MISE tools={\"foo\":\"1.0.0\"}\nset -eu\nfoo --check\n",
	}
	count(msgs) == 3
}

test_denies_when_mise_scripts_data_missing if {
	msgs := deny with input as []
	count(msgs) == 1
	some msg in msgs
	contains(msg, "mise_scripts data is not loaded")
}

test_denies_shell_wrapping_mise_tasks_scripts if {
	bad := deny with input as [{
		"path": "mise.toml",
		"contents": {"tasks": {
			"verify:test:unit": {"run": "bash mise-tasks/test/nextest.sh unit"},
			"verify:features:1": {"run": "sh mise-tasks/check/features.sh"},
			"direct": {"run": "./mise-tasks/check/size.sh"},
			"bun_script": {"run": "bun mise-tasks/check/literals.ts"},
			"uv_script": {"run": "uv run mise-tasks/check/audit.py"},
		}},
	}] with data.mise_scripts as {}
	count(bad) == 5

	good := deny with input as [{
		"path": "mise.toml",
		"contents": {"tasks": {
			"verify:test:unit": {"run": [{"task": "verify:test unit"}]},
			"test:scripts": {"run": "bun test ./oracle/ ./mise-tasks/"},
			"lib_helper": {"run": "bash mise-tasks/lib/helper.sh"},
			"check_absent": {"run": "test ! -e mise-tasks/check/local.sh || exit 1"},
		}},
	}] with data.mise_scripts as {}
	count(good) == 0
}

test_denies_deprecated_tera_arg_macros if {
	bad := deny with input as [{
		"path": "mise.toml",
		"contents": {"tasks": {
			"a": {"run": "cargo test {{arg(name=\"file\")}}"},
			"b": {"run": "deploy {{ option(name=\"env\") }}"},
			"c": {"run": "build {{flag(name=\"verbose\")}}"},
		}},
	}] with data.mise_scripts as {}
	count(bad) == 3

	good := deny with input as [{
		"path": "mise.toml",
		"contents": {"tasks": {
			"a": {
				"usage": "arg \"<file>\"",
				"run": "cargo test \"${usage_file?}\"",
			},
		}},
	}] with data.mise_scripts as {}
	count(good) == 0
}

test_denies_inline_mise_env_in_toml_and_scripts if {
	bad := deny with input as [{
		"path": "mise-tasks/check.toml",
		"contents": {
			"check:bench": {"run": "MISE_ENV=ci,bench cargo test"},
		},
	}] with data.mise_scripts as {
		"mise-tasks/check/bench.sh": "#!/usr/bin/env bash\nset -euo pipefail\nexport MISE_ENV=dev,bench\ncargo test\n",
	}
	count(bad) == 2

	allowed := deny with input as [] with data.mise_scripts as {
		"mise-tasks/check/probe.sh": "#!/usr/bin/env bash\n# allow-nested-mise\nset -euo pipefail\nMISE_ENV=ci cargo test\n",
	}
	count(allowed) == 0
}

test_denies_manual_arg_parsing_in_file_tasks_but_allows_helper_functions_and_usage if {
	bad := deny with input as [] with data.mise_scripts as {
		"mise-tasks/verify/a.sh": "#!/usr/bin/env bash\nset -euo pipefail\nsuite=\"${1:-}\"\necho \"$suite\"\n",
		"mise-tasks/verify/b.sh": "#!/usr/bin/env bash\nset -euo pipefail\ncase \"$1\" in\n  unit) echo ok ;;\nesac\n",
		"mise-tasks/verify/c.sh": "#!/usr/bin/env bash\nset -euo pipefail\nshift\necho \"$@\"\n",
		"mise-tasks/verify/d.sh": "#!/usr/bin/env bash\nset -euo pipefail\nwhile [[ $# -gt 0 ]]; do\n  echo \"$1\"\n  shift\ndone\n",
		"mise-tasks/verify/e.sh": "#!/usr/bin/env bash\nset -euo pipefail\necho \"usage: $0 <suite>\" >&2\nexit 2\n",
	}
	count(bad) == 5

	good := deny with input as [] with data.mise_scripts as {
		"mise-tasks/verify/test.sh": "#!/usr/bin/env bash\n#USAGE arg \"<suite>\"\nset -euo pipefail\nhelper() {\n  local name=$1\n  shift\n  echo \"$name\"\n}\nhelper \"${usage_suite?}\"\n",
		"mise-tasks/check/size.sh": "#!/usr/bin/env bash\nset -euo pipefail\nawk '\n  $1 == \".text\" { text = $2 }\n' /dev/null\necho done\n",
		"mise-tasks/codegen.sh": "#!/usr/bin/env bash\n# allow-raw-args\nset -euo pipefail\nbase=\"${1:-origin/main}\"\necho \"$base\"\n",
	}
	count(good) == 0
}
