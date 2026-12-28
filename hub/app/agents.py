from __future__ import annotations

import asyncio
import base64
import binascii
import json
import os
import re
import shutil
import signal
import subprocess
import time
import uuid
from collections import defaultdict
from pathlib import Path
from typing import Any

from .config import Settings
from .db import OperatorDB, utc_now_iso
from .git_ops import get_repo_git_state
from .projects import detect_mobile_platform
from .security import SecurityError, safe_resolve_under
from .system import FULL_PATH, resolve_binary
from .worktrees import create_worktree, get_git_exclude_path, has_git_head, is_git_repo, resolve_git_dirs

SAFETY_PREAMBLE = (
    "[OPERATOR SAFETY RULES — ALWAYS OBEY]\n"
    "1. NEVER delete, move, or overwrite any user photos, videos, or media library files.\n"
    "2. Do NOT run destructive commands (rm -rf outside task temp files, git push --force, DB drops, billing/deploy mutations) without explicit confirmation.\n"
    "3. Never expose secrets, API keys, or bearer tokens in replies.\n"
    "4. Keep the final answer crisp, concrete, and formatted for fast mobile reading.\n"
    "5. If you make visual/UI/TUI/chart changes OR generate any video/GIF (including via Higgsfield MCP/CLI, ffmpeg, Remotion, or screen recording) in execute mode, save/download every finished image (.png/.jpg/.jpeg/.webp), GIF (.gif), or video (.mp4/.mov/.m4v/.webm) inside the workspace (e.g. docs/images/, previews/, or renders/), and list all relative paths in your reply.\n"
    "6. When committing changes, use short lowercase Conventional Commits (e.g. feat: ..., fix: ..., chore: ..., refactor: ..., docs: ...). Never amend or force-push unless explicitly asked.\n"
    "---\n\n"
)

_STATIC_IMAGE_EXTS = {".png", ".jpg", ".jpeg", ".webp"}
_IMAGE_EXTS = _STATIC_IMAGE_EXTS | {".gif"}
_VIDEO_EXTS = {".mp4", ".mov", ".m4v", ".webm"}
_MEDIA_EXTS = _IMAGE_EXTS | _VIDEO_EXTS
_SKIP_IMG_DIRS = {".git", "node_modules", ".venv", "venv", "__pycache__", ".cache", ".next", "Pods"}
_SKIP_BASELINE_DIRS = _SKIP_IMG_DIRS | {"build", "DerivedData", "Assets.xcassets"}
_IMG_REF_RE = re.compile(r"([A-Za-z0-9_./-]+\.(?:png|jpg|jpeg|webp|gif|mp4|mov|m4v|webm))", re.IGNORECASE)
_MAX_IMAGE_BYTES = 15 * 1024 * 1024
_MAX_VIDEO_BYTES = 150 * 1024 * 1024
_MAX_ANNOTATION_BYTES = 8 * 1024 * 1024
_MAX_BASELINE_FILES = 20
_MAX_BASELINE_FILE_BYTES = 5 * 1024 * 1024


def artifact_kind_for_ext(ext: str) -> str:
    low = ext.lower()
    if low in _VIDEO_EXTS:
        return "video"
    if low == ".gif":
        return "gif"
    return "image"

_RISKY_PATTERNS: tuple[tuple[str, str, re.Pattern[str]], ...] = (
    ("push", "Git Push / Force Push", re.compile(r"\bgit\s+push\b|\bforce[\s-]push\b|\bgh\s+pr\s+merge\b", re.IGNORECASE)),
    ("delete", "Destructive Delete", re.compile(r"\brm\s+-[a-z]*[rf]{2}|\bshutil\.rmtree\b|\bdrop\s+database\b|\btruncate\s+table\b|\bdelete\s+(?:branch|all|prod)\b", re.IGNORECASE)),
    ("deploy", "Production Deploy", re.compile(r"\bvercel\s+--prod\b|\bfly\s+deploy\b|\bwrangler\s+deploy\b|\brailway\s+up\b|\bprod(?:uction)?\s+deploy\b|\bterraform\s+apply\b", re.IGNORECASE)),
    ("migration", "Database Migration", re.compile(r"\balembic\s+upgrade\b|\bprisma\s+migrate\b|\bdb:migrate\b|\bdrop\s+table\b|\bschema\s+migration\b", re.IGNORECASE)),
)


def detect_risky_intent(text: str) -> tuple[str, str] | None:
    raw = (text or "").strip()
    if not raw:
        return None
    for category, title, pat in _RISKY_PATTERNS:
        if pat.search(raw):
            return category, title
    return None


def _is_preview_baseline_path(rel_path: Path) -> bool:
    parts = rel_path.parts
    if any(part in _SKIP_BASELINE_DIRS for part in parts):
        return False
    if len(parts) == 1:
        return True
    lowered = [p.lower() for p in parts[:-1]]
    if any(p in ("previews", "screenshots") for p in lowered):
        return True
    if len(lowered) >= 2 and lowered[0] == "docs" and lowered[1] == "images":
        return True
    return False


def capture_preview_baselines(workspace: Path) -> dict[str, bytes]:
    """Capture pre-run image bytes only for preview/screenshot paths (capped at 20 files / 5MB each)."""
    baselines: dict[str, bytes] = {}
    if not workspace.exists():
        return baselines
    ws_resolved = workspace.resolve()
    try:
        for root, dirs, files in os.walk(ws_resolved):
            dirs[:] = [d for d in dirs if d not in _SKIP_BASELINE_DIRS]
            rel_dir = Path(root).relative_to(ws_resolved)
            if len(rel_dir.parts) >= 4:
                dirs[:] = []
            for fname in sorted(files):
                p = Path(root) / fname
                if p.suffix.lower() not in _STATIC_IMAGE_EXTS:
                    continue
                rel = p.relative_to(ws_resolved)
                if not _is_preview_baseline_path(rel):
                    continue
                try:
                    st = p.stat()
                    if 0 < st.st_size <= _MAX_BASELINE_FILE_BYTES:
                        baselines[str(p.resolve())] = p.read_bytes()
                except OSError:
                    continue
                if len(baselines) >= _MAX_BASELINE_FILES:
                    return baselines
    except OSError:
        pass
    return baselines


def get_artifact_before_path(baselines_dir: Path, run_id: str, index: int) -> Path | None:
    run_dir = (baselines_dir / run_id).resolve()
    if not run_dir.is_relative_to(baselines_dir.resolve()) or not run_dir.is_dir():
        return None
    for ext in ("png", "jpg", "jpeg", "webp"):
        cand = safe_resolve_under([baselines_dir], run_dir / f"{index}.{ext}")
        if cand.is_file():
            return cand
    return None


