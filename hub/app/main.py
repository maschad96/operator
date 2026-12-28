from __future__ import annotations

import asyncio
import json
import logging
import time
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any, Literal

import httpx
from fastapi import Depends, FastAPI, HTTPException, Query, Request, status
from fastapi.responses import FileResponse, JSONResponse, Response, StreamingResponse
from pydantic import BaseModel, Field

from .agents import AgentRunner, get_artifact_before_path
from .brain import PLAYBOOKS, list_models, run_brain_sync, stream_brain
from .config import Settings, load_settings
from .db import OperatorDB
from .git_ops import commit_workspace, draft_commit_message, get_repo_git_state
from .ios_deploy import IOSDeployManager
from .modules_engine import execute_module_action, list_modules, query_module
from .notifications import NotificationService
from .preview import PreviewManager, hash_preview_token
from .projects import create_project, scan_projects
from .security import SecurityError, SlidingWindowRateLimiter, fetch_url_text, safe_resolve_under, verify_bearer_token
from .system import collect_pulse
from .usage import fetch_usage_limits
from .vault import capture_to_inbox, search_vault
from .voice_router import route_voice
from .worktrees import get_worktree_info, merge_worktree, remove_worktree

logger = logging.getLogger("operator_hub")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")


class ChatMessage(BaseModel):
    role: Literal["user", "assistant"]
    content: str = Field(min_length=1, max_length=24000)


class BrainRequest(BaseModel):
    messages: list[ChatMessage] = Field(min_length=1, max_length=40)
    model: str = Field(default="auto", max_length=120)
    playbook: str = Field(default="general", max_length=40)
    effort: Literal["low", "medium", "high", "xhigh", "persistent"] = "medium"
    use_vault: bool = True
    url: str | None = Field(default=None, max_length=2048)
    image_base64: str | None = Field(default=None, max_length=10_000_000)
    thread_id: str | None = Field(default=None, max_length=64)


class BrainSyncRequest(BaseModel):
    prompt: str = Field(min_length=1, max_length=16000)
    model: str = Field(default="auto", max_length=120)
    playbook: str = Field(default="general", max_length=40)
    effort: Literal["low", "medium", "high", "xhigh", "persistent"] = "medium"
    use_vault: bool = True
    url: str | None = Field(default=None, max_length=2048)
    image_base64: str | None = Field(default=None, max_length=10_000_000)


class AnnotationPin(BaseModel):
    id: str | None = Field(default=None, max_length=64)
    x: float = Field(default=0.0, ge=0.0, le=1.0)
    y: float = Field(default=0.0, ge=0.0, le=1.0)
    label: str | None = Field(default=None, max_length=120)
    note: str | None = Field(default=None, max_length=1000)


class AgentRunRequest(BaseModel):
    agent: Literal["claude", "codex", "agy", "gemini"] = "codex"
    prompt: str = Field(min_length=1, max_length=20000)
    workspace: str | None = Field(default="scratch", max_length=512)
    mode: Literal["plan", "execute"] = "plan"
    effort: Literal["low", "medium", "high", "xhigh", "persistent"] = "medium"
    auto_deploy: bool = False
    require_approval_for_risky: bool = False
    image_base64: str | None = Field(default=None, max_length=12_000_000)
    annotations: list[AnnotationPin] | None = Field(default=None, max_length=24)


class AgentFollowupRequest(BaseModel):
    prompt: str = Field(min_length=1, max_length=20000)
    mode: Literal["plan", "execute"] | None = None
    effort: Literal["low", "medium", "high", "xhigh", "persistent"] | None = None
    reference_run_id: str | None = Field(default=None, max_length=64)
    image_base64: str | None = Field(default=None, max_length=12_000_000)
    annotations: list[AnnotationPin] | None = Field(default=None, max_length=24)
    auto_deploy: bool = False
    require_approval_for_risky: bool = False


class PreviewCreateRequest(BaseModel):
    port: int = 3000
    ttl_seconds: int = 1800


class PushTokenRequest(BaseModel):
    token: str = Field(min_length=1, max_length=512)
    kind: Literal["apns", "live_activity_start", "live_activity_update"] = "apns"
    run_id: str | None = Field(default=None, max_length=64)
    bundle_id: str | None = Field(default=None, max_length=160)
    sandbox: bool = True


class CreateApprovalRequest(BaseModel):
    risk_category: Literal["push", "delete", "deploy", "migration"]
    title: str = Field(min_length=1, max_length=200)
    command_preview: str = Field(min_length=1, max_length=1000)


class ApprovalDecisionRequest(BaseModel):
    decision: Literal["allow", "deny", "allowed", "denied"]


class CodexEffortRequest(BaseModel):
    effort: Literal["low", "medium", "high", "xhigh", "persistent"]


class CreateProjectRequest(BaseModel):
    name: str = Field(min_length=1, max_length=64)
    parent: str = Field(default="dev", min_length=1, max_length=32)
    owner: str = Field(default="", max_length=64)
    visibility: Literal["private", "public"] = "private"
    create_github: bool = True


class CommitRequest(BaseModel):
    message: str = Field(min_length=1, max_length=120)
    push: bool = False
    create_pr: bool = False
    pr_title: str | None = Field(default=None, max_length=200)
    pr_body: str | None = Field(default=None, max_length=8000)
    base_branch: str | None = Field(default=None, max_length=120)


