from __future__ import annotations

import os
import re
import subprocess
import uuid
from pathlib import Path
from typing import Any

import httpx

from .config import Settings
from .projects import invalidate_projects_cache
from .system import FULL_PATH

_CONV_PREFIX_RE = re.compile(r"^(feat|fix|chore|refactor|docs|test|style|perf|build|ci)(\([^)]+\))?:\s+.+")
_FAST_DRAFT_MODELS = ("qwen3.5:9b", "mistral:latest", "qwen3:4b")

_MAX_FILE_DIFF_LINES = 400
_MAX_FILE_DIFF_BYTES = 16 * 1024
_MAX_TOTAL_DIFF_BYTES = 64 * 1024


def _run_git(ws: Path, args: list[str], timeout: float = 10.0) -> subprocess.CompletedProcess[str]:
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


def _is_git_ws(ws: Path) -> bool:
    if (ws / ".git").exists():
        return True
    res = _run_git(ws, ["rev-parse", "--is-inside-work-tree"], timeout=3.0)
    return res.returncode == 0 and res.stdout.strip().lower() == "true"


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


def _clip_diff_text(diff_text: str, max_lines: int = _MAX_FILE_DIFF_LINES, max_bytes: int = _MAX_FILE_DIFF_BYTES) -> str:
    if not diff_text:
        return ""
    lines = diff_text.splitlines()
    clipped = False
    if len(lines) > max_lines:
        lines = lines[:max_lines]
        clipped = True
    out = "\n".join(lines)
    encoded = out.encode("utf-8", errors="replace")
    if len(encoded) > max_bytes:
        out = encoded[:max_bytes].decode("utf-8", errors="ignore")
        clipped = True
    if clipped:
        out = out.rstrip() + "\n... [truncated]"
    return out


def _collect_file_diffs(ws: Path, has_head: bool) -> list[dict[str, Any]]:
    ws_resolved = ws.resolve()
    porcelain = _run_git(ws_resolved, ["status", "--porcelain=v1", "--untracked-files=all"], timeout=8.0)
    if porcelain.returncode != 0:
        return []

    file_diffs: list[dict[str, Any]] = []
    total_bytes = 0

    for raw_line in porcelain.stdout.splitlines():
        if len(raw_line) < 4:
            continue
        xy = raw_line[:2]
        path_part = raw_line[3:].strip()
        if not path_part:
            continue
        if " -> " in path_part:
            path_part = path_part.split(" -> ", 1)[1].strip()
        # Strip git quotes if filename had spaces/special chars
        if path_part.startswith('"') and path_part.endswith('"') and len(path_part) >= 2:
            path_part = path_part[1:-1]

        status_code = "??" if xy == "??" else (xy.strip() or "M")
        additions = 0
        deletions = 0
        is_binary = False
        unified = ""

        if xy == "??":
            target = (ws_resolved / path_part).resolve()
            if not target.is_relative_to(ws_resolved) or not target.is_file():
                continue
            try:
                raw_bytes = target.read_bytes()
            except OSError:
                continue
            if b"\x00" in raw_bytes[:8192]:
                is_binary = True
                unified = f"Binary file {path_part} (new, {len(raw_bytes)} bytes)"
            else:
                text = raw_bytes.decode("utf-8", errors="replace")
                lines = text.splitlines()
                additions = len(lines)
                if total_bytes < _MAX_TOTAL_DIFF_BYTES:
                    body_lines = [f"+{ln}" for ln in lines[:_MAX_FILE_DIFF_LINES]]
                    header = f"--- /dev/null\n+++ b/{path_part}\n@@ -0,0 +1,{len(lines)} @@"
                    raw_unified = header + ("\n" + "\n".join(body_lines) if body_lines else "")
                    if len(lines) > _MAX_FILE_DIFF_LINES:
                        raw_unified += "\n... [truncated]"
                    unified = _clip_diff_text(raw_unified)
        else:
            diff_args = ["diff", "HEAD", "--", path_part] if has_head else ["diff", "--cached", "--", path_part]
            d_res = _run_git(ws_resolved, diff_args, timeout=8.0)
            raw_diff = d_res.stdout or ""
            if not raw_diff and xy[0] != " " and xy[1] != " ":
                raw_diff = (_run_git(ws_resolved, ["diff", "--cached", "--", path_part], timeout=8.0).stdout or "")
            if "Binary files " in raw_diff or "GIT binary patch" in raw_diff:
                is_binary = True
                unified = raw_diff.strip()[:512] or f"Binary file {path_part} modified"
            else:
                for ln in raw_diff.splitlines():
                    if ln.startswith("+") and not ln.startswith("+++"):
                        additions += 1
                    elif ln.startswith("-") and not ln.startswith("---"):
                        deletions += 1
                if total_bytes < _MAX_TOTAL_DIFF_BYTES:
                    unified = _clip_diff_text(raw_diff)

        remaining = max(0, _MAX_TOTAL_DIFF_BYTES - total_bytes)
        if unified and len(unified.encode("utf-8", errors="ignore")) > remaining:
            if remaining > 64:
                unified = unified.encode("utf-8", errors="ignore")[:remaining].decode("utf-8", errors="ignore") + "\n... [total diff cap reached]"
            else:
                unified = ""
        total_bytes += len(unified.encode("utf-8", errors="ignore"))

        file_diffs.append(
            {
                "path": path_part,
                "status": status_code,
                "additions": additions,
                "deletions": deletions,
                "is_binary": is_binary,
                "unified_diff": unified,
            }
        )
        if len(file_diffs) >= 80:
            break

    return file_diffs


