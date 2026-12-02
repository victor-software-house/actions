# Structural layout rules for mise configs and tasks.
# Run with `conftest test --combine --namespace mise_task_layout` over tracked
# mise TOML files (`mise.toml`, `mise.*.toml`, `.config/mise/conf.d/*.toml`,
# and `mise-tasks/**/*.toml`) with `--data` from `policy/mise-scripts.sh`.
#
# Ten rules hold for every repository:
# 1. No executable script in mise-tasks/ with zero or one command line.
# 2. No multi-line inline shell script or shebang inside a TOML `run` string.
# 3. No `&&` chains inside a TOML `run` string.
# 4. No nested `mise run`, `mise x`, or `mise exec` calls inside TOML tasks or
#    executable mise-tasks/ scripts (use `depends`, `run = [{ task = "..." }]`,
#    or direct tool calls; mark explicit fixture probes `# allow-nested-mise`).
# 5. No flat prefixed conf.d files such as `lint-*.toml`.
# 6. No `tools` declarations in mise-tasks/ files or env-scoped conf.d/*.<env>.toml.
# 7. No TOML task invoking a mise-tasks/ file script through a shell or path.
# 8. No deprecated Tera arg()/option()/flag() macros in TOML run strings.
# 9. No inline MISE_ENV= assignments inside TOML run strings or mise-tasks/ scripts.
# 10. No hand-made top-level CLI argument or usage parsing in executable
#     mise-tasks/ scripts (use #USAGE specs; mark raw wrappers `# allow-raw-args`).
package mise_task_layout

import rego.v1

flat_prefixes := ["lint-", "hooks-", "specs-", "template-"]

nested_mise_pattern := "(?:^|[\\s;|&(^`'\"{])mise(?:\\s+-[A-Za-z]+(?:\\s+\\S+)?|\\s+--\\S+(?:\\s+\\S+)?)*\\s+(?:run|r|x|exec)(?:\\s|$)"

chain_pattern := `(?:^|[^&])&&(?:[^&]|$)`

mise_task_script_pattern := "(?:^|[;&(|`{]\\s*)(?:(?:env\\s+(?:[A-Za-z_][A-Za-z0-9_]*=\\S+\\s+)*)?(?:(?:bash|zsh|dash|ash|sh|bun|node|deno|python3?|nu|ruby)(?:\\s+-[A-Za-z]+)*\\s+|uv\\s+run(?:\\s+--?\\S+)*\\s+))?(?:\\./)?(mise-tasks/[^\\s\"'`;|&)]+\\.[A-Za-z0-9]+)(?:[\\s\"'`;|&)]|$)"

deprecated_tera_arg_pattern := `\{\{\s*(?:arg|option|flag)\s*\(`

inline_mise_env_pattern := `(?:^|[\s;|&(^])(?:export\s+)?MISE_ENV=`

manual_usage_pattern := `(?i)\busage:\s*(?:\$0|\$\{0\})`

top_level_positional_arg_pattern := `^(?:[A-Za-z_][A-Za-z0-9_]*=.*\$\{?[1-9](?:[^0-9]|$)|case\s+["']?\$\{?[1-9@*]|shift(?:\s|$)|while\s+(?:\[\[?\s*\$#|getopts\b|\(\(\s*\$#)|getopts\b)`

# Normalize a relative or absolute path into a forward-slash path with no `./`.
norm_path(path) := trim_prefix(replace(path, "\\", "/"), "./")

basename(path) := parts[count(parts) - 1] if {
	parts := split(norm_path(path), "/")
}

is_conf_d(path) if {
	regex.match(`(?:^|/)(?:\.config/mise|\.mise|mise)/conf\.d/[^/]+\.toml$`, norm_path(path))
}

is_task_toml(path) if {
	regex.match(`(?:^|/)mise-tasks/.+\.toml$`, norm_path(path))
}

is_root_mise(path) if {
	not is_conf_d(path)
	not is_task_toml(path)
	base := basename(path)
	regex.match(`^mise(?:\.[^/]+)?\.toml$`, base)
}

conf_d_stem(path) := trim_suffix(basename(path), ".toml")

# Extract string commands from one TOML task declaration.
# Structured task steps such as `{ task = "ver check registry" }` are objects,
# not strings, so they are intentionally skipped.
task_runs(decl) := [decl] if {
	is_string(decl)
}

task_runs(decl) := [entry |
	is_array(decl)
	some entry in decl
	is_string(entry)
] if {
	is_array(decl)
}

