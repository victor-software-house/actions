#!/bin/sh
# Unit tests for mise/check-relay.{sh,ps1} and mise/route-mirror.{sh,ps1}.
set -eu

repo_root=$(pwd)
check_script="$repo_root/mise/check-relay.sh"
route_script="$repo_root/mise/route-mirror.sh"
check_ps1="$repo_root/mise/check-relay.ps1"
route_ps1="$repo_root/mise/route-mirror.ps1"
tmp=$(mktemp -d)
server_pid=""
cleanup() {
  if [ -n "$server_pid" ]; then
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
  fi
  rm -rf "$tmp"
}
trap cleanup EXIT

out_val() { sed -n "s/^$2=//p" "$1"; }
env_val() { sed -n "s/^$2=//p" "$1"; }

# Start a lightweight loopback HTTP server serving /healthz (200), /prefix/healthz (200),
# and /bad/healthz (503) for GET and HEAD, plus an unused closed port for ECONNREFUSED tests.
ports_file="$tmp/ports"
python3 - "$ports_file" <<'PY' &
import http.server
import socket
import sys
from pathlib import Path

ports_file = Path(sys.argv[1])

class HealthHandler(http.server.BaseHTTPRequestHandler):
    def _handle(self, send_body: bool):
        if self.path in ("/healthz", "/prefix/healthz"):
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.end_headers()
            if send_body:
                self.wfile.write(b"ok\n")
            return
        if self.path == "/bad/healthz":
            self.send_response(503)
            self.end_headers()
            return
        self.send_response(404)
        self.end_headers()

    def do_GET(self):
        self._handle(True)

    def do_HEAD(self):
        self._handle(False)

    def log_message(self, fmt, *args):
        pass

httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), HealthHandler)
ok_port = httpd.server_address[1]

# Reserve and close a socket to obtain a loopback port that refuses connections.
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.bind(("127.0.0.1", 0))
dead_port = s.getsockname()[1]
s.close()

# Optional IPv6 loopback listener when the host supports ::1.
v6_port = 0
try:
    class V6Server(http.server.ThreadingHTTPServer):
        address_family = socket.AF_INET6
    httpd6 = V6Server(("::1", 0), HealthHandler)
    v6_port = httpd6.server_address[1]
    import threading
    threading.Thread(target=httpd6.serve_forever, daemon=True).start()
except OSError:
    pass

ports_file.write_text(f"{ok_port} {dead_port} {v6_port}\n", encoding="utf-8")
httpd.serve_forever()
PY
server_pid=$!

wait_tries=0
while [ ! -s "$ports_file" ]; do
  wait_tries=$((wait_tries + 1))
  [ "$wait_tries" -lt 50 ] || {
    echo "FAIL: healthz test server failed to bind" >&2; exit 1
  }
  sleep 0.1
done
read -r ok_port dead_port v6_port <"$ports_file"
ok_cache="http://127.0.0.1:${ok_port}"
ok_healthz="${ok_cache}/healthz"
bad_healthz="${ok_cache}/bad/healthz"
dead_cache="http://127.0.0.1:${dead_port}"
dead_healthz="${dead_cache}/healthz"

# Build a minimal PATH exposing system tools plus jq (when installed on the host).
base_path="/usr/bin:/bin"
jq_dir=""
if command -v jq >/dev/null 2>&1; then
  jq_dir=$(dirname "$(command -v jq)")
  case ":$base_path:" in
    *":$jq_dir:"*) ;;
    *) base_path="${jq_dir}:${base_path}" ;;
  esac
fi

# shellcheck disable=SC2016 # $1 is a literal mise URL replacement capture
expected_repl='{"https://github.com/": "https://releases.vsh.dev/", "regex:^https://ghcr\\.io/(token\\?.*scope=repository%3Avictor-software-house%2F.*|v2/victor-software-house/.*)$": "https://releases.vsh.dev/$1"}'
expected_fallback='{"https://github.com/astral-sh/": "https://releases.astral.sh/github/"}'
# shellcheck disable=SC2016 # $1 is a literal mise URL replacement capture
valid_local_repl=$(printf '{"https://github.com/": "%s/github/", "regex:^https://api\\\\.github\\\\.com/(repos/[^/]+/[^/]+/(?:releases|tags).*)$": "%s/github-api/$1"}' "$ok_cache" "$ok_cache")

# 1. Default issuer with OIDC and inactive relay starts edge-relay for both default hosts.
out="$tmp/out1"
: >"$out"
env -i PATH="$base_path" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="https://releases.vsh.dev/" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$check_script"
[ "$(out_val "$out" mode)" = "edge_relay" ] || {
  echo "FAIL case 1 mode" >&2; exit 1
}
[ "$(out_val "$out" start)" = "true" ] || {
  echo "FAIL case 1 start" >&2; exit 1
}
[ "$(out_val "$out" issuer)" = "https://releases.vsh.dev" ] || {
  echo "FAIL case 1 issuer" >&2; exit 1
}
[ "$(out_val "$out" host)" = "releases.vsh.dev" ] || {
  echo "FAIL case 1 host" >&2; exit 1
}
[ "$(out_val "$out" hosts-csv)" = "releases.vsh.dev,nix-cache.vsh.dev" ] || {
  echo "FAIL case 1 hosts-csv" >&2; exit 1
}
[ "$(out_val "$out" host-served)" = "false" ] || {
  echo "FAIL case 1 host-served" >&2; exit 1
}
grep -qx "releases.vsh.dev" "$out" || {
  echo "FAIL case 1 hosts releases" >&2; exit 1
}
grep -qx "nix-cache.vsh.dev" "$out" || {
  echo "FAIL case 1 hosts nix-cache" >&2; exit 1
}

# 2. Already active relay serving the requested host skips start and reports host-served=true.
out="$tmp/out2"
: >"$out"
env -i PATH="$base_path" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="https://releases.vsh.dev" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  EDGE_RELAY_ACTIVE="1" \
  EDGE_RELAY_HOSTS="releases.vsh.dev,nix-cache.vsh.dev" \
  sh "$check_script"
