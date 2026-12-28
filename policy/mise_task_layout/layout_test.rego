package mise_task_layout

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
	]
		with data.mise_scripts as {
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
	}]
		with data.mise_scripts as {}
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
	}]
		with data.mise_scripts as {}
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
	}]
		with data.mise_scripts as {}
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
	}]
		with data.mise_scripts as {}
	count(bad) == 8

	good := deny with input as [{
		"path": "mise.toml",
		"contents": {"tasks": {
			"check:registry": {"run": [{"task": "ver check registry"}]},
			"lock": {"run": "mise lock --platform linux-x64"},
		}},
	}]
		with data.mise_scripts as {}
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
	}]
		with data.mise_scripts as {}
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
	]
		with data.mise_scripts as {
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
			"config_root": {"run": "bash {{config_root}}/mise-tasks/test/foo.sh"},
			"proj_root": {"run": "$MISE_PROJECT_ROOT/mise-tasks/check/size.sh"},
			"env_direct": {"run": "env FOO=1 ./mise-tasks/check/size.sh"},
		}},
	}]
		with data.mise_scripts as {}
	count(bad) == 8

	good := deny with input as [{
		"path": "mise.toml",
		"contents": {"tasks": {
			"verify:test:unit": {"run": [{"task": "verify:test unit"}]},
			"test:scripts": {"run": "bun test ./oracle/ ./mise-tasks/"},
			"test:file": {"run": "bun test mise-tasks/check/literals.test.ts"},
			"lint:sh": {"run": "shellcheck mise-tasks/check/foo.sh"},
			"lint:py": {"run": "ruff check mise-tasks/check/audit.py"},
			"fmt:sh": {"run": "shfmt -d mise-tasks/test/nextest.sh"},
			"lib_helper": {"run": "bash mise-tasks/lib/helper.sh"},
			"check_absent": {"run": "test ! -e mise-tasks/check/local.sh || exit 1"},
		}},
	}]
		with data.mise_scripts as {}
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
	}]
		with data.mise_scripts as {}
	count(bad) == 3

	good := deny with input as [{
		"path": "mise.toml",
		"contents": {"tasks": {
			"a": {
				"usage": "arg \"<file>\"",
				"run": "cargo test \"${usage_file?}\"",
			},
		}},
	}]
		with data.mise_scripts as {}
	count(good) == 0
}

test_denies_inline_mise_env_in_toml if {
	bad := deny with input as [{
		"path": "mise-tasks/check.toml",
		"contents": {
			"check:bench": {"run": "MISE_ENV=ci,bench cargo test"},
		},
	}]
		with data.mise_scripts as {}
	count(bad) == 1
}

test_denies_shell_wrapping_script_files_in_toml_run if {
	bad := deny with input as [{
		"path": "mise-tasks/hooks.toml",
		"contents": {
			"hooks:lockfile": {"run": "sh template/.config/mise/scripts/hooks/lockfile.sh"},
			"hooks:pushed": {"run": "bash template/.config/mise/scripts/hooks/pushed.sh"},
			"nu_script": {"run": "nu scripts/check.nu"},
			"py_script": {"run": "python3 scripts/check.py"},
			"direct_script": {"run": "./scripts/check.sh"},
		},
	}]
		with data.mise_scripts as {}
	count(bad) == 5

	good := deny with input as [{
		"path": "mise-tasks/hooks.toml",
		"contents": {
			"hooks:lockfile": {"file": "template/.config/mise/scripts/hooks/lockfile.sh"},
			"nu_expr": {"run": "use lib/render.nu; render all"},
			"bun_dev": {"run": "bun --watch src/server/index.ts"},
			"inline_sh": {"run": "sh -c 'echo ok'"},
		},
	}]
		with data.mise_scripts as {}
	count(good) == 0
}

test_denies_stuttering_script_filename if {
	body := "#!/usr/bin/env nu\nlet x = 1\nprint $x\n"
	bad := deny with input as [] with data.mise_scripts as {
		"mise-tasks/check/nu.nu": body,
		"mise-tasks/lint/sh.sh": "#!/bin/sh\nset -eu\necho ok\n",
	}
	bad == {
		"mise-tasks/check/nu.nu repeats its extension in the file name; rename it to mise-tasks/check/nu/_default.nu to keep the same task name",
		"mise-tasks/lint/sh.sh repeats its extension in the file name; rename it to mise-tasks/lint/sh/_default.sh to keep the same task name",
	}

	good := deny with input as [] with data.mise_scripts as {
		"mise-tasks/check/nu/_default.nu": body,
		"mise-tasks/format/toml.sh": "#!/bin/sh\nset -eu\necho ok\n",
	}
	count(good) == 0
}

test_supports_hidden_and_config_native_task_dirs if {
	bad_toml := deny with input as [
		{
			"path": ".mise-tasks/check.toml",
			"contents": {"check:bad": {"run": "echo ok", "tools": {"jq": "1.8.2"}}},
		},
		{
			"path": ".config/mise/tasks/test.toml",
			"contents": {
				"wrap": {"run": "sh .mise-tasks/check/run.sh"},
				"wrap_cfg": {"run": "bash .config/mise/tasks/check/run.sh"},
				"wrap_nested": {"run": "sh .mise-tasks/sub/.mise-tasks/run.sh"},
			},
		},
	]
		with data.mise_scripts as {}
	bad_toml == {
		".mise-tasks/check.toml task \"check:bad\" declares tools inside mise-tasks/; move tools to mise.toml or mise.<env>.toml to avoid duplicate lock entries",
		".config/mise/tasks/test.toml task \"wrap\" invokes .mise-tasks/check/run.sh via shell or path; move the script to its namespace path under mise-tasks/ or call it with run = [{ task = \"...\" }]",
		".config/mise/tasks/test.toml task \"wrap_cfg\" invokes .config/mise/tasks/check/run.sh via shell or path; move the script to its namespace path under mise-tasks/ or call it with run = [{ task = \"...\" }]",
		".config/mise/tasks/test.toml task \"wrap_nested\" invokes .mise-tasks/sub/.mise-tasks/run.sh via shell or path; move the script to its namespace path under mise-tasks/ or call it with run = [{ task = \"...\" }]",
	}

	good_lib := deny with input as [{
		"path": ".mise-tasks/check.toml",
		"contents": {
			"helper_dot": {"run": "sh .mise-tasks/lib/helper.sh"},
			"helper_cfg": {"run": "sh .config/mise/tasks/lib/helper.sh"},
		},
	}]
		with data.mise_scripts as {
			".mise-tasks/check/nu/_default.nu": "#!/usr/bin/env nu\nlet x = 1\nprint $x\n",
			".config/mise/tasks/test/smoke.sh": "#!/bin/sh\nset -eu\necho ok\n",
		}
	count(good_lib) == 0
}
