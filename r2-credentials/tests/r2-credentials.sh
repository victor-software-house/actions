#!/usr/bin/env bash
# Unit tests for r2-credentials/r2-credentials.sh, check-relay.sh, and export-relay.sh.
set -euo pipefail

repo_root=$(pwd)
script="$repo_root/r2-credentials/r2-credentials.sh"
check_script="$repo_root/r2-credentials/check-relay.sh"
export_script="$repo_root/r2-credentials/export-relay.sh"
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

port_file="$tmp/port"
req_log="$tmp/requests.jsonl"
: >"$req_log"

python3 - "$port_file" "$req_log" <<'PY' &
import http.server
import json
import sys
from pathlib import Path

port_file = Path(sys.argv[1])
req_log = Path(sys.argv[2])

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        pass

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length).decode("utf-8") if length else ""
        entry = {
            "path": self.path,
            "auth": self.headers.get("Authorization"),
            "content_type": self.headers.get("Content-Type"),
            "body": json.loads(body) if body else None,
        }
        with req_log.open("a", encoding="utf-8") as f:
            f.write(json.dumps(entry) + "\n")
        if self.path == "/mbx/credentials":
            payload = {
                "remote_url": "s3://build-cache",
                "namespace": "123456",
                "access_key_id": "AKIA_TEST",
                "secret_access_key": "SECRET_TEST",
                "session_token": "SESSION_TEST",
                "s3_endpoint": "https://r2.example.invalid",
                "s3_region": "auto",
                "mode": "read-write" if entry["body"].get("generation") == "rw" else "read-only",
                "expires_at": "2026-12-29T20:00:00Z",
            }
            data = json.dumps(payload).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        self.send_response(404)
        self.end_headers()

httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
port_file.write_text(str(httpd.server_address[1]), encoding="utf-8")
httpd.serve_forever()
PY
server_pid=$!

wait_tries=0
while [ ! -s "$port_file" ]; do
  wait_tries=$((wait_tries + 1))
  [ "$wait_tries" -lt 50 ] || { echo "FAIL: mock server failed to bind" >&2; exit 1; }
  sleep 0.1
done
port=$(cat "$port_file")
endpoint="http://127.0.0.1:$port"

env_val() { sed -n "s/^$2=//p" "$1"; }
out_val() { sed -n "s/^$2=//p" "$1"; }

# 1. check-relay.sh starts once for default issuer, reports hosts-csv, and checks host-served.
out1="$tmp/check1"
: >"$out1"
GITHUB_OUTPUT="$out1" ENDPOINT="https://releases.vsh.dev" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  EDGE_RELAY_ACTIVE="" bash "$check_script"
[ "$(out_val "$out1" start)" = "true" ] || { echo "FAIL case 1a" >&2; exit 1; }
[ "$(out_val "$out1" hosts-csv)" = "releases.vsh.dev,nix-cache.vsh.dev" ] || { echo "FAIL case 1b" >&2; exit 1; }
grep -qx "releases.vsh.dev" "$out1" || { echo "FAIL case 1c" >&2; exit 1; }
grep -qx "nix-cache.vsh.dev" "$out1" || { echo "FAIL case 1d" >&2; exit 1; }

out2="$tmp/check2"
: >"$out2"
GITHUB_OUTPUT="$out2" ENDPOINT="https://releases.vsh.dev" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  EDGE_RELAY_ACTIVE="1" EDGE_RELAY_HOSTS="releases.vsh.dev,nix-cache.vsh.dev" bash "$check_script"
[ "$(out_val "$out2" start)" = "false" ] || { echo "FAIL case 1e" >&2; exit 1; }
[ "$(out_val "$out2" host-served)" = "true" ] || { echo "FAIL case 1f" >&2; exit 1; }

out3="$tmp/check3"
: >"$out3"
GITHUB_OUTPUT="$out3" ENDPOINT="https://other.example.com" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  EDGE_RELAY_ACTIVE="1" EDGE_RELAY_HOSTS="releases.vsh.dev,nix-cache.vsh.dev" bash "$check_script"
[ "$(out_val "$out3" start)" = "false" ] || { echo "FAIL case 1g" >&2; exit 1; }
[ "$(out_val "$out3" host-served)" = "false" ] || { echo "FAIL case 1h" >&2; exit 1; }

# 2. export-relay.sh exports EDGE_RELAY_ACTIVE=1, EDGE_RELAY_HOSTS, and merges pre-existing NODE_EXTRA_CA_CERTS.
env_exp="$tmp/env_exp"
: >"$env_exp"
linux_ca="$tmp/linux-edge-relay.crt"
printf 'RELAY-CA\n' >"$linux_ca"
GITHUB_ENV="$env_exp" RELAY_OS="Linux" LINUX_CA_CERT_PATH="$linux_ca" \
  RELAY_CA_CERT="$tmp/private/ca.crt" RELAY_HOSTS_CSV="releases.vsh.dev,nix-cache.vsh.dev" \
  NODE_EXTRA_CA_CERTS="" bash "$export_script"
