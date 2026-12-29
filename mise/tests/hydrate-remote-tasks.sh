#!/bin/sh
# Unit and integration tests for `mise/remote-tasks-lib.sh` and
# `mise/hydrate-remote-tasks.sh`. Covers monorepo ancestor discovery, multiline
# TOML includes, cache key immutability, and mirror archive hydration with
# stdin-only curl auth. Also verifies GitHub archive fallback, symlink-escape
# rejection, fail-open behavior, and offline `mise run` execution.
set -eu

repo_root=$(pwd)
prepare_script="$repo_root/mise/prepare-cache.sh"
hydrate_script="$repo_root/mise/hydrate-remote-tasks.sh"
check_script="$repo_root/mise/check-remote-tasks-cache.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 1. Monorepo ancestor discovery + multiline """oci::...""" + mutable ref key.
mono="$tmp/mono"
mkdir -p "$mono/crates" "$mono/.config/mise/conf.d"
sha_actions="ca37af1bff6045bba50901f059833c96f05964c6"
sha_qctl="d944b7dc952e52f329a5ccbd6feac2292674724c"
digest_oci="9dbe200899e239236d98a88416e1c78fe60e7d06343bc40fa52665e8f7102f0e"

cat >"$mono/mise.toml" <<EOF
[task_config]
includes = [
  "mise-tasks",
  # Commented out include must be ignored:
  # "git::https://github.com/victor-software-house/ignored.git//tasks/x.toml?ref=main",
  """oci::ghcr.io/victor-software-house/tasks-specs@sha256:\\
    ${digest_oci}""",
  "git::https://github.com/victor-software-house/qctl.git//tasks/q?ref=${sha_qctl}",
]
EOF

cat >"$mono/crates/mise.toml" <<EOF
[task_config]
includes = [
  "git::https://github.com/victor-software-house/actions.git//tasks/rust.toml?ref=${sha_actions}",
]
EOF

out_mono="$tmp/out-mono"
: >"$out_mono"
env -i PATH="$PATH" HOME="$tmp/home" GITHUB_WORKSPACE="$mono" GITHUB_OUTPUT="$out_mono" \
  WORK_DIR="$mono/crates" RUNNER_OS=Linux MISE_ENV=ci MISE_REMOTE_TASKS_UTC_DAY=2026-12-29 \
  sh "$prepare_script" >/dev/null

key_mono=$(sed -n 's/^remote_tasks_cache_key=//p' "$out_mono")
dir_mono=$(sed -n 's/^remote_tasks_cache_dir=//p' "$out_mono")
pin_mono=$(sed -n 's/^has_pinned_github_git_tasks=//p' "$out_mono")

[ "$dir_mono" = "$tmp/home/.cache/mise" ] || { echo "FAIL case 1: unexpected cache dir: $dir_mono" >&2; exit 1; }
[ "$pin_mono" = "true" ] || { echo "FAIL case 1: expected has_pinned_github_git_tasks=true, got $pin_mono" >&2; exit 1; }
case "$key_mono" in
  mise-remote-tasks-v1-linux-[0-9a-f]*) ;;
  *) echo "FAIL case 1: unexpected key: $key_mono" >&2; exit 1 ;;
esac
# All three includes are immutable, so no date suffix may be appended.
case "$key_mono" in
  *-2026-12-29) echo "FAIL case 1: immutable includes must not carry date suffix: $key_mono" >&2; exit 1 ;;
esac

# Editing root mise.toml's qctl SHA must change the crates/ working_directory key.
cat >"$mono/mise.toml" <<EOF
[task_config]
includes = [
  """oci::ghcr.io/victor-software-house/tasks-specs@sha256:\\
    ${digest_oci}""",
  "git::https://github.com/victor-software-house/qctl.git//tasks/q?ref=1111111111111111111111111111111111111111",
]
EOF
out_mono2="$tmp/out-mono2"
: >"$out_mono2"
env -i PATH="$PATH" HOME="$tmp/home" GITHUB_WORKSPACE="$mono" GITHUB_OUTPUT="$out_mono2" \
  WORK_DIR="$mono/crates" RUNNER_OS=Linux MISE_ENV=ci MISE_REMOTE_TASKS_UTC_DAY=2026-12-29 \
  sh "$prepare_script" >/dev/null
key_mono2=$(sed -n 's/^remote_tasks_cache_key=//p' "$out_mono2")
[ "$key_mono" != "$key_mono2" ] || { echo "FAIL case 1b: root mise.toml SHA bump did not change nested key" >&2; exit 1; }

# 2. Mutable git ref adds UTC date suffix; repo with zero remote includes yields empty key.
cat >"$mono/mise.toml" <<'EOF'
[task_config]
includes = ["git::https://github.com/victor-software-house/qctl.git//tasks/q?ref=v0.7.0"]
EOF
out_mut="$tmp/out-mut"
: >"$out_mut"
env -i PATH="$PATH" HOME="$tmp/home" GITHUB_WORKSPACE="$mono" GITHUB_OUTPUT="$out_mut" \
  WORK_DIR="$mono" RUNNER_OS=macOS MISE_ENV=ci MISE_REMOTE_TASKS_UTC_DAY=2026-12-29 \
  sh "$prepare_script" >/dev/null
key_mut=$(sed -n 's/^remote_tasks_cache_key=//p' "$out_mut")
dir_mut=$(sed -n 's/^remote_tasks_cache_dir=//p' "$out_mut")
pin_mut=$(sed -n 's/^has_pinned_github_git_tasks=//p' "$out_mut")
[ "$dir_mut" = "$tmp/home/Library/Caches/mise" ] || { echo "FAIL case 2: unexpected macOS cache dir: $dir_mut" >&2; exit 1; }
[ "$pin_mut" = "false" ] || { echo "FAIL case 2: mutable ref must set has_pinned_github_git_tasks=false" >&2; exit 1; }
case "$key_mut" in
  mise-remote-tasks-v1-macos-*-2026-12-29) ;;
  *) echo "FAIL case 2: expected daily macOS key, got: $key_mut" >&2; exit 1 ;;
esac

plain="$tmp/plain"
mkdir -p "$plain"
cat >"$plain/mise.toml" <<'EOF'
[tools]
jq = "1.8.2"
EOF
out_plain="$tmp/out-plain"
: >"$out_plain"
env -i PATH="$PATH" HOME="$tmp/home" GITHUB_WORKSPACE="$plain" GITHUB_OUTPUT="$out_plain" \
  WORK_DIR="$plain" RUNNER_OS=Linux MISE_ENV=ci sh "$prepare_script" >/dev/null
[ -z "$(sed -n 's/^remote_tasks_cache_key=//p' "$out_plain")" ] || { echo "FAIL case 2b: plain repo must emit empty remote_tasks_cache_key" >&2; exit 1; }
[ "$(sed -n 's/^has_pinned_github_git_tasks=//p' "$out_plain")" = "false" ] || { echo "FAIL case 2b: plain repo must emit false" >&2; exit 1; }

# 2c. Unset HOME (as under `env -i` on Linux dash) must succeed cleanly with empty remote_tasks_cache_key.
out_nohome="$tmp/out-nohome"
: >"$out_nohome"
env -i PATH="$PATH" GITHUB_WORKSPACE="$mono" GITHUB_OUTPUT="$out_nohome" \
  WORK_DIR="$mono" RUNNER_OS=Linux MISE_ENV=ci sh "$prepare_script" >/dev/null
[ -z "$(sed -n 's/^remote_tasks_cache_dir=//p' "$out_nohome")" ] || { echo "FAIL case 2c: expected empty dir without HOME" >&2; exit 1; }
[ -z "$(sed -n 's/^remote_tasks_cache_key=//p' "$out_nohome")" ] || { echo "FAIL case 2c: expected empty key without HOME" >&2; exit 1; }

# 3. End-to-end hydration against local mock mirror + fallback + symlink escape + completeness check + offline mise execution.
python3 - "$hydrate_script" "$check_script" "$tmp" <<'PY'
import base64, hashlib, http.server, io, os, pathlib, shutil, subprocess, sys, tarfile, threading

hydrate_script = sys.argv[1]
check_script = sys.argv[2]
tmp = pathlib.Path(sys.argv[3])

def make_tar_gz(top_dir: str, files: dict[str, tuple[bytes, int]], symlinks: dict[str, str] | None = None) -> bytes:
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz") as tf:
        for rel, (data, mode) in files.items():
            ti = tarfile.TarInfo(f"{top_dir}/{rel}")
            ti.size = len(data)
            ti.mode = mode
            tf.addfile(ti, io.BytesIO(data))
        for rel, target in (symlinks or {}).items():
            ti = tarfile.TarInfo(f"{top_dir}/{rel}")
            ti.type = tarfile.SYMTYPE
            ti.linkname = target
            tf.addfile(ti)
    return buf.getvalue()

sha_a = "a" * 40
sha_b = "b" * 40
sha_evil = "c" * 40
sha_missing = "d" * 40

tar_a = make_tar_gz(f"repo-a-{sha_a}", {
    "tasks/hello.toml": (b'[hello]\ndescription = "hydrated via mirror"\nrun = "echo HYDRATED_MIRROR_OK"\n', 0o644),
})
tar_b = make_tar_gz(f"repo-b-{sha_b}", {
    "tasks/dir/greet.sh": (b'#!/bin/sh\necho HYDRATED_FALLBACK_OK\n', 0o755),
})
tar_evil = make_tar_gz(f"repo-evil-{sha_evil}", {}, symlinks={"tasks/escape.toml": "/etc/passwd"})

mirror_seen = []
fallback_seen = []
expected_auth = "Basic " + base64.b64encode(b"ci.testkey:testsession").decode()

class FallbackHandler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        fallback_seen.append((self.path, self.headers.get("Authorization")))
        if self.path == f"/vsh/repo-b/archive/{sha_b}.tar.gz":
            self.send_response(200)
            self.send_header("Content-Type", "application/gzip")
            self.end_headers()
            self.wfile.write(tar_b)
        elif self.path == f"/vsh/repo-evil/archive/{sha_evil}.tar.gz":
            self.send_response(200)
            self.send_header("Content-Type", "application/gzip")
            self.end_headers()
            self.wfile.write(tar_evil)
        else:
            self.send_response(404)
            self.end_headers()
    def log_message(self, *args): pass

fb_srv = http.server.HTTPServer(("127.0.0.1", 0), FallbackHandler)
fb_port = fb_srv.server_address[1]
threading.Thread(target=fb_srv.serve_forever, daemon=True).start()

class MirrorHandler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        mirror_seen.append((self.path, self.headers.get("Authorization")))
        if self.path == f"/vsh/repo-a/archive/{sha_a}.tar.gz":
            assert self.headers.get("Authorization") == expected_auth, f"missing auth: {self.headers}"
            self.send_response(200)
            self.send_header("Content-Type", "application/gzip")
            self.end_headers()
            self.wfile.write(tar_a)
        else:
            # Force fast fallback (404 avoids curl 5xx retry backoff in test).
            self.send_response(404)
            self.end_headers()
    def log_message(self, *args): pass

m_srv = http.server.HTTPServer(("127.0.0.1", 0), MirrorHandler)
m_port = m_srv.server_address[1]
threading.Thread(target=m_srv.serve_forever, daemon=True).start()

try:
    proj = tmp / "proj"
    (proj / "sub").mkdir(parents=True)
    (proj / "mise.toml").write_text(f'''[settings]
experimental = true
[task_config]
includes = [
  "git::https://github.com/vsh/repo-a.git//tasks/hello.toml?ref={sha_a}",
  "git::https://github.com/vsh/repo-evil.git//tasks/escape.toml?ref={sha_evil}",
  "git::https://github.com/vsh/repo-missing.git//tasks/nope.toml?ref={sha_missing}",
]
''')
    (proj / "sub" / "mise.toml").write_text(f'''[settings]
experimental = true
[task_config]
includes = [
  "git::https://github.com/vsh/repo-b.git//tasks/dir?ref={sha_b}",
]
''')
    cache_dir = tmp / "mise-cache"
    env = {
        "PATH": os.environ["PATH"],
        "HOME": str(tmp / "home"),
        "NO_PROXY": "127.0.0.1,localhost",
        "no_proxy": "127.0.0.1,localhost",
        "GITHUB_WORKSPACE": str(proj),
        "WORK_DIR": str(proj / "sub"),
        "RUNNER_OS": "Linux",
        "MISE_CACHE_DIR": str(cache_dir),
        "MISE_URL_REPLACEMENTS": f'{{"https://github.com/": "http://ci.testkey:testsession@127.0.0.1:{m_port}/"}}',
        "MISE_HYDRATE_GITHUB_BASE": f"http://127.0.0.1:{fb_port}",
    }
    res = subprocess.run(["sh", hydrate_script], env=env, capture_output=True, text=True, check=True)
    assert "Hydrated remote git task cache for vsh/repo-a@" in res.stdout and "via release mirror" in res.stdout, res.stdout
    assert "Hydrated remote git task cache for vsh/repo-b@" in res.stdout and "via GitHub archive" in res.stdout, res.stdout
    assert "Could not hydrate remote git task cache for vsh/repo-missing@" in res.stdout, res.stdout
    assert "lacked expected task path" in res.stdout, res.stdout

    # Fallback server must NEVER receive mirror Basic auth.
    for path, auth in fallback_seen:
        assert auth is None, f"fallback received unexpected auth on {path}: {auth}"

    # Symlink escape and missing repo must NOT leave cache entries behind.
    evil_key = hashlib.sha256(f"https://github.com/vsh/repo-evil.git{sha_evil}".encode()).hexdigest()
    miss_key = hashlib.sha256(f"https://github.com/vsh/repo-missing.git{sha_missing}".encode()).hexdigest()
    assert not (cache_dir / "remote-git-tasks-cache" / evil_key).exists()
    assert not (cache_dir / "remote-git-tasks-cache" / miss_key).exists()

    # Running hydrate a second time must skip already-cached repos (zero new mirror hits for repo-a).
    before_a = sum(1 for p, _ in mirror_seen if "repo-a" in p)
    before_b = sum(1 for p, _ in fallback_seen if "repo-b" in p)
    subprocess.run(["sh", hydrate_script], env=env, capture_output=True, text=True, check=True)
    after_a = sum(1 for p, _ in mirror_seen if "repo-a" in p)
    after_b = sum(1 for p, _ in fallback_seen if "repo-b" in p)
    assert after_a == before_a and after_b == before_b, "re-hydration should skip already-cached entries"

    # Completeness check must refuse partial cache (repo-missing and repo-evil are missing).
    # Pass PATH without mise so the warm-up probe does not contact real github.com here.
    no_mise_env = {**env, "PATH": "/usr/bin:/bin"}
    chk_partial = subprocess.run(["sh", check_script], env=no_mise_env, capture_output=True, text=True, check=True)
    assert chk_partial.stdout.strip() == "false", f"expected false for partial cache, got {chk_partial.stdout!r}"

    # Verify config-includes and oci:: warm-up paths in check-remote-tasks-cache.sh.
    oci_ref = f"ghcr.io/vsh/tasks-demo@sha256:{'1' * 64}"
    oci_key = hashlib.sha256(oci_ref.encode()).hexdigest()
    cfg_inc = f"git::https://github.com/vsh/cfg-frag.git//frag.toml?ref={'2' * 40}"
    cfg_abs = str((proj / "mise.toml").resolve())
    cfg_key = hashlib.sha256(f"{cfg_abs}\n{cfg_inc}".encode()).hexdigest()
    (proj / "mise.toml").write_text(f'''include = ["{cfg_inc}"]
[settings]
experimental = true
[task_config]
includes = [
  "git::https://github.com/vsh/repo-a.git//tasks/hello.toml?ref={sha_a}",
  "oci::{oci_ref}",
]
''')
    # Stub `mise` to require `tasks ls` and populate oci:: + config-includes.
    stub_bin = tmp / "stub-bin"
    stub_bin.mkdir(exist_ok=True)
    stub_mise = stub_bin / "mise"
    stub_mise.write_text(f"""#!/bin/sh
