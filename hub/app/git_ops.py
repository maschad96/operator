from __future__ import annotations

import os
import re
import subprocess
from pathlib import Path
from typing import Any

import httpx

from .config import Settings
from .projects import invalidate_projects_cache
from .system import FULL_PATH

_CONV_PREFIX_RE = re.compile(r"^(feat|fix|chore|refactor|docs|test|style|perf|build|ci)(\([^)]+\))?:\s+.+")
_FAST_DRAFT_MODELS = ("qwen3.5:9b", "mistral:latest", "qwen3:4b")


def _run_git(ws: Path, args: list[str], timeout: float = 10.0) -> subprocess.CompletedProcess[str]:
    env = os.environ.copy()
    env["PATH"] = FULL_PATH + ":" + env.get("PATH", "")
    return subprocess.run(
        ["git", "-C", str(ws), *args],
        env=env,
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )


def remote_to_github_url(remote: str) -> str | None:
    raw = (remote or "").strip()
    if not raw:
        return None
    # SSH: git@github.com:owner/repo.git or ssh://git@github.com/owner/repo.git
    m = re.match(r"^(?:ssh://)?git@github\.com[:/]([^/\s]+)/([^/\s]+?)(?:\.git)?/?$", raw, flags=re.IGNORECASE)
    if m:
        return f"https://github.com/{m.group(1)}/{m.group(2)}"
    # HTTPS: https://github.com/owner/repo(.git)
    m = re.match(r"^https?://(?:www\.)?github\.com/([^/\s]+)/([^/\s]+?)(?:\.git)?/?$", raw, flags=re.IGNORECASE)
    if m:
        return f"https://github.com/{m.group(1)}/{m.group(2)}"
    return None


def get_repo_git_state(ws: Path) -> dict[str, Any]:
    if not (ws / ".git").exists():
        return {"is_git": False, "branch": "", "status": "", "files": [], "changed_count": 0, "diff_excerpt": "", "github_url": None}

    branch_res = _run_git(ws, ["branch", "--show-current"])
    branch = branch_res.stdout.strip() or "detached"
    remote_res = _run_git(ws, ["remote", "get-url", "origin"])
    github_url = remote_to_github_url(remote_res.stdout.strip()) if remote_res.returncode == 0 else None
    status_res = _run_git(ws, ["status", "--short"])
    raw_status = status_res.stdout.strip()
    files = [ln.strip() for ln in raw_status.splitlines() if ln.strip()]

    diff_res = _run_git(ws, ["diff", "--stat", "HEAD"])
    diff_patch = _run_git(ws, ["diff", "HEAD"])
    diff_excerpt = (diff_res.stdout.strip() + "\n\n" + diff_patch.stdout.strip()).strip()[:6000]
    if not diff_excerpt:
        staged = _run_git(ws, ["diff", "--cached"])
        diff_excerpt = staged.stdout.strip()[:6000]

    return {
        "is_git": True,
        "branch": branch,
        "status": raw_status[:4000],
        "files": files[:80],
        "changed_count": len(files),
        "diff_excerpt": diff_excerpt,
        "github_url": github_url,
    }


def sanitize_commit_message(raw: str, fallback: str) -> str:
    # Take first non-empty line, strip markdown/quotes/backticks
    lines = [ln.strip() for ln in (raw or "").splitlines() if ln.strip()]
    msg = lines[0] if lines else ""
    msg = msg.strip("`'\" ").rstrip(".")
    msg = re.sub(r"^(commit message|message):\s*", "", msg, flags=re.IGNORECASE).strip()
    msg = msg.replace("\r", " ").replace("\n", " ")
    if not msg:
        return fallback
    # Lowercase the conventional prefix if present
    msg = re.sub(
        r"^(Feat|Fix|Chore|Refactor|Docs|Test|Style|Perf|Build|Ci)(\([^)]+\))?:",
        lambda m: m.group(0).lower(),
        msg,
    )
    if not _CONV_PREFIX_RE.match(msg):
        msg = f"chore: {msg[0].lower() + msg[1:]}" if len(msg) > 1 else f"chore: {msg.lower()}"
    if len(msg) > 72:
        clipped = msg[:72].rsplit(" ", 1)[0].rstrip(",;:-")
        msg = clipped if len(clipped) >= 24 else msg[:72]
    return msg


def _heuristic_commit_message(ws: Path, files: list[str], context_hint: str) -> str:
    low_ctx = context_hint.lower()
    if any(w in low_ctx for w in ("fix ", "bug", "broken", "error", "crash", "repair")):
        prefix = "fix"
    elif any(w in low_ctx for w in ("add ", "implement", "build", "create", "feature", "new ")):
        prefix = "feat"
    elif any(w in low_ctx for w in ("refactor", "clean", "rename", "simplify")):
        prefix = "refactor"
    elif files and all(f.lower().endswith((".md", ".png", ".jpg", ".svg")) for f in files):
        prefix = "docs"
    else:
        prefix = "chore"
    return f"{prefix}: update {ws.name.lower()} ({len(files)} files)" if len(files) > 1 else f"{prefix}: update {ws.name.lower()}"


