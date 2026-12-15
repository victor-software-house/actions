#!/usr/bin/env bash
# Classifies a pull request or merge group into one of three scopes and writes
# scope=<docs|version|code> and build=<true|false> to GITHUB_OUTPUT.
#
# - docs: every changed path is documentation that no enabled source or package
#   manifest reads.
# - version: a pure release version bump (verctl/release/<default> on
#   pull_request, or an equivalent diff on merge_group) touching only consumed
#   fragments, changelogs, a VERSION file, XcodeGen's MARKETING_VERSION, and
#   local version fields in manifests and lockfiles.
# - code: anything else, or any non-PR/merge-group event.
set -euo pipefail

# Fails unless each named input is true or false.
check_flags() {
  local name value
  for name in "$@"; do
    value=${!name:-false}
    case $value in
      true | false) ;;
      *)
        echo "::error::build-scope: the ${name,,} input is '$value', and must be true or false"
        exit 1
        ;;
    esac
  done
}

# A //go:embed line names files with no quotes, as a directory or a glob,
# relative to its own package, and a package embeds only files in its own
# directory or below. So a Go source with such a line, in the file's directory
# or a directory above it, may embed the file.
embeds() {
  local dir=$1
  while :; do
    if git grep -qE '^[[:space:]]*//go:embed' -- ":(glob)${dir:+$dir/}*.go"; then
      return 0
    fi
    if [ -z "$dir" ]; then
      return 1
    fi
    case $dir in
      */*) dir=${dir%/*} ;;
      *) dir='' ;;
    esac
  done
}

# Whether a published Rust crate packages the documentation file $1.
packaged_rust_doc() {
  local file=$1
  case $file in
    README.md | */README.md | THIRD-PARTY-NOTICES.md | */THIRD-PARTY-NOTICES.md | CHANGELOG.md | */CHANGELOG.md)
      return 0
      ;;
  esac
  if git grep -qF -e "/$file\"" -e "\"$file\"" -e "\"./$file\"" -- 'Cargo.toml' ':(glob)**/Cargo.toml'; then
    return 0
  fi
  return 1
}

