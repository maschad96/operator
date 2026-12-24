from __future__ import annotations

import asyncio
import json
import os
import re
import signal
import subprocess
import uuid
from collections import defaultdict
from pathlib import Path
from typing import Any

from .config import Settings
from .db import OperatorDB, utc_now_iso
from .security import SecurityError, safe_resolve_under
from .system import FULL_PATH, resolve_binary

SAFETY_PREAMBLE = (
    "[OPERATOR SAFETY RULES — ALWAYS OBEY]\n"
    "1. NEVER delete, move, or overwrite any user photos, videos, or media library files.\n"
    "2. Do NOT run destructive commands (rm -rf outside task temp files, git push --force, DB drops, billing/deploy mutations) without explicit confirmation.\n"
    "3. Never expose secrets, API keys, or bearer tokens in replies.\n"
    "4. Keep the final answer crisp, concrete, and formatted for fast mobile reading.\n"
    "5. If you make visual/UI/TUI/chart changes in execute mode, capture and save a clean preview screenshot (.png/.jpg/.webp) for EVERY distinct visual feature, screen, modal, or state you built or changed (not just one summary shot) inside the workspace (e.g. docs/images/ or previews/), and list all relative paths in your reply.\n"
    "6. When committing changes, use short lowercase Conventional Commits (e.g. feat: ..., fix: ..., chore: ..., refactor: ..., docs: ...). Never amend or force-push unless explicitly asked.\n"
    "---\n\n"
)

_IMAGE_EXTS = {".png", ".jpg", ".jpeg", ".webp"}
_SKIP_IMG_DIRS = {".git", "node_modules", ".venv", "venv", "__pycache__", ".cache", ".next", "Pods"}
_IMG_REF_RE = re.compile(r"([A-Za-z0-9_./-]+\.(?:png|jpg|jpeg|webp))", re.IGNORECASE)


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
                if p.suffix.lower() not in _IMAGE_EXTS:
                    continue
                try:
                    st = p.stat()
                    if 0 < st.st_size <= 15 * 1024 * 1024:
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
        if candidate.is_file() and candidate.suffix.lower() in _IMAGE_EXTS:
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
        if prev is None or mtime > prev + 0.01:
            changed.append((mtime, Path(path_str)))
    changed.sort(key=lambda item: item[0], reverse=True)
    for _, p in changed:
        key = str(p)
        if key not in seen:
            seen.add(key)
            chosen.append(p)

    artifacts: list[dict[str, Any]] = []
    for idx, p in enumerate(chosen[:limit]):
        try:
            st = p.stat()
            if st.st_size <= 0 or st.st_size > 15 * 1024 * 1024:
                continue
            rel = str(p.relative_to(ws_resolved))
            artifacts.append(
                {
                    "index": idx,
                    "name": p.name,
                    "path": rel,
                    "size_bytes": int(st.st_size),
                    "ext": p.suffix.lower().lstrip("."),
                }
            )
        except (OSError, ValueError):
            continue
    return artifacts


VALID_EFFORTS = ("low", "medium", "high", "xhigh", "persistent")


def normalize_effort(effort: str | None) -> str:
    val = (effort or "medium").strip().lower()
    return val if val in VALID_EFFORTS else "medium"