[ "$(env_val "$env_exp" EDGE_RELAY_ACTIVE)" = "1" ] || { echo "FAIL case 2a" >&2; exit 1; }
[ "$(env_val "$env_exp" EDGE_RELAY_HOSTS)" = "releases.vsh.dev,nix-cache.vsh.dev" ] || { echo "FAIL case 2b" >&2; exit 1; }
[ "$(env_val "$env_exp" NODE_EXTRA_CA_CERTS)" = "$linux_ca" ] || { echo "FAIL case 2c" >&2; exit 1; }

env_merge="$tmp/env_merge"
: >"$env_merge"
mkdir -p "$tmp/rtemp-merge"
existing_ca="$tmp/existing-ca.crt"
printf 'EXISTING-CA' >"$existing_ca"
GITHUB_ENV="$env_merge" RUNNER_TEMP="$tmp/rtemp-merge" RELAY_OS="Linux" \
  LINUX_CA_CERT_PATH="$linux_ca" RELAY_CA_CERT="$tmp/private/ca.crt" \
  RELAY_HOSTS_CSV="releases.vsh.dev,nix-cache.vsh.dev" NODE_EXTRA_CA_CERTS="$existing_ca" \
  bash "$export_script"
bundle="$tmp/rtemp-merge/edge-relay-ca-bundle.crt"
[ "$(env_val "$env_merge" NODE_EXTRA_CA_CERTS)" = "$bundle" ] || { echo "FAIL case 2d bundle path" >&2; exit 1; }
grep -qx 'EXISTING-CA' "$bundle" || { echo "FAIL case 2e existing CA" >&2; exit 1; }
grep -qx 'RELAY-CA' "$bundle" || { echo "FAIL case 2f relay CA" >&2; exit 1; }

# 3. Active edge-relay serving host posts /mbx/credentials without an Authorization header.
env3="$tmp/env3"
out3="$tmp/out3"
: >"$env3"
: >"$out3"
log3=$(GITHUB_ENV="$env3" GITHUB_OUTPUT="$out3" \
  ENDPOINT="$endpoint" TTL_MINUTES="60" GENERATION="" DROP="false" \
  EDGE_RELAY_ACTIVE="1" EDGE_RELAY_HOSTS="127.0.0.1" bash "$script")
[ "$(out_val "$out3" mode)" = "read-only" ] || { echo "FAIL case 3 mode" >&2; exit 1; }
[ "$(env_val "$env3" AWS_ACCESS_KEY_ID)" = "AKIA_TEST" ] || { echo "FAIL case 3 key" >&2; exit 1; }
[ "$(env_val "$env3" MBX_REMOTE_NAMESPACE)" = "123456" ] || { echo "FAIL case 3 namespace" >&2; exit 1; }
[ -z "$(env_val "$env3" MBX_REMOTE_TRUST_WRITES)" ] || { echo "FAIL case 3 read-only must not trust writes" >&2; exit 1; }
grep -q '::add-mask::SECRET_TEST' <<<"$log3" || { echo "FAIL case 3 secret mask" >&2; exit 1; }
! grep -q '::add-mask::123456' <<<"$log3" || { echo "FAIL case 3 must not mask namespace" >&2; exit 1; }
auth_hdr=$(jq -r '.auth // ""' <"$req_log" | tail -n 1)
[ -z "$auth_hdr" ] || { echo "FAIL case 3 unexpected Authorization header: $auth_hdr" >&2; exit 1; }

# 4. read-write response also exports MBX_REMOTE_TRUST_WRITES=true.
env4="$tmp/env4"
out4="$tmp/out4"
: >"$env4"
: >"$out4"
GITHUB_ENV="$env4" GITHUB_OUTPUT="$out4" \
  ENDPOINT="$endpoint" TTL_MINUTES="60" GENERATION="rw" DROP="false" \
  EDGE_RELAY_ACTIVE="1" EDGE_RELAY_HOSTS="127.0.0.1" bash "$script" >/dev/null
[ "$(out_val "$out4" mode)" = "read-write" ] || { echo "FAIL case 4 mode" >&2; exit 1; }
[ "$(env_val "$env4" MBX_REMOTE_TRUST_WRITES)" = "true" ] || { echo "FAIL case 4 trust writes" >&2; exit 1; }

# 5. Inactive edge-relay warns and exits 0 with empty mode and no credentials.
env5="$tmp/env5"
out5="$tmp/out5"
: >"$env5"
: >"$out5"
log5=$(GITHUB_ENV="$env5" GITHUB_OUTPUT="$out5" \
  ENDPOINT="$endpoint" TTL_MINUTES="60" GENERATION="" DROP="false" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  EDGE_RELAY_ACTIVE="" bash "$script")
[ -z "$(out_val "$out5" mode)" ] || { echo "FAIL case 5 mode must be empty" >&2; exit 1; }
[ -z "$(env_val "$env5" AWS_ACCESS_KEY_ID)" ] || { echo "FAIL case 5 env must be empty" >&2; exit 1; }
grep -q '::warning::edge-relay is not active' <<<"$log5" || { echo "FAIL case 5 warning" >&2; exit 1; }

