#!/usr/bin/env bash
#MISE description="build-scope classifies docs, pure Version PRs, and code diffs accurately"
#MISE tags=["check"]
set -euo pipefail

script="$PWD/build-scope/build-scope.sh"
work=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$work"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR

cd "$work"
git init -q -b main
git config user.name test
git config user.email test@example.com

mkdir -p crates/demo/src openspec .changeset
cat >Cargo.toml <<'EOF'
[workspace]
members = ["crates/demo"]

[workspace.package]
version = "0.1.0"

[workspace.dependencies]
demo = { path = "crates/demo", version = "=0.1.0" }
serde = { version = "1.0.228" }

[dependencies.ext]
version = "1.0.0"

[dependencies.local_dep]
path = "crates/demo"
version = "=0.1.0"
EOF
cat >crates/demo/Cargo.toml <<'EOF'
[package]
name = "demo"
version.workspace = true
readme = "README.md"
EOF
cat >crates/demo/src/lib.rs <<'EOF'
#![doc = include_str!("../../../README.md")]
pub fn hi() {}
EOF
cat >Cargo.lock <<'EOF'
version = 4

[[package]]
name = "demo"
version = "0.1.0"
dependencies = [
 "serde",
]

[[package]]
name = "serde"
version = "1.0.228"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "abc"
EOF
cat >package.json <<'EOF'
{
  "name": "demo",
  "version": "0.1.0",
  "dependencies": {
    "zod": "4.0.0"
  }
}
EOF
cat >bun.lock <<'EOF'
{
  "lockfileVersion": 1,
  "workspaces": {
    "": {
      "name": "demo",
      "version": "0.1.0"
    }
  },
  "packages": {
    "zod": ["zod@4.0.0", "", {}, "sha512-aaa"]
  }
}
EOF
printf '0.1.0\n' >VERSION
cat >project.yml <<'EOF'
name: Demo
settings:
  base:
    MARKETING_VERSION: "0.1.0"
    CURRENT_PROJECT_VERSION: "1"
EOF
printf '# Demo\n' >README.md
printf '# Changelog\n' >CHANGELOG.md
printf 'prefix: DEM\n' >tasks.yaml
printf '# Spec\n' >openspec/spec.md
printf -- '---\ndemo: patch\n---\n\nFix bug.\n' >.changeset/fix.md
git add .
git commit -q -m "init"
base=$(git rev-parse HEAD)

run_case() {
  local name=$1 want_scope=$2 want_build=$3
  shift 3
  local out="$work/out.txt"
  local log="$work/log.txt"
  : >"$out"
  if ! env "$@" GITHUB_OUTPUT="$out" BASE_SHA="$base" "$script" >"$log" 2>&1; then
    echo "✘ $name: build-scope exited non-zero" >&2
    cat "$log" >&2
    exit 1
  fi
  local got_scope got_build
  got_scope=$(awk -F= '$1=="scope"{print $2}' "$out")
  got_build=$(awk -F= '$1=="build"{print $2}' "$out")
  if [ "$got_scope" != "$want_scope" ] || [ "$got_build" != "$want_build" ]; then
    echo "✘ $name: got scope=$got_scope build=$got_build, want scope=$want_scope build=$want_build" >&2
    exit 1
  fi
  echo "✔ $name"
}

reset_base() {
  git reset -q --hard "$base"
  git clean -q -fd
}

# 1. Docs-only change in published Rust crate (openspec + tasks.yaml + changeset).
reset_base
printf 'updated\n' >>openspec/spec.md
printf '# note\n' >>tasks.yaml
git commit -q -am "docs"
run_case "published rust openspec+tasks is docs" docs false \
  EVENT_NAME=pull_request IS_VERSION_PR=false RUST=true PUBLISHED=true \
  ALL=2 DOCS=2 DOCS_FILES='["openspec/spec.md","tasks.yaml"]' VERSION=0 VERSION_FILES='[]'

# 2. README.md read by Rust source / published crate stays code.
reset_base
printf 'more\n' >>README.md
git commit -q -am "readme"
run_case "published rust README.md is code" code true \
  EVENT_NAME=pull_request IS_VERSION_PR=false RUST=true PUBLISHED=true \
  ALL=1 DOCS=1 DOCS_FILES='["README.md"]' VERSION=0 VERSION_FILES='[]'

# 3. Pure Rust Version PR (Cargo.toml workspace + path dep, Cargo.lock local pkg, CHANGELOG, .changeset).
reset_base
git rm -q .changeset/fix.md
printf '\n## 0.1.1\n' >>CHANGELOG.md
sed -i.bak 's/0\.1\.0/0.1.1/g' Cargo.toml Cargo.lock
rm -f Cargo.toml.bak Cargo.lock.bak
git commit -q -am "version"
run_case "pure rust Version PR is version" version false \
  EVENT_NAME=pull_request IS_VERSION_PR=true RUST=true PUBLISHED=true \
  ALL=4 DOCS=2 DOCS_FILES='[".changeset/fix.md","CHANGELOG.md"]' \
  VERSION=4 VERSION_FILES='[".changeset/fix.md","CHANGELOG.md","Cargo.toml","Cargo.lock"]'

# 4. Same pure Rust Version PR on merge_group is version.
run_case "pure rust merge_group is version" version false \
  EVENT_NAME=merge_group IS_VERSION_PR=false RUST=true PUBLISHED=true \
  ALL=4 DOCS=2 DOCS_FILES='[".changeset/fix.md","CHANGELOG.md"]' \
  VERSION=4 VERSION_FILES='[".changeset/fix.md","CHANGELOG.md","Cargo.toml","Cargo.lock"]'