task_runs(decl) := [raw] if {
	is_object(decl)
	raw := object.get(decl, "run", null)
	is_string(raw)
}

task_runs(decl) := [entry |
	is_object(decl)
	raw := object.get(decl, "run", null)
	is_array(raw)
	some entry in raw
	is_string(entry)
] if {
	is_object(decl)
	is_array(object.get(decl, "run", null))
}

# All TOML tasks across mise.toml, mise.*.toml, conf.d/*.toml, and mise-tasks/**/*.toml.
toml_tasks contains {"path": norm_path(doc.path), "name": name, "decl": decl} if {
	some doc in input
	is_root_mise(doc.path)
	some name, decl in object.get(doc.contents, "tasks", {})
}

toml_tasks contains {"path": norm_path(doc.path), "name": name, "decl": decl} if {
	some doc in input
	is_conf_d(doc.path)
	some name, decl in object.get(doc.contents, "tasks", {})
}

toml_tasks contains {"path": norm_path(doc.path), "name": name, "decl": decl} if {
	some doc in input
	is_task_toml(doc.path)
	some name, decl in doc.contents
}

has_multiline_or_shebang(cmd) if contains(trim_space(cmd), "\n")

has_multiline_or_shebang(cmd) if startswith(trim_space(cmd), "#!")

# Strip double- and single-quoted string literals before scanning shell code
# lines so error messages mentioning `mise run ...` do not trigger Rule 4.
strip_quotes(line) := regex.replace(regex.replace(line, `"[^"]*"`, `""`), `'[^']*'`, `''`)

script_code_lines(text) := [trimmed |
	some raw in split(text, "\n")
	trimmed := trim_space(raw)
	trimmed != ""
	not startswith(trimmed, "#")
]

script_allows_nested(text) if {
	some raw in split(text, "\n")
	regex.match(`^\s*#\s*allow-nested-mise\b`, raw)
}

script_allows_raw_args(text) if {
	some raw in split(text, "\n")
	regex.match(`^\s*#\s*allow-raw-args\b`, raw)
}

script_has_mise_tools(text) if {
	some raw in split(text, "\n")
	regex.match(`^\s*#MISE\s+tools\b`, raw)
}

script_has_nested_mise(text) if {
	some line in script_code_lines(text)
	regex.match(nested_mise_pattern, strip_quotes(line))
}

script_has_inline_mise_env(text) if {
	some line in script_code_lines(text)
	regex.match(inline_mise_env_pattern, strip_quotes(line))
}

script_has_manual_arg_parsing(text) if {
	some raw in split(text, "\n")
	trimmed := trim_space(raw)
	trimmed != ""
	not startswith(trimmed, "#")
	regex.match(manual_usage_pattern, raw)
}

script_has_manual_arg_parsing(text) if {
	some raw in split(text, "\n")
	raw != ""
	not startswith(raw, "#")
	not startswith(raw, " ")
	not startswith(raw, "\t")
	regex.match(top_level_positional_arg_pattern, raw)
}

wrapped_mise_task_targets(cmd) := [target |
	some match in regex.find_all_string_submatch_n(mise_task_script_pattern, cmd, -1)
	target := match[1]
	not startswith(target, "mise-tasks/lib/")
]

mise_scripts_loaded if {
	is_object(data.mise_scripts)
}

deny contains "mise_scripts data is not loaded; pass policy/mise-scripts.sh's output with --data" if {
	not mise_scripts_loaded
}

# Rule 1: no zero-line or one-line executable script file tasks.
deny contains msg if {
	some path, text in data.mise_scripts
	lines := count(script_code_lines(text))
	lines <= 1
	msg := sprintf("%s has %d command line(s); move short tasks into mise-tasks/<group>.toml or .config/mise/conf.d/<group>.toml", [path, lines])
}

# Rule 2: no multi-line inline shell or shebang inside TOML run strings.
deny contains msg if {
	some item in toml_tasks
	some cmd in task_runs(item.decl)
	has_multiline_or_shebang(cmd)
	msg := sprintf("%s task %q runs a multi-line or shebang inline script; move it to a dedicated script file", [item.path, item.name])
}

# Rule 3: no && chains in TOML run strings.
deny contains msg if {
	some item in toml_tasks
	some cmd in task_runs(item.decl)
	regex.match(chain_pattern, cmd)
	msg := sprintf("%s task %q chains commands with &&; use a run array or depends", [item.path, item.name])
}