def get_repo_git_state(ws: Path) -> dict[str, Any]:
    if not _is_git_ws(ws):
        return {
            "is_git": False,
            "branch": "",
            "status": "",
            "files": [],
            "changed_count": 0,
            "diff_excerpt": "",
            "github_url": None,
            "file_diffs": [],
        }

    branch_res = _run_git(ws, ["branch", "--show-current"])
    branch = branch_res.stdout.strip() or "detached"
    remote_res = _run_git(ws, ["remote", "get-url", "origin"])
    github_url = remote_to_github_url(remote_res.stdout.strip()) if remote_res.returncode == 0 else None
    status_res = _run_git(ws, ["status", "--short"])
    raw_status = status_res.stdout.strip()
    files = [ln.strip() for ln in raw_status.splitlines() if ln.strip()]

    has_head = _run_git(ws, ["rev-parse", "--verify", "HEAD"], timeout=3.0).returncode == 0
    diff_res = _run_git(ws, ["diff", "--stat", "HEAD"]) if has_head else _run_git(ws, ["diff", "--stat", "--cached"])
    diff_patch = _run_git(ws, ["diff", "HEAD"]) if has_head else _run_git(ws, ["diff", "--cached"])
    diff_excerpt = (diff_res.stdout.strip() + "\n\n" + diff_patch.stdout.strip()).strip()[:6000]
    if not diff_excerpt:
        staged = _run_git(ws, ["diff", "--cached"])
        diff_excerpt = staged.stdout.strip()[:6000]

    file_diffs = _collect_file_diffs(ws, has_head=has_head)

    return {
        "is_git": True,
        "branch": branch,
        "status": raw_status[:4000],
        "files": files[:80],
        "changed_count": len(files),
        "diff_excerpt": diff_excerpt,
        "github_url": github_url,
        "file_diffs": file_diffs,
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


def _detect_default_base_branch(ws: Path) -> str:
    sym = _run_git(ws, ["symbolic-ref", "refs/remotes/origin/HEAD"], timeout=4.0)
    if sym.returncode == 0 and sym.stdout.strip():
        ref = sym.stdout.strip()
        prefix = "refs/remotes/origin/"
        if ref.startswith(prefix):
            return ref[len(prefix) :]
    for cand in ("main", "master"):
        if _run_git(ws, ["show-ref", "--verify", f"refs/heads/{cand}"], timeout=3.0).returncode == 0:
            return cand
        if _run_git(ws, ["show-ref", "--verify", f"refs/remotes/origin/{cand}"], timeout=3.0).returncode == 0:
            return cand
    return "main"


def commit_workspace(
    ws: Path,
    message: str,
    push: bool = False,
    create_pr: bool = False,
    pr_title: str | None = None,
    pr_body: str | None = None,
    base_branch: str | None = None,
) -> dict[str, Any]:
    if not _is_git_ws(ws):
        raise ValueError("Workspace is not a git repository.")
    clean_msg = re.sub(r"[\r\n]+", " ", (message or "").strip())
    if not clean_msg or len(clean_msg) > 120:
        raise ValueError("Commit message must be 1 to 120 characters.")

    state = get_repo_git_state(ws)
    if state["changed_count"] == 0:
        raise ValueError("Nothing to commit — working tree is clean.")

    branch_before = _run_git(ws, ["branch", "--show-current"], timeout=5.0).stdout.strip() or "detached"
    base_resolved = (base_branch or "").strip() or (branch_before if branch_before in ("main", "master") else _detect_default_base_branch(ws))

    if create_pr and branch_before in ("main", "master", "detached"):
        new_branch = f"op/{uuid.uuid4().hex[:6]}"
        co_res = _run_git(ws, ["checkout", "-b", new_branch], timeout=10.0)
        if co_res.returncode != 0:
            raise RuntimeError(f"git checkout -b {new_branch} failed: {(co_res.stderr or co_res.stdout).strip()[:240]}")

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

    should_push = bool(push or create_pr)
    pushed = False
    push_error: str | None = None
    if should_push:
        has_upstream = _run_git(ws, ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"], timeout=4.0).returncode == 0
        if create_pr or not has_upstream:
            push_res = _run_git(ws, ["push", "-u", "origin", branch], timeout=30.0)
        else:
            push_res = _run_git(ws, ["push"], timeout=30.0)
        if push_res.returncode == 0:
            pushed = True
        else:
            push_error = (push_res.stderr or push_res.stdout).strip()[:260]

    pr_url: str | None = None
    pr_error: str | None = None
    if create_pr:
        if not pushed:
            pr_error = push_error or "Push failed; cannot create pull request."
        else:
            title = (pr_title or "").strip() or clean_msg
            body = (pr_body or "").strip() or f"Automated PR created by Operator Hub from branch `{branch}`."
            env = os.environ.copy()
            env["PATH"] = FULL_PATH + ":" + env.get("PATH", "")
            try:
                gh_res = subprocess.run(
                    [
                        "gh",
                        "pr",
                        "create",
                        "--title",
                        title,
                        "--body",
                        body,
                        "--base",
                        base_resolved,
                        "--head",
                        branch,
                    ],
                    cwd=str(ws),
                    env=env,
                    stdin=subprocess.DEVNULL,
                    capture_output=True,
                    text=True,
                    timeout=30.0,
                    check=False,
                )
                if gh_res.returncode == 0:
                    out = (gh_res.stdout or "").strip()
                    m = re.search(r"https?://\S+", out)
                    pr_url = m.group(0) if m else (out.splitlines()[-1].strip() if out else None)
                else:
                    pr_error = (gh_res.stderr or gh_res.stdout).strip()[:300] or f"gh pr create exited {gh_res.returncode}"
            except (subprocess.SubprocessError, OSError) as exc:
                pr_error = str(exc)[:260]

    invalidate_projects_cache()
    return {
        "committed": True,
        "hash": short_hash,
        "subject": clean_msg,
        "branch": branch,
        "pushed": pushed,
        "push_error": push_error,
        "pr_url": pr_url,
        "pr_error": pr_error,
    }
