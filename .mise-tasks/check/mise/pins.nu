#!/usr/bin/env nu
#MISE description="Every tracked mise.toml declares the same min_version as the repository root mise.toml"
#MISE tags=["check"]

# Nested mise configs (such as renovate/mise.toml, which sparse-checkout runs
# without the root) must keep their min_version equal to the root mise.toml so
# a single bump moves every config in the repository.

def main []: nothing -> nothing {
    let root = (^git rev-parse --show-toplevel | str trim)
    let root_config = ($root | path join "mise.toml")
    let root_ver = (open $root_config | get --optional min_version)
    if ($root_ver | is-empty) {
        print -e "✘ mise.toml has no top-level min_version"
        exit 1
    }

    let configs = (
        ^git -C $root ls-files -z -- ':(glob)**/mise.toml' ':(exclude)**/tests/fixtures/**' ':(exclude)**/testdata/**'
        | split row (char nul)
        | where {|p| not ($p | is-empty) and $p != "mise.toml" }
    )

    let drifted = (
        $configs
        | each {|rel|
            let ver = (open ($root | path join $rel) | get --optional min_version)
            { file: $rel, version: $ver }
        }
        | where {|row| $row.version != $root_ver }
    )

    if not ($drifted | is-empty) {
        for row in $drifted {
            let found = if ($row.version | is-empty) { "(missing)" } else { $row.version }
            print -e $"✘ ($row.file): min_version is ($found), expected ($root_ver) from mise.toml"
        }
        exit 1
    }

    print $"✔ every tracked mise.toml matches root min_version ($root_ver)"
}