async def draft_commit_message(settings: Settings, ws: Path, context_hint: str = "") -> dict[str, Any]:
    state = get_repo_git_state(ws)
    if not state["is_git"]:
        raise ValueError("Workspace is not a git repository.")
    if state["changed_count"] == 0:
        return {"message": "", "changed_count": 0, "branch": state["branch"], "files": [], "source": "empty"}

    fallback = _heuristic_commit_message(ws, state["files"], context_hint)
    stat_res = _run_git(ws, ["diff", "--stat", "HEAD"], timeout=5.0)
    stat_text = stat_res.stdout.strip()[:1000]
    patch_excerpt = ""
    if not context_hint.strip() or len(context_hint.strip()) < 160:
        patch_res = _run_git(ws, ["diff", "HEAD"], timeout=5.0)
        patch_excerpt = patch_res.stdout.strip()[:1400]

    prompt = (
        "Write ONLY one concise lowercase Conventional Commit subject line (max 72 chars).\n"
        "Format: <type>: <specific item a>, <item b>, <item c>\n"
        "Types: feat, fix, refactor, chore, docs, test, perf.\n"
        "Rules:\n"
        "- Name the actual concrete features, views, or bugs changed (short 1-3 word phrases, comma-separated).\n"
        "- NEVER write vague fillers like 'upgrade X with all features', 'planned changes', 'implement plan', 'update app', or 'various improvements'.\n"
        "- Good example: feat: auth middleware, rate limiting, health endpoint\n"
        "- Good example: fix: retry timeout on upload, null check in parser\n"
        "- No quotes, no backticks, no trailing period, no explanation.\n\n"
        f"Repo: {ws.name}\n"
        f"Files ({state['changed_count']}):\n"
        + "\n".join(state["files"][:30])
    )
    if stat_text:
        prompt += f"\n\nDiff stat:\n{stat_text}"
    if context_hint.strip():
        prompt += f"\n\nRun details:\n{context_hint.strip()[:2200]}"
    if patch_excerpt:
        prompt += f"\n\nDiff excerpt:\n{patch_excerpt}"

    source = "fallback"
    message = fallback

    # Use fast non-thinking Ollama model so auto-draft returns in ~1-2s warm (never queued behind TensorFold reasoning)
    try:
        async with httpx.AsyncClient(timeout=httpx.Timeout(18.0, connect=3.0)) as client:
            tags_resp = await client.get(f"{settings.ollama_url}/api/tags")
            installed = {m.get("name") for m in tags_resp.json().get("models", [])} if tags_resp.status_code == 200 else set()
            chosen = next((m for m in _FAST_DRAFT_MODELS if m in installed), None)
            if chosen:
                chat_resp = await client.post(
                    f"{settings.ollama_url}/api/chat",
                    json={
                        "model": chosen,
                        "stream": False,
                        "think": False,
                        "keep_alive": "30m",
                        "options": {"num_predict": 42, "temperature": 0.2},
                        "messages": [{"role": "user", "content": prompt}],
                    },
                )
                if chat_resp.status_code == 200:
                    raw = ((chat_resp.json().get("message") or {}).get("content") or "").strip()
                    if raw:
                        message = sanitize_commit_message(raw, fallback)
                        source = f"ollama:{chosen}"
    except Exception:
        pass

    return {
        "message": message,
        "changed_count": state["changed_count"],
        "branch": state["branch"],
        "files": state["files"],
        "source": source,
    }


def commit_workspace(ws: Path, message: str, push: bool = False) -> dict[str, Any]:
    if not (ws / ".git").exists():
        raise ValueError("Workspace is not a git repository.")
    clean_msg = re.sub(r"[\r\n]+", " ", (message or "").strip())
    if not clean_msg or len(clean_msg) > 120:
        raise ValueError("Commit message must be 1 to 120 characters.")

    state = get_repo_git_state(ws)
    if state["changed_count"] == 0:
        raise ValueError("Nothing to commit — working tree is clean.")

    add_res = _run_git(ws, ["add", "-A"], timeout=15.0)
    if add_res.returncode != 0:
        raise RuntimeError(f"git add failed: {(add_res.stderr or add_res.stdout).strip()[:240]}")

    commit_res = _run_git(ws, ["commit", "-m", clean_msg], timeout=20.0)
    if commit_res.returncode != 0:
        raise RuntimeError(f"git commit failed: {(commit_res.stderr or commit_res.stdout).strip()[:240]}")

    rev_res = _run_git(ws, ["rev-parse", "--short", "HEAD"])
    short_hash = rev_res.stdout.strip() or "unknown"
    branch_res = _run_git(ws, ["branch", "--show-current"])
    branch = branch_res.stdout.strip() or "detached"

    pushed = False
    push_error: str | None = None
    if push:
        push_res = _run_git(ws, ["push"], timeout=30.0)
        if push_res.returncode == 0:
            pushed = True
        else:
            push_error = (push_res.stderr or push_res.stdout).strip()[:260]

    invalidate_projects_cache()
    return {
        "committed": True,
        "hash": short_hash,
        "subject": clean_msg,
        "branch": branch,
        "pushed": pushed,
        "push_error": push_error,
    }