[ "$1" = "tasks" ] && [ "$2" = "ls" ] || exit 1
mkdir -p "{cache_dir}/remote-oci-tasks-cache/{oci_key}" "{cache_dir}/config-includes"
printf 'ok\\n' >"{cache_dir}/remote-oci-tasks-cache/{oci_key}/task.sh"
printf '[env]\\n' >"{cache_dir}/config-includes/{cfg_key}.toml"
""")
    stub_mise.chmod(0o755)
    # Top-level dotted task_config.includes MUST be classified as task, not config.
    (proj / "mise.toml").write_text(f'''task_config.includes = ["git::https://github.com/vsh/repo-a.git//tasks/hello.toml?ref={sha_a}"]
''')
    chk_dotted = subprocess.run(["sh", check_script], env=no_mise_env, capture_output=True, text=True, check=True)
    assert chk_dotted.stdout.strip() == "true", f"expected true for top-level task_config.includes, got {chk_dotted.stdout!r}"

    # Even if repo-a is in remote-git-tasks-cache, a top-level include pointing at
    # repo-a MUST still require its config-includes/<key>.toml file.
    (proj / "mise.toml").write_text(f'''include = ["git::https://github.com/vsh/repo-a.git//tasks/hello.toml?ref={sha_a}"]
[settings]
experimental = true
[task_config]
includes = ["git::https://github.com/vsh/repo-a.git//tasks/hello.toml?ref={sha_a}"]
''')
    chk_cfg_missing = subprocess.run(["sh", check_script], env=no_mise_env, capture_output=True, text=True, check=True)
    assert chk_cfg_missing.stdout.strip() == "false", f"expected false when top-level config include missing, got {chk_cfg_missing.stdout!r}"

    # Now restore the oci:: + cfg-frag config and prove a timed-out warm-up does
    # NOT approve saving partially written catalogs.
    (proj / "mise.toml").write_text(f'''include = ["{cfg_inc}"]
[settings]
experimental = true
[task_config]
includes = [
  "git::https://github.com/vsh/repo-a.git//tasks/hello.toml?ref={sha_a}",
  "oci::{oci_ref}",
]
''')
    slow_bin = tmp / "slow-bin"
    slow_bin.mkdir(exist_ok=True)
    slow_mise = slow_bin / "mise"
    slow_mise.write_text(f"""#!/bin/sh