def save_visual_annotation(
    workspace: Path,
    run_id: str,
    image_base64: str | None,
    annotations: list[dict[str, Any]] | None = None,
) -> tuple[Path | None, str]:
    """Decode optional annotation PNG into <ws>/.operator/annotations/, exclude .operator/ in git, and format prompt note."""
    ws_resolved = workspace.resolve()
    rel_img_path: str | None = None
    saved_path: Path | None = None

    if image_base64 and image_base64.strip():
        raw_b64 = image_base64.strip()
        if raw_b64.startswith("data:") and "," in raw_b64:
            raw_b64 = raw_b64.split(",", 1)[1].strip()
        try:
            img_bytes = base64.b64decode(raw_b64, validate=True)
        except (binascii.Error, ValueError) as exc:
            raise ValueError("Invalid base64 image payload for visual annotation.") from exc
        if len(img_bytes) == 0:
            raise ValueError("Annotation image payload is empty.")
        if len(img_bytes) > _MAX_ANNOTATION_BYTES:
            raise ValueError("Annotation image exceeds 8MB limit.")

        ann_dir = safe_resolve_under([ws_resolved], ws_resolved / ".operator" / "annotations")
        ann_dir.mkdir(parents=True, exist_ok=True)
        ts = int(time.time())
        fname = f"{re.sub(r'[^A-Za-z0-9_-]+', '', run_id) or 'run'}-{ts}.png"
        target = safe_resolve_under([ws_resolved], ann_dir / fname)
        target.write_bytes(img_bytes)
        saved_path = target
        rel_img_path = str(target.relative_to(ws_resolved))

        # Idempotently exclude .operator/ in git info/exclude (works in normal repos and worktrees)
        exclude_path = get_git_exclude_path(ws_resolved)
        if exclude_path is not None:
            try:
                exclude_path.parent.mkdir(parents=True, exist_ok=True)
                existing = exclude_path.read_text(encoding="utf-8", errors="ignore") if exclude_path.is_file() else ""
                lines = [ln.strip() for ln in existing.splitlines()]
                if ".operator/" not in lines and ".operator" not in lines:
                    prefix = "" if (not existing or existing.endswith("\n")) else "\n"
                    exclude_path.write_text(existing + prefix + ".operator/\n", encoding="utf-8")
            except OSError:
                pass

    note_lines: list[str] = []
    if rel_img_path:
        note_lines.append(f"[Visual Annotation Attached: {rel_img_path}]")
        note_lines.append("Inspect the annotated screenshot file above directly to see circled/marked UI regions.")
    if annotations:
        note_lines.append("Annotation pins (normalized 0..1 coordinates):")
        for idx, pin in enumerate(annotations[:24], start=1):
            if not isinstance(pin, dict):
                continue
            px = pin.get("x", 0)
            py = pin.get("y", 0)
            label = str(pin.get("label") or f"Pin {idx}").strip()
            note = str(pin.get("note") or "").strip()
            try:
                coord_s = f"x={float(px):.3f}, y={float(py):.3f}"
            except (TypeError, ValueError):
                coord_s = f"x={px}, y={py}"
            detail = f" — {note}" if note else ""
            note_lines.append(f"  #{idx} [{label}] ({coord_s}){detail}")

    return saved_path, "\n".join(note_lines).strip()


def snapshot_workspace_images(workspace: Path) -> dict[str, float]:
    snap: dict[str, float] = {}
    if not workspace.exists():
        return snap
    ws_resolved = workspace.resolve()
    try:
        for root, dirs, files in os.walk(ws_resolved):
            dirs[:] = [d for d in dirs if d not in _SKIP_IMG_DIRS]
            rel_depth = len(Path(root).relative_to(ws_resolved).parts)
            if rel_depth >= 4:
                dirs[:] = []
            for fname in files:
                p = Path(root) / fname
                ext = p.suffix.lower()
                if ext not in _MEDIA_EXTS:
                    continue
                max_bytes = _MAX_VIDEO_BYTES if ext in _VIDEO_EXTS else _MAX_IMAGE_BYTES
                try:
                    st = p.stat()
                    if 0 < st.st_size <= max_bytes:
                        snap[str(p.resolve())] = st.st_mtime
                except OSError:
                    continue
                if len(snap) >= 800:
                    return snap
    except OSError:
        pass
    return snap


def collect_run_artifacts(
    workspace: Path,
    before_snap: dict[str, float],
    output_text: str,
    limit: int = 12,
    *,
    run_id: str | None = None,
    baselines: dict[str, bytes] | None = None,
    baselines_dir: Path | None = None,
    prior_runs: list[dict[str, Any]] | None = None,
) -> list[dict[str, Any]]:
    ws_resolved = workspace.resolve()
    after_snap = snapshot_workspace_images(ws_resolved)
    chosen: list[Path] = []
    seen: set[str] = set()

    # 1. Explicit image paths referenced in the agent's final reply (highest relevance)
    for match in _IMG_REF_RE.findall(output_text or ""):
        raw = match.strip().lstrip("./")
        candidate = (ws_resolved / raw).resolve()
        if not candidate.is_relative_to(ws_resolved):
            continue
        if candidate.is_file() and candidate.suffix.lower() in _MEDIA_EXTS:
            key = str(candidate)
            if key not in seen:
                seen.add(key)
                chosen.append(candidate)

    # 2. Any image created or modified during this run (newest first)
    changed: list[tuple[float, Path]] = []
    for path_str, mtime in after_snap.items():
        if path_str in seen:
            continue
        prev = before_snap.get(path_str)
        content_changed = False
        if prev is not None and baselines and path_str in baselines:
            try:
                content_changed = Path(path_str).read_bytes() != baselines[path_str]
            except OSError:
                content_changed = False
        if prev is None or mtime > prev + 0.01 or content_changed:
            changed.append((mtime, Path(path_str)))
    changed.sort(key=lambda item: item[0], reverse=True)
    for _, p in changed:
        key = str(p)
        if key not in seen:
            seen.add(key)
            chosen.append(p)

    # Index prior turns' artifacts for stem/name fallback pairing
    prior_entries: list[tuple[str, int, Path, dict[str, Any]]] = []
    if prior_runs:
        for pr in reversed(prior_runs):
            pr_id = str(pr.get("id") or "")
            if not pr_id or pr_id == run_id:
                continue
            pr_ws = Path(str(pr.get("workspace") or "")).resolve() if pr.get("workspace") else ws_resolved
            try:
                pr_arts = json.loads(pr.get("artifacts_json") or "[]")
            except (TypeError, json.JSONDecodeError):
                pr_arts = []
            for a in pr_arts:
                if isinstance(a, dict) and a.get("path"):
                    prior_entries.append((pr_id, int(a.get("index", 0)), pr_ws, a))

    artifacts: list[dict[str, Any]] = []
    for idx, p in enumerate(chosen[:limit]):
        try:
            st = p.stat()
            ext_low = p.suffix.lower()
            max_bytes = _MAX_VIDEO_BYTES if ext_low in _VIDEO_EXTS else _MAX_IMAGE_BYTES
            if st.st_size <= 0 or st.st_size > max_bytes:
                continue
            rel = str(p.relative_to(ws_resolved))
            kind = artifact_kind_for_ext(ext_low)
            item: dict[str, Any] = {
                "index": idx,
                "name": p.name,
                "path": rel,
                "size_bytes": int(st.st_size),
                "ext": ext_low.lstrip("."),
                "kind": kind,
            }

            if run_id and baselines_dir and ext_low in _STATIC_IMAGE_EXTS:
                p_key = str(p.resolve())
                before_bytes: bytes | None = None
                before_run_id: str | None = None
                before_idx: int | None = None
                before_ext = p.suffix.lower()

                if baselines and p_key in baselines:
                    try:
                        current_bytes = p.read_bytes()
                        if current_bytes != baselines[p_key]:
                            before_bytes = baselines[p_key]
                            before_run_id = run_id
                            before_idx = idx
                    except OSError:
                        pass

                if before_bytes is None and prior_entries:
                    p_stem = p.stem.lower()
                    matched_prior = next(
                        (
                            pe
                            for pe in prior_entries
                            if pe[3].get("path") == rel
                            or str(pe[3].get("name") or "").lower() == p.name.lower()
                            or Path(str(pe[3].get("name") or "")).stem.lower() == p_stem
                        ),
                        None,
                    )
                    if matched_prior:
                        pr_id, pr_idx, pr_ws, pr_art = matched_prior
                        # Prefer the prior turn's own baseline if it was overwritten, else its saved file
                        pr_cand = get_artifact_before_path(baselines_dir, pr_id, pr_idx)
                        if not pr_cand:
                            cand_ws_file = (pr_ws / str(pr_art["path"])).resolve()
                            if cand_ws_file.is_file() and cand_ws_file != p.resolve():
                                pr_cand = cand_ws_file
                        if pr_cand and pr_cand.is_file():
                            try:
                                bdata = pr_cand.read_bytes()
                                if bdata != p.read_bytes():
                                    before_bytes = bdata
                                    before_run_id = pr_id
                                    before_idx = pr_idx
                                    before_ext = pr_cand.suffix.lower() or before_ext
                            except OSError:
                                pass

                if before_bytes is not None and before_run_id is not None and before_idx is not None:
                    dest_dir = safe_resolve_under([baselines_dir], baselines_dir / run_id)
                    dest_dir.mkdir(parents=True, exist_ok=True)
                    dest_file = safe_resolve_under([baselines_dir], dest_dir / f"{idx}{before_ext}")
                    dest_file.write_bytes(before_bytes)
                    item["has_before"] = True
                    item["before_run_id"] = before_run_id
                    item["before_index"] = before_idx

            artifacts.append(item)
        except (OSError, ValueError, SecurityError):
            continue
    return artifacts