# Whether an enabled source or published manifest reads the documentation file $1.
read_by_source() {
  local file=$1 dir
  case $file in
    */*) dir=${file%/*} ;;
    *) dir='' ;;
  esac
  if [ "$GO" = true ] && { git grep -qF -e "$file" -- '*.go' || embeds "$dir"; }; then
    return 0
  fi
  if [ "$SWIFT" = true ] && git grep -qF -e "/$file\"" -e "\"$file\"" -e "\"./$file\"" -- '*.swift'; then
    return 0
  fi
  if [ "$RUST" = true ]; then
    if git grep -qF -e "/$file\"" -e "\"$file\"" -e "\"./$file\"" -- '*.rs'; then
      return 0
    fi
    if [ "$PUBLISHED" = true ] && packaged_rust_doc "$file"; then
      return 0
    fi
  fi
  if [ "$BUN" = true ] && git grep -qF \
    -e "/$file\"" -e "\"$file\"" -e "\"./$file\"" \
    -e "/$file'" -e "'$file'" -e "'./$file'" \
    -- '*.ts' '*.tsx' '*.js' '*.jsx' '*.mjs' '*.cjs' '*.mts' '*.cts'; then
    return 0
  fi
  return 1
}

# Resolves the git commit to diff against for manifest inspection.
resolve_base() {
  if [ -n "${BASE_SHA:-}" ] && git rev-parse --verify "${BASE_SHA}^{commit}" >/dev/null 2>&1; then
    echo "$BASE_SHA"
    return 0
  fi
  if git rev-parse --verify 'HEAD^2' >/dev/null 2>&1; then
    git rev-parse 'HEAD^1'
    return 0
  fi
  return 1
}

# Fails unless $2 is strictly modified (not added, deleted, or renamed) between $1 and HEAD.
is_modified_only() {
  local base=$1 file=$2 status
  status=$(git diff --name-status --no-renames "$base" HEAD -- "$file" | cut -f1)
  [ "$status" = M ]
}

# Succeeds only when every diff hunk in Cargo.toml changes only a local package,
# workspace package, or internal path-dependency version value.
cargo_toml_version_only() {
  local base=$1 file=$2
  is_modified_only "$base" "$file" || return 1
  [ -f "$file" ] || return 1
  git diff -U0 "$base" HEAD -- "$file" | awk '
    function trim(s) {
      sub(/^[[:space:]]+/, "", s)
      sub(/[[:space:]]+$/, "", s)
      return s
    }
    function allowed_line(line, ln, sec) {
      if (line ~ /path[[:space:]]*=[[:space:]]*"[^"]*"/) {
        return 1
      }
      if (line ~ /^[[:space:]]*version[[:space:]]*=[[:space:]]*"[^"]*"[[:space:]]*$/) {
        sec = section[ln]
        if (sec == "[package]" || sec == "[workspace.package]" || has_path[sec]) {
          return 1
        }
      }
      return 0
    }
    function norm_version(s) {
      sub(/version[[:space:]]*=[[:space:]]*"[^"]*"/, "version = \"<VER>\"", s)
      return s
    }
    function check_hunk(i, r, a, rn, an) {
      if (!in_hunk) return
      if (rem_n == 0 || rem_n != add_n) {
        bad = 1
        return
      }
      for (i = 1; i <= rem_n; i++) {
        r = rem[i]
        a = add[i]
        if (!allowed_line(a, add_ln[i])) {
          bad = 1
          return
        }
        rn = norm_version(r)
        an = norm_version(a)
        if (rn == r || an == a || rn != an) {
          bad = 1
          return
        }
      }
    }
    NR == FNR {
      raw = $0
      sub(/#.*/, "", raw)
      t = trim(raw)
      if (t ~ /^\[.*\]$/) {
        cur_sec = t
      }
      section[FNR] = cur_sec
      if (t ~ /^path[[:space:]]*=[[:space:]]*"[^"]*"$/) {
        has_path[cur_sec] = 1
      }
      next
    }
    /^@@ / {
      check_hunk()
      hunks++
      in_hunk = 1
      rem_n = 0
      add_n = 0
      hdr = $0
      sub(/^.*\+/, "", hdr)
      sub(/[^0-9].*$/, "", hdr)
      cur_ln = hdr + 0
      next
    }
    !in_hunk { next }
    /^\+\+\+ / || /^--- / { next }
    /^-/ {
      rem[++rem_n] = substr($0, 2)
      next
    }
    /^\+/ {
      add[++add_n] = substr($0, 2)
      add_ln[add_n] = cur_ln
      cur_ln++
      next
    }
    END {
      check_hunk()
      exit (bad || hunks == 0) ? 1 : 0
    }
  ' "$file" -
}

# Succeeds only when every diff hunk in Cargo.lock changes only the version line
# of local packages (blocks with no source = entry).
cargo_lock_version_only() {
  local base=$1 file=$2
  is_modified_only "$base" "$file" || return 1
  [ -f "$file" ] || return 1
  git diff -U0 "$base" HEAD -- "$file" | awk '
    function check_hunk(i) {
      if (!in_hunk) return
      if (rem_n == 0 || rem_n != add_n) {
        bad = 1
        return
      }
      for (i = 1; i <= rem_n; i++) {
        if (rem[i] !~ /^version = "[^"]*"$/ || add[i] !~ /^version = "[^"]*"$/) {
          bad = 1
          return
        }
        p = pkg_of[add_ln[i]]
        if (p == 0 || has_source[p]) {
          bad = 1
          return
        }
      }
    }
    NR == FNR {
      if ($0 == "[[package]]") {
        pkg++
      }
      pkg_of[FNR] = pkg
      if ($0 ~ /^source = /) {
        has_source[pkg] = 1
      }
      next
    }
    /^@@ / {
      check_hunk()
      hunks++
      in_hunk = 1
      rem_n = 0
      add_n = 0
      hdr = $0
      sub(/^.*\+/, "", hdr)
      sub(/[^0-9].*$/, "", hdr)
      cur_ln = hdr + 0
      next
    }
    !in_hunk { next }
    /^\+\+\+ / || /^--- / { next }
    /^-/ {
      rem[++rem_n] = substr($0, 2)
      next
    }
    /^\+/ {
      add[++add_n] = substr($0, 2)
      add_ln[add_n] = cur_ln
      cur_ln++
      next
    }
    END {
      check_hunk()
      exit (bad || hunks == 0) ? 1 : 0
    }
  ' "$file" -
}