# 5. Same diff on a non-Version PR branch stays code.
run_case "non-version PR bumping Cargo.toml is code" code true \
  EVENT_NAME=pull_request IS_VERSION_PR=false RUST=true PUBLISHED=true \
  ALL=4 DOCS=2 DOCS_FILES='[".changeset/fix.md","CHANGELOG.md"]' \
  VERSION=4 VERSION_FILES='[".changeset/fix.md","CHANGELOG.md","Cargo.toml","Cargo.lock"]'

# 6. External dependency version bump in Cargo.toml (inline table) stays code.
reset_base
sed -i.bak 's/1\.0\.228/1.0.229/g' Cargo.toml
rm -f Cargo.toml.bak
git commit -q -am "bump external inline dep"
run_case "external inline dep bump in Cargo.toml is code" code true \
  EVENT_NAME=pull_request IS_VERSION_PR=true RUST=true PUBLISHED=true \
  ALL=1 DOCS=0 DOCS_FILES='[]' VERSION=1 VERSION_FILES='["Cargo.toml"]'

# 7. External dependency version bump in Cargo.toml (multi-line table) stays code.
reset_base
sed -i.bak 's/1\.0\.0/1.0.1/g' Cargo.toml
rm -f Cargo.toml.bak
git commit -q -am "bump external table dep"
run_case "external table dep bump in Cargo.toml is code" code true \
  EVENT_NAME=pull_request IS_VERSION_PR=true RUST=true PUBLISHED=true \
  ALL=1 DOCS=0 DOCS_FILES='[]' VERSION=1 VERSION_FILES='["Cargo.toml"]'

# 8. External package version bump in Cargo.lock stays code.
reset_base
sed -i.bak 's/1\.0\.228/1.0.229/g' Cargo.lock
rm -f Cargo.lock.bak
git commit -q -am "bump external lock entry"
run_case "external Cargo.lock package bump is code" code true \
  EVENT_NAME=pull_request IS_VERSION_PR=true RUST=true PUBLISHED=true \
  ALL=1 DOCS=0 DOCS_FILES='[]' VERSION=1 VERSION_FILES='["Cargo.lock"]'

# 9. Pure Bun Version PR (package.json + bun.lock workspace version + CHANGELOG + .changeset).
reset_base
git rm -q .changeset/fix.md
printf '\n## 0.1.1\n' >>CHANGELOG.md
sed -i.bak 's/"0\.1\.0"/"0.1.1"/g' package.json bun.lock
rm -f package.json.bak bun.lock.bak
git commit -q -am "bun version"
run_case "pure bun Version PR is version" version false \
  EVENT_NAME=pull_request IS_VERSION_PR=true BUN=true \
  ALL=4 DOCS=2 DOCS_FILES='[".changeset/fix.md","CHANGELOG.md"]' \
  VERSION=4 VERSION_FILES='[".changeset/fix.md","CHANGELOG.md","package.json","bun.lock"]'

# 10. Bun external dependency bump in package.json stays code.
reset_base
sed -i.bak 's/"4\.0\.0"/"4.0.1"/g' package.json
rm -f package.json.bak
git commit -q -am "bump zod"
run_case "bun external dep bump is code" code true \
  EVENT_NAME=pull_request IS_VERSION_PR=true BUN=true \
  ALL=1 DOCS=0 DOCS_FILES='[]' VERSION=1 VERSION_FILES='["package.json"]'

# 11. Pure Swift Version PR (VERSION + XcodeGen MARKETING_VERSION + CHANGELOG + .changeset), on a PR and in a merge group.
reset_base
git rm -q .changeset/fix.md
printf '\n## 0.1.1\n' >>CHANGELOG.md
sed -i.bak 's/0\.1\.0/0.1.1/' VERSION project.yml
rm -f VERSION.bak project.yml.bak
git commit -q -am "swift version"
for event in pull_request merge_group; do
  run_case "pure swift Version PR on $event is version" version false \
    EVENT_NAME=$event IS_VERSION_PR=$([ $event = pull_request ] && echo true || echo false) SWIFT=true \
    ALL=4 DOCS=2 DOCS_FILES='[".changeset/fix.md","CHANGELOG.md"]' \
    VERSION=4 VERSION_FILES='[".changeset/fix.md","CHANGELOG.md","VERSION","project.yml"]'
done

# 12. Any other project.yml setting stays code, even beside a version bump.
reset_base
sed -i.bak -e 's/0\.1\.0/0.1.1/' -e 's/CURRENT_PROJECT_VERSION: "1"/CURRENT_PROJECT_VERSION: "2"/' project.yml
rm -f project.yml.bak
git commit -q -am "project setting"
run_case "project.yml build setting change is code" code true \
  EVENT_NAME=pull_request IS_VERSION_PR=true SWIFT=true \
  ALL=1 DOCS=0 DOCS_FILES='[]' VERSION=1 VERSION_FILES='["project.yml"]'

# 13. A VERSION line that is not a version stays code.
reset_base
printf 'next\n' >VERSION
git commit -q -am "version text"
run_case "non-version VERSION content is code" code true \
  EVENT_NAME=pull_request IS_VERSION_PR=true SWIFT=true \
  ALL=1 DOCS=0 DOCS_FILES='[]' VERSION=1 VERSION_FILES='["VERSION"]'

# 14. workflow_dispatch always stays code.
reset_base
run_case "workflow_dispatch is code" code true \
  EVENT_NAME=workflow_dispatch IS_VERSION_PR=false RUST=true PUBLISHED=true \
  ALL=0 DOCS=0 DOCS_FILES='[]' VERSION=0 VERSION_FILES='[]'
