from __future__ import annotations

import asyncio
import json
import logging
from contextlib import asynccontextmanager
from typing import Any, Literal

from fastapi import Depends, FastAPI, HTTPException, Query, Request, status
from fastapi.responses import FileResponse, JSONResponse, StreamingResponse
from pydantic import BaseModel, Field

from .agents import AgentRunner
from .brain import PLAYBOOKS, list_models, run_brain_sync, stream_brain
from .config import Settings, load_settings
from .db import OperatorDB
from .git_ops import commit_workspace, draft_commit_message, get_repo_git_state
from .ios_deploy import IOSDeployManager
from .projects import create_project, scan_projects
from .security import SecurityError, SlidingWindowRateLimiter, fetch_url_text, safe_resolve_under, verify_bearer_token
from .system import collect_pulse
from .usage import fetch_usage_limits
from .vault import capture_to_inbox, search_vault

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


class AgentRunRequest(BaseModel):
    agent: Literal["claude", "codex", "agy", "gemini"] = "codex"
    prompt: str = Field(min_length=1, max_length=20000)
    workspace: str | None = Field(default="scratch", max_length=512)
    mode: Literal["plan", "execute"] = "plan"
    effort: Literal["low", "medium", "high", "xhigh", "persistent"] = "medium"


class AgentFollowupRequest(BaseModel):
    prompt: str = Field(min_length=1, max_length=20000)
    mode: Literal["plan", "execute"] | None = None
    effort: Literal["low", "medium", "high", "xhigh", "persistent"] | None = None
    reference_run_id: str | None = Field(default=None, max_length=64)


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


class IOSInstallRequest(BaseModel):
    scheme: str | None = Field(default=None, max_length=120)
    configuration: Literal["Debug", "Release"] = "Debug"
    launch: bool = True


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
    runner = AgentRunner(cfg, db)
    ios_deployer = IOSDeployManager(cfg)
    limiter = SlidingWindowRateLimiter()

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
    app.state.db = db
    app.state.runner = runner
    app.state.ios_deployer = ios_deployer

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
        from pathlib import Path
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
        if not target.is_file() or target.suffix.lower() not in {".png", ".jpg", ".jpeg", ".webp"}:
            raise HTTPException(status_code=404, detail="Artifact file missing")
        media_map = {
            ".png": "image/png",
            ".jpg": "image/jpeg",
            ".jpeg": "image/jpeg",
            ".webp": "image/webp",
        }
        return FileResponse(path=str(target), media_type=media_map.get(target.suffix.lower(), "application/octet-stream"))

    @app.get("/api/agents/runs/{run_id}/git")
    async def get_agent_run_git(run_id: str, _: str = Depends(require_auth)):
        from pathlib import Path
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        ws = safe_resolve_under(cfg.allowed_roots, Path(run["workspace"]))
        return await asyncio.to_thread(get_repo_git_state, ws)

    @app.post("/api/agents/runs/{run_id}/commit/draft")
    async def draft_agent_run_commit(run_id: str, _: str = Depends(require_auth)):
        from pathlib import Path
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        ws = safe_resolve_under(cfg.allowed_roots, Path(run["workspace"]))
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
        from pathlib import Path
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        ws = safe_resolve_under(cfg.allowed_roots, Path(run["workspace"]))
        try:
            result = await asyncio.to_thread(commit_workspace, ws, req.message, req.push)
            # Refresh stored git_status on this run
            db.update_run(run_id, git_status="")
            return result
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))
        except RuntimeError as exc:
            raise HTTPException(status_code=500, detail=str(exc))

    # --- iOS Build & Install (devicectl push + tailnet HTTPS OTA fallback) ---
    @app.get("/api/agents/runs/{run_id}/ios")
    async def get_agent_run_ios(run_id: str, _: str = Depends(require_auth)):
        from pathlib import Path
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        ws = safe_resolve_under(cfg.allowed_roots, Path(run["workspace"]))
        return await asyncio.to_thread(ios_deployer.detect_state, ws)

    @app.post("/api/agents/runs/{run_id}/ios/install")
    async def install_agent_run_ios(run_id: str, req: IOSInstallRequest, client_ip: str = Depends(require_auth)):
        from pathlib import Path
        if not limiter.allow(f"ios:{client_ip}", limit=10, window_seconds=60.0):
            raise HTTPException(status_code=429, detail="iOS build rate limit exceeded")
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        ws = safe_resolve_under(cfg.allowed_roots, Path(run["workspace"]))
        try:
            return await ios_deployer.start_install(
                ws,
                run_id=run_id,
                scheme=req.scheme,
                configuration=req.configuration,
                launch=req.launch,
            )
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))

    @app.get("/api/ios/builds/{build_id}")
    async def get_ios_build(build_id: str, _: str = Depends(require_auth)):
        job = ios_deployer.get_job(build_id)
        if not job:
            raise HTTPException(status_code=404, detail="Build not found")
        return job

    # OTA endpoints intentionally omit Bearer auth because Apple's itunesstored
    # cannot send custom Authorization headers. Access requires a 192-bit CSPRNG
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
            return await runner.start_run(
                agent=parent["agent"],
                prompt=req.prompt,
                workspace=parent["workspace"],
                mode=req.mode or parent["mode"],
                parent_run_id=run_id,
                effort=req.effort or parent.get("effort") or "medium",
                reference_run_id=req.reference_run_id,
            )
        except (ValueError, RuntimeError) as exc:
            raise HTTPException(status_code=400, detail=str(exc))

    @app.get("/api/agents/codex/effort")
    async def get_codex_effort(_: str = Depends(require_auth)):
        from pathlib import Path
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
        from pathlib import Path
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

    # --- iOS Build & Install (devicectl push + tailnet HTTPS OTA fallback) ---
    @app.get("/api/agents/runs/{run_id}/ios")
    async def get_agent_run_ios(run_id: str, _: str = Depends(require_auth)):
        from pathlib import Path
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        ws = safe_resolve_under(cfg.allowed_roots, Path(run["workspace"]))
        return await asyncio.to_thread(ios_deployer.detect_state, ws)

    @app.post("/api/agents/runs/{run_id}/ios/install")
    async def install_agent_run_ios(run_id: str, req: IOSInstallRequest, client_ip: str = Depends(require_auth)):
        from pathlib import Path
        if not limiter.allow(f"ios:{client_ip}", limit=10, window_seconds=60.0):
            raise HTTPException(status_code=429, detail="iOS build rate limit exceeded")
        run = db.get_run(run_id)
        if not run:
            raise HTTPException(status_code=404, detail="Run not found")
        ws = safe_resolve_under(cfg.allowed_roots, Path(run["workspace"]))
        try:
            return await ios_deployer.start_install(
                ws,
                run_id=run_id,
                scheme=req.scheme,
                configuration=req.configuration,
                launch=req.launch,
            )
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))

    @app.get("/api/ios/builds/{build_id}")
    async def get_ios_build(build_id: str, _: str = Depends(require_auth)):
        job = ios_deployer.get_job(build_id)
        if not job:
            raise HTTPException(status_code=404, detail="Build not found")
        return job

    # OTA endpoints intentionally omit Bearer auth because Apple's itunesstored
    # cannot send custom Authorization headers. Access requires a 192-bit CSPRNG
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