# Rule 4: no nested `mise run`, `mise x`, or `mise exec` in TOML or script tasks.
deny contains msg if {
	some item in toml_tasks
	some cmd in task_runs(item.decl)
	regex.match(nested_mise_pattern, cmd)
	msg := sprintf("%s task %q invokes nested mise run/x/exec; use depends, run = [{ task = \"...\" }], or direct tool calls", [item.path, item.name])
}

deny contains msg if {
	some path, text in data.mise_scripts
	not script_allows_nested(text)
	script_has_nested_mise(text)
	msg := sprintf("%s invokes nested mise run/x/exec; use depends or direct tool calls (or mark a fixture probe with # allow-nested-mise)", [path])
}

# Rule 5: no flat prefixed conf.d files.
deny contains msg if {
	some doc in input
	is_conf_d(doc.path)
	name := basename(doc.path)
	some prefix in flat_prefixes
	startswith(name, prefix)
	group := trim_suffix(prefix, "-")
	msg := sprintf("%s uses a flat prefix; group it into %s.toml", [norm_path(doc.path), group])
}

# Rule 6: no tools declared inside mise-tasks/ files or env-scoped conf.d/*.<env>.toml.
deny contains msg if {
	some item in toml_tasks
	is_task_toml(item.path)
	is_object(item.decl)
	object.get(item.decl, "tools", null) != null
	msg := sprintf("%s task %q declares tools inside mise-tasks/; move tools to mise.toml or mise.<env>.toml to avoid duplicate lock entries", [item.path, item.name])
}

deny contains msg if {
	some path, text in data.mise_scripts
	script_has_mise_tools(text)
	msg := sprintf("%s declares #MISE tools inside mise-tasks/; move tools to mise.toml or mise.<env>.toml to avoid duplicate lock entries", [path])
}

deny contains msg if {
	some doc in input
	is_conf_d(doc.path)
	contains(conf_d_stem(doc.path), ".")
	env_conf_d_has_tools(doc.contents)
	msg := sprintf("%s declares tools in an env-scoped conf.d file; mise locks those into base mise.lock, so move them to mise.<env>.toml", [norm_path(doc.path)])
}

env_conf_d_has_tools(contents) if object.get(contents, "tools", null) != null

env_conf_d_has_tools(contents) if {
	some _, decl in object.get(contents, "tasks", {})
	is_object(decl)
	object.get(decl, "tools", null) != null
}

# Rule 7: no TOML task invoking a mise-tasks/ script directly via shell or path.
deny contains msg if {
	some item in toml_tasks
	some cmd in task_runs(item.decl)
	some target in wrapped_mise_task_targets(cmd)
	msg := sprintf("%s task %q invokes %s via shell or path; move the script to its namespace path under mise-tasks/ or call it with run = [{ task = \"...\" }]", [item.path, item.name, target])
}

# Rule 8: no deprecated Tera arg()/option()/flag() macros in TOML run strings.
deny contains msg if {
	some item in toml_tasks
	some cmd in task_runs(item.decl)
	regex.match(deprecated_tera_arg_pattern, cmd)
	msg := sprintf("%s task %q uses deprecated Tera arg()/option()/flag() macros; declare arguments with a usage spec instead", [item.path, item.name])
}

# Rule 9: no inline MISE_ENV= inside TOML run strings or executable mise-tasks/ scripts.
deny contains msg if {
	some item in toml_tasks
	some cmd in task_runs(item.decl)
	regex.match(inline_mise_env_pattern, strip_quotes(cmd))
	msg := sprintf("%s task %q sets MISE_ENV inline; load profiles through mise config or the caller environment", [item.path, item.name])
}

deny contains msg if {
	some path, text in data.mise_scripts
	not script_allows_nested(text)
	script_has_inline_mise_env(text)
	msg := sprintf("%s sets MISE_ENV inline; load profiles through mise config or the caller environment (or mark a fixture probe with # allow-nested-mise)", [path])
}

# Rule 10: no hand-made top-level CLI argument or usage parsing in executable mise-tasks/ scripts.
deny contains msg if {
	some path, text in data.mise_scripts
	not script_allows_raw_args(text)
	script_has_manual_arg_parsing(text)
	msg := sprintf("%s parses CLI arguments or prints usage by hand; declare arguments and flags with #USAGE headers (or shared .usage.kdl) and read ${usage_<name>}", [path])
}
