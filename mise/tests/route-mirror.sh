#!/bin/sh
# Unit tests for mise/check-relay.sh and mise/route-mirror.sh.
set -eu

repo_root=$(pwd)
check_script="$repo_root/mise/check-relay.sh"
route_script="$repo_root/mise/route-mirror.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

out_val() { sed -n "s/^$2=//p" "$1"; }
env_val() { sed -n "s/^$2=//p" "$1"; }

# shellcheck disable=SC2016 # $1 is a literal mise URL replacement capture
expected_repl='{"https://github.com/": "https://releases.vsh.dev/", "regex:^https://ghcr\\.io/(token\\?.*scope=repository%3Avictor-software-house%2F.*|v2/victor-software-house/.*)$": "https://releases.vsh.dev/$1"}'
expected_fallback='{"https://github.com/astral-sh/": "https://releases.astral.sh/github/"}'

# 1. Default issuer with OIDC and inactive relay starts edge-relay for both default hosts.
out="$tmp/out1"
: >"$out"
env -i PATH="/usr/bin:/bin" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="https://releases.vsh.dev/" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$check_script"
[ "$(out_val "$out" start)" = "true" ] || { echo "FAIL case 1 start" >&2; exit 1; }
[ "$(out_val "$out" issuer)" = "https://releases.vsh.dev" ] || { echo "FAIL case 1 issuer" >&2; exit 1; }
[ "$(out_val "$out" host)" = "releases.vsh.dev" ] || { echo "FAIL case 1 host" >&2; exit 1; }
[ "$(out_val "$out" hosts-csv)" = "releases.vsh.dev,nix-cache.vsh.dev" ] || { echo "FAIL case 1 hosts-csv" >&2; exit 1; }
[ "$(out_val "$out" host-served)" = "false" ] || { echo "FAIL case 1 host-served" >&2; exit 1; }
grep -qx "releases.vsh.dev" "$out" || { echo "FAIL case 1 hosts releases" >&2; exit 1; }
grep -qx "nix-cache.vsh.dev" "$out" || { echo "FAIL case 1 hosts nix-cache" >&2; exit 1; }

# 2. Already active relay serving the requested host skips start and reports host-served=true.
out="$tmp/out2"
: >"$out"
env -i PATH="/usr/bin:/bin" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="https://releases.vsh.dev" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  EDGE_RELAY_ACTIVE="1" \
  EDGE_RELAY_HOSTS="releases.vsh.dev,nix-cache.vsh.dev" \
  sh "$check_script"
[ "$(out_val "$out" start)" = "false" ] || { echo "FAIL case 2 start" >&2; exit 1; }
[ "$(out_val "$out" host-served)" = "true" ] || { echo "FAIL case 2 host-served" >&2; exit 1; }
[ "$(out_val "$out" issuer)" = "https://releases.vsh.dev" ] || { echo "FAIL case 2 issuer" >&2; exit 1; }

# 3. Already active relay for a different host skips start and reports host-served=false.
out="$tmp/out3"
: >"$out"
env -i PATH="/usr/bin:/bin" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="https://other.example.com" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  EDGE_RELAY_ACTIVE="1" \
  EDGE_RELAY_HOSTS="releases.vsh.dev,nix-cache.vsh.dev" \
  sh "$check_script"
[ "$(out_val "$out" start)" = "false" ] || { echo "FAIL case 3 start" >&2; exit 1; }
[ "$(out_val "$out" host-served)" = "false" ] || { echo "FAIL case 3 host-served" >&2; exit 1; }

# 4. Missing OIDC skips relay start.
out="$tmp/out4"
: >"$out"
env -i PATH="/usr/bin:/bin" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="https://releases.vsh.dev" \
  sh "$check_script"
[ "$(out_val "$out" start)" = "false" ] || { echo "FAIL case 4 start" >&2; exit 1; }

# 5. Empty mirror-url disables relay even with OIDC.
out="$tmp/out5"
: >"$out"
env -i PATH="/usr/bin:/bin" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$check_script"
[ "$(out_val "$out" start)" = "false" ] || { echo "FAIL case 5 start" >&2; exit 1; }
[ -z "$(out_val "$out" issuer)" ] || { echo "FAIL case 5 issuer" >&2; exit 1; }

