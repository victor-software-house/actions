# Structural layout rules for mise configs and tasks.
# Run with `conftest test --combine --namespace mise_task_layout` over tracked
# mise TOML files (`mise.toml`, `mise.*.toml`, `.config/mise/conf.d/*.toml`,
# and `<task-dir>/**/*.toml` across native mise task directories: `mise-tasks`,
# `.mise-tasks`, `mise/tasks`, `.mise/tasks`, `.config/mise/tasks`) with
# `--data` from `policy/mise-scripts.sh`.
#
# Eleven rules hold for every repository:
# 1. No executable script in a task dir with zero or one command line.
# 2. No multi-line inline shell script or shebang inside a TOML `run` string.
# 3. No `&&` chains inside a TOML `run` string.
# 4. No nested `mise run`, `mise x`, or `mise exec` calls inside TOML tasks or
#    executable task scripts (use `depends`, `run = [{ task = "..." }]`,
#    or direct tool calls; mark explicit fixture probes `# allow-nested-mise`).
# 5. No flat prefixed conf.d files such as `lint-*.toml`.
# 6. No `tools` declarations in task-dir files or env-scoped conf.d/*.<env>.toml.
# 7. No TOML task invoking a task-dir file script through a shell or path.
# 8. No deprecated Tera arg()/option()/flag() macros in TOML run strings.
# 9. No inline MISE_ENV= assignments inside TOML run strings.
# 10. No TOML `run` string invoking a script file through a shell, interpreter,
#     or direct path; set `file = "<path>"` on the task instead.
# 11. No executable script in a task dir whose filename repeats its extension
#     (such as `nu.nu`); move it to `<ext>/_default.<ext>` for the same task name.
package mise_task_layout

import future.keywords.or

flat_prefixes := ["lint-", "hooks-", "specs-", "template-"]

native_task_dirs := [
	".config/mise/tasks",
	".mise-tasks",
	".mise/tasks",
	"mise-tasks",
	"mise/tasks",
]

nested_mise_pattern := `(?:^|[\s;|&(^\x60'"{])mise(?:\s+-[A-Za-z]+(?:\s+\S+)?|\s+--\S+(?:\s+\S+)?)*\s+(?:run|r|x|exec)(?:\s|$)`

chain_pattern := `(?:^|[^&])&&(?:[^&]|$)`

mise_task_interp_pattern := `(?:^|[\s;|&(\x60'"{])(?:(?:bash|zsh|dash|ash|sh|bun|node|deno|python3?|nu|ruby)(?:\s+-[A-Za-z]+)*\s+|uv\s+run(?:\s+--?\S+)*\s+)["']?([^\s"'\x60;|&()]+\.[A-Za-z0-9]+)(?:[\s"'\x60;|&()]|$)`

mise_task_direct_pattern := `(?:^|[;|&(\x60{]\s*)(?:(?:env\s+)?(?:[A-Za-z_][A-Za-z0-9_]*=\S+\s+)*)?["']?([^\s"'\x60;|&()]+\.[A-Za-z0-9]+)(?:[\s"'\x60;|&()]|$)`

script_file_interp_pattern := `^\s*(?:env\s+)?(?:[A-Za-z_][A-Za-z0-9_]*=\S+\s+)*(?:(?:bash|zsh|dash|ash|sh|nu|python3?|ruby)(?:\s+-[A-Za-z]+)*\s+|uv\s+run(?:\s+--?\S+)*\s+)["']?([^\s"'\x60;|&()]+\.(?:sh|bash|zsh|nu|py|rb))["']?(?:\s|$)`

script_file_direct_pattern := `^\s*(?:env\s+)?(?:[A-Za-z_][A-Za-z0-9_]*=\S+\s+)*["']?([^\s"'\x60;|&()]+/[^\s"'\x60;|&()]+\.(?:sh|bash|zsh|nu|py|rb))["']?(?:\s|$)`

deprecated_tera_arg_pattern := `\{\{\s*(?:arg|option|flag)\s*\(`

inline_mise_env_pattern := `(?:^|[\s;|&(^])(?:export\s+)?MISE_ENV=`

# Normalize a relative or absolute path into a forward-slash path with no `./`.
norm_path(path) := trim_prefix(replace(path, "\\", "/"), "./")

basename(path) := parts[count(parts) - 1] if {
	parts := split(norm_path(path), "/")
}

is_conf_d(path) if regex.match(`(?:^|/)(?:\.config/mise|\.mise|mise)/conf\.d/[^/]+\.toml$`, norm_path(path))

match_dir_suffix(p, prefix) := p if startswith(p, prefix)

