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
prepare_ps1="$repo_root/mise/prepare-cache.ps1"
check_ps1="$repo_root/mise/check-remote-tasks-cache.ps1"
python3 - "$prepare_script" "$hydrate_script" "$check_script" "$prepare_ps1" "$check_ps1" "$tmp" <<'PY'
import base64, hashlib, http.server, io, os, pathlib, shutil, signal, subprocess, sys, tarfile, threading, time

prepare_script = sys.argv[1]
hydrate_script = sys.argv[2]
check_script = sys.argv[3]
prepare_ps1 = sys.argv[4]
check_ps1 = sys.argv[5]
tmp = pathlib.Path(sys.argv[6])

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

    # Also prove perl timeout fallback works when neither timeout nor gtimeout is on PATH:
    # 1) timeout kills child AND grandchild process group and discards partial files;
    # 2) child signal death maps to non-zero exit (128+sig), not 0;
    # 3) SIGTERM sent to perl forwards TERM/KILL to the child process group.
    perl_only_bin = tmp / "perl-only-bin"
    perl_only_bin.mkdir(exist_ok=True)
    for cmd in ("awk", "basename", "dirname", "kill", "ls", "mkdir", "mktemp", "mv", "perl", "rm", "sh", "shasum", "sha256sum", "sleep", "sort", "tr", "cut"):
        found = shutil.which(cmd)
        if found:
            dst = perl_only_bin / cmd
            if not dst.exists():
                dst.symlink_to(found)

    def wait_for_file(path: pathlib.Path, deadline_sec: float = 5.0) -> None:
        end = time.monotonic() + deadline_sec
        while time.monotonic() < end:
            if path.exists() and path.stat().st_size > 0:
                return
            time.sleep(0.05)
        raise AssertionError(f"timed out waiting for {path}")

    def assert_pid_dead(pid: int, deadline_sec: float = 3.0) -> None:
        end = time.monotonic() + deadline_sec
        while time.monotonic() < end:
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return
            time.sleep(0.05)
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            return
        raise AssertionError(f"process {pid} survived termination")

    runner_temp = tmp / "runner-temp"
    runner_temp.mkdir(exist_ok=True)

    # 3a. Perl timeout kills child and grandchild in its process group.
    pg_bin = tmp / "pg-bin"
    pg_bin.mkdir(exist_ok=True)
    pg_grandchild = tmp / "pg-grandchild.pid"
    pg_mise = pg_bin / "mise"
    pg_mise.write_text(f"""#!/bin/sh
mkdir -p "{cache_dir}/remote-oci-tasks-cache/{oci_key}" "{cache_dir}/config-includes"
printf 'partial\\n' >"{cache_dir}/remote-oci-tasks-cache/{oci_key}/task.sh"
printf '[env]\\n' >"{cache_dir}/config-includes/{cfg_key}.toml"
sleep 30 &
printf '%s\\n' "$!" >"{pg_grandchild}"
wait
""")
    pg_mise.chmod(0o755)
    perl_slow_env = {
        **env,
        "PATH": f"{pg_bin}:{perl_only_bin}",
        "RUNNER_TEMP": str(runner_temp),
        "MISE_REMOTE_TASKS_WARMUP_TIMEOUT": "1",
    }
    chk_perl_timeout = subprocess.run(["sh", check_script], env=perl_slow_env, capture_output=True, text=True, check=True)
    assert chk_perl_timeout.stdout.strip() == "false", f"expected false on perl timed-out warm-up, got {chk_perl_timeout.stdout!r}"
    assert "timed out" in chk_perl_timeout.stderr, chk_perl_timeout.stderr
    assert not (cache_dir / "remote-oci-tasks-cache" / oci_key).exists(), "perl timeout must also discard partial oci dir"
    assert not (cache_dir / "config-includes" / f"{cfg_key}.toml").exists(), "perl timeout must also discard partial config-include"
    assert not list(runner_temp.glob("mise-remote-tasks-warmup-*.pending")), "pending marker must be cleared after handled timeout"
    assert_pid_dead(int(pg_grandchild.read_text().strip()))

    # 3b. Perl fallback maps a signal-killed child (SIGKILL -> 137) to non-zero, never 0.
    sig_bin = tmp / "sig-bin"
    sig_bin.mkdir(exist_ok=True)
    sig_mise = sig_bin / "mise"
    sig_mise.write_text(f"""#!/bin/sh
mkdir -p "{cache_dir}/remote-oci-tasks-cache/{oci_key}" "{cache_dir}/config-includes"
printf 'partial\\n' >"{cache_dir}/remote-oci-tasks-cache/{oci_key}/task.sh"
printf '[env]\\n' >"{cache_dir}/config-includes/{cfg_key}.toml"
kill -KILL $$
""")
    sig_mise.chmod(0o755)
    perl_sig_env = {
        **env,
        "PATH": f"{sig_bin}:{perl_only_bin}",
        "RUNNER_TEMP": str(runner_temp),
        "MISE_REMOTE_TASKS_WARMUP_TIMEOUT": "10",
    }
    chk_perl_sig = subprocess.run(["sh", check_script], env=perl_sig_env, capture_output=True, text=True, check=True)
    assert chk_perl_sig.stdout.strip() == "false", f"expected false on signal-killed warm-up, got {chk_perl_sig.stdout!r}"
    assert "exit 137" in chk_perl_sig.stderr, f"expected exit 137 in stderr, got {chk_perl_sig.stderr!r}"
    assert not (cache_dir / "remote-oci-tasks-cache" / oci_key).exists(), "signal death must discard partial oci dir"
    assert not (cache_dir / "config-includes" / f"{cfg_key}.toml").exists(), "signal death must discard partial config-include"

    # 3c. Perl fallback forwards SIGTERM to the child process group on cancellation.
    term_bin = tmp / "term-bin"
    term_bin.mkdir(exist_ok=True)
    term_perl_pid = tmp / "term-perl.pid"
    term_grandchild = tmp / "term-grandchild.pid"
    term_ready = tmp / "term.ready"
    term_mise = term_bin / "mise"
    term_mise.write_text(f"""#!/bin/sh
mkdir -p "{cache_dir}/remote-oci-tasks-cache/{oci_key}" "{cache_dir}/config-includes"
printf 'partial\\n' >"{cache_dir}/remote-oci-tasks-cache/{oci_key}/task.sh"
printf '[env]\\n' >"{cache_dir}/config-includes/{cfg_key}.toml"
printf '%s\\n' "$PPID" >"{term_perl_pid}"
sleep 30 &
printf '%s\\n' "$!" >"{term_grandchild}"
printf 'ready\\n' >"{term_ready}"
wait
""")
    term_mise.chmod(0o755)
    perl_term_env = {
        **env,
        "PATH": f"{term_bin}:{perl_only_bin}",
        "RUNNER_TEMP": str(runner_temp),
        "MISE_REMOTE_TASKS_WARMUP_TIMEOUT": "30",
    }
    term_proc = subprocess.Popen(["sh", check_script], env=perl_term_env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        wait_for_file(term_ready)
        os.kill(int(term_perl_pid.read_text().strip()), signal.SIGTERM)
        t_out, t_err = term_proc.communicate(timeout=5)
    finally:
        if term_proc.poll() is None:
            term_proc.kill()
            term_proc.wait()
    assert term_proc.returncode == 0 and t_out.strip() == "false", (term_proc.returncode, t_out, t_err)
    assert "exit 143" in t_err, f"expected exit 143 on SIGTERM cancellation, got {t_err!r}"
    assert_pid_dead(int(term_grandchild.read_text().strip()))
    assert not (cache_dir / "remote-oci-tasks-cache" / oci_key).exists(), "SIGTERM must discard partial oci dir"
    assert not (cache_dir / "config-includes" / f"{cfg_key}.toml").exists(), "SIGTERM must discard partial config-include"

    # 3d. Hard-killed check-remote-tasks-cache (simulating a step timeout in a
    # continue-on-error install) persists pending targets in RUNNER_TEMP so the
    # same-job retry scrubs partial files instead of approving an incomplete cache.
    kill_bin = tmp / "kill-bin"
    kill_bin.mkdir(exist_ok=True)
    kill_ready = tmp / "kill.ready"
    kill_mise = kill_bin / "mise"
    kill_mise.write_text(f"""#!/bin/sh
mkdir -p "{cache_dir}/remote-oci-tasks-cache/{oci_key}" "{cache_dir}/config-includes"
printf 'partial\\n' >"{cache_dir}/remote-oci-tasks-cache/{oci_key}/task.sh"
printf '[env]\\n' >"{cache_dir}/config-includes/{cfg_key}.toml"
printf 'ready\\n' >"{kill_ready}"
sleep 30
""")
    kill_mise.chmod(0o755)
    kill_env = {
        **env,
        "PATH": f"{kill_bin}:{perl_only_bin}",
        "RUNNER_TEMP": str(runner_temp),
        "MISE_REMOTE_TASKS_WARMUP_TIMEOUT": "30",
    }
    kill_proc = subprocess.Popen(
        ["sh", check_script],
        env=kill_env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        start_new_session=True,
    )
    try:
        wait_for_file(kill_ready)
        os.killpg(kill_proc.pid, signal.SIGKILL)
        kill_proc.wait(timeout=5)
    finally:
        if kill_proc.poll() is None:
            os.killpg(kill_proc.pid, signal.SIGKILL)
            kill_proc.wait()
    assert list(runner_temp.glob("mise-remote-tasks-warmup-*.pending")), "pending marker must survive SIGKILL in RUNNER_TEMP"
    assert (cache_dir / "remote-oci-tasks-cache" / oci_key).exists(), "test precondition: partial oci dir left on disk"
    retry_env = {**no_mise_env, "RUNNER_TEMP": str(runner_temp)}
    chk_retry = subprocess.run(["sh", check_script], env=retry_env, capture_output=True, text=True, check=True)
    assert chk_retry.stdout.strip() == "false", f"retry must not approve partial cache after SIGKILL, got {chk_retry.stdout!r}"
    assert "interrupted warm-up" in chk_retry.stderr, chk_retry.stderr
    assert not (cache_dir / "remote-oci-tasks-cache" / oci_key).exists(), "retry must scrub partial oci dir"
    assert not (cache_dir / "config-includes" / f"{cfg_key}.toml").exists(), "retry must scrub partial config-include"
    assert (cache_dir / "remote-git-tasks-cache" / key_a / "tasks" / "hello.toml").exists(), "retry must preserve pre-hydrated repo-a"
    assert not list(runner_temp.glob("mise-remote-tasks-warmup-*.pending")), "retry must clear pending marker after cleanup"

    # 3d2. Full action.yml retry ordering (prepare-cache -> hydrate -> check):
    # When attempt 1 recorded a missing git repo (repo-b) in the pending marker
    # and died mid-warm-up, prepare-cache scrubs BEFORE hydrate runs so check
    # never deletes the freshly hydrated repo-b.
    key_b = hashlib.sha256(f"https://github.com/vsh/repo-b.git{sha_b}".encode()).hexdigest()
    shutil.rmtree(cache_dir / "remote-git-tasks-cache" / key_b, ignore_errors=True)
    kill_ready.unlink(missing_ok=True)
    kill_proc2 = subprocess.Popen(
        ["sh", check_script],
        env=kill_env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        start_new_session=True,
    )
    try:
        wait_for_file(kill_ready)
        os.killpg(kill_proc2.pid, signal.SIGKILL)
        kill_proc2.wait(timeout=5)
    finally:
        if kill_proc2.poll() is None:
            os.killpg(kill_proc2.pid, signal.SIGKILL)
            kill_proc2.wait()
    pending_files = list(runner_temp.glob("mise-remote-tasks-warmup-*.pending"))
    assert pending_files, "pending marker must exist before retry prepare-cache"
    assert str(cache_dir / "remote-git-tasks-cache" / key_b) in pending_files[0].read_text()
    # Retry runs prepare-cache first, then hydrate, then check.
    prep_out = tmp / "retry-prep-out"
    prep_out.write_text("")
    prep_retry_env = {**env, "RUNNER_TEMP": str(runner_temp), "GITHUB_OUTPUT": str(prep_out)}
    subprocess.run(["sh", prepare_script], env=prep_retry_env, capture_output=True, text=True, check=True)
    assert not list(runner_temp.glob("mise-remote-tasks-warmup-*.pending")), "prepare-cache must scrub and clear pending marker before hydrate"
    assert not (cache_dir / "remote-oci-tasks-cache" / oci_key).exists(), "prepare-cache must scrub partial oci dir"
    subprocess.run(["sh", hydrate_script], env=env, capture_output=True, text=True, check=True)
    assert (cache_dir / "remote-git-tasks-cache" / key_b / "tasks" / "dir" / "greet.sh").exists(), "hydrate must repopulate repo-b"
    chk_after_hydrate = subprocess.run(["sh", check_script], env=retry_env, capture_output=True, text=True, check=True)
    assert chk_after_hydrate.stdout.strip() == "false"
    assert (cache_dir / "remote-git-tasks-cache" / key_b / "tasks" / "dir" / "greet.sh").exists(), "check must preserve freshly hydrated repo-b"

    # 3d3. Incomplete warm-up that exits 0 cleanly must skip saving (false) and
    # clear the pending marker WITHOUT deleting catalogs mise fetched cleanly.
    half_bin = tmp / "half-bin"
    half_bin.mkdir(exist_ok=True)
    half_mise = half_bin / "mise"
    half_mise.write_text(f"""#!/bin/sh
mkdir -p "{cache_dir}/remote-oci-tasks-cache/{oci_key}"
printf 'clean-oci\\n' >"{cache_dir}/remote-oci-tasks-cache/{oci_key}/task.sh"
exit 0
""")
    half_mise.chmod(0o755)
    half_env = {**env, "PATH": f"{half_bin}:{perl_only_bin}", "RUNNER_TEMP": str(runner_temp)}
    chk_half = subprocess.run(["sh", check_script], env=half_env, capture_output=True, text=True, check=True)
    assert chk_half.stdout.strip() == "false", f"incomplete warm-up must emit false, got {chk_half.stdout!r}"
    assert (cache_dir / "remote-oci-tasks-cache" / oci_key / "task.sh").exists(), "exit-0 incomplete warm-up must keep cleanly fetched catalogs"
    assert not list(runner_temp.glob("mise-remote-tasks-warmup-*.pending")), "exit-0 incomplete warm-up must clear pending marker"
    shutil.rmtree(cache_dir / "remote-oci-tasks-cache" / oci_key, ignore_errors=True)

    # 3d4. If a stale target cannot be deleted (e.g., locked directory), prune
    # already-deleted entries from the marker, keep surviving ones, and fail
    # closed (false) instead of approving an incomplete cache.
    if os.geteuid() != 0:  # root bypasses directory permission bits
        locked_parent = tmp / "locked-parent"
        locked_entry = locked_parent / "stuck-entry"
        removable_entry = tmp / "removable-entry"
        locked_entry.mkdir(parents=True, exist_ok=True)
        (locked_entry / "file").write_text("stuck\n")
        removable_entry.mkdir(parents=True, exist_ok=True)
        (removable_entry / "file").write_text("gone\n")
        cache_id_hex = hashlib.sha256(str(cache_dir).rstrip("/").encode()).hexdigest()
        locked_marker = runner_temp / f"mise-remote-tasks-warmup-{cache_id_hex}.pending"
        locked_marker.write_text(f"{removable_entry}\n{locked_entry}\n")
        locked_parent.chmod(0o555)
        try:
            chk_locked = subprocess.run(["sh", check_script], env=retry_env, capture_output=True, text=True, check=True)
            assert chk_locked.stdout.strip() == "false", f"locked stale target must emit false, got {chk_locked.stdout!r}"
            assert not removable_entry.exists(), "removable sibling entry must be deleted"
            assert locked_marker.exists(), "marker must remain when stale target cannot be removed"
            remaining_lines = locked_marker.read_text().splitlines()
            assert remaining_lines == [str(locked_entry)], f"marker must retain only surviving targets, got {remaining_lines!r}"
        finally:
            locked_parent.chmod(0o755)
            locked_marker.unlink(missing_ok=True)
            shutil.rmtree(locked_parent, ignore_errors=True)
            shutil.rmtree(removable_entry, ignore_errors=True)

    # 3e. PowerShell parity when a working pwsh binary is available: timeout tree-kill + RUNNER_TEMP retry cleanup.
    pwsh_bin = shutil.which("pwsh")
    pwsh_ready = False
    if pwsh_bin:
        pwsh_probe = subprocess.run([pwsh_bin, "-NoLogo", "-NoProfile", "-Command", "exit 0"], capture_output=True)
        pwsh_ready = pwsh_probe.returncode == 0
    if pwsh_ready:
        ps_grandchild = tmp / "ps-grandchild.pid"
        ps_bin = tmp / "ps-bin"
        ps_bin.mkdir(exist_ok=True)
        ps_mise = ps_bin / "mise"
        ps_mise.write_text(f"""#!/bin/sh
mkdir -p "{cache_dir}/remote-oci-tasks-cache/{oci_key}" "{cache_dir}/config-includes"
printf 'partial\\n' >"{cache_dir}/remote-oci-tasks-cache/{oci_key}/task.sh"
printf '[env]\\n' >"{cache_dir}/config-includes/{cfg_key}.toml"
sleep 30 &
printf '%s\\n' "$!" >"{ps_grandchild}"
wait
""")
        ps_mise.chmod(0o755)
        ps_env = {
            **env,
            "GITHUB_WORKSPACE": str(proj.resolve()),
            "WORK_DIR": str(proj.resolve()),
            "PATH": f"{ps_bin}:{os.environ['PATH']}",
            "RUNNER_TEMP": str(runner_temp),
            "MISE_REMOTE_TASKS_WARMUP_TIMEOUT": "1",
        }
        chk_ps_timeout = subprocess.run(
            ["pwsh", "-NoLogo", "-NoProfile", "-File", check_ps1],
            env=ps_env,
            capture_output=True,
            text=True,
            check=True,
        )
        assert chk_ps_timeout.stdout.strip() == "false", (chk_ps_timeout.stdout, chk_ps_timeout.stderr)
        assert "timed out" in chk_ps_timeout.stderr, chk_ps_timeout.stderr
        assert_pid_dead(int(ps_grandchild.read_text().strip()))
        assert not (cache_dir / "remote-oci-tasks-cache" / oci_key).exists(), "pwsh timeout must discard partial oci dir"
        assert not (cache_dir / "config-includes" / f"{cfg_key}.toml").exists(), "pwsh timeout must discard partial config-include"
        assert not list(runner_temp.glob("mise-remote-tasks-warmup-*.pending")), "pwsh timeout must clear pending marker"

        # Simulate a SIGKILLed pwsh attempt leaving partial files + pending marker in RUNNER_TEMP.
        ps_kill_ready = tmp / "ps-kill.ready"
        ps_kill_bin = tmp / "ps-kill-bin"
        ps_kill_bin.mkdir(exist_ok=True)
        ps_kill_mise = ps_kill_bin / "mise"
        ps_kill_mise.write_text(f"""#!/bin/sh
mkdir -p "{cache_dir}/remote-oci-tasks-cache/{oci_key}" "{cache_dir}/config-includes"
printf 'partial\\n' >"{cache_dir}/remote-oci-tasks-cache/{oci_key}/task.sh"
printf '[env]\\n' >"{cache_dir}/config-includes/{cfg_key}.toml"
printf 'ready\\n' >"{ps_kill_ready}"
sleep 30
""")
        ps_kill_mise.chmod(0o755)
        ps_kill_env = {
            **env,
            "GITHUB_WORKSPACE": str(proj.resolve()),
            "WORK_DIR": str(proj.resolve()),
            "PATH": f"{ps_kill_bin}:{os.environ['PATH']}",
            "RUNNER_TEMP": str(runner_temp),
            "MISE_REMOTE_TASKS_WARMUP_TIMEOUT": "30",
        }
        ps_kill_proc = subprocess.Popen(
            ["pwsh", "-NoLogo", "-NoProfile", "-File", check_ps1],
            env=ps_kill_env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            start_new_session=True,
        )
        try:
            wait_for_file(ps_kill_ready)
            os.killpg(ps_kill_proc.pid, signal.SIGKILL)
            ps_kill_proc.wait(timeout=5)
        finally:
            if ps_kill_proc.poll() is None:
                os.killpg(ps_kill_proc.pid, signal.SIGKILL)
                ps_kill_proc.wait()
        assert list(runner_temp.glob("mise-remote-tasks-warmup-*.pending")), "pwsh pending marker must survive SIGKILL"
        ps_retry_env = {
            **env,
            "GITHUB_WORKSPACE": str(proj.resolve()),
            "WORK_DIR": str(proj.resolve()),
            "PATH": f"{os.path.dirname(shutil.which('pwsh'))}:/usr/bin:/bin",
            "RUNNER_TEMP": str(runner_temp),
        }
        chk_ps_retry = subprocess.run(
            ["pwsh", "-NoLogo", "-NoProfile", "-File", check_ps1],
            env=ps_retry_env,
            capture_output=True,
            text=True,
            check=True,
        )
        assert chk_ps_retry.stdout.strip() == "false", (chk_ps_retry.stdout, chk_ps_retry.stderr)
        assert "interrupted warm-up" in chk_ps_retry.stderr, chk_ps_retry.stderr
        assert not (cache_dir / "remote-oci-tasks-cache" / oci_key).exists(), "pwsh retry must scrub partial oci dir"
        assert not (cache_dir / "config-includes" / f"{cfg_key}.toml").exists(), "pwsh retry must scrub partial config-include"
        assert (cache_dir / "remote-git-tasks-cache" / key_a / "tasks" / "hello.toml").exists(), "pwsh retry must preserve repo-a"
        assert not list(runner_temp.glob("mise-remote-tasks-warmup-*.pending")), "pwsh retry must clear pending marker"

        # PowerShell empty-array Get-MissingWarmupTargets (repo dir exists without
        # target file) must NOT throw ArgumentNullException in WriteAllLines, and
        # prepare-cache.ps1 must scrub stale markers before hydration.
        empty_proj = tmp / "ps-empty-proj"
        empty_proj.mkdir(exist_ok=True)
        (empty_proj / "mise.toml").write_text(f'''[task_config]
includes = ["git::https://github.com/vsh/repo-a.git//tasks/missing.toml?ref={sha_a}"]
''')
        ps_empty_env = {
            **env,
            "GITHUB_WORKSPACE": str(empty_proj.resolve()),
            "WORK_DIR": str(empty_proj.resolve()),
            "PATH": f"{stub_bin}:{os.environ['PATH']}",
            "RUNNER_TEMP": str(runner_temp),
        }
        chk_ps_empty = subprocess.run(
            ["pwsh", "-NoLogo", "-NoProfile", "-File", check_ps1],
            env=ps_empty_env,
            capture_output=True,
            text=True,
            check=True,
        )
        assert chk_ps_empty.stdout.strip() == "false", (chk_ps_empty.stdout, chk_ps_empty.stderr)
        assert not list(runner_temp.glob("mise-remote-tasks-warmup-*.pending"))

        # Verify prepare-cache.ps1 scrubs a stale marker before check runs.
        ps_stale_dir = cache_dir / "remote-oci-tasks-cache" / oci_key
        ps_stale_dir.mkdir(parents=True, exist_ok=True)
        (ps_stale_dir / "partial").write_text("partial\n")
        ps_cache_id = hashlib.sha256(str(cache_dir).rstrip("/\\").encode()).hexdigest()
        ps_marker = runner_temp / f"mise-remote-tasks-warmup-{ps_cache_id}.pending"
        ps_marker.write_text(f"{ps_stale_dir}\n")
        ps_prep_out = tmp / "ps-prep-out"
        ps_prep_out.write_text("")
        ps_prep_env = {
            **ps_retry_env,
            "GITHUB_OUTPUT": str(ps_prep_out),
        }
        subprocess.run(
            ["pwsh", "-NoLogo", "-NoProfile", "-File", prepare_ps1],
            env=ps_prep_env,
            capture_output=True,
            text=True,
            check=True,
        )
        assert not ps_stale_dir.exists(), "prepare-cache.ps1 must scrub stale oci dir"
        assert not ps_marker.exists(), "prepare-cache.ps1 must clear pending marker"

        # Verify Clear-WarmupPendingFile prunes removed targets while retaining locked ones.
        if os.geteuid() != 0:  # root bypasses directory permission bits
            ps_locked_parent = tmp / "ps-locked-parent"
            ps_locked_entry = ps_locked_parent / "stuck-entry"
            ps_removable_entry = tmp / "ps-removable-entry"
            ps_locked_entry.mkdir(parents=True, exist_ok=True)
            (ps_locked_entry / "file").write_text("stuck\n")
            ps_removable_entry.mkdir(parents=True, exist_ok=True)
            (ps_removable_entry / "file").write_text("gone\n")
            ps_marker.write_text(f"{ps_removable_entry}\n{ps_locked_entry}\n")
            ps_locked_parent.chmod(0o555)
            try:
                chk_ps_locked = subprocess.run(
                    ["pwsh", "-NoLogo", "-NoProfile", "-File", check_ps1],
                    env=ps_retry_env,
                    capture_output=True,
                    text=True,
                    check=True,
                )
                assert chk_ps_locked.stdout.strip() == "false", (chk_ps_locked.stdout, chk_ps_locked.stderr)
                assert not ps_removable_entry.exists(), "pwsh must delete removable sibling entry"
                assert ps_marker.exists(), "pwsh marker must remain when stale target cannot be removed"
                assert ps_marker.read_text().splitlines() == [str(ps_locked_entry)], ps_marker.read_text()
            finally:
                ps_locked_parent.chmod(0o755)
                ps_marker.unlink(missing_ok=True)
                shutil.rmtree(ps_locked_parent, ignore_errors=True)
                shutil.rmtree(ps_removable_entry, ignore_errors=True)

    # Clean warm-up exits 0 and populates the remaining entries.
    warm_env = {**env, "PATH": f"{stub_bin}:/usr/bin:/bin", "RUNNER_TEMP": str(runner_temp)}
    chk_warmed = subprocess.run(["sh", check_script], env=warm_env, capture_output=True, text=True, check=True)
    assert chk_warmed.stdout.strip() == "true", f"expected true after warm-up, got {chk_warmed.stdout!r}"
    assert not list(runner_temp.glob("mise-remote-tasks-warmup-*.pending")), "clean warm-up must clear pending marker"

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