[ "$(out_val "$out" mode)" = "edge_relay" ] || {
  echo "FAIL case 2 mode" >&2; exit 1
}
[ "$(out_val "$out" start)" = "false" ] || {
  echo "FAIL case 2 start" >&2; exit 1
}
[ "$(out_val "$out" host-served)" = "true" ] || {
  echo "FAIL case 2 host-served" >&2; exit 1
}
[ "$(out_val "$out" issuer)" = "https://releases.vsh.dev" ] || {
  echo "FAIL case 2 issuer" >&2; exit 1
}

# 3. Already active relay for a different host skips start and reports host-served=false.
out="$tmp/out3"
: >"$out"
env -i PATH="$base_path" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="https://other.example.com" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  EDGE_RELAY_ACTIVE="1" \
  EDGE_RELAY_HOSTS="releases.vsh.dev,nix-cache.vsh.dev" \
  sh "$check_script"
[ "$(out_val "$out" start)" = "false" ] || {
  echo "FAIL case 3 start" >&2; exit 1
}
[ "$(out_val "$out" host-served)" = "false" ] || {
  echo "FAIL case 3 host-served" >&2; exit 1
}

# 4. Missing OIDC skips relay start.
out="$tmp/out4"
: >"$out"
env -i PATH="$base_path" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="https://releases.vsh.dev" \
  sh "$check_script"
[ "$(out_val "$out" start)" = "false" ] || {
  echo "FAIL case 4 start" >&2; exit 1
}

# 5. Empty mirror-url disables relay even with OIDC and healthy local cache.
out="$tmp/out5"
: >"$out"
env -i PATH="$base_path" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="" \
  VSH_LOCAL_HTTP_CACHE="$ok_cache" \
  MISE_URL_REPLACEMENTS="$valid_local_repl" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$check_script"
[ "$(out_val "$out" mode)" = "opt_out" ] || {
  echo "FAIL case 5 mode" >&2; exit 1
}
[ "$(out_val "$out" start)" = "false" ] || {
  echo "FAIL case 5 start" >&2; exit 1
}
[ -z "$(out_val "$out" issuer)" ] || {
  echo "FAIL case 5 issuer" >&2; exit 1
}