VALID_EFFORTS = ("low", "medium", "high", "xhigh", "persistent")


def normalize_effort(effort: str | None) -> str:
    val = (effort or "medium").strip().lower()
    return val if val in VALID_EFFORTS else "medium"


def _codex_mcp_server_names() -> dict[str, str | None]:
    """Read enabled [mcp_servers.<name>] entries and optional bearer_token_env_var from ~/.codex/config.toml."""
    cfg_path = Path.home() / ".codex" / "config.toml"
    if not cfg_path.is_file():
        return {}
    servers: dict[str, str | None] = {}
    current: str | None = None
    enabled = True
    bearer_env: str | None = None

    def _flush() -> None:
        if current and enabled:
            servers[current] = bearer_env

    try:
        for raw in cfg_path.read_text(encoding="utf-8", errors="ignore").splitlines():
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            if line.startswith("[") and line.endswith("]"):
                _flush()
                section = line[1:-1].strip()
                m = re.fullmatch(r'mcp_servers\.([A-Za-z0-9_-]+|"(?:[^"]+)")', section)
                if m:
                    current = m.group(1).strip('"')
                    enabled = True
                    bearer_env = None
                else:
                    current = None
                continue
            if current is None or "=" not in line:
                continue
            k, v = [p.strip() for p in line.split("=", 1)]
            if k == "enabled":
                enabled = v.lower() != "false"
            elif k == "bearer_token_env_var":
                bearer_env = v.strip().strip('"').strip("'") or None
        _flush()
    except OSError:
        return {}
    return servers


def _codex_required_mcp_args(prompt: str, env: dict[str, str] | None = None) -> list[str]:
    """Ensure codex exec waits for requested/mentioned MCP servers instead of omitting them after ~2s."""
    configured = _codex_mcp_server_names()
    if not configured:
        return []
    low = (prompt or "").lower()
    wants_all = bool(re.search(r"\bmcp\b", low))
    source_env = env if env is not None else os.environ
    keyword_map: dict[str, tuple[str, ...]] = {
        "higgsfield": ("higgsfield", "seedance", "nano banana", "soul cinema", "kling", "virality predictor"),
        "tinyfish": ("tinyfish", "deep research", "browse", "scrape", "dataset"),
        "cua-driver": ("cua-driver", "cua", "computer use", "click", "desktop"),
    }
    args: list[str] = []
    for name, bearer_env in configured.items():
        if name in ("node_repl", "cua_repl"):
            continue
        if bearer_env and not source_env.get(bearer_env):
            continue
        hints = keyword_map.get(name, (name.lower(),))
        if wants_all or any(h in low for h in hints):
            args.extend(["-c", f"mcp_servers.{name}.required=true"])
    return args


def build_agent_command(
    agent: str,
    binary: str,
    workspace: Path,
    mode: str,
    prompt: str,
    resume_session_id: str | None = None,
    effort: str = "medium",
    env: dict[str, str] | None = None,
) -> list[str]:
    safe_mode = "execute" if mode == "execute" else "plan"
    safe_effort = normalize_effort(effort)
    full_prompt = SAFETY_PREAMBLE + prompt.strip()
    is_git = is_git_repo(workspace)

    if agent == "claude":
        perm = "acceptEdits" if safe_mode == "execute" else "plan"
        claude_effort = "high" if safe_effort in ("xhigh", "persistent") else safe_effort
        cmd = [
            binary,
            "-p",
            full_prompt,
            "--output-format",
            "stream-json",
            "--verbose",
            "--permission-mode",
            perm,
            "--effort",
            claude_effort,
        ]
        if resume_session_id:
            cmd.extend(["--resume", resume_session_id])
        return cmd
    if agent == "codex":
        plan_net_args = (
            "-c",
            "permissions.plan_net.network.enabled=true",
            "-c",
            'permissions.plan_net.filesystem={ "/" = "read" }',
            "-c",
            'default_permissions="plan_net"',
        )
        exec_sandbox_args = (
            "-c",
            'sandbox_mode="workspace-write"',
            "-c",
            "sandbox_workspace_write.network_access=true",
        )
        git_dirs = resolve_git_dirs(workspace) if is_git else []
        mcp_required_args = _codex_required_mcp_args(prompt, env=env)
        if resume_session_id:
            if safe_mode == "execute":
                resume_mode_args = [
                    *exec_sandbox_args,
                    *(["-c", f"sandbox_workspace_write.writable_roots={json.dumps(git_dirs)}"] if git_dirs else []),
                ]
            else:
                resume_mode_args = list(plan_net_args)
            cmd = [
                binary,
                "exec",
                "resume",
                *resume_mode_args,
                *mcp_required_args,
                "-c",
                'approval_policy="never"',
                "-c",
                f'model_reasoning_effort="{safe_effort}"',
                "--json",
            ]
            if not is_git:
                cmd.append("--skip-git-repo-check")
            cmd.extend([resume_session_id, full_prompt])
            return cmd
        if safe_mode == "execute":
            add_dir_args: list[str] = []
            for gd in git_dirs:
                add_dir_args.extend(["--add-dir", gd])
            mode_args = [
                "-s",
                "workspace-write",
                "-c",
                "sandbox_workspace_write.network_access=true",
                *add_dir_args,
            ]
        else:
            mode_args = list(plan_net_args)
        cmd = [
            binary,
            "exec",
            "-C",
            str(workspace),
            *mode_args,
            *mcp_required_args,
            "-c",
            'approval_policy="never"',
            "-c",
            f'model_reasoning_effort="{safe_effort}"',
            "--color",
            "never",
            "--json",
        ]
        if not is_git:
            cmd.append("--skip-git-repo-check")
        cmd.append(full_prompt)
        return cmd
    if agent == "agy":
        agy_mode = "auto" if safe_mode == "execute" else "plan"
        agy_effort = "max" if safe_effort == "persistent" else safe_effort
        cmd = [
            binary,
            "-p",
            full_prompt,
            "--mode",
            agy_mode,
            "--effort",
            agy_effort,
            "--output-format",
            "stream-json",
        ]
        if resume_session_id:
            cmd.extend(["--conversation", resume_session_id])
        return cmd
    if agent == "gemini":
        gem_mode = "auto_edit" if safe_mode == "execute" else "plan"
        cmd = [
            binary,
            "-p",
            full_prompt,
            "--skip-trust",
            "--approval-mode",
            gem_mode,
        ]
        skills_dir = Path.home() / ".agents" / "skills"
        if skills_dir.is_dir():
            cmd.extend(["--include-directories", str(skills_dir)])
        return cmd
    raise ValueError(f"Unsupported agent: {agent}")


