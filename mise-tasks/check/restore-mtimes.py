#!/usr/bin/env python3
#MISE description="restore-mtimes sets git commit timestamps and touches files changed since cache base"
"""Verify restore-mtimes action behavior across cold, warm, legacy, and stale cache states."""

from __future__ import annotations

import os
import subprocess
import sys
import tempfile
from pathlib import Path


def git(cwd: Path, *args: str, date: str | None = None) -> str:
    env = {
        k: v
        for k, v in os.environ.items()
        if k
        not in {
            "GIT_DIR",
            "GIT_WORK_TREE",
            "GIT_INDEX_FILE",
            "GIT_OBJECT_DIRECTORY",
            "GIT_COMMON_DIR",
        }
    }
    if date is not None:
        env["GIT_AUTHOR_DATE"] = date
        env["GIT_COMMITTER_DATE"] = date
    return subprocess.check_output(
        ["git", *args], cwd=cwd, env=env, text=True
    ).strip()


def run_action(script: Path, work: Path, extra_env: dict[str, str]) -> None:
    env = {
        k: v
        for k, v in os.environ.items()
        if k
        not in {
            "GIT_DIR",
            "GIT_WORK_TREE",
            "GIT_INDEX_FILE",
            "GIT_OBJECT_DIRECTORY",
            "GIT_COMMON_DIR",
        }
    }
    env["RESTORE_DIR"] = str(work)
    env["CACHE_BASE_FILE"] = ".build/.vsh-cache-base-sha"
    env.update(extra_env)
    subprocess.check_call([sys.executable, str(script)], env=env)


def main() -> int:
    script = Path.cwd() / "restore-mtimes" / "restore-mtimes.py"
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp).resolve()
        git(work, "init", "-q", "-b", "main")
        git(work, "config", "user.name", "test")
        git(work, "config", "user.email", "test@example.com")

        (work / "Sources").mkdir()
        (work / ".build").mkdir()
        file_a = work / "Sources" / "A.swift"
        file_b = work / "Sources" / "File With Spaces.swift"
        file_a.write_text("let a = 1\n", encoding="utf-8")
        file_b.write_text("let b = 1\n", encoding="utf-8")
        git(work, "add", ".")
        git(work, "commit", "-q", "-m", "first", date="2025-01-10T00:00:00Z")
        base_sha = git(work, "rev-parse", "HEAD")
        t1 = 1736467200

        file_b.write_text("let b = 2\n", encoding="utf-8")
        git(work, "commit", "-q", "-am", "second", date="2025-02-20T00:00:00Z")
        t2 = 1740009600
        head_sha = git(work, "rev-parse", "HEAD")

        # 1. Record cache base SHA on default branch.
        run_action(script, work, {"SAVE_BASE": "true"})
        base_file = work / ".build" / ".vsh-cache-base-sha"
        assert base_file.read_text(encoding="ascii").strip() == head_sha

        # 2. Cold build restores each file to its own last commit timestamp.
        os.utime(file_a, None)
        os.utime(file_b, None)
        run_action(
            script,
            work,
            {"CACHE_MATCHED": "", "IS_DEFAULT_BRANCH": "true", "SAVE_BASE": "false"},
        )
        assert int(file_a.stat().st_mtime) == t1
        assert int(file_b.stat().st_mtime) == t2

        # 3. Warm PR cache: changed file touched to now, unchanged keeps t1.
        base_file.write_text(f"{base_sha}\n", encoding="ascii")
        os.utime(file_a, None)
        os.utime(file_b, None)
        run_action(
            script,
            work,
            {
                "CACHE_MATCHED": "swift-linux-1",
                "IS_DEFAULT_BRANCH": "false",
                "SAVE_BASE": "false",
            },
        )
        assert int(file_a.stat().st_mtime) == t1
        assert int(file_b.stat().st_mtime) > t2

        # 4. Legacy cache without base file on PR leaves checkout timestamps intact.
        base_file.unlink()
        os.utime(file_a, None)
        run_action(
            script,
            work,
            {
                "CACHE_MATCHED": "swift-linux-old",
                "IS_DEFAULT_BRANCH": "false",
                "SAVE_BASE": "false",
            },
        )
        assert int(file_a.stat().st_mtime) > t1

        # 5. Unknown base SHA touches all tracked files to now.
        base_file.write_text("deadbeef" * 5 + "\n", encoding="ascii")
        os.utime(file_a, None)
        run_action(
            script,
            work,
            {
                "CACHE_MATCHED": "swift-linux-stale",
                "IS_DEFAULT_BRANCH": "false",
                "SAVE_BASE": "false",
            },
        )
        assert int(file_a.stat().st_mtime) > t1

    print("restore-mtimes checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