# 6. Non-https or invalid characters warn and disable relay.
out="$tmp/out6"
: >"$out"
msg=$(env -i PATH="$base_path" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="http://releases.vsh.dev" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$check_script")
[ "$(out_val "$out" mode)" = "opt_out" ] || {
  echo "FAIL case 6 mode" >&2; exit 1
}
[ "$(out_val "$out" start)" = "false" ] || {
  echo "FAIL case 6 start" >&2; exit 1
}
[ -z "$(out_val "$out" issuer)" ] || {
  echo "FAIL case 6 issuer" >&2; exit 1
}
printf '%s' "$msg" | grep -q '::warning::' || {
  echo "FAIL case 6 warning" >&2; exit 1
}

# 7. Custom issuer scopes hosts and hosts-csv to that host alone.
out="$tmp/out7"
: >"$out"
env -i PATH="$base_path" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="edge.example.com" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$check_script"
[ "$(out_val "$out" start)" = "true" ] || {
  echo "FAIL case 7 start" >&2; exit 1
}
[ "$(out_val "$out" issuer)" = "https://edge.example.com" ] || {
  echo "FAIL case 7 issuer" >&2; exit 1
}
[ "$(out_val "$out" host)" = "edge.example.com" ] || {
  echo "FAIL case 7 host" >&2; exit 1
}
[ "$(out_val "$out" hosts-csv)" = "edge.example.com" ] || {
  echo "FAIL case 7 hosts-csv" >&2; exit 1
}
! grep -qx "nix-cache.vsh.dev" "$out" || {
  echo "FAIL case 7 unexpected nix-cache host" >&2; exit 1
}

# 8. Linux relay success + healthy /healthz exports EDGE_RELAY_ACTIVE=1, EDGE_RELAY_HOSTS, CA cert, and MISE_URL_REPLACEMENTS.
env_file="$tmp/env8"
: >"$env_file"
linux_ca="$tmp/edge-relay.crt"
printf 'RELAY-CERT\n' >"$linux_ca"
env -i PATH="$base_path" \
  GITHUB_ENV="$env_file" \
  MIRROR_URL="https://releases.vsh.dev" \
  MIRROR_ISSUER="https://releases.vsh.dev" \
  MIRROR_HOST="releases.vsh.dev" \
  RELAY_HOSTS_CSV="releases.vsh.dev,nix-cache.vsh.dev" \
  RELAY_OUTCOME="success" \
  RELAY_CA_CERT="$tmp/unreadable/ca.crt" \
  RELAY_OS="Linux" \
  LINUX_CA_CERT_PATH="$linux_ca" \
  MIRROR_HEALTHZ_URL="$ok_healthz" \
  sh "$route_script" >/dev/null
[ "$(env_val "$env_file" EDGE_RELAY_ACTIVE)" = "1" ] || {
  echo "FAIL case 8 EDGE_RELAY_ACTIVE" >&2; exit 1
}
[ "$(env_val "$env_file" EDGE_RELAY_HOSTS)" = "releases.vsh.dev,nix-cache.vsh.dev" ] || {
  echo "FAIL case 8 EDGE_RELAY_HOSTS" >&2; exit 1
}
[ "$(env_val "$env_file" NODE_EXTRA_CA_CERTS)" = "$linux_ca" ] || {
  echo "FAIL case 8 NODE_EXTRA_CA_CERTS" >&2; exit 1
}
[ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_repl" ] || {
  echo "FAIL case 8 MISE_URL_REPLACEMENTS" >&2; exit 1
}

# 9. Pre-existing NODE_EXTRA_CA_CERTS merges into a combined PEM bundle instead of overwriting.
env_file="$tmp/env9"
: >"$env_file"
mkdir -p "$tmp/rtemp-merge"
existing_ca="$tmp/corporate.crt"
printf 'EXISTING-CA-CERT' >"$existing_ca"
env -i PATH="$base_path" \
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
  MIRROR_HEALTHZ_URL="$ok_healthz" \
  sh "$route_script" >/dev/null
bundle="$tmp/rtemp-merge/edge-relay-ca-bundle.crt"
[ "$(env_val "$env_file" NODE_EXTRA_CA_CERTS)" = "$bundle" ] || {
  echo "FAIL case 9 bundle path" >&2; exit 1
}
grep -qx 'EXISTING-CA-CERT' "$bundle" || {
  echo "FAIL case 9 missing existing CA" >&2; exit 1
}
grep -qx 'RELAY-CERT' "$bundle" || {
  echo "FAIL case 9 missing relay CA" >&2; exit 1
}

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
env -i PATH="$stub_bin:$base_path" \
  GITHUB_ENV="$env_file" \
  RUNNER_TEMP="$tmp/rtemp" \
  MIRROR_URL="https://releases.vsh.dev" \
  MIRROR_ISSUER="https://releases.vsh.dev" \
  MIRROR_HOST="releases.vsh.dev" \
  RELAY_HOSTS_CSV="releases.vsh.dev,nix-cache.vsh.dev" \
  RELAY_OUTCOME="success" \
  RELAY_CA_CERT="$tmp/missing-private/ca.crt" \
  RELAY_OS="Darwin" \
  MIRROR_HEALTHZ_URL="$ok_healthz" \
  sh "$route_script" >/dev/null
[ "$(env_val "$env_file" EDGE_RELAY_ACTIVE)" = "1" ] || {
  echo "FAIL case 10 EDGE_RELAY_ACTIVE" >&2; exit 1
}
[ "$(env_val "$env_file" NODE_EXTRA_CA_CERTS)" = "$tmp/rtemp/edge-relay-ca.crt" ] || {
  echo "FAIL case 10 NODE_EXTRA_CA_CERTS" >&2; exit 1
}
[ -r "$tmp/rtemp/edge-relay-ca.crt" ] || {
  echo "FAIL case 10 copied cert missing" >&2; exit 1
}

# 11. Reusing EDGE_RELAY_ACTIVE=1 with matching EDGE_RELAY_HOSTS routes to mirror without re-probing /healthz or re-exporting.
env_file="$tmp/env11"
: >"$env_file"
env -i PATH="$base_path" \
  GITHUB_ENV="$env_file" \
  EDGE_RELAY_ACTIVE="1" \
  EDGE_RELAY_HOSTS="releases.vsh.dev,nix-cache.vsh.dev" \
  MIRROR_URL="https://releases.vsh.dev" \
  MIRROR_ISSUER="https://releases.vsh.dev" \
  MIRROR_HOST="releases.vsh.dev" \
  RELAY_OUTCOME="skipped" \
  MIRROR_HEALTHZ_URL="$dead_healthz" \
  sh "$route_script" >/dev/null
[ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_repl" ] || {
  echo "FAIL case 11 MISE_URL_REPLACEMENTS" >&2; exit 1
}
[ -z "$(env_val "$env_file" EDGE_RELAY_ACTIVE)" ] || {
  echo "FAIL case 11 unexpected re-export" >&2; exit 1
}

# 12. EDGE_RELAY_ACTIVE=1 for a different host warns and falls back to Astral.
env_file="$tmp/env12"
: >"$env_file"
msg=$(env -i PATH="$base_path" \
  GITHUB_ENV="$env_file" \
  EDGE_RELAY_ACTIVE="1" \
  EDGE_RELAY_HOSTS="other.example.com" \
  MIRROR_URL="https://releases.vsh.dev" \
  MIRROR_ISSUER="https://releases.vsh.dev" \
  MIRROR_HOST="releases.vsh.dev" \
  RELAY_OUTCOME="skipped" \
  sh "$route_script")
[ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_fallback" ] || {
  echo "FAIL case 12 fallback" >&2; exit 1
}
printf '%s' "$msg" | grep -q '::warning::edge-relay is active for other.example.com, not releases.vsh.dev' || {
  echo "FAIL case 12 warning" >&2; exit 1
}

# 13. EDGE_RELAY_ACTIVE=1 with unset EDGE_RELAY_HOSTS warns and falls back to Astral.
env_file="$tmp/env13"
: >"$env_file"
msg=$(env -i PATH="$base_path" \
  GITHUB_ENV="$env_file" \
  EDGE_RELAY_ACTIVE="1" \
  MIRROR_URL="https://releases.vsh.dev" \
  MIRROR_ISSUER="https://releases.vsh.dev" \
  MIRROR_HOST="releases.vsh.dev" \
  RELAY_OUTCOME="skipped" \
  sh "$route_script")
[ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_fallback" ] || {
  echo "FAIL case 13 fallback" >&2; exit 1
}
printf '%s' "$msg" | grep -q '::warning::edge-relay is active for unknown hosts, not releases.vsh.dev' || {
  echo "FAIL case 13 warning" >&2; exit 1
}

# 14. Explicit empty mirror-url writes Astral fallback even if EDGE_RELAY_ACTIVE=1 or local cache is active.
env_file="$tmp/env14"
: >"$env_file"
env -i PATH="$base_path" \
  GITHUB_ENV="$env_file" \
  EDGE_RELAY_ACTIVE="1" \
  EDGE_RELAY_HOSTS="releases.vsh.dev,nix-cache.vsh.dev" \
  VSH_LOCAL_HTTP_CACHE="$ok_cache" \
  MISE_URL_REPLACEMENTS="$valid_local_repl" \
  RELAY_MODE="opt_out" \
  MIRROR_URL="" \
  MIRROR_ISSUER="" \
  RELAY_OUTCOME="skipped" \
  sh "$route_script" >/dev/null
[ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_fallback" ] || {
  echo "FAIL case 14 fallback" >&2; exit 1
}

# 15. Failed relay falls back to Astral and does not set EDGE_RELAY_ACTIVE.
env_file="$tmp/env15"
: >"$env_file"
msg=$(env -i PATH="$base_path" \
  GITHUB_ENV="$env_file" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  MIRROR_URL="https://releases.vsh.dev" \
  MIRROR_ISSUER="https://releases.vsh.dev" \
  MIRROR_HOST="releases.vsh.dev" \
  RELAY_OUTCOME="failure" \
  sh "$route_script")
[ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_fallback" ] || {
  echo "FAIL case 15 fallback" >&2; exit 1
}
[ -z "$(env_val "$env_file" EDGE_RELAY_ACTIVE)" ] || {
  echo "FAIL case 15 EDGE_RELAY_ACTIVE must stay unset" >&2; exit 1
}
printf '%s' "$msg" | grep -q '::warning::' || {
  echo "FAIL case 15 warning" >&2; exit 1
}

# 16. Explicit :443 port normalizes to bare host and issuer in check-relay.sh and route-mirror.sh.
out="$tmp/out16"
: >"$out"
env -i PATH="$base_path" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="https://Releases.VSH.dev:443/" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$check_script"
[ "$(out_val "$out" start)" = "true" ] || {
  echo "FAIL case 16a start" >&2; exit 1
}
[ "$(out_val "$out" issuer)" = "https://releases.vsh.dev" ] || {
  echo "FAIL case 16b issuer" >&2; exit 1
}
[ "$(out_val "$out" host)" = "releases.vsh.dev" ] || {
  echo "FAIL case 16c host" >&2; exit 1
}
[ "$(out_val "$out" hosts-csv)" = "releases.vsh.dev,nix-cache.vsh.dev" ] || {
  echo "FAIL case 16d hosts-csv" >&2; exit 1
}

env_file="$tmp/env16"
: >"$env_file"
env -i PATH="$base_path" \
  GITHUB_ENV="$env_file" \
  EDGE_RELAY_ACTIVE="1" \
  EDGE_RELAY_HOSTS="releases.vsh.dev,nix-cache.vsh.dev" \
  MIRROR_URL="https://releases.vsh.dev:443" \
  MIRROR_ISSUER="https://releases.vsh.dev:443" \
  RELAY_OUTCOME="skipped" \
  sh "$route_script" >/dev/null
[ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_repl" ] || {
  echo "FAIL case 16e :443 route" >&2; exit 1
}

# 17. Non-443 explicit port (:8443) is rejected by check-relay.sh and route-mirror.sh -> GitHub/Astral fallback.
out="$tmp/out17"
: >"$out"
msg=$(env -i PATH="$base_path" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="https://mirror.example.com:8443" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$check_script")
[ "$(out_val "$out" start)" = "false" ] || {
  echo "FAIL case 17a start" >&2; exit 1
}
[ -z "$(out_val "$out" issuer)" ] || {
  echo "FAIL case 17b issuer" >&2; exit 1
}
[ -z "$(out_val "$out" host)" ] || {
  echo "FAIL case 17c host" >&2; exit 1
}
[ "$(out_val "$out" host-served)" = "false" ] || {
  echo "FAIL case 17d host-served" >&2; exit 1
}
printf '%s' "$msg" | grep -q '::warning::' || {
  echo "FAIL case 17e warning" >&2; exit 1
}

env_file="$tmp/env17"
: >"$env_file"
env -i PATH="$base_path" \
  GITHUB_ENV="$env_file" \
  EDGE_RELAY_ACTIVE="1" \
  EDGE_RELAY_HOSTS="mirror.example.com" \
  MIRROR_URL="https://mirror.example.com:8443" \
  MIRROR_ISSUER="https://mirror.example.com:8443" \
  RELAY_OUTCOME="skipped" \
  sh "$route_script" >/dev/null
[ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_fallback" ] || {
  echo "FAIL case 17f :8443 fallback" >&2; exit 1
}

# 18. All 3 local-cache gates pass (including custom non-github-only route & custom mirror-url):
#     check-relay emits mode=local_cache, start=false; route-mirror writes NOTHING to GITHUB_ENV.
out="$tmp/out18"
: >"$out"
non_gh_repl=$(printf '{"https://api.github.com/": "%s/custom-api/"}' "$ok_cache")
msg=$(env -i PATH="$base_path" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="https://custom.example.com" \
  VSH_LOCAL_HTTP_CACHE="${ok_cache}/" \
  MISE_URL_REPLACEMENTS="$non_gh_repl" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$check_script")
[ "$(out_val "$out" mode)" = "local_cache" ] || {
  echo "FAIL case 18a mode" >&2; exit 1
}
[ "$(out_val "$out" start)" = "false" ] || {
  echo "FAIL case 18b start" >&2; exit 1
}
[ "$(out_val "$out" local-cache-base)" = "$ok_cache" ] || {
  echo "FAIL case 18c base" >&2; exit 1
}
[ -z "$msg" ] || {
  echo "FAIL case 18d unexpected output: $msg" >&2; exit 1
}

env_file="$tmp/env18"
: >"$env_file"
env -i PATH="$base_path" \
  GITHUB_ENV="$env_file" \
  RELAY_MODE="local_cache" \
  LOCAL_CACHE_BASE="$ok_cache" \
  MIRROR_URL="https://custom.example.com" \
  MIRROR_ISSUER="https://custom.example.com" \
  RELAY_OUTCOME="skipped" \
  sh "$route_script" >/dev/null
[ ! -s "$env_file" ] || {
  echo "FAIL case 18e route-mirror must write nothing to GITHUB_ENV in local_cache mode" >&2; exit 1
}

# 19. localhost with path prefix passes all 3 gates.
out="$tmp/out19"
: >"$out"
prefix_cache="http://localhost:${ok_port}/prefix"
prefix_repl=$(printf '{"https://github.com/": "%s/github/"}' "$prefix_cache")
env -i PATH="$base_path" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="https://releases.vsh.dev" \
  VSH_LOCAL_HTTP_CACHE="http://LOCALHOST:${ok_port}/prefix/" \
  MISE_URL_REPLACEMENTS="$prefix_repl" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$check_script"
[ "$(out_val "$out" mode)" = "local_cache" ] || {
  echo "FAIL case 19a mode" >&2; exit 1
}
[ "$(out_val "$out" local-cache-base)" = "$prefix_cache" ] || {
  echo "FAIL case 19b base" >&2; exit 1
}

# 20. IPv6 [::1] loopback cache passes all 3 gates when ::1 is bound.
if [ "$v6_port" != "0" ]; then
  out="$tmp/out20"
  : >"$out"
  v6_cache="http://[::1]:${v6_port}"
  v6_repl=$(printf '{"https://github.com/": "%s/github/"}' "$v6_cache")
  env -i PATH="$base_path" \
    GITHUB_OUTPUT="$out" \
    MIRROR_URL="https://releases.vsh.dev" \
    VSH_LOCAL_HTTP_CACHE="$v6_cache" \
    MISE_URL_REPLACEMENTS="$v6_repl" \
    ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
    sh "$check_script"
  [ "$(out_val "$out" mode)" = "local_cache" ] || {
    echo "FAIL case 20a mode" >&2; exit 1
  }
  [ "$(out_val "$out" start)" = "false" ] || {
    echo "FAIL case 20b start" >&2; exit 1
  }
  [ "$(out_val "$out" local-cache-base)" = "$v6_cache" ] || {
    echo "FAIL case 20c base" >&2; exit 1
  }
fi

# 21. Empty or "{}" MISE_URL_REPLACEMENTS falls through quietly to edge-relay with NO warning.
for empty_repl in "" "{}" " { } "; do
  out="$tmp/out21"
  : >"$out"
  msg=$(env -i PATH="$base_path" \
    GITHUB_OUTPUT="$out" \
    MIRROR_URL="https://releases.vsh.dev" \
    VSH_LOCAL_HTTP_CACHE="$ok_cache" \
    MISE_URL_REPLACEMENTS="$empty_repl" \
    ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
    sh "$check_script")
  [ "$(out_val "$out" mode)" = "edge_relay" ] || {
    echo "FAIL case 21 mode for '$empty_repl'" >&2; exit 1
  }
  [ "$(out_val "$out" start)" = "true" ] || {
    echo "FAIL case 21 start for '$empty_repl'" >&2; exit 1
  }
  [ -z "$msg" ] || {
    echo "FAIL case 21 unexpected warning for '$empty_repl': $msg" >&2; exit 1
  }
done

# 22. Malformed JSON, non-object JSON, or target outside <base>/ warns and falls through to edge-relay.
for bad_repl in 'not-json' '["a"]' '{"k": 123}' '{"https://github.com/": "https://evil.example/github/"}'; do
  out="$tmp/out22"
  : >"$out"
  msg=$(env -i PATH="$base_path" \
    GITHUB_OUTPUT="$out" \
    MIRROR_URL="https://releases.vsh.dev" \
    VSH_LOCAL_HTTP_CACHE="$ok_cache" \
    MISE_URL_REPLACEMENTS="$bad_repl" \
    ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
    sh "$check_script")
  [ "$(out_val "$out" mode)" = "edge_relay" ] || {
    echo "FAIL case 22 mode for '$bad_repl'" >&2; exit 1
  }
  [ "$(out_val "$out" start)" = "true" ] || {
    echo "FAIL case 22 start for '$bad_repl'" >&2; exit 1
  }
  printf '%s' "$msg" | grep -q '::warning::' || {
    echo "FAIL case 22 warning for '$bad_repl'" >&2; exit 1
  }
done

# 23. POSIX awk JSON validator fallback (when jq is absent from PATH) accepts valid JSON and rejects off-prefix JSON.
no_jq_bin="$tmp/no-jq-bin"
mkdir -p "$no_jq_bin"
for tool in awk curl dirname sh tr sed printf; do
  if tool_path=$(command -v "$tool" 2>/dev/null); then
    ln -sf "$tool_path" "$no_jq_bin/$tool"
  fi
done
out="$tmp/out23a"
: >"$out"
env -i PATH="$no_jq_bin" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="https://releases.vsh.dev" \
  VSH_LOCAL_HTTP_CACHE="$ok_cache" \
  MISE_URL_REPLACEMENTS="$valid_local_repl" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$check_script"
[ "$(out_val "$out" mode)" = "local_cache" ] || {
  echo "FAIL case 23a awk fallback valid mode" >&2; exit 1
}

out="$tmp/out23b"
: >"$out"
msg=$(env -i PATH="$no_jq_bin" \
  GITHUB_OUTPUT="$out" \
  MIRROR_URL="https://releases.vsh.dev" \
  VSH_LOCAL_HTTP_CACHE="$ok_cache" \
  MISE_URL_REPLACEMENTS='{"https://github.com/": "https://other.example/github/"}' \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  sh "$check_script")
[ "$(out_val "$out" mode)" = "edge_relay" ] || {
  echo "FAIL case 23b awk fallback invalid mode" >&2; exit 1
}
printf '%s' "$msg" | grep -q '::warning::' || {
  echo "FAIL case 23b awk fallback warning" >&2; exit 1
}

# 24. Unreachable (/healthz ECONNREFUSED) or non-2xx (/bad/healthz 503) warns and falls through to edge-relay.
for bad_base in "$dead_cache" "${ok_cache}/bad"; do
  out="$tmp/out24"
  : >"$out"
  bad_base_repl=$(printf '{"https://github.com/": "%s/github/"}' "$bad_base")
  msg=$(env -i PATH="$base_path" \
    GITHUB_OUTPUT="$out" \
    MIRROR_URL="https://releases.vsh.dev" \
    VSH_LOCAL_HTTP_CACHE="$bad_base" \
    MISE_URL_REPLACEMENTS="$bad_base_repl" \
    ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
    sh "$check_script")
  [ "$(out_val "$out" mode)" = "edge_relay" ] || {
    echo "FAIL case 24 mode for '$bad_base'" >&2; exit 1
  }
  [ "$(out_val "$out" start)" = "true" ] || {
    echo "FAIL case 24 start for '$bad_base'" >&2; exit 1
  }
  printf '%s' "$msg" | grep -q '::warning::' || {
    echo "FAIL case 24 warning for '$bad_base'" >&2; exit 1
  }
done

# 25. Invalid VSH_LOCAL_HTTP_CACHE URLs warn and fall through to edge-relay.
for bad_url in \
  "http://cache.example.com:31005" \
  "https://127.0.0.1:31005" \
  "http://127.0.0.1" \
  "http://127.0.0.1:0" \
  "http://127.0.0.1:99999" \
  "http://user:pass@127.0.0.1:31005"; do
  out="$tmp/out25"
  : >"$out"
  msg=$(env -i PATH="$base_path" \
    GITHUB_OUTPUT="$out" \
    MIRROR_URL="https://releases.vsh.dev" \
    VSH_LOCAL_HTTP_CACHE="$bad_url" \
    MISE_URL_REPLACEMENTS="$valid_local_repl" \
    ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
    sh "$check_script")
  [ "$(out_val "$out" mode)" = "edge_relay" ] || {
    echo "FAIL case 25 mode for '$bad_url'" >&2; exit 1
  }
  [ "$(out_val "$out" start)" = "true" ] || {
    echo "FAIL case 25 start for '$bad_url'" >&2; exit 1
  }
  printf '%s' "$msg" | grep -q '::warning::' || {
    echo "FAIL case 25 warning for '$bad_url'" >&2; exit 1
  }
done

# 26. Failed HEAD /healthz exports EDGE_RELAY_ACTIVE=1, EDGE_RELAY_HOSTS, and EDGE_RELAY_MIRROR_UNHEALTHY=1.
#     Other consumers like r2-credentials still see EDGE_RELAY_HOSTS, while downloads fall back to Astral.
#     A second actions/mise step in the same job stays on Astral without restarting relay.
for fail_hz in "$bad_healthz" "$dead_healthz"; do
  env_file="$tmp/env26"
  : >"$env_file"
  msg=$(env -i PATH="$base_path" \
    GITHUB_ENV="$env_file" \
    MIRROR_URL="https://releases.vsh.dev" \
    MIRROR_ISSUER="https://releases.vsh.dev" \
    MIRROR_HOST="releases.vsh.dev" \
    RELAY_HOSTS_CSV="releases.vsh.dev,nix-cache.vsh.dev" \
    RELAY_OUTCOME="success" \
    RELAY_CA_CERT="$tmp/unreadable/ca.crt" \
    RELAY_OS="Linux" \
    LINUX_CA_CERT_PATH="$linux_ca" \
    MIRROR_HEALTHZ_URL="$fail_hz" \
    sh "$route_script")
  [ "$(env_val "$env_file" EDGE_RELAY_ACTIVE)" = "1" ] || {
    echo "FAIL case 26a EDGE_RELAY_ACTIVE for $fail_hz" >&2; exit 1
  }
  [ "$(env_val "$env_file" EDGE_RELAY_MIRROR_UNHEALTHY)" = "1" ] || {
    echo "FAIL case 26b EDGE_RELAY_MIRROR_UNHEALTHY for $fail_hz" >&2; exit 1
  }
  [ "$(env_val "$env_file" EDGE_RELAY_HOSTS)" = "releases.vsh.dev,nix-cache.vsh.dev" ] || {
    echo "FAIL case 26c EDGE_RELAY_HOSTS must stay exported for $fail_hz" >&2; exit 1
  }
  [ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_fallback" ] || {
    echo "FAIL case 26d fallback for $fail_hz" >&2; exit 1
  }
  printf '%s' "$msg" | grep -q '::warning::Release mirror health check' || {
    echo "FAIL case 26e warning for $fail_hz" >&2; exit 1
  }

  # Step 2 in the same job inherits Step 1's GITHUB_ENV.
  # It must not start a second daemon and must stay on Astral fallback even with EDGE_RELAY_HOSTS set.
  out2="$tmp/out26-step2"
  : >"$out2"
  env -i PATH="$base_path" \
    GITHUB_OUTPUT="$out2" \
    EDGE_RELAY_ACTIVE="1" \
    EDGE_RELAY_HOSTS="releases.vsh.dev,nix-cache.vsh.dev" \
    EDGE_RELAY_MIRROR_UNHEALTHY="1" \
    MIRROR_URL="https://releases.vsh.dev" \
    ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
    sh "$check_script"
  [ "$(out_val "$out2" start)" = "false" ] || {
    echo "FAIL case 26f step2 start for $fail_hz" >&2; exit 1
  }

  env_file2="$tmp/env26-step2"
  : >"$env_file2"
  msg2=$(env -i PATH="$base_path" \
    GITHUB_ENV="$env_file2" \
    EDGE_RELAY_ACTIVE="1" \
    EDGE_RELAY_HOSTS="releases.vsh.dev,nix-cache.vsh.dev" \
    EDGE_RELAY_MIRROR_UNHEALTHY="1" \
    MIRROR_URL="https://releases.vsh.dev" \
    MIRROR_ISSUER="https://releases.vsh.dev" \
    MIRROR_HOST="releases.vsh.dev" \
    RELAY_OUTCOME="skipped" \
    sh "$route_script")
  [ "$(env_val "$env_file2" MISE_URL_REPLACEMENTS)" = "$expected_fallback" ] || {
    echo "FAIL case 26h step2 fallback for $fail_hz" >&2; exit 1
  }
  printf '%s' "$msg2" | grep -q '::warning::Release mirror health check' || {
    echo "FAIL case 26i step2 warning for $fail_hz" >&2; exit 1
  }
done

# 27. PowerShell parity suite (when a working pwsh binary is available).
if command -v pwsh >/dev/null 2>&1 && pwsh --version >/dev/null 2>&1; then
  pwsh_bin=$(command -v pwsh)
  # 27a. Healthy 3-gate local cache -> mode=local_cache, start=false, route-mirror writes nothing.
  out="$tmp/ps-out-ok"
  : >"$out"
  env -i PATH="$(dirname "$pwsh_bin"):$base_path" \
    HOME="$HOME" \
    GITHUB_OUTPUT="$out" \
    MIRROR_URL="https://releases.vsh.dev" \
    VSH_LOCAL_HTTP_CACHE="$ok_cache" \
    MISE_URL_REPLACEMENTS="$valid_local_repl" \
    ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
    "$pwsh_bin" -NoProfile -File "$check_ps1"
  [ "$(out_val "$out" mode)" = "local_cache" ] || {
    echo "FAIL case 27a pwsh mode" >&2; exit 1
  }
  [ "$(out_val "$out" start)" = "false" ] || {
    echo "FAIL case 27a pwsh start" >&2; exit 1
  }
  [ "$(out_val "$out" local-cache-base)" = "$ok_cache" ] || {
    echo "FAIL case 27a pwsh base" >&2; exit 1
  }

  env_file="$tmp/ps-env-ok"
  : >"$env_file"
  env -i PATH="$(dirname "$pwsh_bin"):$base_path" \
    HOME="$HOME" \
    GITHUB_ENV="$env_file" \
    RELAY_MODE="local_cache" \
    LOCAL_CACHE_BASE="$ok_cache" \
    MIRROR_URL="https://releases.vsh.dev" \
    MIRROR_ISSUER="https://releases.vsh.dev" \
    "$pwsh_bin" -NoProfile -File "$route_ps1" >/dev/null
  [ ! -s "$env_file" ] || {
    echo "FAIL case 27a pwsh route-mirror must write nothing" >&2; exit 1
  }

  # 27b. Empty "{}" replacements -> quiet fallback to edge_relay.
  out="$tmp/ps-out-empty"
  : >"$out"
  msg=$(env -i PATH="$(dirname "$pwsh_bin"):$base_path" \
    HOME="$HOME" \
    GITHUB_OUTPUT="$out" \
    MIRROR_URL="https://releases.vsh.dev" \
    VSH_LOCAL_HTTP_CACHE="$ok_cache" \
    MISE_URL_REPLACEMENTS="{}" \
    ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
    "$pwsh_bin" -NoProfile -File "$check_ps1")
  [ "$(out_val "$out" mode)" = "edge_relay" ] || {
    echo "FAIL case 27b pwsh mode" >&2; exit 1
  }
  [ "$(out_val "$out" start)" = "true" ] || {
    echo "FAIL case 27b pwsh start" >&2; exit 1
  }
  [ -z "$msg" ] || {
    echo "FAIL case 27b pwsh unexpected warning: $msg" >&2; exit 1
  }

  # 27c. Unreachable local cache -> warning + edge_relay fallback.
  out="$tmp/ps-out-dead"
  : >"$out"
  dead_repl=$(printf '{"https://github.com/": "%s/github/"}' "$dead_cache")
  msg=$(env -i PATH="$(dirname "$pwsh_bin"):$base_path" \
    HOME="$HOME" \
    GITHUB_OUTPUT="$out" \
    MIRROR_URL="https://releases.vsh.dev" \
    VSH_LOCAL_HTTP_CACHE="$dead_cache" \
    MISE_URL_REPLACEMENTS="$dead_repl" \
    ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
    "$pwsh_bin" -NoProfile -File "$check_ps1")
  [ "$(out_val "$out" mode)" = "edge_relay" ] || {
    echo "FAIL case 27c pwsh mode" >&2; exit 1
  }
  printf '%s' "$msg" | grep -q '::warning::' || {
    echo "FAIL case 27c pwsh warning" >&2; exit 1
  }

  # 27d. Fresh relay start: healthy HEAD /healthz routes to mirror; degraded 503 warns and falls back.
  env_file="$tmp/ps-env-relay-ok"
  : >"$env_file"
  env -i PATH="$(dirname "$pwsh_bin"):$base_path" \
    HOME="$HOME" \
    GITHUB_ENV="$env_file" \
    MIRROR_URL="https://releases.vsh.dev" \
    MIRROR_ISSUER="https://releases.vsh.dev" \
    MIRROR_HOST="releases.vsh.dev" \
    RELAY_HOSTS_CSV="releases.vsh.dev,nix-cache.vsh.dev" \
    RELAY_OUTCOME="success" \
    MIRROR_HEALTHZ_URL="$ok_healthz" \
    "$pwsh_bin" -NoProfile -File "$route_ps1" >/dev/null
  [ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_repl" ] || {
    echo "FAIL case 27d pwsh healthy relay" >&2; exit 1
  }

  env_file="$tmp/ps-env-relay-bad"
  : >"$env_file"
  msg=$(env -i PATH="$(dirname "$pwsh_bin"):$base_path" \
    HOME="$HOME" \
    GITHUB_ENV="$env_file" \
    MIRROR_URL="https://releases.vsh.dev" \
    MIRROR_ISSUER="https://releases.vsh.dev" \
    MIRROR_HOST="releases.vsh.dev" \
    RELAY_HOSTS_CSV="releases.vsh.dev,nix-cache.vsh.dev" \
    RELAY_OUTCOME="success" \
    MIRROR_HEALTHZ_URL="$bad_healthz" \
    "$pwsh_bin" -NoProfile -File "$route_ps1")
  [ "$(env_val "$env_file" EDGE_RELAY_ACTIVE)" = "1" ] || {
    echo "FAIL case 27d pwsh degraded EDGE_RELAY_ACTIVE" >&2; exit 1
  }
  [ "$(env_val "$env_file" EDGE_RELAY_MIRROR_UNHEALTHY)" = "1" ] || {
    echo "FAIL case 27d pwsh degraded EDGE_RELAY_MIRROR_UNHEALTHY" >&2; exit 1
  }
  [ "$(env_val "$env_file" EDGE_RELAY_HOSTS)" = "releases.vsh.dev,nix-cache.vsh.dev" ] || {
    echo "FAIL case 27d pwsh degraded EDGE_RELAY_HOSTS" >&2; exit 1
  }
  [ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" = "$expected_fallback" ] || {
    echo "FAIL case 27d pwsh degraded fallback" >&2; exit 1
  }
  printf '%s' "$msg" | grep -q '::warning::Release mirror health check' || {
    echo "FAIL case 27d pwsh degraded warning" >&2; exit 1
  }

  # Step 2 on Windows with inherited unhealthy mirror env stays on Astral fallback.
  env_file2="$tmp/ps-env-relay-bad-step2"
  : >"$env_file2"
  msg2=$(env -i PATH="$(dirname "$pwsh_bin"):$base_path" \
    HOME="$HOME" \
    GITHUB_ENV="$env_file2" \
    EDGE_RELAY_ACTIVE="1" \
    EDGE_RELAY_HOSTS="releases.vsh.dev,nix-cache.vsh.dev" \
    EDGE_RELAY_MIRROR_UNHEALTHY="1" \
    MIRROR_URL="https://releases.vsh.dev" \
    MIRROR_ISSUER="https://releases.vsh.dev" \
    MIRROR_HOST="releases.vsh.dev" \
    RELAY_OUTCOME="skipped" \
    "$pwsh_bin" -NoProfile -File "$route_ps1")
  [ "$(env_val "$env_file2" MISE_URL_REPLACEMENTS)" = "$expected_fallback" ] || {
    echo "FAIL case 27e pwsh step2 fallback" >&2; exit 1
  }
  printf '%s' "$msg2" | grep -q '::warning::Release mirror health check' || {
    echo "FAIL case 27e pwsh step2 warning" >&2; exit 1
  }

  # 27f. HTTPS custom CA validation in pwsh proves the C# callback runs on thread-pool threads.
  if command -v openssl >/dev/null 2>&1; then
    tls_ca_key="$tmp/tls-ca.key"
    tls_ca_crt="$tmp/tls-ca.crt"
    tls_other_key="$tmp/tls-other.key"
    tls_other_crt="$tmp/tls-other.crt"
    tls_srv_key="$tmp/tls-srv.key"
    tls_srv_csr="$tmp/tls-srv.csr"
    tls_srv_crt="$tmp/tls-srv.crt"
    tls_ext="$tmp/tls-ext.cnf"
    printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' >"$tls_ext"
    openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=VshTestCA" \
      -keyout "$tls_ca_key" -out "$tls_ca_crt" 2>/dev/null
    openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=VshOtherCA" \
      -keyout "$tls_other_key" -out "$tls_other_crt" 2>/dev/null
    openssl req -newkey rsa:2048 -nodes -subj "/CN=127.0.0.1" \
      -keyout "$tls_srv_key" -out "$tls_srv_csr" 2>/dev/null
    openssl x509 -req -in "$tls_srv_csr" -CA "$tls_ca_crt" -CAkey "$tls_ca_key" -CAcreateserial \
      -days 1 -extfile "$tls_ext" -out "$tls_srv_crt" 2>/dev/null

    tls_port_file="$tmp/tls-port"
    python3 - "$tls_srv_crt" "$tls_srv_key" "$tls_port_file" <<'PY' &
import http.server
import ssl
import sys
from pathlib import Path

crt, key, port_file = sys.argv[1], sys.argv[2], Path(sys.argv[3])

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass
    def do_HEAD(self):
        self.send_response(200)
        self.end_headers()

httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(certfile=crt, keyfile=key)
httpd.socket = ctx.wrap_socket(httpd.socket, server_side=True)
port_file.write_text(str(httpd.server_address[1]), encoding="utf-8")
httpd.serve_forever()
PY
    tls_pid=$!
    tls_tries=0
    while [ ! -s "$tls_port_file" ]; do
      tls_tries=$((tls_tries + 1))
      [ "$tls_tries" -lt 50 ] || {
        kill "$tls_pid" 2>/dev/null || true
        echo "FAIL case 27f tls server bind" >&2; exit 1
      }
      sleep 0.1
    done
    tls_url="https://127.0.0.1:$(cat "$tls_port_file")/healthz"

    # Trusted CA passes HEAD /healthz and routes to mirror.
    env_file="$tmp/ps-env-tls-ok"
    : >"$env_file"
    env -i PATH="$(dirname "$pwsh_bin"):$base_path" \
      HOME="$HOME" \
      GITHUB_ENV="$env_file" \
      MIRROR_URL="https://releases.vsh.dev" \
      MIRROR_ISSUER="https://releases.vsh.dev" \
      MIRROR_HOST="releases.vsh.dev" \
      RELAY_HOSTS_CSV="releases.vsh.dev,nix-cache.vsh.dev" \
      RELAY_OUTCOME="success" \
      RELAY_CA_CERT="$tls_ca_crt" \
      MIRROR_HEALTHZ_URL="$tls_url" \
      "$pwsh_bin" -NoProfile -File "$route_ps1" >/dev/null
    if [ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" != "$expected_repl" ]; then
      kill "$tls_pid" 2>/dev/null || true
      echo "FAIL case 27f pwsh HTTPS trusted CA must route to mirror" >&2; exit 1
    fi

    # Untrusted CA fails HEAD /healthz and falls back to Astral.
    env_file="$tmp/ps-env-tls-bad"
    : >"$env_file"
    env -i PATH="$(dirname "$pwsh_bin"):$base_path" \
      HOME="$HOME" \
      GITHUB_ENV="$env_file" \
      MIRROR_URL="https://releases.vsh.dev" \
      MIRROR_ISSUER="https://releases.vsh.dev" \
      MIRROR_HOST="releases.vsh.dev" \
      RELAY_HOSTS_CSV="releases.vsh.dev,nix-cache.vsh.dev" \
      RELAY_OUTCOME="success" \
      RELAY_CA_CERT="$tls_other_crt" \
      MIRROR_HEALTHZ_URL="$tls_url" \
      "$pwsh_bin" -NoProfile -File "$route_ps1" >/dev/null
    if [ "$(env_val "$env_file" MISE_URL_REPLACEMENTS)" != "$expected_fallback" ]; then
      kill "$tls_pid" 2>/dev/null || true
      echo "FAIL case 27f pwsh HTTPS untrusted CA must fall back" >&2; exit 1
    fi

    kill "$tls_pid" 2>/dev/null || true
    wait "$tls_pid" 2>/dev/null || true
  fi
fi

echo "✔ mise/check-relay & route-mirror: all 27 cases passed"