class IOSInstallRequest(BaseModel):
    scheme: str | None = Field(default=None, max_length=120)
    configuration: Literal["Debug", "Release"] = "Debug"
    launch: bool = True
    platform: Literal["ios", "android", "rn"] | None = None


class ReinstallRequest(BaseModel):
    launch: bool = True


class ModuleActionRequest(BaseModel):
    item_id: str = Field(default="", max_length=1024)
    payload: dict[str, Any] = Field(default_factory=dict)


class VoiceRouteRequest(BaseModel):
    transcript: str = Field(default="", max_length=4000)
    context: dict[str, Any] = Field(default_factory=dict)


class WorktreeMergeRequest(BaseModel):
    cleanup: bool = False


class ReviewRunRequest(BaseModel):
    target_agent: Literal["claude", "codex", "agy", "gemini"] | None = None
    effort: Literal["low", "medium", "high", "xhigh", "persistent"] = "medium"


class HandoffRunRequest(BaseModel):
    target_agent: Literal["claude", "codex", "agy", "gemini"]
    prompt: str | None = Field(default=None, max_length=20000)
    mode: Literal["plan", "execute"] | None = None
    effort: Literal["low", "medium", "high", "xhigh", "persistent"] | None = None


class VaultCaptureRequest(BaseModel):
    title: str = Field(min_length=1, max_length=140)
    body: str = Field(min_length=1, max_length=40000)
    source_url: str | None = Field(default=None, max_length=2048)
    tags: list[str] = Field(default_factory=list, max_length=10)


def _sse(event: str, data: dict[str, Any]) -> str:
    return f"event: {event}\ndata: {json.dumps(data, ensure_ascii=False)}\n\n"