# Succeeds only when every diff hunk in $2 replaces lines matching the ERE $3,
# one for one, with lines that differ only in their version number.
version_lines_only() {
  local base=$1 file=$2 line=$3
  is_modified_only "$base" "$file" || return 1
  [ -f "$file" ] || return 1
  git diff -U0 "$base" HEAD -- "$file" | awk -v line="$line" '
    function norm_version(s) {
      sub(/[0-9]+\.[0-9]+\.[0-9]+[0-9A-Za-z.+-]*/, "<VER>", s)
      return s
    }
    function check_hunk(i, r, a, rn, an) {
      if (!in_hunk) return
      if (rem_n == 0 || rem_n != add_n) {
        bad = 1
        return
      }
      for (i = 1; i <= rem_n; i++) {
        r = rem[i]
        a = add[i]
        if (r !~ line || a !~ line) {
          bad = 1
          return
        }
        rn = norm_version(r)
        an = norm_version(a)
        if (rn == r || an == a || rn != an) {
          bad = 1
          return
        }
      }
    }
    /^@@ / {
      check_hunk()
      hunks++
      in_hunk = 1
      rem_n = 0
      add_n = 0
      next
    }
    !in_hunk { next }
    /^\+\+\+ / || /^--- / { next }
    /^-/ {
      rem[++rem_n] = substr($0, 2)
      next
    }
    /^\+/ {
      add[++add_n] = substr($0, 2)
      next
    }
    END {
      check_hunk()
      exit (bad || hunks == 0) ? 1 : 0
    }
  '
}

# Succeeds when every changed file is release version metadata and every changed
# manifest or lockfile alters only local package versions.
is_version_only() {
  local base file
  if [ "$EVENT_NAME" = pull_request ] && [ "${IS_VERSION_PR:-false}" != true ]; then
    return 1
  fi
  if [ "${ALL:-0}" -eq 0 ] || [ "${ALL:-0}" != "${VERSION:-0}" ]; then
    return 1
  fi
  base=$(resolve_base) || return 1
  while IFS= read -r file; do
    case $file in
      Cargo.toml | */Cargo.toml)
        cargo_toml_version_only "$base" "$file" || return 1
        ;;
      Cargo.lock | */Cargo.lock)
        cargo_lock_version_only "$base" "$file" || return 1
        ;;
      package.json | */package.json | bun.lock)
        version_lines_only "$base" "$file" '^[[:space:]]*"version":[[:space:]]*"[^"]*",?[[:space:]]*$' || return 1
        ;;
      VERSION)
        version_lines_only "$base" "$file" '^[0-9]+\.[0-9]+\.[0-9]+[0-9A-Za-z.+-]*$' || return 1
        ;;
      project.yml | */project.yml)
        version_lines_only "$base" "$file" '^[[:space:]]*MARKETING_VERSION:[[:space:]]*"?[0-9][^"]*"?[[:space:]]*$' || return 1
        ;;
      .changeset/*.md | CHANGELOG.md | */CHANGELOG.md)
        ;;
      *)
        return 1
        ;;
    esac
  done < <(jq -r '.[]' <<<"$VERSION_FILES")
  return 0
}

# Prints docs, version, or code.
decide() {
  local file
  case ${EVENT_NAME:-pull_request} in
    pull_request | merge_group) ;;
    *)
      echo code
      return
      ;;
  esac
  if [ "${ALL:-0}" -gt 0 ] && [ "$ALL" = "${DOCS:-0}" ]; then
    if [ "$GO" = true ] || [ "$SWIFT" = true ] || [ "$RUST" = true ] || [ "$BUN" = true ]; then
      while IFS= read -r file; do
        if read_by_source "$file"; then
          echo "A source or package manifest reads $file, so the build reads it." >&2
          echo code
          return
        fi
      done < <(jq -r '.[]' <<<"$DOCS_FILES")
    fi
    echo docs
    return
  fi
  if is_version_only; then
    echo "Only release version metadata changed; full build and test suite can be skipped." >&2
    echo version
    return
  fi
  echo code
}

GO=${GO:-false}
SWIFT=${SWIFT:-false}
RUST=${RUST:-false}
BUN=${BUN:-false}
PUBLISHED=${PUBLISHED:-false}
check_flags GO SWIFT RUST BUN PUBLISHED
scope=$(decide)
if [ "$scope" = code ]; then
  build=true
else
  build=false
fi
{
  echo "scope=$scope"
  echo "build=$build"
} >>"$GITHUB_OUTPUT"
