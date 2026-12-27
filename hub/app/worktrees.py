from __future__ import annotations

import os
import re
import shutil
import subprocess
from pathlib import Path
from typing import Any

from .system import FULL_PATH

_SAFE_ID_RE = re.compile(r"^[A-Za-z0-9._-]+$")


def _run_git(ws: Path, args: list[str], timeout: float = 15.0) -> subprocess.CompletedProcess[str]:
    env = os.environ.copy()
    env["PATH"] = FULL_PATH + ":" + env.get("PATH", "")
    return subprocess.run(
        ["git", "-C", str(ws), *args],
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )


def _safe_slug(text: str) -> str:
    cleaned = re.sub(r"[^A-Za-z0-9._-]+", "-", (text or "repo").strip()).strip("-_")
    return cleaned[:48] or "repo"


def is_git_repo(ws: Path) -> bool:
    if not ws.exists() or not ws.is_dir():
        return False
    try:
        res = _run_git(ws, ["rev-parse", "--is-inside-work-tree"], timeout=3.0)
        return res.returncode == 0 and res.stdout.strip().lower() == "true"
    except (subprocess.SubprocessError, OSError):
        return (ws / ".git").exists()


def has_git_head(ws: Path) -> bool:
    if not is_git_repo(ws):
        return False
    try:
        res = _run_git(ws, ["rev-parse", "--verify", "HEAD"], timeout=3.0)
        return res.returncode == 0
    except (subprocess.SubprocessError, OSError):
        return False


def resolve_git_dirs(ws: Path) -> list[str]:
    """Return resolved, deduplicated --git-dir and --git-common-dir paths for sandbox access."""
    if not ws.exists() or not ws.is_dir():
        return []
    dirs: list[str] = []
    seen: set[str] = set()
    for flag in ("--git-dir", "--git-common-dir"):
        try:
            res = _run_git(ws, ["rev-parse", flag], timeout=3.0)
        except (subprocess.SubprocessError, OSError):
            continue
        if res.returncode != 0:
            continue
        raw = res.stdout.strip()
        if not raw:
            continue
        p = Path(raw)
        if not p.is_absolute():
            p = ws / p
        resolved = str(p.resolve())
        if resolved not in seen:
            seen.add(resolved)
            dirs.append(resolved)
    if not dirs and (ws / ".git").exists():
        dirs.append(str((ws / ".git").resolve()))
    return dirs


def get_git_exclude_path(ws: Path) -> Path | None:
    """Resolve info/exclude path in both normal repositories and git worktrees."""
    if not is_git_repo(ws):
        return None
    try:
        res = _run_git(ws, ["rev-parse", "--git-path", "info/exclude"], timeout=3.0)
    except (subprocess.SubprocessError, OSError):
        return None
    if res.returncode != 0 or not res.stdout.strip():
        return None
    p = Path(res.stdout.strip())
    if not p.is_absolute():
        p = ws / p
    return p.resolve()


def create_worktree(base_ws: Path, scratch_dir: Path, run_id: str) -> dict[str, Any]:
    base_resolved = base_ws.resolve()
    if not is_git_repo(base_resolved):
        raise ValueError(f"Workspace is not a git repository: {base_resolved}")
    if not has_git_head(base_resolved):
        raise ValueError("Repository has no commits yet; cannot create an isolated worktree.")
    if not _SAFE_ID_RE.match(run_id):
        raise ValueError("Invalid run_id for worktree.")

    wt_root = (scratch_dir.resolve() / "_worktrees").resolve()
    wt_root.mkdir(parents=True, exist_ok=True)
    wt_dir = (wt_root / f"{_safe_slug(base_resolved.name)}-{run_id}").resolve()
    if not wt_dir.is_relative_to(wt_root):
        raise ValueError("Worktree path escapes scratch worktree root.")
    branch = f"op/{run_id}"

    if wt_dir.exists():
        remove_worktree(wt_dir, base_resolved, branch=branch, force=True)

    # Clean up stale branch if one exists from a crashed attempt
    _run_git(base_resolved, ["worktree", "prune"], timeout=5.0)
    chk = _run_git(base_resolved, ["show-ref", "--verify", f"refs/heads/{branch}"], timeout=3.0)
    if chk.returncode == 0:
        _run_git(base_resolved, ["branch", "-D", branch], timeout=5.0)

    res = _run_git(base_resolved, ["worktree", "add", "-b", branch, str(wt_dir), "HEAD"], timeout=30.0)
    if res.returncode != 0:
        err = (res.stderr or res.stdout).strip()[:280]
        raise RuntimeError(f"git worktree add failed: {err}")

    return {
        "base_workspace": str(base_resolved),
        "worktree_path": str(wt_dir),
        "worktree_branch": branch,
        "is_worktree": True,
    }