def create_app(settings: Settings | None = None) -> FastAPI:
    cfg = settings or load_settings()
    db = OperatorDB(cfg.db_path)
    notifier = NotificationService(cfg, db)
    preview_manager = PreviewManager(cfg, db)
    ios_deployer = IOSDeployManager(cfg, notifier=notifier)
    runner = AgentRunner(cfg, db, notifier=notifier, ios_deployer=ios_deployer)
    limiter = SlidingWindowRateLimiter()

    def _allowed_ws_roots() -> tuple[Path, ...]:
        return (*cfg.allowed_roots, cfg.scratch_dir.resolve())

    @asynccontextmanager
    async def lifespan(_: FastAPI):
        db.mark_orphaned_runs_stopped()
        logger.info("Operator Hub v%s started on %s:%s", cfg.version, cfg.host, cfg.port)
        yield
        await runner.shutdown()
        db.close()
        logger.info("Operator Hub stopped cleanly")

    app = FastAPI(title="Operator Hub", version=cfg.version, docs_url=None, redoc_url=None, lifespan=lifespan)
    app.state.settings = cfg
    app.state.cfg = cfg
    app.state.db = db
    app.state.runner = runner
    app.state.ios_deployer = ios_deployer
    app.state.notifier = notifier
    app.state.preview_manager = preview_manager

    @app.middleware("http")
    async def security_and_limits_middleware(request: Request, call_next):
        content_length = request.headers.get("content-length")
        if content_length:
            try:
                if int(content_length) > cfg.max_body_bytes:
                    return JSONResponse(status_code=413, content={"error": "Payload too large"})
            except ValueError:
                return JSONResponse(status_code=400, content={"error": "Invalid Content-Length"})

        response = await call_next(request)
        response.headers["X-Content-Type-Options"] = "nosniff"
        if request.url.path.startswith("/api/preview/"):
            response.headers.setdefault("X-Frame-Options", "SAMEORIGIN")
        else:
            response.headers["X-Frame-Options"] = "DENY"
        response.headers["Referrer-Policy"] = "no-referrer"
        response.headers["Cache-Control"] = "no-store"
        return response

    @app.exception_handler(SecurityError)
    async def security_error_handler(_: Request, exc: SecurityError):
        return JSONResponse(status_code=400, content={"error": str(exc)})

    @app.exception_handler(Exception)
    async def unhandled_exception_handler(_: Request, exc: Exception):
        logger.exception("Unhandled error: %s", exc)
        return JSONResponse(status_code=500, content={"error": "Internal hub error"})

    def require_auth(request: Request) -> str:
        client_ip = request.client.host if request.client else "unknown"
        if not limiter.allow(f"global:{client_ip}", limit=180, window_seconds=60.0):
            raise HTTPException(status_code=status.HTTP_429_TOO_MANY_REQUESTS, detail="Rate limit exceeded")
        auth = request.headers.get("authorization")
        if not verify_bearer_token(auth, cfg.bearer_token):
            raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Unauthorized")
        return client_ip

    # --- Public minimal health ---
    @app.get("/api/health")
    async def health():
        return {"status": "ok", "version": cfg.version}

    # --- Auth check & pairing ---
    @app.get("/api/devices/check")
    async def devices_check(_: str = Depends(require_auth)):
        return {
            "ok": True,
            "version": cfg.version,
            "tailscale_url": cfg.tailscale_url,
            "playbooks": [{"id": k, "label": v["label"]} for k, v in PLAYBOOKS.items()],
        }

    @app.get("/api/pairing")
    async def pairing_info(_: str = Depends(require_auth)):
        return {
            "url": cfg.tailscale_url,
            "token": cfg.bearer_token,
            "version": cfg.version,
        }

    # --- Pulse, Usage Limits & Models ---
    @app.get("/api/pulse")
    async def pulse(_: str = Depends(require_auth)):
        return await collect_pulse(cfg, runner.active_count())

    @app.get("/api/usage")
    async def usage_limits(refresh: bool = Query(default=False), _: str = Depends(require_auth)):
        return await fetch_usage_limits(force=refresh)

    @app.get("/api/models")
    async def models(_: str = Depends(require_auth)):
        return {"models": await list_models(cfg)}

    # --- Brain ---
    @app.post("/api/brain/stream")
    async def brain_stream(req: BrainRequest, _: str = Depends(require_auth)):
        msgs = [m.model_dump() for m in req.messages]
        last_user = next((m["content"] for m in reversed(msgs) if m["role"] == "user"), "Operator Chat")
        thread_id = db.ensure_thread(req.thread_id, last_user, req.playbook, req.model)
        db.add_message(
            thread_id,
            "user",
            last_user,
            meta={"url": req.url, "has_image": bool(req.image_base64), "playbook": req.playbook},
        )

        async def gen():
            yield _sse("thread", {"thread_id": thread_id})
            final_text = ""
            used_model = req.model
            async for ev in stream_brain(
                settings=cfg,
                messages=msgs,
                model=req.model,
                playbook=req.playbook,
                use_vault=req.use_vault,
                url=req.url,
                image_base64=req.image_base64,
                effort=req.effort,
            ):
                if ev["event"] == "meta" and ev["data"].get("model"):
                    used_model = ev["data"]["model"]
                if ev["event"] == "done":
                    final_text = ev["data"].get("text", "")
                    used_model = ev["data"].get("model", used_model)
                    if final_text:
                        db.add_message(thread_id, "assistant", final_text, model=used_model)
                        db.ensure_thread(thread_id, last_user, req.playbook, used_model)
                yield _sse(ev["event"], ev["data"])

        return StreamingResponse(
            gen(),
            media_type="text/event-stream",
            headers={"X-Accel-Buffering": "no", "Cache-Control": "no-cache"},
        )

    @app.post("/api/brain/sync")
    async def brain_sync(req: BrainSyncRequest, _: str = Depends(require_auth)):
        result = await run_brain_sync(
            settings=cfg,
            prompt=req.prompt,
            model=req.model,
            playbook=req.playbook,
            use_vault=req.use_vault,
            url=req.url,
            image_base64=req.image_base64,
            effort=req.effort,
        )
        tid = db.ensure_thread(None, req.prompt, req.playbook, result["model"])
        db.add_message(tid, "user", req.prompt, meta={"url": req.url, "playbook": req.playbook, "via": "sync"})
        db.add_message(tid, "assistant", result["text"], model=result["model"])
        result["thread_id"] = tid
        return result

    @app.get("/api/threads")
    async def list_threads(limit: int = Query(default=40, ge=1, le=100), _: str = Depends(require_auth)):
        return {"threads": db.list_threads(limit)}

    @app.get("/api/threads/{thread_id}")
    async def get_thread(thread_id: str, _: str = Depends(require_auth)):
        t = db.get_thread(thread_id)
        if not t:
            raise HTTPException(status_code=404, detail="Thread not found")
        return t

    @app.delete("/api/threads/{thread_id}")
    async def delete_thread(thread_id: str, _: str = Depends(require_auth)):
        ok = db.delete_thread(thread_id)
        if not ok:
            raise HTTPException(status_code=404, detail="Thread not found")
        return {"deleted": True, "id": thread_id}

    # --- Agents ---
    @app.post("/api/agents/run")
    @app.post("/api/agents/runs")
    async def start_agent_run(req: AgentRunRequest, client_ip: str = Depends(require_auth)):
        if not limiter.allow(f"agent:{client_ip}", limit=20, window_seconds=60.0):
            raise HTTPException(status_code=429, detail="Agent dispatch rate limit exceeded")
        try:
            run = await runner.start_run(
                agent=req.agent,
                prompt=req.prompt,
                workspace=req.workspace,
                mode=req.mode,
                effort=req.effort,
                auto_deploy=req.auto_deploy,
                require_approval_for_risky=req.require_approval_for_risky,
                image_base64=req.image_base64,
                annotations=[a.model_dump() for a in req.annotations] if req.annotations else None,
            )
            return run
        except (ValueError, RuntimeError) as exc:
            raise HTTPException(status_code=400, detail=str(exc))

    @app.get("/api/agents/runs")
    async def list_agent_runs(
        status_filter: str | None = Query(default=None, alias="status"),
        limit: int = Query(default=50, ge=1, le=100),
        _: str = Depends(require_auth),
    ):
        return {"runs": db.list_runs(status=status_filter, limit=limit)}

    @app.get("/api/agents/threads")
    async def list_agent_threads(
        status_filter: str | None = Query(default=None, alias="status"),
        limit: int = Query(default=50, ge=1, le=100),
        _: str = Depends(require_auth),
    ):
        return {"threads": db.list_run_threads(status=status_filter, limit=limit)}

    @app.get("/api/agents/runs/{run_id}/thread")
    async def get_agent_run_thread(run_id: str, _: str = Depends(require_auth)):
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        chain = db.get_run_chain(run_id)
        latest = chain[-1] if chain else run
        events = db.get_run_events(latest["id"])
        return {
            "root_id": latest.get("root_run_id") or chain[0]["id"],
            "runs": chain,
            "latest_events": events,
        }

    @app.get("/api/agents/runs/{run_id}")
    async def get_agent_run(run_id: str, _: str = Depends(require_auth)):
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        events = db.get_run_events(run_id)
        return {"run": run, "events": events}

    @app.get("/api/agents/runs/{run_id}/artifacts/{index}")
    async def get_agent_run_artifact(run_id: str, index: int, _: str = Depends(require_auth)):
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        try:
            artifacts = json.loads(run.get("artifacts_json") or "[]")
        except (TypeError, json.JSONDecodeError):
            artifacts = []
        item = next((a for a in artifacts if int(a.get("index", -1)) == index), None)
        if not item:
            raise HTTPException(status_code=404, detail="Artifact not found")
        ws = Path(run["workspace"]).resolve()
        target = safe_resolve_under([ws], ws / str(item["path"]))
        media_map = {
            ".png": "image/png",
            ".jpg": "image/jpeg",
            ".jpeg": "image/jpeg",
            ".webp": "image/webp",
            ".gif": "image/gif",
            ".mp4": "video/mp4",
            ".mov": "video/quicktime",
            ".m4v": "video/x-m4v",
            ".webm": "video/webm",
        }
        ext_low = target.suffix.lower()
        if not target.is_file() or ext_low not in media_map:
            raise HTTPException(status_code=404, detail="Artifact file missing")
        return FileResponse(path=str(target), media_type=media_map[ext_low], filename=target.name)

    @app.get("/api/agents/runs/{run_id}/artifacts/{index}/thumbnail")
    async def get_agent_run_artifact_thumbnail(run_id: str, index: int, _: str = Depends(require_auth)):
        import os
        import subprocess
        from .system import FULL_PATH, resolve_binary

        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        try:
            artifacts = json.loads(run.get("artifacts_json") or "[]")
        except (TypeError, json.JSONDecodeError):
            artifacts = []
        item = next((a for a in artifacts if int(a.get("index", -1)) == index), None)
        if not item:
            raise HTTPException(status_code=404, detail="Artifact not found")
        ws = Path(run["workspace"]).resolve()
        target = safe_resolve_under([ws], ws / str(item["path"]))
        ext_low = target.suffix.lower()
        if not target.is_file():
            raise HTTPException(status_code=404, detail="Artifact file missing")
        if ext_low in {".png", ".jpg", ".jpeg", ".webp", ".gif"}:
            img_map = {".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".webp": "image/webp", ".gif": "image/gif"}
            return FileResponse(path=str(target), media_type=img_map[ext_low])
        if ext_low not in {".mp4", ".mov", ".m4v", ".webm"}:
            raise HTTPException(status_code=404, detail="Unsupported thumbnail format")
        ffmpeg_bin = resolve_binary("ffmpeg")
        if not ffmpeg_bin:
            raise HTTPException(status_code=503, detail="ffmpeg not available for video thumbnail")
        thumbs_dir = safe_resolve_under([runner.baselines_dir], runner.baselines_dir / "_thumbs")
        thumbs_dir.mkdir(parents=True, exist_ok=True)
        safe_id = "".join(ch for ch in run_id if ch.isalnum() or ch in "-_") or "run"
        thumb_path = safe_resolve_under([runner.baselines_dir], thumbs_dir / f"{safe_id}_{int(index)}.jpg")
        if not thumb_path.is_file() or thumb_path.stat().st_mtime < target.stat().st_mtime:
            env = os.environ.copy()
            env["PATH"] = FULL_PATH
            for ss in ("0.2", "0"):
                res = await asyncio.to_thread(
                    subprocess.run,
                    [ffmpeg_bin, "-y", "-ss", ss, "-i", str(target), "-frames:v", "1", "-vf", "scale=720:-2", "-q:v", "4", str(thumb_path)],
                    env=env,
                    capture_output=True,
                    timeout=15.0,
                    check=False,
                )
                if res.returncode == 0 and thumb_path.is_file() and thumb_path.stat().st_size > 0:
                    break
        if not thumb_path.is_file() or thumb_path.stat().st_size == 0:
            raise HTTPException(status_code=500, detail="Could not extract video thumbnail")
        return FileResponse(path=str(thumb_path), media_type="image/jpeg")

    @app.get("/api/agents/runs/{run_id}/artifacts/{index}/before")
    async def get_agent_run_artifact_before(run_id: str, index: int, _: str = Depends(require_auth)):
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        before_path = get_artifact_before_path(runner.baselines_dir, run_id, index)
        if not before_path or not before_path.is_file():
            raise HTTPException(status_code=404, detail="Baseline image not found")
        media_map = {
            ".png": "image/png",
            ".jpg": "image/jpeg",
            ".jpeg": "image/jpeg",
            ".webp": "image/webp",
        }
        return FileResponse(
            path=str(before_path),
            media_type=media_map.get(before_path.suffix.lower(), "application/octet-stream"),
        )

    @app.get("/api/agents/runs/{run_id}/git")
    async def get_agent_run_git(run_id: str, _: str = Depends(require_auth)):
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        ws = safe_resolve_under(_allowed_ws_roots(), Path(run["workspace"]))
        return await asyncio.to_thread(get_repo_git_state, ws)

    @app.post("/api/agents/runs/{run_id}/commit/draft")
    async def draft_agent_run_commit(run_id: str, _: str = Depends(require_auth)):
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        ws = safe_resolve_under(_allowed_ws_roots(), Path(run["workspace"]))
        output_excerpt = str(run.get("output") or "").strip()[:2200]
        hint_parts = [str(run.get("prompt") or "").strip()[:300]]
        if output_excerpt:
            hint_parts.append(output_excerpt)
        elif run.get("summary"):
            hint_parts.append(str(run.get("summary") or "").strip()[:300])
        hint = "\n\n".join(p for p in hint_parts if p)
        try:
            return await draft_commit_message(cfg, ws, context_hint=hint)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))

    @app.post("/api/agents/runs/{run_id}/commit")
    async def commit_agent_run(run_id: str, req: CommitRequest, _: str = Depends(require_auth)):
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        ws = safe_resolve_under(_allowed_ws_roots(), Path(run["workspace"]))
        try:
            result = await asyncio.to_thread(
                commit_workspace,
                ws,
                req.message,
                req.push,
                req.create_pr,
                req.pr_title,
                req.pr_body,
                req.base_branch,
            )
            db.update_run(run_id, git_status="")
            return result
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))
        except RuntimeError as exc:
            raise HTTPException(status_code=500, detail=str(exc))

    # --- Live Preview Proxy & Session Management ---
    @app.get("/api/agents/runs/{run_id}/preview")
    async def get_agent_run_preview(run_id: str, _: str = Depends(require_auth)):
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        return await preview_manager.get_preview_state(run_id)

    @app.post("/api/agents/runs/{run_id}/preview")
    async def create_agent_run_preview(run_id: str, req: PreviewCreateRequest | None = None, _: str = Depends(require_auth)):
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        port = req.port if req else 3000
        ttl = req.ttl_seconds if req else 1800
        return preview_manager.create_session(run_id, port=port, ttl_seconds=ttl)

    @app.delete("/api/agents/runs/{run_id}/preview")
    async def delete_agent_run_preview(run_id: str, _: str = Depends(require_auth)):
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        count = preview_manager.revoke_run_sessions(run_id)
        return {"revoked": True, "count": count, "run_id": run_id}

    async def _handle_preview_proxy(token: str, subpath: str, request: Request) -> Response:
        raw_body = await request.body() if request.method not in ("GET", "HEAD") else b""
        try:
            status_code, resp_headers, resp_body = await preview_manager.proxy_request(
                token=token,
                subpath=subpath,
                method=request.method,
                headers=dict(request.headers),
                query_string=request.url.query,
                body=raw_body,
            )
            return Response(content=resp_body, status_code=status_code, headers=resp_headers)
        except PermissionError:
            row = db.get_preview_session_by_hash(hash_preview_token(token))
            if row and (int(row.get("revoked", 0)) != 0 or float(row.get("expires_at", 0.0)) <= time.time()):
                raise HTTPException(status_code=410, detail="Preview session expired or revoked")
            raise HTTPException(status_code=404, detail="Preview session not found")
        except SecurityError as exc:
            raise HTTPException(status_code=403, detail=str(exc))
        except httpx.HTTPError:
            raise HTTPException(status_code=502, detail="Local dev server unreachable")

    @app.api_route("/api/preview/{token}", methods=["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"])
    async def proxy_preview_root(token: str, request: Request):
        return await _handle_preview_proxy(token, "", request)

    @app.api_route("/api/preview/{token}/{subpath:path}", methods=["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"])
    async def proxy_preview_subpath(token: str, subpath: str, request: Request):
        return await _handle_preview_proxy(token, subpath, request)

    # --- Notifications, Push Tokens & Approvals ---
    @app.post("/api/devices/push-token")
    async def register_push_token(req: PushTokenRequest, _: str = Depends(require_auth)):
        try:
            row = notifier.register_device_token(
                token=req.token,
                kind=req.kind,
                run_id=req.run_id,
                bundle_id=req.bundle_id,
                sandbox=req.sandbox,
            )
            return {"registered": True, **row}
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))

    @app.get("/api/notifications/stream")
    async def stream_notifications(_: str = Depends(require_auth)):
        return StreamingResponse(
            notifier.stream_events(),
            media_type="text/event-stream",
            headers={"X-Accel-Buffering": "no", "Cache-Control": "no-cache"},
        )

    @app.get("/api/approvals")
    async def list_approvals(
        status_filter: str | None = Query(default=None, alias="status"),
        run_id: str | None = Query(default=None),
        limit: int = Query(default=50, ge=1, le=200),
        _: str = Depends(require_auth),
    ):
        return {"approvals": db.list_approvals(status=status_filter, run_id=run_id, limit=limit)}

    @app.post("/api/agents/runs/{run_id}/approvals")
    async def create_run_approval(run_id: str, req: CreateApprovalRequest, _: str = Depends(require_auth)):
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        try:
            return await runner.create_manual_approval(run_id, req.risk_category, req.title, req.command_preview)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))

    @app.post("/api/approvals/{approval_id}/decide")
    async def decide_approval(approval_id: str, req: ApprovalDecisionRequest, _: str = Depends(require_auth)):
        try:
            row = await runner.decide_approval(approval_id, req.decision)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))
        if not row:
            raise HTTPException(status_code=404, detail="Approval not found")
        return {"decided": True, **row}

    # --- Mobile Build, Install & History Rollback ---
    @app.get("/api/agents/runs/{run_id}/ios")
    async def get_agent_run_ios(run_id: str, _: str = Depends(require_auth)):
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        ws = safe_resolve_under(_allowed_ws_roots(), Path(run["workspace"]))
        return await asyncio.to_thread(ios_deployer.detect_state, ws)

    @app.post("/api/agents/runs/{run_id}/ios/install")
    async def install_agent_run_ios(run_id: str, req: IOSInstallRequest, client_ip: str = Depends(require_auth)):
        if not limiter.allow(f"ios:{client_ip}", limit=10, window_seconds=60.0):
            raise HTTPException(status_code=429, detail="iOS build rate limit exceeded")
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        ws = safe_resolve_under(_allowed_ws_roots(), Path(run["workspace"]))
        try:
            return await ios_deployer.start_install(
                ws,
                run_id=run_id,
                scheme=req.scheme,
                configuration=req.configuration,
                launch=req.launch,
                platform=req.platform,
            )
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))

    @app.get("/api/agents/runs/{run_id}/builds")
    async def get_agent_run_builds(run_id: str, _: str = Depends(require_auth)):
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        ws = safe_resolve_under(_allowed_ws_roots(), Path(run["workspace"]))
        return {"builds": ios_deployer.list_builds(workspace=ws, limit=5)}

    @app.get("/api/mobile/builds")
    async def list_mobile_builds(
        workspace: str | None = Query(default=None, max_length=512),
        limit: int = Query(default=20, ge=1, le=50),
        _: str = Depends(require_auth),
    ):
        ws_path: Path | None = None
        if workspace and workspace.strip():
            cand = Path(workspace).expanduser()
            if cand.is_absolute():
                ws_path = safe_resolve_under(_allowed_ws_roots(), cand)
            else:
                ws_path = runner.resolve_workspace(workspace)
        return {"builds": ios_deployer.list_builds(workspace=ws_path, limit=limit)}

    @app.post("/api/mobile/builds/{build_id}/reinstall")
    async def reinstall_mobile_build(build_id: str, req: ReinstallRequest | None = None, _: str = Depends(require_auth)):
        try:
            return await ios_deployer.reinstall_build(build_id, launch=(req.launch if req else True))
        except ValueError as exc:
            msg = str(exc)
            code = 404 if "not found" in msg.lower() else 400
            raise HTTPException(status_code=code, detail=msg)
        except RuntimeError as exc:
            raise HTTPException(status_code=500, detail=str(exc))

    @app.get("/api/mobile/builds/{build_id}/download")
    async def download_mobile_build(build_id: str, _: str = Depends(require_auth)):
        resolved = ios_deployer.get_build_file(build_id)
        if not resolved:
            raise HTTPException(status_code=404, detail="Build artifact not found")
        path, media_type, filename = resolved
        return FileResponse(str(path), media_type=media_type, filename=filename, headers={"Cache-Control": "no-store"})

    @app.get("/api/ios/builds/{build_id}")
    async def get_ios_build(build_id: str, _: str = Depends(require_auth)):
        job = ios_deployer.get_job(build_id)
        if not job:
            raise HTTPException(status_code=404, detail="Build not found")
        return job

    # OTA endpoints intentionally omit Bearer auth because Apple's itunesstored / Android
    # installer cannot send custom Authorization headers. Access requires a 192-bit CSPRNG
    # expiring token (30m TTL, max download cap) over tailnet-only HTTPS.
    @app.api_route("/api/ios/ota/{token}/manifest.plist", methods=["GET", "HEAD"])
    async def serve_ios_ota_manifest(token: str):
        resolved = ios_deployer.resolve_ota_artifact(token, "manifest", consume_download=False)
        if not resolved:
            raise HTTPException(status_code=404, detail="OTA manifest not found or expired")
        path, media_type, filename = resolved
        return FileResponse(path, media_type=media_type, filename=filename, headers={"Cache-Control": "no-store"})

    @app.api_route("/api/ios/ota/{token}/app.ipa", methods=["GET", "HEAD"])
    async def serve_ios_ota_ipa(token: str, request: Request):
        consume = request.method == "GET" and not request.headers.get("range")
        resolved = ios_deployer.resolve_ota_artifact(token, "ipa", consume_download=consume)
        if not resolved:
            raise HTTPException(status_code=404, detail="OTA package not found or expired")
        path, media_type, filename = resolved
        return FileResponse(path, media_type=media_type, filename=filename, headers={"Cache-Control": "no-store"})

    @app.api_route("/api/mobile/ota/{token}/app.apk", methods=["GET", "HEAD"])
    async def serve_mobile_ota_apk(token: str, request: Request):
        consume = request.method == "GET" and not request.headers.get("range")
        resolved = ios_deployer.resolve_apk_ota(token, consume_download=consume)
        if not resolved:
            raise HTTPException(status_code=404, detail="OTA APK not found or expired")
        path, media_type, filename = resolved
        return FileResponse(path, media_type=media_type, filename=filename, headers={"Cache-Control": "no-store"})

    @app.get("/api/agents/runs/{run_id}/stream")
    async def stream_agent_run(run_id: str, after_seq: int = Query(default=0, ge=0), _: str = Depends(require_auth)):
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")

        q = runner.subscribe(run_id)

        async def gen():
            last_seq = after_seq
            try:
                existing = db.get_run_events(run_id, after_seq=after_seq)
                for ev in existing:
                    last_seq = max(last_seq, ev["seq"])
                    yield _sse("event", ev)
                latest = db.get_run(run_id)
                if latest and latest["status"] not in ("queued", "running"):
                    yield _sse("done", {"status": latest["status"], "exit_code": latest.get("exit_code")})
                    return
                while True:
                    try:
                        ev = await asyncio.wait_for(q.get(), timeout=15.0)
                    except asyncio.TimeoutError:
                        yield ": keepalive\n\n"
                        latest = db.get_run(run_id)
                        if latest and latest["status"] not in ("queued", "running"):
                            yield _sse("done", {"status": latest["status"], "exit_code": latest.get("exit_code")})
                            return
                        continue
                    if ev["kind"] == "__done__":
                        latest = db.get_run(run_id)
                        yield _sse("done", {"status": ev["text"], "exit_code": latest.get("exit_code") if latest else None})
                        return
                    if ev["seq"] > last_seq:
                        last_seq = ev["seq"]
                        yield _sse("event", ev)
            finally:
                runner.unsubscribe(run_id, q)

        return StreamingResponse(
            gen(),
            media_type="text/event-stream",
            headers={"X-Accel-Buffering": "no", "Cache-Control": "no-cache"},
        )

    @app.post("/api/agents/runs/{run_id}/stop")
    async def stop_agent_run(run_id: str, _: str = Depends(require_auth)):
        stopped = await runner.stop_run(run_id)
        return {"run_id": run_id, "stopped": stopped}

    @app.post("/api/agents/runs/{run_id}/followup")
    async def followup_agent_run(run_id: str, req: AgentFollowupRequest, client_ip: str = Depends(require_auth)):
        if not limiter.allow(f"agent:{client_ip}", limit=20, window_seconds=60.0):
            raise HTTPException(status_code=429, detail="Agent dispatch rate limit exceeded")
        parent = db.get_run(run_id)
        if not parent:
            raise HTTPException(status_code=404, detail="Parent run not found")
        try:
            return await runner.followup_run(
                run_id=run_id,
                prompt=req.prompt,
                mode=req.mode,
                effort=req.effort,
                reference_run_id=req.reference_run_id,
                image_base64=req.image_base64,
                annotations=[a.model_dump() for a in req.annotations] if req.annotations else None,
                auto_deploy=req.auto_deploy,
                require_approval_for_risky=req.require_approval_for_risky,
            )
        except (ValueError, RuntimeError) as exc:
            raise HTTPException(status_code=400, detail=str(exc))

    # --- Worktrees, Cross-Agent Review & Quota Handoff ---
    @app.get("/api/agents/runs/{run_id}/worktree")
    async def get_agent_run_worktree(run_id: str, _: str = Depends(require_auth)):
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        wt_raw = run.get("worktree_path")
        if not wt_raw:
            return {
                "exists": False,
                "is_worktree": False,
                "worktree_path": None,
                "base_workspace": run.get("base_workspace") or run.get("workspace"),
                "worktree_branch": "",
                "branch": "",
                "dirty_count": 0,
                "files": [],
                "ahead_commits": 0,
                "diff_stat": "",
            }
        wt = safe_resolve_under(_allowed_ws_roots(), Path(wt_raw))
        base_raw = run.get("base_workspace")
        if base_raw:
            safe_resolve_under(_allowed_ws_roots(), Path(base_raw))
        return await asyncio.to_thread(get_worktree_info, wt, base_raw, run.get("worktree_branch"))

    @app.post("/api/agents/runs/{run_id}/worktree/merge")
    async def merge_agent_run_worktree(
        run_id: str,
        req: WorktreeMergeRequest | None = None,
        _: str = Depends(require_auth),
    ):
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        wt_raw = run.get("worktree_path")
        base_raw = run.get("base_workspace")
        branch = run.get("worktree_branch")
        if not wt_raw or not base_raw or not branch:
            raise HTTPException(status_code=400, detail="Run does not have an isolated worktree.")
        wt = safe_resolve_under(_allowed_ws_roots(), Path(wt_raw))
        base = safe_resolve_under(_allowed_ws_roots(), Path(base_raw))
        try:
            res = await asyncio.to_thread(merge_worktree, wt, base, branch, cleanup=(req.cleanup if req else False))
            if res.get("cleaned_up"):
                db.update_run(run_id, is_worktree=0)
            return res
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))
        except RuntimeError as exc:
            raise HTTPException(status_code=409, detail=str(exc))

    @app.delete("/api/agents/runs/{run_id}/worktree")
    async def delete_agent_run_worktree(run_id: str, _: str = Depends(require_auth)):
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        wt_raw = run.get("worktree_path")
        if not wt_raw:
            raise HTTPException(status_code=400, detail="Run does not have an isolated worktree.")
        wt = safe_resolve_under(_allowed_ws_roots(), Path(wt_raw))
        base = safe_resolve_under(_allowed_ws_roots(), Path(run["base_workspace"])) if run.get("base_workspace") else None
        res = await asyncio.to_thread(remove_worktree, wt, base, branch=run.get("worktree_branch"), force=True)
        db.update_run(run_id, is_worktree=0)
        return res

    @app.post("/api/agents/runs/{run_id}/review")
    async def review_agent_run(
        run_id: str,
        req: ReviewRunRequest | None = None,
        client_ip: str = Depends(require_auth),
    ):
        if not limiter.allow(f"agent:{client_ip}", limit=20, window_seconds=60.0):
            raise HTTPException(status_code=429, detail="Agent dispatch rate limit exceeded")
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        try:
            return await runner.review_run(
                run_id,
                target_agent=req.target_agent if req else None,
                effort=req.effort if req else "medium",
            )
        except (ValueError, RuntimeError) as exc:
            raise HTTPException(status_code=400, detail=str(exc))

    @app.post("/api/agents/runs/{run_id}/handoff")
    async def handoff_agent_run(
        run_id: str,
        req: HandoffRunRequest,
        client_ip: str = Depends(require_auth),
    ):
        if not limiter.allow(f"agent:{client_ip}", limit=20, window_seconds=60.0):
            raise HTTPException(status_code=429, detail="Agent dispatch rate limit exceeded")
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        try:
            return await runner.handoff_run(
                run_id,
                target_agent=req.target_agent,
                prompt=req.prompt,
                mode=req.mode,
                effort=req.effort,
            )
        except (ValueError, RuntimeError) as exc:
            raise HTTPException(status_code=400, detail=str(exc))

    @app.get("/api/agents/codex/effort")
    async def get_codex_effort(_: str = Depends(require_auth)):
        import re
        cfg_path = Path.home() / ".codex" / "config.toml"
        effort = "medium"
        if cfg_path.exists():
            txt = cfg_path.read_text(encoding="utf-8", errors="ignore")
            m = re.search(r'^\s*model_reasoning_effort\s*=\s*"([^"]+)"', txt, flags=re.MULTILINE)
            if m:
                effort = m.group(1).strip().lower()
        return {"effort": effort, "path": str(cfg_path)}

    @app.post("/api/agents/codex/effort")
    async def set_codex_effort(req: CodexEffortRequest, _: str = Depends(require_auth)):
        import re
        cfg_path = Path.home() / ".codex" / "config.toml"
        if not cfg_path.exists():
            raise HTTPException(status_code=404, detail="~/.codex/config.toml not found")
        original = cfg_path.read_text(encoding="utf-8")
        pattern = re.compile(r'^(\s*model_reasoning_effort\s*=\s*)"[^"]*"', flags=re.MULTILINE)
        if pattern.search(original):
            updated = pattern.sub(rf'\1"{req.effort}"', original, count=1)
        else:
            updated = f'model_reasoning_effort = "{req.effort}"\n' + original
        tmp = cfg_path.with_suffix(".toml.tmp")
        tmp.write_text(updated, encoding="utf-8")
        tmp.replace(cfg_path)
        return {"updated": True, "effort": req.effort}

    # --- Projects Tree & New Project ---
    @app.get("/api/projects")
    async def list_projects(
        include_all: bool = Query(default=False),
        refresh: bool = Query(default=False),
        _: str = Depends(require_auth),
    ):
        return await asyncio.to_thread(scan_projects, cfg, include_all, refresh)

    @app.post("/api/projects")
    async def create_new_project(req: CreateProjectRequest, _: str = Depends(require_auth)):
        try:
            return await asyncio.to_thread(
                create_project,
                cfg,
                req.name,
                req.parent,
                req.owner,
                req.visibility,
                req.create_github,
            )
        except FileExistsError as exc:
            raise HTTPException(status_code=409, detail=str(exc))
        except RuntimeError as exc:
            raise HTTPException(status_code=500, detail=str(exc))

    # --- Declarative Hub Modules ---
    @app.get("/api/modules")
    async def get_modules(_: str = Depends(require_auth)):
        return {"modules": await asyncio.to_thread(list_modules, cfg)}

    @app.get("/api/modules/{module_id}")
    async def get_module_detail(
        module_id: str,
        request: Request,
        search: str = Query(default="", max_length=200),
        _: str = Depends(require_auth),
    ):
        filters = {
            k: v
            for k, v in request.query_params.items()
            if k not in ("search", "q") and v.strip()
        }
        effective_search = search or request.query_params.get("q", "")
        try:
            return await query_module(module_id, filters, effective_search, cfg)
        except FileNotFoundError as exc:
            raise HTTPException(status_code=404, detail=str(exc))
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))

    @app.post("/api/modules/{module_id}/actions/{action_id}")
    async def run_module_action(
        module_id: str,
        action_id: str,
        req: ModuleActionRequest | None = None,
        _: str = Depends(require_auth),
    ):
        try:
            return await execute_module_action(
                module_id,
                action_id,
                req.item_id if req else "",
                req.payload if req else {},
                cfg,
            )
        except FileNotFoundError as exc:
            raise HTTPException(status_code=404, detail=str(exc))
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))

    # --- Voice OS Router ---
    @app.post("/api/voice/route")
    async def voice_route(req: VoiceRouteRequest, _: str = Depends(require_auth)):
        return await route_voice(req.transcript, context=req.context, cfg=cfg, db=db)

    # --- Notes Vault (optional; set OPERATOR_VAULT_PATH) ---
    @app.get("/api/vault/search")
    async def vault_search(q: str = Query(min_length=1, max_length=200), _: str = Depends(require_auth)):
        if cfg.vault_path is None:
            return {"results": []}
        return {"results": await asyncio.to_thread(search_vault, cfg.vault_path, q, 8)}

    @app.post("/api/vault/capture")
    async def vault_capture(req: VaultCaptureRequest, _: str = Depends(require_auth)):
        if cfg.vault_path is None:
            raise HTTPException(status_code=400, detail="Notes vault is not configured (set OPERATOR_VAULT_PATH).")
        saved = await asyncio.to_thread(capture_to_inbox, cfg.vault_path, req.title, req.body, req.source_url, req.tags)
        return {"saved": True, **saved}

    # --- Safe URL preview ---
    @app.get("/api/url/preview")
    async def url_preview(url: str = Query(min_length=8, max_length=2048), _: str = Depends(require_auth)):
        return await fetch_url_text(url, max_chars=2400, timeout_s=8.0)

    return app


app = create_app()