def build_agent_command(
    agent: str,
    binary: str,
    workspace: Path,
    mode: str,
    prompt: str,
    resume_session_id: str | None = None,
    effort: str = "medium",
) -> list[str]:
    safe_mode = "execute" if mode == "execute" else "plan"
    safe_effort = normalize_effort(effort)
    full_prompt = SAFETY_PREAMBLE + prompt.strip()
    is_git = (workspace / ".git").exists()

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
        git_dir = str((workspace / ".git").resolve())
        if resume_session_id:
            if safe_mode == "execute":
                resume_mode_args = [
                    *exec_sandbox_args,
                    *(["-c", f"sandbox_workspace_write.writable_roots={json.dumps([git_dir])}"] if is_git else []),
                ]
            else:
                resume_mode_args = list(plan_net_args)
            cmd = [
                binary,
                "exec",
                "resume",
                *resume_mode_args,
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
            mode_args = [
                "-s",
                "workspace-write",
                "-c",
                "sandbox_workspace_write.network_access=true",
                *(["--add-dir", git_dir] if is_git else []),
            ]
        else:
            mode_args = list(plan_net_args)
        cmd = [
            binary,
            "exec",
            "-C",
            str(workspace),
            *mode_args,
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
        return [
            binary,
            "-p",
            full_prompt,
            "--skip-trust",
            "--approval-mode",
            gem_mode,
        ]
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
    """Resolve auth env vars (like GEMINI_API_KEY) dynamically for LaunchAgent subprocesses."""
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
                    cmd_s = str(item.get("command") or "")[:120]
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
                    cmd_s = str(item.get("command") or "")[:100]
                    if exit_c not in (None, 0):
                        return "stderr", f"cmd failed ({exit_c}): {cmd_s}", session_id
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
    def __init__(self, settings: Settings, db: OperatorDB) -> None:
        self.settings = settings
        self.db = db
        self._procs: dict[str, asyncio.subprocess.Process] = {}
        self._tasks: dict[str, asyncio.Task[None]] = {}
        self._subscribers: dict[str, set[asyncio.Queue[dict[str, Any]]]] = defaultdict(set)
        self._stopped_ids: set[str] = set()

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
        resolved = safe_resolve_under(self.settings.allowed_roots, candidate)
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

    async def start_run(
        self,
        agent: str,
        prompt: str,
        workspace: str | None = None,
        mode: str = "plan",
        parent_run_id: str | None = None,
        effort: str = "medium",
        reference_run_id: str | None = None,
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

        if parent_run_id:
            parent = self.db.get_run(parent_run_id)
            if parent:
                root_run_id = self.db.get_run_root_id(parent_run_id)
                chain = self.db.get_run_chain(parent_run_id)
                # Prefer native session resume if latest turn in same agent has a real session_id
                if parent.get("agent") == agent and parent.get("session_id"):
                    resume_session_id = str(parent["session_id"])
                    if parent.get("mode") != safe_mode:
                        mode_note = (
                            "[Mode switched to EXECUTE — you may now edit files and run commands inside this workspace.]\n\n"
                            if safe_mode == "execute"
                            else "[Mode switched to PLAN — read-only inspection and planning only.]\n\n"
                        )
                        effective_prompt = mode_note + prompt.strip()
                else:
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
        )
        cmd = build_agent_command(
            agent,
            binary,
            ws,
            safe_mode,
            effective_prompt,
            resume_session_id=resume_session_id,
            effort=safe_effort,
        )
        task = asyncio.create_task(self._execute(run_id, agent, ws, cmd, resume_session_id))
        self._tasks[run_id] = task
        return run_row

    async def _execute(
        self,
        run_id: str,
        agent: str,
        ws: Path,
        cmd: list[str],
        initial_session_id: str | None = None,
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
        self._emit(run_id, seq, "status", f"Started {agent} in {ws.name}")
        before_images = await asyncio.to_thread(snapshot_workspace_images, ws)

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
            artifacts = await asyncio.to_thread(collect_run_artifacts, ws, before_images, output_text)

            if run_id in self._stopped_ids:
                status = "stopped"
            else:
                status = "completed" if exit_code == 0 else "failed"

            self.db.update_run(
                run_id,
                status=status,
                exit_code=exit_code,
                output=output_text[:40000],
                summary=summary,
                git_status=git_stat,
                session_id=session_id,
                artifacts_json=json.dumps(artifacts),
                finished_at=utc_now_iso(),
            )
            seq += 1
            self._emit(run_id, seq, "status", f"Run {status} (exit {exit_code})")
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
            self._notify_done(run_id, "failed")
        finally:
            self._procs.pop(run_id, None)
            self._stopped_ids.discard(run_id)
            self._tasks.pop(run_id, None)

    async def stop_run(self, run_id: str) -> bool:
        proc = self._procs.get(run_id)
        if not proc or proc.returncode is not None:
            return False
        self._stopped_ids.add(run_id)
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
        for run_id in list(self._procs.keys()):
            await self.stop_run(run_id)
        if self._tasks:
            await asyncio.gather(*self._tasks.values(), return_exceptions=True)