def get_worktree_info(
    ws: Path,
    base_workspace: str | None = None,
    worktree_branch: str | None = None,
) -> dict[str, Any]:
    wt_resolved = ws.resolve()
    exists = wt_resolved.exists() and wt_resolved.is_dir()
    base_path = Path(base_workspace).resolve() if base_workspace else None
    if not exists:
        return {
            "exists": False,
            "is_worktree": bool(base_workspace),
            "worktree_path": str(wt_resolved),
            "base_workspace": str(base_path) if base_path else None,
            "worktree_branch": worktree_branch or "",
            "branch": worktree_branch or "",
            "dirty_count": 0,
            "files": [],
            "ahead_commits": 0,
            "diff_stat": "",
        }

    branch_res = _run_git(wt_resolved, ["branch", "--show-current"], timeout=5.0)
    branch = branch_res.stdout.strip() or (worktree_branch or "detached")
    status_res = _run_git(wt_resolved, ["status", "--short"], timeout=5.0)
    files = [ln.strip() for ln in status_res.stdout.splitlines() if ln.strip()]

    ahead = 0
    diff_stat = ""
    if base_path and base_path.exists() and is_git_repo(base_path):
        base_branch_res = _run_git(base_path, ["branch", "--show-current"], timeout=5.0)
        base_ref = base_branch_res.stdout.strip() or "HEAD"
        rev_res = _run_git(base_path, ["rev-list", "--count", f"{base_ref}..{branch}"], timeout=5.0)
        if rev_res.returncode == 0 and rev_res.stdout.strip().isdigit():
            ahead = int(rev_res.stdout.strip())
        stat_res = _run_git(base_path, ["diff", "--stat", f"{base_ref}...{branch}"], timeout=5.0)
        if stat_res.returncode == 0:
            diff_stat = stat_res.stdout.strip()[:2000]
    if not diff_stat:
        wt_stat = _run_git(wt_resolved, ["diff", "--stat", "HEAD"], timeout=5.0)
        diff_stat = wt_stat.stdout.strip()[:2000]

    return {
        "exists": True,
        "is_worktree": True,
        "worktree_path": str(wt_resolved),
        "base_workspace": str(base_path) if base_path else None,
        "worktree_branch": worktree_branch or branch,
        "branch": branch,
        "dirty_count": len(files),
        "files": files[:80],
        "ahead_commits": ahead,
        "diff_stat": diff_stat,
    }


def merge_worktree(
    worktree_path: Path,
    base_workspace: Path,
    branch: str,
    cleanup: bool = False,
) -> dict[str, Any]:
    wt_resolved = worktree_path.resolve()
    base_resolved = base_workspace.resolve()
    if not is_git_repo(base_resolved):
        raise ValueError("Base workspace is not a git repository.")
    if wt_resolved.exists():
        st = _run_git(wt_resolved, ["status", "--short"], timeout=5.0)
        if st.stdout.strip():
            raise ValueError("Worktree has uncommitted changes; commit them before merging.")

    target_branch_res = _run_git(base_resolved, ["branch", "--show-current"], timeout=5.0)
    target_branch = target_branch_res.stdout.strip() or "HEAD"

    ahead_res = _run_git(base_resolved, ["rev-list", "--count", f"HEAD..{branch}"], timeout=5.0)
    ahead = int(ahead_res.stdout.strip()) if ahead_res.returncode == 0 and ahead_res.stdout.strip().isdigit() else 0

    merge_res = _run_git(base_resolved, ["merge", "--no-edit", branch], timeout=30.0)
    if merge_res.returncode != 0:
        _run_git(base_resolved, ["merge", "--abort"], timeout=10.0)
        err = (merge_res.stderr or merge_res.stdout).strip()[:300]
        raise RuntimeError(f"Merge failed (aborted cleanly): {err}")

    rev = _run_git(base_resolved, ["rev-parse", "--short", "HEAD"], timeout=5.0)
    cleaned = False
    if cleanup:
        remove_worktree(wt_resolved, base_resolved, branch=branch, force=True)
        cleaned = True

    return {
        "merged": True,
        "target_branch": target_branch,
        "source_branch": branch,
        "commits_merged": ahead,
        "commit_hash": rev.stdout.strip(),
        "cleaned_up": cleaned,
    }


def remove_worktree(
    worktree_path: Path,
    base_workspace: Path | None = None,
    branch: str | None = None,
    force: bool = True,
) -> dict[str, Any]:
    wt_resolved = worktree_path.resolve()
    base_resolved = base_workspace.resolve() if base_workspace else None

    if not base_resolved and wt_resolved.exists():
        dirs = resolve_git_dirs(wt_resolved)
        if dirs:
            common = Path(dirs[-1])
            if common.name == ".git":
                base_resolved = common.parent.resolve()

    removed = False
    if base_resolved and is_git_repo(base_resolved):
        args = ["worktree", "remove"]
        if force:
            args.append("--force")
        args.append(str(wt_resolved))
        res = _run_git(base_resolved, args, timeout=15.0)
        removed = res.returncode == 0
        if not removed and wt_resolved.exists():
            shutil.rmtree(wt_resolved, ignore_errors=True)
            removed = not wt_resolved.exists()
        _run_git(base_resolved, ["worktree", "prune"], timeout=10.0)
        if branch and branch.startswith("op/"):
            _run_git(base_resolved, ["branch", "-D" if force else "-d", branch], timeout=10.0)
    elif wt_resolved.exists():
        shutil.rmtree(wt_resolved, ignore_errors=True)
        removed = not wt_resolved.exists()

    return {
        "removed": removed or not wt_resolved.exists(),
        "worktree_path": str(wt_resolved),
        "branch": branch,
    }
