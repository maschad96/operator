from __future__ import annotations

import os
import subprocess
from pathlib import Path
from typing import Any

from app.config import Settings
from app.modules_engine import ModuleAction, ModuleCard, ModuleItem, ModuleMeta
from app.security import safe_resolve_under
from app.system import FULL_PATH

MODULE_META = ModuleMeta(
    id="repo_health",
    title="Repo Health",
    subtitle="Git dirty state, branches & ahead/behind sync",
    icon="arrow.triangle.branch",
    accent="cyan",
    facets=["status", "branch"],
)


def _git(repo: Path, args: list[str], timeout: float = 2.0) -> tuple[int, str]:
    env = os.environ.copy()
    env["PATH"] = FULL_PATH + ":" + env.get("PATH", "")
    try:
        res = subprocess.run(
            ["git", "-C", str(repo), *args],
            env=env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        return res.returncode, (res.stdout or res.stderr).strip()
    except (subprocess.SubprocessError, OSError):
        return 1, ""


def _discover_repos(cfg: Settings, limit: int = 60) -> list[Path]:
    repos: list[Path] = []
    seen: set[Path] = set()
    for root in cfg.allowed_roots:
        r = root.expanduser().resolve()
        if not r.is_dir():
            continue
        if (r / ".git").exists():
            if r not in seen:
                seen.add(r)
                repos.append(r)
        try:
            children = sorted(r.iterdir(), key=lambda p: p.name.lower())
        except OSError:
            continue
        for child in children:
            if child.name.startswith(".") or not child.is_dir():
                continue
            if (child / ".git").exists():
                resolved = child.resolve()
                if resolved not in seen:
                    seen.add(resolved)
                    repos.append(resolved)
                    if len(repos) >= limit:
                        return repos
    return repos


def _inspect_repo(repo: Path) -> dict[str, Any]:
    rc_b, branch = _git(repo, ["branch", "--show-current"])
    branch_name = branch if rc_b == 0 and branch else "detached"

    rc_s, st_out = _git(repo, ["status", "--short"], timeout=2.5)
    dirty_lines = [ln for ln in st_out.splitlines() if ln.strip()] if rc_s == 0 and st_out else []
    dirty_count = len(dirty_lines)

    ahead = 0
    behind = 0
    rc_ab, ab_out = _git(repo, ["rev-list", "--left-right", "--count", "@{u}...HEAD"])
    if rc_ab == 0 and ab_out:
        parts = ab_out.split()
        if len(parts) == 2 and parts[0].isdigit() and parts[1].isdigit():
            behind = int(parts[0])
            ahead = int(parts[1])

    rc_l, last_log = _git(repo, ["log", "-1", "--oneline"])
    last_commit = last_log[:100] if rc_l == 0 else ""

    if dirty_count > 0:
        status_label = "dirty"
        tone = "warn"
    elif behind > 0:
        status_label = "behind"
        tone = "warn"
    elif ahead > 0:
        status_label = "ahead"
        tone = "accent"
    else:
        status_label = "clean"
        tone = "good"

    badge_parts: list[str] = []
    if dirty_count:
        badge_parts.append(f"{dirty_count} dirty")
    if ahead:
        badge_parts.append(f"+{ahead}")
    if behind:
        badge_parts.append(f"-{behind}")
    badge = " · ".join(badge_parts) if badge_parts else "clean"

    detail_lines = [
        f"**Path**: `{repo}`",
        f"**Branch**: `{branch_name}`",
        f"**Ahead / Behind**: `{ahead}` ahead / `{behind}` behind",
    ]
    if last_commit:
        detail_lines.append(f"**Latest Commit**: `{last_commit}`")
    if dirty_lines:
        preview = "\n".join(dirty_lines[:20])
        detail_lines.extend(["", "**Working Tree Changes**:", f"```text\n{preview}\n```"])
    else:
        detail_lines.extend(["", "Working tree clean."])

    return {
        "repo": repo,
        "name": repo.name,
        "branch": branch_name,
        "dirty_count": dirty_count,
        "ahead": ahead,
        "behind": behind,
        "status": status_label,
        "tone": tone,
        "badge": badge,
        "last_commit": last_commit,
        "detail_markdown": "\n".join(detail_lines),
    }


def query(filters: dict[str, str], search: str, cfg: Settings) -> dict[str, Any]:
    repos = _discover_repos(cfg)
    inspected = [_inspect_repo(r) for r in repos]

    total = len(inspected)
    dirty_total = sum(1 for r in inspected if r["dirty_count"] > 0)
    sync_total = sum(1 for r in inspected if r["ahead"] > 0 or r["behind"] > 0)
    clean_total = sum(1 for r in inspected if r["status"] == "clean")

    cards = [
        ModuleCard(label="Repos", value=str(total), tone="neutral"),
        ModuleCard(label="Dirty", value=str(dirty_total), tone="warn" if dirty_total else "good"),
        ModuleCard(label="Ahead/Behind", value=str(sync_total), tone="accent" if sync_total else "neutral"),
        ModuleCard(label="Clean", value=str(clean_total), tone="good"),
    ]

    all_statuses = sorted({r["status"] for r in inspected})
    all_branches = sorted({r["branch"] for r in inspected})

    status_filter = (filters.get("status") or "").strip().lower()
    branch_filter = (filters.get("branch") or "").strip().lower()
    q = (search or "").strip().lower()

    items: list[ModuleItem] = []
    for r in inspected:
        if status_filter and r["status"].lower() != status_filter:
            continue
        if branch_filter and r["branch"].lower() != branch_filter:
            continue
        if q and q not in r["name"].lower() and q not in r["branch"].lower() and q not in r["last_commit"].lower():
            continue
        items.append(
            ModuleItem(
                id=str(r["repo"]),
                title=r["name"],
                subtitle=f"{r['branch']} · {r['last_commit'] or str(r['repo'])}",
                badge=r["badge"],
                tone=r["tone"],
                facets={"status": r["status"], "branch": r["branch"]},
                detail_markdown=r["detail_markdown"],
                actions=[
                    ModuleAction(id="fetch", label="Fetch Origin", style="primary"),
                    ModuleAction(id="status", label="Refresh Status", style="default"),
                ],
            )
        )

    return {
        "cards": cards,
        "items": items,
        "facet_values": {
            "status": all_statuses,
            "branch": all_branches,
        },
    }


def perform_action(action_id: str, item_id: str, payload: dict[str, Any], cfg: Settings) -> dict[str, Any]:
    repo = safe_resolve_under(cfg.allowed_roots, item_id)
    if not (repo / ".git").exists():
        raise ValueError("Target is not a git repository.")

    if action_id == "fetch":
        rc, out = _git(repo, ["fetch", "--prune"], timeout=15.0)
        if rc != 0:
            return {"ok": False, "message": out or "git fetch failed"}
        info = _inspect_repo(repo)
        return {
            "ok": True,
            "message": f"Fetched origin for {repo.name} ({info['badge']})",
            "detail_markdown": info["detail_markdown"],
        }

    if action_id == "status":
        rc_s, st = _git(repo, ["status", "--short", "--branch"], timeout=3.0)
        rc_l, log_out = _git(repo, ["log", "-5", "--oneline"], timeout=3.0)
        parts = [f"### {repo.name}"]
        if rc_s == 0 and st:
            parts.append(f"```text\n{st}\n```")
        if rc_l == 0 and log_out:
            parts.append("**Recent Commits**")
            parts.append(f"```text\n{log_out}\n```")
        return {
            "ok": True,
            "message": f"Updated git status for {repo.name}",
            "detail_markdown": "\n\n".join(parts),
        }

    raise ValueError(f"Unsupported action '{action_id}'")