match_dir_suffix(p, prefix) := substring(p, idx + 1, (count(p) - idx) - 1) if {
	needle := concat("", ["/", prefix])
	idx := indexof(p, needle)
	idx >= 0
}

# Canonical `<native-task-dir>/<rest>` suffix for a path token, picking the
# longest match so `.config/mise/tasks/...` never truncates to `mise/tasks/...`.
task_dir_suffix(raw) := longest if {
	p := norm_path(raw)
	matches := {suffix |
		some dir in native_task_dirs
		prefix := concat("", [dir, "/"])
		suffix := match_dir_suffix(p, prefix)
	}
	count(matches) > 0
	max_len := max([count(s) | some s in matches])
	some longest in matches
	count(longest) == max_len
}

is_task_toml(path) if {
	endswith(norm_path(path), ".toml")
	task_dir_suffix(path)
}

is_root_mise(path) if {
	not is_conf_d(path)
	not is_task_toml(path)
	regex.match(`^mise(?:\.[^/]+)?\.toml$`, basename(path))
}

conf_d_stem(path) := trim_suffix(basename(path), ".toml")

# Extract string commands from one TOML task declaration.
# Structured task steps such as `{ task = "ver check registry" }` are objects,
# not strings, so they are intentionally skipped.
string_entries(raw) := [raw] if is_string(raw)

string_entries(raw) := [entry |
	some entry in raw
	is_string(entry)
] if is_array(raw)

task_runs(decl) := string_entries(object.get(decl, "run", null)) if is_object(decl)

else := string_entries(decl)

# All TOML tasks across mise.toml, mise.*.toml, conf.d/*.toml, and mise-tasks/**/*.toml.
toml_tasks contains {"path": norm_path(doc.path), "name": name, "decl": decl} if {
	some doc in input
	is_root_mise(doc.path) or is_conf_d(doc.path)
	some name, decl in object.get(doc.contents, "tasks", {})
}

toml_tasks contains {"path": norm_path(doc.path), "name": name, "decl": decl} if {
	some doc in input
	is_task_toml(doc.path)
	some name, decl in doc.contents
}

has_multiline_or_shebang(cmd) if {
	trimmed := trim_space(cmd)
	contains(trimmed, "\n") or startswith(trimmed, "#!")
}

# Strip double- and single-quoted string literals in one pass before scanning
# shell code lines so error messages mentioning `mise run ...` do not trigger Rule 4.
strip_quotes(line) := regex.replace(line, `"[^"]*"|'[^']*'`, `""`)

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

script_has_mise_tools(text) if {
	some raw in split(text, "\n")
	regex.match(`^\s*#MISE\s+tools\b`, raw)
}

script_has_nested_mise(text) if {
	some line in script_code_lines(text)
	regex.match(nested_mise_pattern, strip_quotes(line))
}

is_task_lib(target) if {
	some dir in native_task_dirs
	startswith(target, concat("", [dir, "/lib/"]))
}

is_in_task_dir(target) if task_dir_suffix(target)

wrapped_mise_task_targets(cmd) := {target |
	some pattern in [mise_task_interp_pattern, mise_task_direct_pattern]
	some match in regex.find_all_string_submatch_n(pattern, cmd, -1)
	target := task_dir_suffix(match[1])
	not is_task_lib(target)
}

wrapped_script_file_targets(cmd) := {target |
	some pattern in [script_file_interp_pattern, script_file_direct_pattern]
	some match in regex.find_all_string_submatch_n(pattern, cmd, -1)
	target := match[1]
	not is_in_task_dir(target)
}

mise_scripts_loaded if is_object(data.mise_scripts)

deny contains "mise_scripts data is not loaded; pass policy/mise-scripts.sh's output with --data" if not mise_scripts_loaded

# Rule 1: no zero-line or one-line executable script file tasks.
deny contains $"{path} has {lines} command line(s); move short tasks into mise-tasks/<group>.toml or .config/mise/conf.d/<group>.toml" if {
	some path, text in data.mise_scripts
	lines := count(script_code_lines(text))
	lines <= 1
}

# Rule 2: no multi-line inline shell or shebang inside TOML run strings.
deny contains $"{item.path} task {sprintf("%q", [item.name])} runs a multi-line or shebang inline script; move it to a dedicated script file" if {
	some item in toml_tasks
	some cmd in task_runs(item.decl)
	has_multiline_or_shebang(cmd)
}

# Rule 3: no && chains in TOML run strings.
deny contains $"{item.path} task {sprintf("%q", [item.name])} chains commands with &&; use a run array or depends" if {
	some item in toml_tasks
	some cmd in task_runs(item.decl)
	regex.match(chain_pattern, cmd)
}