_AGENT_ENV_CACHE: dict[str, str] = {}
_GEMINI_ENV_KEYS = ("GEMINI_API_KEY", "GOOGLE_API_KEY", "GOOGLE_GENAI_USE_VERTEXAI", "GOOGLE_GENAI_USE_GCA")
_GEMINI_NOISE_PREFIXES = (
    "Warning: Basic terminal detected",
    "Warning: 256-color support not detected",
    "Ripgrep is not available",
    "[STARTUP] Phase ",
    "[STARTUP] Cannot measure phase ",
)


def _read_env_file(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    if not path.is_file():
        return values
    try:
        for raw_line in path.read_text(encoding="utf-8", errors="ignore").splitlines():
            line = raw_line.strip()
            if not line or line.startswith("#"):
                continue
            if line.startswith("export "):
                line = line[7:].strip()
            if "=" not in line:
                continue
            key, val = line.split("=", 1)
            key = key.strip()
            val = val.strip()
            if len(val) >= 2 and val[0] == val[-1] and val[0] in ("'", '"'):
                val = val[1:-1].strip()
            if key and val:
                values[key] = val
    except OSError:
        pass
    return values


def _hydrate_shell_env(env: dict[str, str], agent: str) -> None:
    """Resolve auth env vars (like GEMINI_API_KEY, TINYFISH_API_KEY) dynamically for LaunchAgent subprocesses."""
    if agent in ("codex", "gemini", "claude") and not env.get("TINYFISH_API_KEY"):
        cached_tf = _AGENT_ENV_CACHE.get("TINYFISH_API_KEY")
        if cached_tf:
            env["TINYFISH_API_KEY"] = cached_tf
        else:
            try:
                res = subprocess.run(
                    ["/bin/zsh", "-lc", 'printf %s "${TINYFISH_API_KEY:-}"'],
                    capture_output=True,
                    text=True,
                    timeout=3.0,
                    check=False,
                )
                val = res.stdout.strip()
                if res.returncode == 0 and val:
                    _AGENT_ENV_CACHE["TINYFISH_API_KEY"] = val
                    env["TINYFISH_API_KEY"] = val
            except (subprocess.SubprocessError, OSError):
                pass
    if agent != "gemini":
        return
    if env.get("GEMINI_API_KEY") or env.get("GOOGLE_GENAI_USE_VERTEXAI") or env.get("GOOGLE_GENAI_USE_GCA"):
        return
    for key in _GEMINI_ENV_KEYS:
        cached = _AGENT_ENV_CACHE.get(key)
        if cached:
            env[key] = cached
    if env.get("GEMINI_API_KEY") or env.get("GOOGLE_API_KEY") or env.get("GOOGLE_GENAI_USE_VERTEXAI") or env.get("GOOGLE_GENAI_USE_GCA"):
        return
    file_vals = _read_env_file(Path.home() / ".config" / "operator-hub" / "gemini.env")
    for key in _GEMINI_ENV_KEYS:
        val = file_vals.get(key)
        if val:
            _AGENT_ENV_CACHE[key] = val
            env[key] = val
    if env.get("GEMINI_API_KEY") or env.get("GOOGLE_API_KEY") or env.get("GOOGLE_GENAI_USE_VERTEXAI") or env.get("GOOGLE_GENAI_USE_GCA"):
        return
    try:
        res = subprocess.run(
            ["/bin/zsh", "-lc", 'printf %s "${GEMINI_API_KEY:-}"'],
            capture_output=True,
            text=True,
            timeout=3.0,
            check=False,
        )
        val = res.stdout.strip()
        if res.returncode == 0 and val:
            _AGENT_ENV_CACHE["GEMINI_API_KEY"] = val
            env["GEMINI_API_KEY"] = val
    except (subprocess.SubprocessError, OSError):
        pass


def parse_stream_line(agent: str, raw_line: str) -> tuple[str | None, str, str | None]:
    """Return (display_kind, text, session_id_if_found). Kind is None to skip noise."""
    line = raw_line.strip()
    if not line:
        return None, "", None

    if agent in ("claude", "agy", "codex") and line.startswith("{"):
        try:
            obj = json.loads(line)
        except json.JSONDecodeError:
            return "stdout", line, None

        session_id = obj.get("session_id") or obj.get("conversation_id") or obj.get("thread_id")

        # Codex exec --json JSONL schema
        if agent == "codex":
            ev = str(obj.get("type") or "").lower()
            if ev == "thread.started":
                return "status", "[thread] session ready", session_id
            if ev == "item.started":
                item = obj.get("item") or {}
                itype = str(item.get("type") or "")
                if itype == "command_execution":
                    cmd_s = str(item.get("command") or "")[:240]
                    return "status", f"-> cmd: {cmd_s}", session_id
                return None, "", session_id
            if ev == "item.completed":
                item = obj.get("item") or {}
                itype = str(item.get("type") or "")
                if itype == "agent_message":
                    msg_text = str(item.get("text") or "").strip()
                    if msg_text:
                        return "result", msg_text, session_id
                elif itype == "file_change":
                    changes = item.get("changes") or []
                    if isinstance(changes, list) and changes:
                        paths = ", ".join(str(c.get("path", "")) for c in changes[:4] if isinstance(c, dict))
                        return "status", f"-> edit: {paths}", session_id
                elif itype == "command_execution":
                    exit_c = item.get("exit_code")
                    cmd_s = str(item.get("command") or "")[:300]
                    if exit_c not in (None, 0):
                        agg = str(item.get("aggregated_output") or "").strip()
                        tail_lines = [ln.strip() for ln in agg.splitlines() if ln.strip()][-3:]
                        detail = " | ".join(tail_lines)[:300] if tail_lines else ""
                        msg = f"cmd failed ({exit_c}): {cmd_s}" + (f"\n  {detail}" if detail else "")
                        return "stderr", msg, session_id
                return None, "", session_id
            if ev in ("turn.failed", "error"):
                err = obj.get("error") or {}
                msg = err.get("message") if isinstance(err, dict) else str(obj.get("message") or obj)
                return "stderr", str(msg)[:800], session_id
            return None, "", session_id

        # Antigravity (agy) stream-json schema: {"event":"init|step_update|result", ...}
        agy_event = str(obj.get("event") or "").lower()
        if agy_event == "init":
            return "status", "[init] session ready", session_id
        if agy_event == "step_update":
            su = obj.get("step_update") or {}
            if not session_id:
                session_id = su.get("conversation_id")
            delta = su.get("text_delta")
            if isinstance(delta, str) and delta.strip():
                return "text", delta.strip(), session_id
            step_type = str(su.get("step_type") or "")
            if step_type and step_type not in ("user_input", "agent_response"):
                state = str(su.get("state") or "").lower()
                if state in ("active", "running"):
                    return "status", f"-> {step_type}", session_id
            return None, "", session_id
        if agy_event == "result":
            res_obj = obj.get("result") or {}
            if not session_id:
                session_id = res_obj.get("conversation_id")
            resp = str(res_obj.get("response") or "").strip()
            if resp:
                return "result", resp, session_id
            return None, "", session_id

        ev_type = str(obj.get("type") or "").lower()

        if ev_type == "system":
            sub = obj.get("subtype") or "init"
            return "status", f"[{sub}] session ready", session_id

        if ev_type == "assistant":
            msg = obj.get("message") or {}
            blocks = msg.get("content") if isinstance(msg, dict) else None
            if isinstance(blocks, list):
                out_parts: list[str] = []
                for b in blocks:
                    if not isinstance(b, dict):
                        continue
                    btype = b.get("type")
                    if btype == "text" and b.get("text"):
                        out_parts.append(str(b["text"]))
                    elif btype == "tool_use":
                        tname = b.get("name", "tool")
                        inp = b.get("input") or {}
                        hint = inp.get("command") or inp.get("file_path") or inp.get("path") or inp.get("pattern") or ""
                        hint_s = str(hint)[:110]
                        out_parts.append(f"-> {tname}" + (f": {hint_s}" if hint_s else ""))
                joined = "\n".join(out_parts).strip()
                if joined:
                    return "text", joined, session_id
            return None, "", session_id

        if ev_type == "result":
            res_text = str(obj.get("result") or "").strip()
            if res_text:
                return "result", res_text, session_id
            return None, "", session_id

        # Generic JSON event fallback (agy delta/message/content)
        for key in ("delta", "text", "result", "content", "message"):
            val = obj.get(key)
            if isinstance(val, str) and val.strip():
                return "text", val.strip(), session_id
            if isinstance(val, dict) and isinstance(val.get("text"), str) and val["text"].strip():
                return "text", val["text"].strip(), session_id
        return None, "", session_id

    if agent == "gemini" and any(line.startswith(pfx) for pfx in _GEMINI_NOISE_PREFIXES):
        return None, "", None

    return "stdout", raw_line.rstrip("\n"), None


def _git_status_summary(workspace: Path) -> str:
    if not (workspace / ".git").exists():
        return ""
    try:
        res = subprocess.run(
            ["git", "-C", str(workspace), "status", "--short"],
            capture_output=True,
            text=True,
            timeout=3.0,
            check=False,
        )
        return res.stdout.strip()[:2500] if res.returncode == 0 else ""
    except (subprocess.SubprocessError, OSError):
        return ""


class AgentRunner:
    def __init__(
        self,
        settings: Settings,
        db: OperatorDB,
        notifier: Any = None,
        ios_deployer: Any = None,
    ) -> None:
        self.settings = settings
        self.db = db
        self.notifier = notifier
        self.ios_deployer = ios_deployer
        self.baselines_dir = (settings.db_path.parent / "run_baselines").resolve()
        self.baselines_dir.mkdir(parents=True, exist_ok=True)
        self._procs: dict[str, asyncio.subprocess.Process] = {}
        self._tasks: dict[str, asyncio.Task[None]] = {}
        self._subscribers: dict[str, set[asyncio.Queue[dict[str, Any]]]] = defaultdict(set)
        self._stopped_ids: set[str] = set()
        self._approval_events: dict[str, asyncio.Event] = {}
        self._approval_run_map: dict[str, str] = {}

    def set_notifier(self, notifier: Any) -> None:
        self.notifier = notifier

    def set_ios_deployer(self, ios_deployer: Any) -> None:
        self.ios_deployer = ios_deployer

    def active_count(self) -> int:
        return sum(1 for t in self._tasks.values() if not t.done())

    def resolve_workspace(self, workspace: str | None) -> Path:
        if not workspace or workspace.strip().lower() in ("scratch", "default"):
            return self.settings.scratch_dir.resolve()
        raw = workspace.strip()
        # Allow short repo name under ~/dev
        candidate = Path(raw).expanduser()
        if not candidate.is_absolute():
            candidate = Path.home() / "dev" / raw
        roots = (*self.settings.allowed_roots, self.settings.scratch_dir.resolve())
        resolved = safe_resolve_under(roots, candidate)
        if not resolved.exists() or not resolved.is_dir():
            raise SecurityError(f"Workspace does not exist: {resolved}")
        return resolved

    def _emit(self, run_id: str, seq: int, kind: str, text: str) -> None:
        ev = self.db.append_run_event(run_id, seq, kind, text)
        for q in list(self._subscribers.get(run_id, ())):
            try:
                q.put_nowait(ev)
            except asyncio.QueueFull:
                pass

    def _notify_done(self, run_id: str, status: str) -> None:
        sentinel = {"seq": -1, "kind": "__done__", "text": status, "created_at": utc_now_iso()}
        for q in list(self._subscribers.get(run_id, ())):
            try:
                q.put_nowait(sentinel)
            except asyncio.QueueFull:
                pass

    async def _emit_notification(self, event_type: str, payload: dict[str, Any]) -> None:
        if not self.notifier:
            return
        try:
            fn = getattr(self.notifier, "emit_event", None) or getattr(self.notifier, "emit", None)
            if fn:
                res = fn(event_type, payload)
                if asyncio.iscoroutine(res):
                    await res
        except Exception:
            pass

    async def create_manual_approval(
        self,
        run_id: str,
        risk_category: str,
        title: str,
        command_preview: str,
    ) -> dict[str, Any]:
        if risk_category not in ("push", "delete", "deploy", "migration"):
            raise ValueError("risk_category must be one of: push, delete, deploy, migration.")
        approval_id = uuid.uuid4().hex[:12]
        row = self.db.create_approval(approval_id, run_id, risk_category, title, command_preview)
        ev = asyncio.Event()
        self._approval_events[approval_id] = ev
        self._approval_run_map[approval_id] = run_id
        await self._emit_notification(
            "approval_required",
            {
                "approval_id": approval_id,
                "run_id": run_id,
                "risk_category": risk_category,
                "title": title,
                "command_preview": command_preview[:400],
            },
        )
        return row

    async def request_approval(
        self,
        run_id: str,
        risk_category: str,
        title: str,
        command_preview: str,
        timeout_seconds: float = 900.0,
    ) -> str:
        approval_id = uuid.uuid4().hex[:12]
        self.db.create_approval(approval_id, run_id, risk_category, title, command_preview)
        ev = asyncio.Event()
        self._approval_events[approval_id] = ev
        self._approval_run_map[approval_id] = run_id
        await self._emit_notification(
            "approval_required",
            {
                "approval_id": approval_id,
                "run_id": run_id,
                "risk_category": risk_category,
                "title": title,
                "command_preview": command_preview[:400],
            },
        )
        try:
            await asyncio.wait_for(ev.wait(), timeout=timeout_seconds)
        except asyncio.TimeoutError:
            self.db.decide_approval(approval_id, "expired")
            await self._emit_notification(
                "approval_resolved",
                {"approval_id": approval_id, "run_id": run_id, "decision": "expired"},
            )
            return "expired"
        finally:
            self._approval_events.pop(approval_id, None)
            self._approval_run_map.pop(approval_id, None)

        row = self.db.get_approval(approval_id)
        return str(row["status"]) if row else "denied"

    async def decide_approval(self, approval_id: str, decision: str) -> dict[str, Any] | None:
        norm = (decision or "").strip().lower()
        if norm in ("allow", "allowed"):
            target_status = "allowed"
        elif norm in ("deny", "denied"):
            target_status = "denied"
        else:
            raise ValueError("Decision must be 'allow' or 'deny'.")
        row = self.db.decide_approval(approval_id, target_status)
        if not row:
            return None
        ev = self._approval_events.pop(approval_id, None)
        self._approval_run_map.pop(approval_id, None)
        if ev:
            ev.set()
        await self._emit_notification(
            "approval_resolved",
            {
                "approval_id": approval_id,
                "run_id": row["run_id"],
                "decision": row["status"],
            },
        )
        return row

    async def start_run(
        self,
        agent: str,
        prompt: str,
        workspace: str | None = None,
        mode: str = "plan",
        parent_run_id: str | None = None,
        effort: str = "medium",
        reference_run_id: str | None = None,
        auto_deploy: bool = False,
        require_approval_for_risky: bool = False,
        image_base64: str | None = None,
        annotations: list[dict[str, Any]] | None = None,
        review_of_run_id: str | None = None,
        handoff_from_run_id: str | None = None,
    ) -> dict[str, Any]:
        agent = agent.strip().lower()
        if agent not in ("claude", "codex", "agy", "gemini"):
            raise ValueError("Agent must be one of: claude, codex, agy, gemini.")
        binary = resolve_binary(agent)
        if not binary:
            raise RuntimeError(f"CLI binary '{agent}' is not installed on this Mac.")
        ws = self.resolve_workspace(workspace)
        run_id = uuid.uuid4().hex[:12]
        repo_name = "scratch" if ws == self.settings.scratch_dir.resolve() else ws.name
        safe_mode = "execute" if mode == "execute" else "plan"
        safe_effort = normalize_effort(effort)

        root_run_id = run_id
        resume_session_id: str | None = None
        effective_prompt = prompt.strip()

        base_workspace: str | None = None
        worktree_path: str | None = None
        worktree_branch: str | None = None
        is_worktree = 0

        if parent_run_id:
            parent = self.db.get_run(parent_run_id)
            if parent:
                root_run_id = self.db.get_run_root_id(parent_run_id)
                chain = self.db.get_run_chain(parent_run_id)
                # Preserve existing isolated worktree across followups / handoffs
                p_wt = parent.get("worktree_path")
                if p_wt and Path(str(p_wt)).is_dir():
                    ws = Path(str(p_wt)).resolve()
                    base_workspace = parent.get("base_workspace")
                    worktree_path = str(ws)
                    worktree_branch = parent.get("worktree_branch")
                    is_worktree = 1
                    if base_workspace:
                        repo_name = Path(str(base_workspace)).name
                    elif parent.get("repo_name"):
                        repo_name = str(parent["repo_name"])
                elif parent.get("base_workspace"):
                    base_workspace = parent.get("base_workspace")
                    repo_name = Path(str(base_workspace)).name

                # Prefer native session resume if latest turn in same agent has a real session_id
                if parent.get("agent") == agent and parent.get("session_id") and not handoff_from_run_id:
                    resume_session_id = str(parent["session_id"])
                    if parent.get("mode") != safe_mode:
                        mode_note = (
                            "[Mode switched to EXECUTE — you may now edit files and run commands inside this workspace.]\n\n"
                            if safe_mode == "execute"
                            else "[Mode switched to PLAN — read-only inspection and planning only.]\n\n"
                        )
                        effective_prompt = mode_note + prompt.strip()
                elif not handoff_from_run_id:
                    # Replay full multi-turn conversation history when resuming older runs without session_id
                    history_blocks: list[str] = []
                    for idx, turn in enumerate(chain[-6:], start=1):
                        turn_mode = str(turn.get("mode") or "plan").upper()
                        t_prompt = str(turn.get("prompt") or "")[:1200]
                        t_out = str(turn.get("output") or "")[-2200:]
                        history_blocks.append(f"Turn {idx} [{turn_mode}] User: {t_prompt}\nAssistant: {t_out}")
                    effective_prompt = (
                        "[Full prior conversation history]\n"
                        + "\n\n".join(history_blocks)
                        + f"\n\n[Current turn mode: {safe_mode.upper()}]\n"
                        + f"Follow-up request:\n{prompt.strip()}"
                    )
        else:
            # R7: Automatic isolated Git worktree ONLY when >=1 OTHER active execute run targets the same repo
            if safe_mode == "execute" and not review_of_run_id:
                base_ws = ws.resolve()
                if (
                    base_ws != self.settings.scratch_dir.resolve()
                    and is_git_repo(base_ws)
                    and has_git_head(base_ws)
                ):
                    other_active = self.db.count_other_active_execute_runs(
                        str(base_ws),
                        exclude_root_run_id=root_run_id,
                    )
                    if other_active >= 1:
                        wt = await asyncio.to_thread(create_worktree, base_ws, self.settings.scratch_dir, run_id)
                        ws = Path(wt["worktree_path"]).resolve()
                        base_workspace = wt["base_workspace"]
                        worktree_path = wt["worktree_path"]
                        worktree_branch = wt["worktree_branch"]
                        is_worktree = 1
                        repo_name = base_ws.name

        if reference_run_id:
            ref = self.db.get_run(reference_run_id)
            if ref and (ref.get("output") or "").strip():
                ref_out = str(ref["output"]).strip()[:6000]
                ref_prompt = str(ref.get("prompt") or "").strip()[:800]
                effective_prompt = (
                    f"[Referenced plan from run {reference_run_id} ({ref.get('mode', 'plan').upper()})]\n"
                    f"Original request: {ref_prompt}\n"
                    f"Plan/output to implement:\n{ref_out}\n\n"
                    f"---\n{effective_prompt}"
                )

        if image_base64 or annotations:
            _saved_ann, ann_note = await asyncio.to_thread(
                save_visual_annotation,
                ws,
                run_id,
                image_base64,
                annotations,
            )
            if ann_note:
                effective_prompt = f"{ann_note}\n\n---\n{effective_prompt}"

        run_row = self.db.create_run(
            run_id=run_id,
            agent=agent,
            mode=safe_mode,
            workspace=str(ws),
            repo_name=repo_name,
            prompt=prompt.strip(),
            parent_run_id=parent_run_id,
            root_run_id=root_run_id,
            effort=safe_effort,
            base_workspace=base_workspace,
            worktree_path=worktree_path,
            worktree_branch=worktree_branch,
            is_worktree=is_worktree,
            auto_deploy=1 if auto_deploy else 0,
            review_of_run_id=review_of_run_id,
            handoff_from_run_id=handoff_from_run_id,
        )
        probe_env = os.environ.copy()
        _hydrate_shell_env(probe_env, agent)
        cmd = build_agent_command(
            agent,
            binary,
            ws,
            safe_mode,
            effective_prompt,
            resume_session_id=resume_session_id,
            effort=safe_effort,
            env=probe_env,
        )
        task = asyncio.create_task(
            self._execute(
                run_id,
                agent,
                ws,
                cmd,
                resume_session_id,
                safe_mode=safe_mode,
                repo_name=repo_name,
                raw_prompt=prompt.strip(),
                auto_deploy=bool(auto_deploy),
                require_approval_for_risky=bool(require_approval_for_risky),
            )
        )
        self._tasks[run_id] = task
        return run_row

    def _resolve_run_active_workspace(self, run: dict[str, Any]) -> str:
        wt = run.get("worktree_path")
        if wt and Path(str(wt)).is_dir():
            return str(wt)
        ws = run.get("workspace")
        if ws and Path(str(ws)).is_dir():
            return str(ws)
        base_ws = run.get("base_workspace")
        if base_ws and Path(str(base_ws)).is_dir():
            return str(base_ws)
        return str(ws or self.settings.scratch_dir.resolve())

    async def followup_run(
        self,
        run_id: str,
        prompt: str,
        mode: str | None = None,
        effort: str | None = None,
        reference_run_id: str | None = None,
        image_base64: str | None = None,
        annotations: list[dict[str, Any]] | None = None,
        auto_deploy: bool = False,
        require_approval_for_risky: bool = False,
    ) -> dict[str, Any]:
        parent = self.db.get_run(run_id)
        if not parent:
            raise ValueError("Parent run not found")
        target_ws = self._resolve_run_active_workspace(parent)
        return await self.start_run(
            agent=parent["agent"],
            prompt=prompt,
            workspace=target_ws,
            mode=mode or parent["mode"],
            parent_run_id=run_id,
            effort=effort or parent.get("effort") or "medium",
            reference_run_id=reference_run_id,
            auto_deploy=auto_deploy,
            require_approval_for_risky=require_approval_for_risky,
            image_base64=image_base64,
            annotations=annotations,
        )

    async def review_run(
        self,
        run_id: str,
        target_agent: str | None = None,
        effort: str = "medium",
    ) -> dict[str, Any]:
        orig = self.db.get_run(run_id)
        if not orig:
            raise ValueError("Run not found")

        chosen_agent = (target_agent or "").strip().lower()
        if not chosen_agent:
            candidates = [a for a in ("claude", "codex", "gemini", "agy") if a != orig["agent"] and resolve_binary(a)]
            chosen_agent = candidates[0] if candidates else orig["agent"]

        raw_ws = self._resolve_run_active_workspace(orig)
        ws = self.resolve_workspace(raw_ws)
        git_state = await asyncio.to_thread(get_repo_git_state, ws)

        files_s = "\n".join(git_state.get("files") or [])[:1500] or "(no dirty files)"
        diff_s = str(git_state.get("diff_excerpt") or "")[:6000] or "(no uncommitted diff)"
        orig_out = str(orig.get("output") or orig.get("summary") or "")[-2500:]
        review_prompt = (
            f"Perform a concise, read-only code & diff review of work done by {orig['agent']} (run {run_id}).\n"
            f"Original task: {str(orig.get('prompt') or '')[:800]}\n\n"
            f"Agent summary/output:\n{orig_out}\n\n"
            f"Changed files:\n{files_s}\n\n"
            f"Git diff excerpt:\n{diff_s}\n\n"
            "List any bugs, edge cases, security issues, missing tests, or regressions concisely."
        )
        return await self.start_run(
            agent=chosen_agent,
            prompt=review_prompt,
            workspace=str(ws),
            mode="plan",
            effort=effort,
            review_of_run_id=run_id,
        )

    async def handoff_run(
        self,
        run_id: str,
        target_agent: str,
        prompt: str | None = None,
        mode: str | None = None,
        effort: str | None = None,
    ) -> dict[str, Any]:
        orig = self.db.get_run(run_id)
        if not orig:
            raise ValueError("Run not found")

        chosen_agent = (target_agent or "").strip().lower()
        if chosen_agent not in ("claude", "codex", "agy", "gemini"):
            raise ValueError("Agent must be one of: claude, codex, agy, gemini.")

        raw_ws = self._resolve_run_active_workspace(orig)
        ws = self.resolve_workspace(raw_ws)
        chain = self.db.get_run_chain(run_id)
        git_state = await asyncio.to_thread(get_repo_git_state, ws)

        history_blocks: list[str] = []
        for idx, turn in enumerate(chain[-6:], start=1):
            t_mode = str(turn.get("mode") or "plan").upper()
            t_prompt = str(turn.get("prompt") or "")[:900]
            t_out = str(turn.get("output") or turn.get("summary") or "")[-1800:]
            history_blocks.append(f"Turn {idx} ({turn.get('agent')}, {t_mode}): {t_prompt}\nResult: {t_out}")

        diff_s = str(git_state.get("diff_excerpt") or "")[:4000]
        extra = (prompt or "").strip() or "Continue and complete the remaining work cleanly."
        handoff_prompt = (
            f"[Quota / Context Handoff from {orig['agent']} (run {run_id})]\n"
            + "\n\n".join(history_blocks)
            + (f"\n\n[Current workspace diff excerpt]\n{diff_s}" if diff_s else "")
            + f"\n\n[Next instruction]\n{extra}"
        )
        return await self.start_run(
            agent=chosen_agent,
            prompt=handoff_prompt,
            workspace=str(ws),
            mode=mode or orig.get("mode") or "execute",
            parent_run_id=run_id,
            effort=effort or orig.get("effort") or "medium",
            handoff_from_run_id=run_id,
        )

    async def _execute(
        self,
        run_id: str,
        agent: str,
        ws: Path,
        cmd: list[str],
        initial_session_id: str | None = None,
        *,
        safe_mode: str = "plan",
        repo_name: str = "",
        raw_prompt: str = "",
        auto_deploy: bool = False,
        require_approval_for_risky: bool = False,
    ) -> None:
        seq = 0
        collected: list[str] = []
        final_result = ""
        session_id: str | None = initial_session_id
        env = os.environ.copy()
        env["PATH"] = FULL_PATH + ":" + env.get("PATH", "")
        env["NO_COLOR"] = "1"
        env["TERM"] = "dumb"
        _hydrate_shell_env(env, agent)

        seq += 1
        self._emit(run_id, seq, "status", f"Started {agent} in {repo_name or ws.name}")
        await self._emit_notification(
            "run_started",
            {"run_id": run_id, "agent": agent, "repo_name": repo_name or ws.name, "mode": safe_mode},
        )

        # R2: Deadlock-free risky step approval gate
        if require_approval_for_risky and safe_mode == "execute":
            risky = detect_risky_intent(raw_prompt)
            if risky:
                cat, title = risky
                seq += 1
                self._emit(run_id, seq, "status", f"Waiting for approval ({cat}: {title})…")
                decision = await self.request_approval(run_id, cat, title, raw_prompt[:400])
                if decision != "allowed":
                    status = "stopped" if (run_id in self._stopped_ids or decision == "expired") else "failed"
                    err_msg = f"Action {decision}: {title}"
                    self.db.update_run(
                        run_id,
                        status=status,
                        error=err_msg,
                        summary=err_msg,
                        finished_at=utc_now_iso(),
                    )
                    seq += 1
                    self._emit(run_id, seq, "status", f"Run {status} ({err_msg})")
                    await self._emit_notification(
                        "run_completed",
                        {
                            "run_id": run_id,
                            "agent": agent,
                            "repo_name": repo_name or ws.name,
                            "status": status,
                            "summary": err_msg,
                            "screenshot_count": 0,
                            "dirty_count": 0,
                        },
                    )
                    self._notify_done(run_id, status)
                    self._stopped_ids.discard(run_id)
                    self._tasks.pop(run_id, None)
                    return

        before_images = await asyncio.to_thread(snapshot_workspace_images, ws)
        baselines = await asyncio.to_thread(capture_preview_baselines, ws)

        try:
            proc = await asyncio.create_subprocess_exec(
                *cmd,
                cwd=str(ws),
                env=env,
                stdin=asyncio.subprocess.DEVNULL,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE,
                start_new_session=True,
                limit=2 * 1024 * 1024,
            )
            self._procs[run_id] = proc

            async def drain_stream(stream: asyncio.StreamReader | None, is_stderr: bool) -> None:
                nonlocal seq, final_result, session_id
                if stream is None:
                    return
                while True:
                    raw = await stream.readline()
                    if not raw:
                        break
                    decoded = raw.decode("utf-8", errors="replace")
                    if is_stderr:
                        clean = decoded.strip()
                        if clean.lower().startswith("session id:") and not session_id:
                            session_id = clean.split(":", 1)[1].strip()
                        if agent == "gemini" and any(clean.startswith(pfx) for pfx in _GEMINI_NOISE_PREFIXES):
                            continue
                        if clean and not clean.startswith("Reading additional input from stdin"):
                            seq += 1
                            self._emit(run_id, seq, "stderr", clean[:1500])
                        continue
                    kind, text, sid = parse_stream_line(agent, decoded)
                    if sid and not session_id:
                        session_id = sid
                    if kind is None or not text:
                        continue
                    seq += 1
                    self._emit(run_id, seq, kind, text[:4000])
                    if kind == "result":
                        final_result = text
                    elif kind in ("text", "stdout"):
                        collected.append(text)

            await asyncio.gather(
                drain_stream(proc.stdout, False),
                drain_stream(proc.stderr, True),
            )
            exit_code = await proc.wait()

            output_text = (final_result or "\n".join(collected)).strip()
            summary = output_text.splitlines()[0][:180] if output_text else f"Finished with exit code {exit_code}"
            git_stat = await asyncio.to_thread(_git_status_summary, ws)
            prior_runs = self.db.get_run_chain(run_id)
            artifacts = await asyncio.to_thread(
                collect_run_artifacts,
                ws,
                before_images,
                output_text,
                run_id=run_id,
                baselines=baselines,
                baselines_dir=self.baselines_dir,
                prior_runs=prior_runs,
            )

            if run_id in self._stopped_ids:
                status = "stopped"
            else:
                status = "completed" if exit_code == 0 else "failed"

            deploy_build_id: str | None = None
            if status == "completed" and safe_mode == "execute" and auto_deploy and self.ios_deployer:
                is_mobile, _platform = await asyncio.to_thread(detect_mobile_platform, ws)
                if is_mobile:
                    try:
                        bjob = await self.ios_deployer.start_install(ws, run_id=run_id)
                        deploy_build_id = str(bjob.get("id") or "") or None
                    except Exception as exc:
                        seq += 1
                        self._emit(run_id, seq, "stderr", f"Auto-deploy skipped: {str(exc)[:200]}")

            self.db.update_run(
                run_id,
                status=status,
                exit_code=exit_code,
                output=output_text[:40000],
                summary=summary,
                git_status=git_stat,
                session_id=session_id,
                artifacts_json=json.dumps(artifacts),
                deploy_build_id=deploy_build_id,
                finished_at=utc_now_iso(),
            )
            seq += 1
            self._emit(run_id, seq, "status", f"Run {status} (exit {exit_code})")
            dirty_count = len([ln for ln in git_stat.splitlines() if ln.strip()])
            await self._emit_notification(
                "run_completed",
                {
                    "run_id": run_id,
                    "agent": agent,
                    "repo_name": repo_name or ws.name,
                    "status": status,
                    "summary": summary,
                    "screenshot_count": len(artifacts),
                    "dirty_count": dirty_count,
                    "deploy_build_id": deploy_build_id,
                },
            )
            self._notify_done(run_id, status)
        except Exception as exc:
            self.db.update_run(
                run_id,
                status="failed",
                error=str(exc)[:1000],
                summary=f"Error: {str(exc)[:140]}",
                finished_at=utc_now_iso(),
            )
            seq += 1
            self._emit(run_id, seq, "stderr", str(exc)[:1000])
            await self._emit_notification(
                "run_completed",
                {
                    "run_id": run_id,
                    "agent": agent,
                    "repo_name": repo_name or ws.name,
                    "status": "failed",
                    "summary": f"Error: {str(exc)[:140]}",
                    "screenshot_count": 0,
                    "dirty_count": 0,
                },
            )
            self._notify_done(run_id, "failed")
        finally:
            self._procs.pop(run_id, None)
            self._stopped_ids.discard(run_id)
            self._tasks.pop(run_id, None)

    async def stop_run(self, run_id: str) -> bool:
        self._stopped_ids.add(run_id)
        # Unblock any pending approval event immediately so the run never deadlocks
        expired = self.db.expire_run_approvals(run_id)
        unblocked = False
        for exp_row in expired:
            exp_id = str(exp_row.get("id") or "")
            if exp_id:
                self._approval_run_map.pop(exp_id, None)
                ev = self._approval_events.pop(exp_id, None)
                if ev:
                    ev.set()
                    unblocked = True
        for aid, mapped_run in list(self._approval_run_map.items()):
            if mapped_run == run_id:
                self._approval_run_map.pop(aid, None)
                ev = self._approval_events.pop(aid, None)
                if ev:
                    ev.set()
                    unblocked = True

        proc = self._procs.get(run_id)
        if not proc or proc.returncode is not None:
            task = self._tasks.get(run_id)
            return bool(expired or unblocked or (task and not task.done()))
        try:
            os.killpg(proc.pid, signal.SIGTERM)
        except ProcessLookupError:
            return True
        try:
            await asyncio.wait_for(proc.wait(), timeout=3.0)
        except asyncio.TimeoutError:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        return True

    def subscribe(self, run_id: str) -> asyncio.Queue[dict[str, Any]]:
        q: asyncio.Queue[dict[str, Any]] = asyncio.Queue(maxsize=256)
        self._subscribers[run_id].add(q)
        return q

    def unsubscribe(self, run_id: str, q: asyncio.Queue[dict[str, Any]]) -> None:
        subs = self._subscribers.get(run_id)
        if subs:
            subs.discard(q)
            if not subs:
                self._subscribers.pop(run_id, None)

    async def shutdown(self) -> None:
        # Unblock all waiting approvals cleanly before stopping processes
        for aid, rid in list(self._approval_run_map.items()):
            self.db.expire_run_approvals(rid)
            self._approval_run_map.pop(aid, None)
            ev = self._approval_events.pop(aid, None)
            if ev:
                ev.set()
        for run_id in list(self._procs.keys()):
            await self.stop_run(run_id)
        if self._tasks:
            await asyncio.gather(*self._tasks.values(), return_exceptions=True)
