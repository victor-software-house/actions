#!/usr/bin/env python3
"""Restore tracked file mtimes from git history for incremental CI caches."""

from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path


def git_bytes(repo_root: Path, *args: str) -> bytes:
    return subprocess.check_output(
        ["git", "-C", str(repo_root), "-c", "core.quotePath=false", *args]
    )


def git_ok(repo_root: Path, *args: str) -> bool:
    result = subprocess.run(
        ["git", "-C", str(repo_root), *args],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        check=False,
    )
    return result.returncode == 0


def is_regular_file(path: Path) -> bool:
    return path.is_file() and not path.is_symlink()


def save_base_sha(repo_root: Path, base_file: Path) -> None:
    if not base_file.parent.is_dir():
        print(f"restore-mtimes: {base_file.parent} does not exist; skipping base SHA record")
        return
    head = git_bytes(repo_root, "rev-parse", "HEAD").decode("ascii").strip()
    base_file.write_text(f"{head}\n", encoding="ascii")
    print(f"restore-mtimes: recorded cache base {head} in {base_file}")


def restore_from_git(repo_root: Path, scope_rel: str) -> tuple[set[bytes], int]:
    ls_args = ["ls-files", "-z"]
    log_args = ["log", "--format=COMMIT:%ct", "--name-only", "-z", "--no-renames", "HEAD"]
    if scope_rel != ".":
        ls_args.extend(["--", scope_rel])
        log_args.extend(["--", scope_rel])

    tracked = {
        entry for entry in git_bytes(repo_root, *ls_args).split(b"\x00") if entry
    }
    if not tracked:
        print("restore-mtimes: no tracked files")
        return tracked, 0

    log_out = git_bytes(repo_root, *log_args)
    seen: set[bytes] = set()
    current_ts: int | None = None
    after_header = False
    updated = 0

    for token in log_out.split(b"\x00"):
        if not token:
            continue
        if token.startswith(b"COMMIT:") and token[7:].isdigit():
            current_ts = int(token[7:])
            after_header = True
            continue
        if after_header and token.startswith(b"\n"):
            token = token[1:]
        after_header = False
        if current_ts is None or token not in tracked or token in seen:
            continue
        seen.add(token)
        target = repo_root / os.fsdecode(token)
        if is_regular_file(target):
            os.utime(target, (current_ts, current_ts))
            updated += 1
        if len(seen) == len(tracked):
            break

    print(f"restore-mtimes: restored {updated} of {len(tracked)} tracked files")
    return tracked, updated


def touch_paths(repo_root: Path, paths: set[bytes] | list[bytes]) -> int:
    touched = 0
    for raw in paths:
        target = repo_root / os.fsdecode(raw)
        if is_regular_file(target):
            os.utime(target, None)
            touched += 1
    return touched


def main() -> int:
    work_dir = Path(os.environ.get("RESTORE_DIR", ".")).resolve()
    base_file_env = os.environ.get("CACHE_BASE_FILE", ".build/.vsh-cache-base-sha")
    base_file = Path(base_file_env)
    if not base_file.is_absolute():
        base_file = work_dir / base_file

    cache_matched = os.environ.get("CACHE_MATCHED", "").strip()
    is_default = os.environ.get("IS_DEFAULT_BRANCH", "false").lower() == "true"
    save_base = os.environ.get("SAVE_BASE", "false").lower() == "true"

    repo_root = Path(
        subprocess.check_output(
            ["git", "-C", str(work_dir), "rev-parse", "--show-toplevel"],
            text=True,
        ).strip()
    ).resolve()
    try:
        scope_rel = os.path.relpath(work_dir, repo_root)
    except ValueError:
        scope_rel = "."

    if save_base:
        save_base_sha(repo_root, base_file)
        return 0

    if cache_matched and not base_file.is_file() and not is_default:
        print(
            f"restore-mtimes: {base_file} is absent for restored cache; "
            "leaving checkout timestamps intact"
        )
        return 0

    tracked, _ = restore_from_git(repo_root, scope_rel)
    if not tracked or not cache_matched:
        return 0

    if not base_file.is_file():
        print(
            f"restore-mtimes: migrating legacy cache on default branch; "
            f"recorded git timestamps for {len(tracked)} tracked files"
        )
        return 0

    base_sha = base_file.read_text(encoding="ascii").strip()
    if base_sha and git_ok(repo_root, "cat-file", "-e", f"{base_sha}^{{commit}}"):
        diff_args = ["diff", "--name-only", "-z", "--no-renames", base_sha, "HEAD"]
        if scope_rel != ".":
            diff_args.extend(["--", scope_rel])
        changed = [
            entry
            for entry in git_bytes(repo_root, *diff_args).split(b"\x00")
            if entry
        ]
        count = touch_paths(repo_root, changed)
        print(f"restore-mtimes: touched {count} file(s) changed since {base_sha[:12]}")
    else:
        count = touch_paths(repo_root, tracked)
        print(
            f"restore-mtimes: cache base {base_sha!r} is missing from history; "
            f"touched all {count} tracked files"
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