# 6. Active edge-relay for a different host warns and skips the request with empty mode.
before_reqs=$(wc -l <"$req_log" | tr -d ' ')
env6="$tmp/env6"
out6="$tmp/out6"
: >"$env6"
: >"$out6"
log6=$(GITHUB_ENV="$env6" GITHUB_OUTPUT="$out6" \
  ENDPOINT="$endpoint" TTL_MINUTES="60" GENERATION="" DROP="false" \
  EDGE_RELAY_ACTIVE="1" EDGE_RELAY_HOSTS="other.example.com" bash "$script")
after_reqs=$(wc -l <"$req_log" | tr -d ' ')
[ "$before_reqs" = "$after_reqs" ] || { echo "FAIL case 6 must not send HTTP request on host mismatch" >&2; exit 1; }
[ -z "$(out_val "$out6" mode)" ] || { echo "FAIL case 6 mode must be empty" >&2; exit 1; }
grep -q '::warning::edge-relay is active for other.example.com, not 127.0.0.1' <<<"$log6" || { echo "FAIL case 6 warning" >&2; exit 1; }

# 7. Drop clears exported variables and leaves EDGE_RELAY_ACTIVE and EDGE_RELAY_HOSTS alone.
env7="$tmp/env7"
out7="$tmp/out7"
: >"$env7"
: >"$out7"
GITHUB_ENV="$env7" GITHUB_OUTPUT="$out7" \
  ENDPOINT="" TTL_MINUTES="" GENERATION="" DROP="true" \
  bash "$script" >/dev/null
grep -qx 'AWS_ACCESS_KEY_ID=' "$env7" || { echo "FAIL case 7 clear AWS" >&2; exit 1; }
grep -qx 'MBX_REMOTE_TRUST_WRITES=' "$env7" || { echo "FAIL case 7 clear MBX" >&2; exit 1; }
! grep -q '^EDGE_RELAY_ACTIVE=' "$env7" || { echo "FAIL case 7 must not clear EDGE_RELAY_ACTIVE" >&2; exit 1; }
! grep -q '^EDGE_RELAY_HOSTS=' "$env7" || { echo "FAIL case 7 must not clear EDGE_RELAY_HOSTS" >&2; exit 1; }

# 8. Empty endpoint warns and exits 0 even if EDGE_RELAY_ACTIVE=1.
env8="$tmp/env8"
out8="$tmp/out8"
: >"$env8"
: >"$out8"
log8=$(GITHUB_ENV="$env8" GITHUB_OUTPUT="$out8" \
  ENDPOINT="" TTL_MINUTES="60" GENERATION="" DROP="false" \
  EDGE_RELAY_ACTIVE="1" EDGE_RELAY_HOSTS="releases.vsh.dev" bash "$script")
[ -z "$(out_val "$out8" mode)" ] || { echo "FAIL case 8 mode" >&2; exit 1; }
grep -q '::warning::No endpoint' <<<"$log8" || { echo "FAIL case 8 warning" >&2; exit 1; }

# 9. check-relay.sh accepts :443 (normalized to bare host) and rejects :8443; r2-credentials.sh rejects :8443.
out9a="$tmp/check9a"
: >"$out9a"
GITHUB_OUTPUT="$out9a" ENDPOINT="https://Releases.VSH.dev:443/" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  EDGE_RELAY_ACTIVE="" bash "$check_script"
[ "$(out_val "$out9a" start)" = "true" ] || { echo "FAIL case 9a start" >&2; exit 1; }
[ "$(out_val "$out9a" issuer)" = "https://releases.vsh.dev" ] || { echo "FAIL case 9b issuer" >&2; exit 1; }
[ "$(out_val "$out9a" host)" = "releases.vsh.dev" ] || { echo "FAIL case 9c host" >&2; exit 1; }

out9b="$tmp/check9b"
: >"$out9b"
GITHUB_OUTPUT="$out9b" ENDPOINT="https://mirror.example.com:8443" \
  ACTIONS_ID_TOKEN_REQUEST_URL="https://token.example/oidc" \
  EDGE_RELAY_ACTIVE="" bash "$check_script"
[ "$(out_val "$out9b" start)" = "false" ] || { echo "FAIL case 9d start" >&2; exit 1; }
[ -z "$(out_val "$out9b" issuer)" ] || { echo "FAIL case 9e issuer" >&2; exit 1; }
[ -z "$(out_val "$out9b" host)" ] || { echo "FAIL case 9f host" >&2; exit 1; }

env9="$tmp/env9"
out9c="$tmp/out9c"
: >"$env9"
: >"$out9c"
log9=$(GITHUB_ENV="$env9" GITHUB_OUTPUT="$out9c" \
  ENDPOINT="https://mirror.example.com:8443" TTL_MINUTES="60" GENERATION="" DROP="false" \
  EDGE_RELAY_ACTIVE="1" EDGE_RELAY_HOSTS="mirror.example.com" bash "$script" 2>&1)
[ -z "$(out_val "$out9c" mode)" ] || { echo "FAIL case 9g mode" >&2; exit 1; }
grep -q 'port 443' <<<"$log9" || { echo "FAIL case 9h warning" >&2; exit 1; }

echo "✔ r2-credentials: all 9 cases passed"