# Rule 4: no nested `mise run`, `mise x`, or `mise exec` in TOML or script tasks.
deny contains $"{item.path} task {sprintf("%q", [item.name])} invokes nested mise run/x/exec; use depends, run = [\{ task = \"...\" }], or direct tool calls" if {
	some item in toml_tasks
	some cmd in task_runs(item.decl)
	regex.match(nested_mise_pattern, cmd)
}

deny contains $"{path} invokes nested mise run/x/exec; use depends or direct tool calls (or mark a fixture probe with # allow-nested-mise)" if {
	some path, text in data.mise_scripts
	not script_allows_nested(text)
	script_has_nested_mise(text)
}

# Rule 5: no flat prefixed conf.d files.
deny contains $"{norm_path(doc.path)} uses a flat prefix; group it into {group}.toml" if {
	some doc in input
	is_conf_d(doc.path)
	name := basename(doc.path)
	some prefix in flat_prefixes
	startswith(name, prefix)
	group := trim_suffix(prefix, "-")
}

# Rule 6: no tools declared inside mise-tasks/ files or env-scoped conf.d/*.<env>.toml.
deny contains $"{item.path} task {sprintf("%q", [item.name])} declares tools inside mise-tasks/; move tools to mise.toml or mise.<env>.toml to avoid duplicate lock entries" if {
	some item in toml_tasks
	is_task_toml(item.path)
	is_object(item.decl)
	object.get(item.decl, "tools", null) != null
}

deny contains $"{path} declares #MISE tools inside mise-tasks/; move tools to mise.toml or mise.<env>.toml to avoid duplicate lock entries" if {
	some path, text in data.mise_scripts
	script_has_mise_tools(text)
}

deny contains $"{norm_path(doc.path)} declares tools in an env-scoped conf.d file; mise locks those into base mise.lock, so move them to mise.<env>.toml" if {
	some doc in input
	is_conf_d(doc.path)
	contains(conf_d_stem(doc.path), ".")
	env_conf_d_has_tools(doc.contents)
}

env_conf_d_has_tools(contents) if object.get(contents, "tools", null) != null

env_conf_d_has_tools(contents) if {
	some _, decl in object.get(contents, "tasks", {})
	is_object(decl)
	object.get(decl, "tools", null) != null
}

# Rule 7: no TOML task invoking a mise-tasks/ script directly via shell or path.
deny contains $"{item.path} task {sprintf("%q", [item.name])} invokes {target} via shell or path; move the script to its namespace path under mise-tasks/ or call it with run = [\{ task = \"...\" }]" if {
	some item in toml_tasks
	some cmd in task_runs(item.decl)
	some target in wrapped_mise_task_targets(cmd)
}

# Rule 8: no deprecated Tera arg()/option()/flag() macros in TOML run strings.
deny contains $"{item.path} task {sprintf("%q", [item.name])} uses deprecated Tera arg()/option()/flag() macros; declare arguments with a usage spec instead" if {
	some item in toml_tasks
	some cmd in task_runs(item.decl)
	regex.match(deprecated_tera_arg_pattern, cmd)
}

# Rule 9: no inline MISE_ENV= inside TOML run strings.
deny contains $"{item.path} task {sprintf("%q", [item.name])} sets MISE_ENV inline; load profiles through mise config or the caller environment" if {
	some item in toml_tasks
	some cmd in task_runs(item.decl)
	regex.match(inline_mise_env_pattern, strip_quotes(cmd))
}

# Rule 10: no TOML run string invoking a script file via interpreter or direct path.
deny contains $"{item.path} task {sprintf("%q", [item.name])} invokes script {target} in run; set file = {sprintf("%q", [target])} on the task instead" if {
	some item in toml_tasks
	some cmd in task_runs(item.decl)
	some target in wrapped_script_file_targets(cmd)
}

stuttering_script_target(path) := $"{dir}{stem}/_default.{ext}" if {
	normalized := norm_path(path)
	name := basename(normalized)
	parts := split(name, ".")
	count(parts) == 2
	stem := parts[0]
	ext := parts[1]
	stem != ""
	lower(stem) == lower(ext)
	dir := trim_suffix(normalized, name)
}

# Rule 11: no stuttering script filenames (`<ext>.<ext>`) under mise-tasks/.
deny contains $"{norm_path(path)} repeats its extension in the file name; rename it to {suggested} to keep the same task name" if {
	some path, _ in data.mise_scripts
	suggested := stuttering_script_target(path)
}