# 6. Non-https or invalid characters warn and disable relay.
out="$tmp/out6"
: >"$out"
msg=$(env -i PATH="/usr/bin:/bin" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="http://releases.vsh.dev" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$check_script")
[ "$(out_val "$out" start)" = "false" ] || { echo "FAIL case 6 start" >&2; exit 1; }
[ -z "$(out_val "$out" issuer)" ] || { echo "FAIL case 6 issuer" >&2; exit 1; }
printf '%s' "$msg" | grep -q '::warning::' || { echo "FAIL case 6 warning" >&2; exit 1; }

# 7. Custom issuer scopes hosts and hosts-csv to that host alone.
out="$tmp/out7"
: >"$out"
env -i PATH="/usr/bin:/bin" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="edge.example.com" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$check_script"
[ "$(out_val "$out" start)" = "true" ] || { echo "FAIL case 7 start" >&2; exit 1; }
[ "$(out_val "$out" issuer)" = "https://edge.example.com" ] || { echo "FAIL case 7 issuer" >&2; exit 1; }
[ "$(out_val "$out" host)" = "edge.example.com" ] || { echo "FAIL case 7 host" >&2; exit 1; }
[ "$(out_val "$out" hosts-csv)" = "edge.example.com" ] || { echo "FAIL case 7 hosts-csv" >&2; exit 1; }
! grep -qx "nix-cache.vsh.dev" "$out" || { echo "FAIL case 7 unexpected nix-cache host" >&2; exit 1; }

# 8. Linux relay success exports EDGE_RELAY_ACTIVE=1, EDGE_RELAY_HOSTS, world-readable Linux CA cert, and credential-free MISE_URL_REPLACEMENTS.
env_file="$tmp/env8"
: >"$env_file"
linux_ca="$tmp/edge-relay.crt"
printf 'RELAY-CERT\n' >"$linux_ca"
env -i PATH="/usr/bin:/bin" \
  GITHUB_ENV="$env_file" \
  MIRROR_URL="https://releases.vsh.dev" \
  MIRROR_ISSUER="https://releases.vsh.dev" \
  MIRROR_HOST="releases.vsh.dev" \
  RELAY_HOSTS_CSV="releases.vsh.dev,nix-cache.vsh.dev" \
  RELAY_OUTCOME="success" \
  RELAY_CA_CERT="$tmp/unreadable/ca.crt" \
  RELAY_OS="Linux" \
  LINUX_CA_CERT_PATH="$linux_ca" \
  sh "$route_script" >/dev/null
[ "$(env_val "$env_file" EDGE_RELAY_ACTIVE)" = "1" ] || { echo "FAIL case 8 EDGE_RELAY_ACTIVE" >&2; exit 1; }
[ "$(env_val "$env_file" EDGE_RELAY_HOSTS)" = "releases.vsh.dev,nix-cache.vsh.dev" ] || { echo "FAIL case 8 EDGE_RELAY_HOSTS" >&2; exit 1; }
[ "$(env_val "$env_file" NODE_EXTRA_CA_CERTS)" = "$linux_ca" ] || { echo "FAIL case 8 NODE_EXTRA_CA_CERTS" >&2; exit 1; }
[ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_repl" ] || { echo "FAIL case 8 MISE_URL_REPLACEMENTS" >&2; exit 1; }

# 9. Pre-existing NODE_EXTRA_CA_CERTS merges into a combined PEM bundle instead of overwriting.
env_file="$tmp/env9"
: >"$env_file"
mkdir -p "$tmp/rtemp-merge"
existing_ca="$tmp/corporate.crt"
printf 'EXISTING-CA-CERT' >"$existing_ca"
env -i PATH="/usr/bin:/bin" \
  GITHUB_ENV="$env_file" \
  RUNNER_TEMP="$tmp/rtemp-merge" \
  NODE_EXTRA_CA_CERTS="$existing_ca" \
  MIRROR_URL="https://releases.vsh.dev" \
  MIRROR_ISSUER="https://releases.vsh.dev" \
  MIRROR_HOST="releases.vsh.dev" \
  RELAY_HOSTS_CSV="releases.vsh.dev,nix-cache.vsh.dev" \
  RELAY_OUTCOME="success" \
  RELAY_CA_CERT="$tmp/unreadable/ca.crt" \
  RELAY_OS="Linux" \
  LINUX_CA_CERT_PATH="$linux_ca" \
  sh "$route_script" >/dev/null
bundle="$tmp/rtemp-merge/edge-relay-ca-bundle.crt"
[ "$(env_val "$env_file" NODE_EXTRA_CA_CERTS)" = "$bundle" ] || { echo "FAIL case 9 bundle path" >&2; exit 1; }
grep -qx 'EXISTING-CA-CERT' "$bundle" || { echo "FAIL case 9 missing existing CA" >&2; exit 1; }
grep -qx 'RELAY-CERT' "$bundle" || { echo "FAIL case 9 missing relay CA" >&2; exit 1; }

# 10. macOS unreadable CA copies via sudo install -m 0644 into RUNNER_TEMP.
env_file="$tmp/env10"
: >"$env_file"
stub_bin="$tmp/bin"
mkdir -p "$stub_bin" "$tmp/rtemp"
cat >"$stub_bin/sudo" <<'EOF'
#!/bin/sh
shift # install
shift # -m
shift # 0644
shift # src
dst="$1"
printf 'COPIED-CERT\n' >"$dst"
chmod 0644 "$dst"
EOF
chmod +x "$stub_bin/sudo"
env -i PATH="$stub_bin:/usr/bin:/bin" \
  GITHUB_ENV="$env_file" \
  RUNNER_TEMP="$tmp/rtemp" \
  MIRROR_URL="https://releases.vsh.dev" \
  MIRROR_ISSUER="https://releases.vsh.dev" \
  MIRROR_HOST="releases.vsh.dev" \
  RELAY_HOSTS_CSV="releases.vsh.dev,nix-cache.vsh.dev" \
  RELAY_OUTCOME="success" \
  RELAY_CA_CERT="$tmp/missing-private/ca.crt" \
  RELAY_OS="Darwin" \
  sh "$route_script" >/dev/null
[ "$(env_val "$env_file" EDGE_RELAY_ACTIVE)" = "1" ] || { echo "FAIL case 10 EDGE_RELAY_ACTIVE" >&2; exit 1; }
[ "$(env_val "$env_file" NODE_EXTRA_CA_CERTS)" = "$tmp/rtemp/edge-relay-ca.crt" ] || { echo "FAIL case 10 NODE_EXTRA_CA_CERTS" >&2; exit 1; }
[ -r "$tmp/rtemp/edge-relay-ca.crt" ] || { echo "FAIL case 10 copied cert missing" >&2; exit 1; }

# 11. Reusing EDGE_RELAY_ACTIVE=1 with matching EDGE_RELAY_HOSTS routes to mirror without re-exporting.
env_file="$tmp/env11"
: >"$env_file"
env -i PATH="/usr/bin:/bin" \
  GITHUB_ENV="$env_file" \
  EDGE_RELAY_ACTIVE="1" \
  EDGE_RELAY_HOSTS="releases.vsh.dev,nix-cache.vsh.dev" \
  MIRROR_URL="https://releases.vsh.dev" \
  MIRROR_ISSUER="https://releases.vsh.dev" \
  MIRROR_HOST="releases.vsh.dev" \
  RELAY_OUTCOME="skipped" \
  sh "$route_script" >/dev/null
[ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_repl" ] || { echo "FAIL case 11 MISE_URL_REPLACEMENTS" >&2; exit 1; }
[ -z "$(env_val "$env_file" EDGE_RELAY_ACTIVE)" ] || { echo "FAIL case 11 unexpected re-export" >&2; exit 1; }

# 12. EDGE_RELAY_ACTIVE=1 for a different host warns and falls back to Astral instead of routing to an unserved host.
env_file="$tmp/env12"
: >"$env_file"
msg=$(env -i PATH="/usr/bin:/bin" \
  GITHUB_ENV="$env_file" \
  EDGE_RELAY_ACTIVE="1" \
  EDGE_RELAY_HOSTS="other.example.com" \
  MIRROR_URL="https://releases.vsh.dev" \
  MIRROR_ISSUER="https://releases.vsh.dev" \
  MIRROR_HOST="releases.vsh.dev" \
  RELAY_OUTCOME="skipped" \
  sh "$route_script")
[ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_fallback" ] || { echo "FAIL case 12 fallback" >&2; exit 1; }
printf '%s' "$msg" | grep -q '::warning::edge-relay is active for other.example.com, not releases.vsh.dev' || { echo "FAIL case 12 warning" >&2; exit 1; }

# 13. EDGE_RELAY_ACTIVE=1 with unset EDGE_RELAY_HOSTS warns and falls back to Astral.
env_file="$tmp/env13"
: >"$env_file"
msg=$(env -i PATH="/usr/bin:/bin" \
  GITHUB_ENV="$env_file" \
  EDGE_RELAY_ACTIVE="1" \
  MIRROR_URL="https://releases.vsh.dev" \
  MIRROR_ISSUER="https://releases.vsh.dev" \
  MIRROR_HOST="releases.vsh.dev" \
  RELAY_OUTCOME="skipped" \
  sh "$route_script")
[ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_fallback" ] || { echo "FAIL case 13 fallback" >&2; exit 1; }
printf '%s' "$msg" | grep -q '::warning::edge-relay is active for unknown hosts, not releases.vsh.dev' || { echo "FAIL case 13 warning" >&2; exit 1; }

# 14. Explicit empty mirror-url falls back to Astral even if EDGE_RELAY_ACTIVE=1.
env_file="$tmp/env14"
: >"$env_file"
env -i PATH="/usr/bin:/bin" \
  GITHUB_ENV="$env_file" \
  EDGE_RELAY_ACTIVE="1" \
  EDGE_RELAY_HOSTS="releases.vsh.dev,nix-cache.vsh.dev" \
  MIRROR_URL="" \
  MIRROR_ISSUER="" \
  RELAY_OUTCOME="skipped" \
  sh "$route_script" >/dev/null
[ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_fallback" ] || { echo "FAIL case 14 fallback" >&2; exit 1; }

# 15. Failed relay falls back to Astral and does not set EDGE_RELAY_ACTIVE.
env_file="$tmp/env15"
: >"$env_file"
msg=$(env -i PATH="/usr/bin:/bin" \
  GITHUB_ENV="$env_file" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  MIRROR_URL="https://releases.vsh.dev" \
  MIRROR_ISSUER="https://releases.vsh.dev" \
  MIRROR_HOST="releases.vsh.dev" \
  RELAY_OUTCOME="failure" \
  sh "$route_script")
[ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_fallback" ] || { echo "FAIL case 15 fallback" >&2; exit 1; }
[ -z "$(env_val "$env_file" EDGE_RELAY_ACTIVE)" ] || { echo "FAIL case 15 EDGE_RELAY_ACTIVE must stay unset" >&2; exit 1; }
printf '%s' "$msg" | grep -q '::warning::' || { echo "FAIL case 15 warning" >&2; exit 1; }

# 16. Explicit :443 port normalizes to bare host and issuer in check-relay.sh and route-mirror.sh.
out="$tmp/out16"
: >"$out"
env -i PATH="/usr/bin:/bin" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="https://Releases.VSH.dev:443/" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$check_script"
[ "$(out_val "$out" start)" = "true" ] || { echo "FAIL case 16a start" >&2; exit 1; }
[ "$(out_val "$out" issuer)" = "https://releases.vsh.dev" ] || { echo "FAIL case 16b issuer" >&2; exit 1; }
[ "$(out_val "$out" host)" = "releases.vsh.dev" ] || { echo "FAIL case 16c host" >&2; exit 1; }
[ "$(out_val "$out" hosts-csv)" = "releases.vsh.dev,nix-cache.vsh.dev" ] || { echo "FAIL case 16d hosts-csv" >&2; exit 1; }

env_file="$tmp/env16"
: >"$env_file"
env -i PATH="/usr/bin:/bin" \
  GITHUB_ENV="$env_file" \
  EDGE_RELAY_ACTIVE="1" \
  EDGE_RELAY_HOSTS="releases.vsh.dev,nix-cache.vsh.dev" \
  MIRROR_URL="https://releases.vsh.dev:443" \
  MIRROR_ISSUER="https://releases.vsh.dev:443" \
  RELAY_OUTCOME="skipped" \
  sh "$route_script" >/dev/null
[ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_repl" ] || { echo "FAIL case 16e :443 route" >&2; exit 1; }

# 17. Non-443 explicit port (:8443) is rejected by check-relay.sh and route-mirror.sh -> GitHub/Astral fallback.
out="$tmp/out17"
: >"$out"
msg=$(env -i PATH="/usr/bin:/bin" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="https://mirror.example.com:8443" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$check_script")
[ "$(out_val "$out" start)" = "false" ] || { echo "FAIL case 17a start" >&2; exit 1; }
[ -z "$(out_val "$out" issuer)" ] || { echo "FAIL case 17b issuer" >&2; exit 1; }
[ -z "$(out_val "$out" host)" ] || { echo "FAIL case 17c host" >&2; exit 1; }
[ "$(out_val "$out" host-served)" = "false" ] || { echo "FAIL case 17d host-served" >&2; exit 1; }
printf '%s' "$msg" | grep -q '::warning::' || { echo "FAIL case 17e warning" >&2; exit 1; }

env_file="$tmp/env17"
: >"$env_file"
env -i PATH="/usr/bin:/bin" \
  GITHUB_ENV="$env_file" \
  EDGE_RELAY_ACTIVE="1" \
  EDGE_RELAY_HOSTS="mirror.example.com" \
  MIRROR_URL="https://mirror.example.com:8443" \
  MIRROR_ISSUER="https://mirror.example.com:8443" \
  RELAY_OUTCOME="skipped" \
  sh "$route_script" >/dev/null
[ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_fallback" ] || { echo "FAIL case 17f :8443 fallback" >&2; exit 1; }

echo "✔ mise/check-relay.sh & route-mirror.sh: all 17 cases passed"