mkdir -p "{cache_dir}/remote-oci-tasks-cache/{oci_key}" "{cache_dir}/config-includes"
printf 'partial\\n' >"{cache_dir}/remote-oci-tasks-cache/{oci_key}/task.sh"
printf '[env]\\n' >"{cache_dir}/config-includes/{cfg_key}.toml"
sleep 5
""")
    slow_mise.chmod(0o755)
    slow_env = {**env, "PATH": f"{slow_bin}:/usr/bin:/bin", "MISE_REMOTE_TASKS_WARMUP_TIMEOUT": "1"}
    chk_timeout = subprocess.run(["sh", check_script], env=slow_env, capture_output=True, text=True, check=True)
    assert chk_timeout.stdout.strip() == "false", f"expected false on timed-out warm-up, got {chk_timeout.stdout!r}"
    # Timed-out warm-up MUST discard partial catalogs while preserving hydrated repo-a.
    key_a = hashlib.sha256(f"https://github.com/vsh/repo-a.git{sha_a}".encode()).hexdigest()
    assert not (cache_dir / "remote-oci-tasks-cache" / oci_key).exists(), "partial oci dir should be removed on warm-up timeout"
    assert not (cache_dir / "config-includes" / f"{cfg_key}.toml").exists(), "partial config-include should be removed on warm-up timeout"
    assert (cache_dir / "remote-git-tasks-cache" / key_a / "tasks" / "hello.toml").exists(), "pre-hydrated repo-a must be preserved"
    chk_after_timeout = subprocess.run(["sh", check_script], env=no_mise_env, capture_output=True, text=True, check=True)
    assert chk_after_timeout.stdout.strip() == "false", f"repeat check after timed-out warm-up must stay false, got {chk_after_timeout.stdout!r}"

    # Also prove perl timeout fallback works when neither timeout nor gtimeout is on PATH.
    perl_only_bin = tmp / "perl-only-bin"
    perl_only_bin.mkdir(exist_ok=True)
    for cmd in ("awk", "basename", "dirname", "ls", "mkdir", "mktemp", "perl", "rm", "sh", "shasum", "sha256sum", "sleep", "sort", "tr", "cut"):
        found = shutil.which(cmd)
        if found:
            dst = perl_only_bin / cmd
            if not dst.exists():
                dst.symlink_to(found)
    perl_slow_env = {**env, "PATH": f"{slow_bin}:{perl_only_bin}", "MISE_REMOTE_TASKS_WARMUP_TIMEOUT": "1"}
    chk_perl_timeout = subprocess.run(["sh", check_script], env=perl_slow_env, capture_output=True, text=True, check=True)
    assert chk_perl_timeout.stdout.strip() == "false", f"expected false on perl timed-out warm-up, got {chk_perl_timeout.stdout!r}"
    assert not (cache_dir / "remote-oci-tasks-cache" / oci_key).exists(), "perl timeout must also discard partial oci dir"
    assert not (cache_dir / "config-includes" / f"{cfg_key}.toml").exists(), "perl timeout must also discard partial config-include"

    # Clean warm-up exits 0 and populates the remaining entries.
    warm_env = {**env, "PATH": f"{stub_bin}:/usr/bin:/bin"}
    chk_warmed = subprocess.run(["sh", check_script], env=warm_env, capture_output=True, text=True, check=True)
    assert chk_warmed.stdout.strip() == "true", f"expected true after warm-up, got {chk_warmed.stdout!r}"

    # Remove the extra test entries so only repo-a + repo-b remain for offline mise execution.
    (proj / "mise.toml").write_text(f'''[settings]
experimental = true
[task_config]
includes = ["git::https://github.com/vsh/repo-a.git//tasks/hello.toml?ref={sha_a}"]
''')
    chk_complete = subprocess.run(["sh", check_script], env=no_mise_env, capture_output=True, text=True, check=True)
    assert chk_complete.stdout.strip() == "true", f"expected true for complete cache, got {chk_complete.stdout!r}"

    # Prove real `mise` loads BOTH hydrated checkouts completely offline.
    if subprocess.run(["sh", "-c", "command -v mise >/dev/null"]).returncode == 0:
        empty_cfg = tmp / "empty.toml"
        empty_cfg.write_text("")
        mise_env = {
            "PATH": os.environ["PATH"],
            "HOME": str(tmp / "home"),
            "MISE_GLOBAL_CONFIG_FILE": str(empty_cfg),
            "MISE_SYSTEM_CONFIG_FILE": str(empty_cfg),
            "MISE_CACHE_DIR": str(cache_dir),
            "MISE_DATA_DIR": str(tmp / "mise-data"),
            "MISE_STATE_DIR": str(tmp / "mise-state"),
            "MISE_TRUSTED_CONFIG_PATHS": f"{proj}:{proj / 'sub'}",
            "MISE_OFFLINE": "1",
        }
        r1 = subprocess.run(["mise", "run", "hello"], cwd=proj / "sub", env=mise_env, capture_output=True, text=True)
        assert r1.returncode == 0 and "HYDRATED_MIRROR_OK" in r1.stdout, (r1.returncode, r1.stdout, r1.stderr)
        r2 = subprocess.run(["mise", "run", "greet"], cwd=proj / "sub", env=mise_env, capture_output=True, text=True)
        assert r2.returncode == 0 and "HYDRATED_FALLBACK_OK" in r2.stdout, (r2.returncode, r2.stdout, r2.stderr)
finally:
    m_srv.shutdown()
    fb_srv.shutdown()
PY

echo "✔ mise/hydrate-remote-tasks.sh: all cases passed"
