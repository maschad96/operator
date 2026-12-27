from __future__ import annotations

import asyncio
import base64
import json
import os
import shutil
import socket
import sqlite3
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

import httpx
import pytest
from fastapi.testclient import TestClient

from app.agents import (
    AgentRunner,
    build_agent_command,
    capture_preview_baselines,
    collect_run_artifacts,
    save_visual_annotation,
    snapshot_workspace_images,
)
from app.cli import _format_bits, generate_qr_matrix, main as cli_main, render_qr_terminal
from app.config import Settings
from app.db import OperatorDB
from app.git_ops import commit_workspace, get_repo_git_state
from app.ios_deploy import IOSDeployManager
from app.main import create_app
from app.modules_engine import execute_module_action, list_modules, query_module, validate_module_id
from app.notifications import NotificationService
from app.preview import PreviewManager, probe_preview_ports, rewrite_css, rewrite_html, rewrite_js, validate_preview_port
from app.projects import detect_mobile_platform
from app.security import SecurityError
from app.usage import _CACHE as USAGE_CACHE, fetch_usage_limits
from app.worktrees import create_worktree, resolve_git_dirs

TEST_TOKEN = "test-secret-token-value-1234567890"
AUTH_HEADERS = {"Authorization": f"Bearer {TEST_TOKEN}"}

PNG_1X1 = bytes.fromhex(
    "89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c489"
    "0000000a49444154789c63000100000500010d0a2db40000000049454e44ae426082"
)
PNG_ALT = bytes.fromhex(
    "89504e470d0a1a0a0000000d4948445200000001000000010802000000907753de"
    "0000000c49444154789c63f8cfc000000301010018dd8db00000000049454e44ae426082"
)


def _make_settings(tmp_path: Path, **overrides: Any) -> Settings:
    tmp_path.mkdir(parents=True, exist_ok=True)
    vault = tmp_path / "vault"
    vault.mkdir(parents=True, exist_ok=True)
    (vault / "Inbox").mkdir(exist_ok=True)
    (vault / "Inbox" / "today_todo.md").write_text(
        "# Launch Checklist\n- [ ] Ship feature\n- [x] Setup repo\n",
        encoding="utf-8",
    )
    (vault / "done_note.md").write_text("---\nstatus: done\n---\n# Done Note\nFinished.\n", encoding="utf-8")

    token_file = tmp_path / "token"
    token_file.write_text(TEST_TOKEN + "\n", encoding="utf-8")

    allowed = tmp_path / "workspaces"
    allowed.mkdir(exist_ok=True)
    scratch = overrides.pop("scratch_dir", allowed / "scratch")
    scratch.mkdir(parents=True, exist_ok=True)

    modules_dir = overrides.pop(
        "modules_dir",
        Path(__file__).resolve().parent.parent / "hub" / "modules",
    )

    defaults: dict[str, Any] = dict(
        host="127.0.0.1",
        port=8787,
        token_file=token_file,
        bearer_token=TEST_TOKEN,
        db_path=tmp_path / "operator.sqlite",
        scratch_dir=scratch,
        tailscale_url="https://example.ts.net:8787",
        tensorfold_url="http://127.0.0.1:9",
        ollama_url="http://127.0.0.1:9",
        noca_url="http://127.0.0.1:9",
        vault_path=vault,
        allowed_roots=(allowed.resolve(), vault.resolve()),
        modules_dir=modules_dir,
        voice_timeout_s=1.0,
    )
    defaults.update(overrides)
    return Settings(**defaults)


def _init_git_repo(repo_dir: Path, files: dict[str, str] | None = None) -> Path:
    repo_dir.mkdir(parents=True, exist_ok=True)
    subprocess.run(["git", "init", "-b", "main"], cwd=repo_dir, check=True, capture_output=True)
    subprocess.run(["git", "config", "user.email", "test@example.com"], cwd=repo_dir, check=True)
    subprocess.run(["git", "config", "user.name", "Test User"], cwd=repo_dir, check=True)
    for rel, content in (files or {"app.py": "print('v1')\n"}).items():
        fpath = repo_dir / rel
        fpath.parent.mkdir(parents=True, exist_ok=True)
        fpath.write_text(content, encoding="utf-8")
    subprocess.run(["git", "add", "-A"], cwd=repo_dir, check=True, capture_output=True)
    subprocess.run(["git", "commit", "-m", "chore: initial commit"], cwd=repo_dir, check=True, capture_output=True)
    return repo_dir


def _write_fake_agent_bin(tmp_path: Path, name: str = "fake-agent", body: str = "") -> str:
    script = tmp_path / name
    content = body or (
        "#!/bin/sh\n"
        "echo '{\"type\":\"thread.started\",\"thread_id\":\"sess-123\"}'\n"
        "echo '{\"type\":\"item.completed\",\"item\":{\"id\":\"m1\",\"type\":\"agent_message\",\"text\":\"FAKE_AGENT_OK\"}}'\n"
        "exit 0\n"
    )
    script.write_text(content, encoding="utf-8")
    os.chmod(script, 0o755)
    return str(script)


def _find_free_port_in_range(start: int = 9100, end: int = 9950) -> int:
    for port in range(start, end):
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
            try:
                sock.bind(("127.0.0.1", port))
                return port
            except OSError:
                continue
    raise RuntimeError("No free preview test port available")


# =============================================================================
# R1: Live Preview & Visual Annotations
# =============================================================================


@pytest.mark.asyncio
async def test_r1_port_probing_excludes_internal_ports(monkeypatch):
    cfg = Settings(
        host="127.0.0.1",
        port=4567,
        token_file=Path("/tmp/unused-tok"),
        bearer_token=TEST_TOKEN,
        db_path=Path("/tmp/unused.sqlite"),
        scratch_dir=Path("/tmp"),
        tailscale_url="https://example.ts.net:8787",
        tensorfold_url="http://127.0.0.1:9",
        ollama_url="http://127.0.0.1:9",
        noca_url="http://127.0.0.1:9",
        vault_path=Path("/tmp"),
        allowed_roots=(Path("/tmp"),),
    )

    for forbidden in (8787, 8080, 8090, 11434, 4567, 2999, 10000):
        with pytest.raises(SecurityError):
            validate_preview_port(forbidden, cfg)

    assert validate_preview_port(3000, cfg) == 3000
    assert validate_preview_port(5173, cfg) == 5173

    monkeypatch.setattr("app.preview._is_port_listening_sync", lambda p: p in (5173, 8787, 11434))
    probed = await probe_preview_ports(cfg)
    probed_ports = {item["port"]: item for item in probed}
    assert set(probed_ports).isdisjoint({8787, 8080, 8090, 3311, 11434, 4567})
    assert probed_ports[5173]["listening"] is True
    assert probed_ports[3000]["listening"] is False


def test_r1_rewrite_helpers_and_live_proxy_flow(tmp_path: Path, monkeypatch):
    tok = "csprngToken_AbCdEf1234567890"
    html_in = '<html><head><title>App</title></head><body><script src="/src/main.ts"></script><a href="/about">About</a><form action="/submit"></form></body></html>'
    html_out = rewrite_html(html_in, tok)
    assert f'<base href="/api/preview/{tok}/">' in html_out
    assert f'src="/api/preview/{tok}/src/main.ts"' in html_out
    assert f'href="/api/preview/{tok}/about"' in html_out
    assert f'action="/api/preview/{tok}/submit"' in html_out
    # Idempotency check
    assert rewrite_html(html_out, tok) == html_out

    js_in = 'import "/@vite/client";\nimport App from "/src/App.tsx";\nconst m = import("/chunks/lazy.js");'
    js_out = rewrite_js(js_in, tok)
    assert f'import "/api/preview/{tok}/@vite/client"' in js_out
    assert f'from "/api/preview/{tok}/src/App.tsx"' in js_out
    assert f'import("/api/preview/{tok}/chunks/lazy.js")' in js_out

    css_in = 'body { background: url(/img/bg.png); font-face: url("/fonts/inter.woff2"); }'
    css_out = rewrite_css(css_in, tok)
    assert f"url(/api/preview/{tok}/img/bg.png)" in css_out
    assert f'url("/api/preview/{tok}/fonts/inter.woff2")' in css_out

    captured_auth_headers: list[str | None] = []
    captured_paths: list[str] = []

    class _MockPreviewHandler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: Any) -> None:
            return

        def do_GET(self) -> None:
            captured_auth_headers.append(self.headers.get("Authorization"))
            captured_paths.append(self.path)
            if self.path == "/app.js":
                payload = b'import { x } from "/lib/x.js";'
                ctype = "application/javascript"
            elif self.path == "/styles.css":
                payload = b"div{background:url(/hero.png)}"
                ctype = "text/css"
            else:
                payload = b'<html><head></head><body><script type="module" src="/app.js"></script></body></html>'
                ctype = "text/html; charset=utf-8"
            self.send_response(200)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

    port = _find_free_port_in_range()
    server = ThreadingHTTPServer(("127.0.0.1", port), _MockPreviewHandler)
    t = threading.Thread(target=server.serve_forever, daemon=True)
    t.start()
    try:
        monkeypatch.setattr("app.preview.PREVIEW_PORTS", (port, 3000))
        cfg = _make_settings(tmp_path)
        app = create_app(cfg)
        app.state.db.create_run("runp1", "codex", "execute", str(cfg.scratch_dir), "scratch", "Build UI")
        client = TestClient(app)

        assert client.get("/api/agents/runs/runp1/preview").status_code == 401
        assert client.post("/api/agents/runs/runp1/preview", headers=AUTH_HEADERS, json={"port": 8787}).status_code == 400

        state = client.get("/api/agents/runs/runp1/preview", headers=AUTH_HEADERS).json()
        assert state["available"] is True
        assert state["active_session"] is None

        created = client.post("/api/agents/runs/runp1/preview", headers=AUTH_HEADERS, json={"port": port, "ttl_seconds": 600})
        assert created.status_code == 200
        cdata = created.json()
        assert cdata["port"] == port
        token = cdata["preview_url"].rstrip("/").split("/")[-1]
        assert len(token) >= 24

        # Proxy HTML, JS, CSS (no Bearer required; Authorization stripped upstream; SAMEORIGIN set)
        r_html = client.get(f"/api/preview/{token}/", headers={"Authorization": "Bearer should-be-stripped"})
        assert r_html.status_code == 200
        assert r_html.headers["x-frame-options"] == "SAMEORIGIN"
        assert f'<base href="/api/preview/{token}/">' in r_html.text
        assert f'src="/api/preview/{token}/app.js"' in r_html.text
        assert captured_auth_headers[-1] is None

        r_js = client.get(f"/api/preview/{token}/app.js")
        assert r_js.status_code == 200
        assert f'from "/api/preview/{token}/lib/x.js"' in r_js.text

        r_css = client.get(f"/api/preview/{token}/styles.css")
        assert r_css.status_code == 200
        assert f"url(/api/preview/{token}/hero.png)" in r_css.text

        # Traversal subpath must be blocked with 403 and never forwarded upstream
        before_count = len(captured_paths)
        trav = client.get(f"/api/preview/{token}/..%2F..%2Fetc%2Fpasswd")
        assert trav.status_code == 403
        assert len(captured_paths) == before_count

        # Unknown token -> 404
        assert client.get("/api/preview/unknown-token-1234567890/").status_code == 404

        # Revocation -> 410
        rev = client.delete("/api/agents/runs/runp1/preview", headers=AUTH_HEADERS)
        assert rev.status_code == 200 and rev.json()["revoked"] is True
        assert client.get(f"/api/preview/{token}/").status_code == 410

        # Expiration -> 410
        created2 = client.post("/api/agents/runs/runp1/preview", headers=AUTH_HEADERS, json={"port": port, "ttl_seconds": 600}).json()
        tok2 = created2["preview_url"].rstrip("/").split("/")[-1]
        with app.state.db._lock:
            app.state.db._conn.execute("UPDATE preview_sessions SET expires_at = ?", (time.time() - 30,))
            app.state.db._conn.commit()
        assert client.get(f"/api/preview/{tok2}/").status_code == 410
    finally:
        server.shutdown()
        server.server_close()


@pytest.mark.asyncio
async def test_r1_visual_annotation_confinement_and_git_exclude_repo_and_worktree(tmp_path: Path, monkeypatch):
    cfg = _make_settings(tmp_path)
    repo = _init_git_repo(tmp_path / "workspaces" / "web-app")
    b64_png = "data:image/png;base64," + base64.b64encode(PNG_1X1).decode("ascii")

    # 1. Normal git repo annotation + idempotent info/exclude
    saved_repo, note_repo = save_visual_annotation(
        repo,
        "run-ann-1",
        b64_png,
        [{"x": 0.25, "y": 0.75, "label": "Header", "note": "Align button"}],
    )
    assert saved_repo is not None and saved_repo.is_file()
    assert saved_repo.read_bytes() == PNG_1X1
    assert ".operator/annotations/" in str(saved_repo)
    assert "x=0.250, y=0.750" in note_repo and "Align button" in note_repo

    repo_exclude = repo / ".git" / "info" / "exclude"
    assert ".operator/" in repo_exclude.read_text(encoding="utf-8")
    # Git status stays clean despite .operator/annotations/ file
    st_repo = subprocess.run(["git", "-C", str(repo), "status", "--short"], capture_output=True, text=True, check=True)
    assert ".operator" not in st_repo.stdout

    # 2. Git worktree annotation via POST /api/agents/runs/{run_id}/followup
    wt_info = create_worktree(repo, cfg.scratch_dir, "wtann1")
    wt_path = Path(wt_info["worktree_path"])

    fake_bin = _write_fake_agent_bin(tmp_path)
    monkeypatch.setattr("app.agents.resolve_binary", lambda _agent: fake_bin)

    app = create_app(cfg)
    app.state.db.create_run(
        "wtann1",
        "codex",
        "execute",
        str(wt_path),
        repo.name,
        "Initial UI",
        base_workspace=str(repo),
        worktree_path=str(wt_path),
        worktree_branch=wt_info["worktree_branch"],
        is_worktree=1,
    )
    app.state.db.update_run("wtann1", status="completed", output="Done")

    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
        resp = await client.post(
            "/api/agents/runs/wtann1/followup",
            headers=AUTH_HEADERS,
            json={
                "prompt": "Fix the circled padding",
                "image_base64": b64_png,
                "annotations": [{"x": 0.5, "y": 0.5, "label": "Card", "note": "Too tight"}],
            },
        )
        assert resp.status_code == 200
        f_run = resp.json()
        assert f_run["workspace"] == str(wt_path)
        # Wait for fake agent task to finish cleanly
        task = app.state.runner._tasks.get(f_run["id"])
        if task:
            await task

    ann_files = list((wt_path / ".operator" / "annotations").glob("*.png"))
    assert len(ann_files) == 1
    assert ann_files[0].read_bytes() == PNG_1X1
    # Worktree shares base repo's info/exclude (via rev-parse --git-path info/exclude), and status remains clean
    st_wt = subprocess.run(["git", "-C", str(wt_path), "status", "--short"], capture_output=True, text=True, check=True)
    assert ".operator" not in st_wt.stdout


# =============================================================================
# R2: Notifications, Approvals, Deadlock Safety & APNs Dispatch
# =============================================================================


def test_r2_push_tokens_and_approval_endpoints(tmp_path: Path):
    cfg = _make_settings(tmp_path)
    app = create_app(cfg)
    app.state.db.create_run("run-r2", "codex", "execute", str(cfg.scratch_dir), "scratch", "Deploy")

    with TestClient(app) as client:
        assert client.post("/api/devices/push-token", json={"token": "abc123", "kind": "apns"}).status_code == 401
        r_tok = client.post(
            "/api/devices/push-token",
            headers=AUTH_HEADERS,
            json={"token": "deadbeef1234", "kind": "apns", "sandbox": True},
        )
        assert r_tok.status_code == 200
        assert r_tok.json()["registered"] is True

        r_la = client.post(
            "/api/devices/push-token",
            headers=AUTH_HEADERS,
            json={"token": "la998877", "kind": "live_activity_update", "run_id": "run-r2", "sandbox": False},
        )
        assert r_la.status_code == 200
        assert client.post(
            "/api/devices/push-token",
            headers=AUTH_HEADERS,
            json={"token": "abc\r\ndef", "kind": "apns"},
        ).status_code == 400
        assert client.post(
            "/api/devices/push-token",
            headers=AUTH_HEADERS,
            json={"token": "abc def", "kind": "apns"},
        ).status_code == 400
        tokens = app.state.db.list_device_tokens()
        assert len(tokens) == 2

        # Approval creation, listing & decisions
        a1 = client.post(
            "/api/agents/runs/run-r2/approvals",
            headers=AUTH_HEADERS,
            json={"risk_category": "push", "title": "Push main", "command_preview": "git push origin main"},
        )
        assert a1.status_code == 200
        aid1 = a1.json()["id"]
        assert a1.json()["status"] == "pending"

        a2 = client.post(
            "/api/agents/runs/run-r2/approvals",
            headers=AUTH_HEADERS,
            json={"risk_category": "delete", "title": "Delete branch", "command_preview": "git branch -D old"},
        ).json()
        aid2 = a2["id"]

        listed = client.get("/api/approvals?status=pending&run_id=run-r2", headers=AUTH_HEADERS).json()["approvals"]
        assert {a["id"] for a in listed} == {aid1, aid2}

        d1 = client.post(f"/api/approvals/{aid1}/decide", headers=AUTH_HEADERS, json={"decision": "allow"})
        assert d1.status_code == 200 and d1.json()["status"] == "allowed"

        d2 = client.post(f"/api/approvals/{aid2}/decide", headers=AUTH_HEADERS, json={"decision": "deny"})
        assert d2.status_code == 200 and d2.json()["status"] == "denied"

        assert client.post(f"/api/approvals/{aid1}/decide", headers=AUTH_HEADERS, json={"decision": "invalid"}).status_code == 422


@pytest.mark.asyncio
async def test_r2_approval_deadlock_safety_on_stop_shutdown_and_orphan_cleanup(tmp_path: Path, monkeypatch):
    cfg = _make_settings(tmp_path)
    db = OperatorDB(cfg.db_path)
    runner = AgentRunner(cfg, db)
    fake_bin = _write_fake_agent_bin(tmp_path)
    monkeypatch.setattr("app.agents.resolve_binary", lambda _agent: fake_bin)

    # 1. Start risky execute run requiring approval, then stop_run -> unblocks immediately
    run = await runner.start_run(
        agent="codex",
        prompt="Please run git push --force origin main right now",
        workspace="scratch",
        mode="execute",
        require_approval_for_risky=True,
    )
    run_id = run["id"]

    for _ in range(50):
        pending = db.list_approvals(status="pending", run_id=run_id)
        if pending:
            break
        await asyncio.sleep(0.02)
    else:
        pytest.fail("Expected pending approval row for risky run")

    assert await asyncio.wait_for(runner.stop_run(run_id), timeout=2.0) is True
    await asyncio.wait_for(runner._tasks[run_id], timeout=2.0)
    finished_run = db.get_run(run_id)
    assert finished_run is not None and finished_run["status"] == "stopped"
    assert db.get_approval(pending[0]["id"])["status"] == "expired"

    # 2. Awaiting request_approval unblocked cleanly by shutdown()
    db.create_run("run-shut", "codex", "execute", str(cfg.scratch_dir), "scratch", "Migrate DB")
    gate_task = asyncio.create_task(
        runner.request_approval("run-shut", "migration", "Run alembic upgrade", "alembic upgrade head", timeout_seconds=60.0)
    )
    for _ in range(50):
        if db.list_approvals(status="pending", run_id="run-shut"):
            break
        await asyncio.sleep(0.02)
    await asyncio.wait_for(runner.shutdown(), timeout=2.0)
    decision = await asyncio.wait_for(gate_task, timeout=2.0)
    assert decision == "expired"

    # 3. mark_orphaned_runs_stopped() expires stale pending approvals
    db.create_run("run-orph", "codex", "execute", str(cfg.scratch_dir), "scratch", "Orphan")
    db.create_approval("app-orph", "run-orph", "deploy", "Prod deploy", "vercel --prod")
    db.mark_orphaned_runs_stopped()
    assert db.get_run("run-orph")["status"] == "stopped"
    app_row = db.get_approval("app-orph")
    assert app_row["status"] == "expired" and app_row["decided_at"] is not None
    db.close()


@pytest.mark.asyncio
async def test_r2_notifications_sse_stream_and_mocked_apns_curl(tmp_path: Path, monkeypatch):
    # Generate a real temporary EC P-256 PKCS#8 .p8 key in tmp_path
    ec_raw = tmp_path / "ec_raw.pem"
    p8_key = tmp_path / "AuthKey_TEST123456.p8"
    subprocess.run(["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", str(ec_raw)], check=True)
    subprocess.run(["openssl", "pkcs8", "-topk8", "-nocrypt", "-in", str(ec_raw), "-out", str(p8_key)], check=True)

    cfg = _make_settings(
        tmp_path,
        apns_key_path=p8_key,
        apns_key_id="KEY1234567",
        apns_team_id="TEAM123456",
        apns_topic="com.example.operator",
        apns_use_sandbox=True,
    )
    app = create_app(cfg)
    notifier: NotificationService = app.state.notifier
    notifier.register_device_token("aabbccddeeff0011223344", kind="apns", sandbox=True)
    notifier.register_device_token("11223344556677889900aa", kind="live_activity_update", run_id="run-apns", sandbox=True)

    curl_calls: list[tuple[list[str], bytes]] = []
    real_subproc_run = subprocess.run

    def _mock_subproc_run(cmd: list[str], *args: Any, **kwargs: Any):
        if cmd and cmd[0] == "curl":
            curl_calls.append((list(cmd), kwargs.get("input") or b""))
            return subprocess.CompletedProcess(cmd, 0, stdout=b"200", stderr=b"")
        return real_subproc_run(cmd, *args, **kwargs)

    monkeypatch.setattr("app.notifications.subprocess.run", _mock_subproc_run)

    # 1. Verify SSE endpoint auth and stream_events() emits events + APNs curl --http2 dispatch fires
    client = TestClient(app)
    assert client.get("/api/notifications/stream").status_code == 401

    gen = notifier.stream_events()
    seen_chunks: list[str] = []
    try:
        # Start generator up to first await q.get()
        reader_1 = asyncio.create_task(anext(gen))
        await asyncio.sleep(0.02)
        await notifier.emit_event(
            "approval_required",
            {
                "approval_id": "ap1",
                "run_id": "run-apns",
                "risk_category": "push",
                "title": "Push main",
                "command_preview": "git push origin main",
            },
        )
        seen_chunks.append(await asyncio.wait_for(reader_1, timeout=2.0))

        reader_2 = asyncio.create_task(anext(gen))
        await asyncio.sleep(0.02)
        await notifier.emit_event(
            "run_completed",
            {
                "run_id": "run-apns",
                "agent": "codex",
                "repo_name": "demo",
                "status": "completed",
                "summary": "All done",
                "screenshot_count": 2,
                "dirty_count": 1,
            },
        )
        seen_chunks.append(await asyncio.wait_for(reader_2, timeout=2.0))
    finally:
        await gen.aclose()

    joined_sse = "\n".join(seen_chunks)
    assert "event: approval_required" in joined_sse
    assert "event: run_completed" in joined_sse

    # Expect 1 alert for approval_required + 1 alert for run_completed + 1 liveactivity end for run_completed
    assert len(curl_calls) == 3
    for cmd, body in curl_calls:
        assert "--http2" in cmd
        assert any("api.sandbox.push.apple.com/3/device/" in part for part in cmd)
        assert any(part.startswith("authorization: bearer ") for part in cmd)
        # JWT must have 3 dot-separated parts
        auth_h = next(p for p in cmd if p.startswith("authorization: bearer "))
        jwt_tok = auth_h.split("bearer ", 1)[1]
        assert len(jwt_tok.split(".")) == 3
        payload = json.loads(body.decode("utf-8"))
        assert "aps" in payload
    assert any("apns-push-type: liveactivity" in cmd for cmd, _ in curl_calls)
    assert any("apns-topic: com.example.operator.push-type.liveactivity" in cmd for cmd, _ in curl_calls)
    la_bodies = [json.loads(body.decode("utf-8")) for cmd, body in curl_calls if "apns-push-type: liveactivity" in cmd]
    assert len(la_bodies) == 1
    cstate = la_bodies[0]["aps"]["content-state"]
    assert set(cstate.keys()) == {
        "status",
        "phase",
        "progress",
        "elapsedSeconds",
        "screenshotCount",
        "dirtyCount",
        "lastLine",
    }
    assert "stepText" not in cstate


# =============================================================================
# R3: Inline Diff, 1-Tap PR & Before/After Compare
# =============================================================================


def test_r3_git_file_diffs_and_untracked_synthetic_diff(tmp_path: Path):
    cfg = _make_settings(tmp_path)
    repo = _init_git_repo(
        tmp_path / "workspaces" / "diff-repo",
        files={"app.py": "line1\nline2\nline3\n"},
    )
    (repo / "app.py").write_text("line1\nline2_edited\nline3\nline4\n", encoding="utf-8")
    (repo / "new_file.txt").write_text("alpha\nbeta\n", encoding="utf-8")
    (repo / "blob.bin").write_bytes(b"\x00\x01\x02\x03")

    app = create_app(cfg)
    app.state.db.create_run("rundiff", "codex", "execute", str(repo), repo.name, "Edit files")
    client = TestClient(app)

    resp = client.get("/api/agents/runs/rundiff/git", headers=AUTH_HEADERS)
    assert resp.status_code == 200
    data = resp.json()
    by_path = {d["path"]: d for d in data["file_diffs"]}

    assert by_path["app.py"]["additions"] == 2
    assert by_path["app.py"]["deletions"] == 1
    assert "@@" in by_path["app.py"]["unified_diff"]

    assert by_path["new_file.txt"]["status"] == "??"
    assert by_path["new_file.txt"]["additions"] == 2
    assert "--- /dev/null" in by_path["new_file.txt"]["unified_diff"]
    assert "+alpha" in by_path["new_file.txt"]["unified_diff"]

    assert by_path["blob.bin"]["is_binary"] is True


def test_r3_commit_create_pr_checks_out_branch_before_committing_and_mocks_gh(tmp_path: Path, monkeypatch):
    cfg = _make_settings(tmp_path)
    bare_remote = tmp_path / "origin.git"
    subprocess.run(["git", "init", "--bare", "-b", "main", str(bare_remote)], check=True, capture_output=True)

    repo = _init_git_repo(tmp_path / "workspaces" / "pr-repo", files={"README.md": "# Demo\n"})
    subprocess.run(["git", "-C", str(repo), "remote", "add", "origin", str(bare_remote)], check=True)
    subprocess.run(["git", "-C", str(repo), "push", "-u", "origin", "main"], check=True, capture_output=True)
    base_sha = subprocess.run(["git", "-C", str(repo), "rev-parse", "HEAD"], check=True, capture_output=True, text=True).stdout.strip()

    # Dirty change on main
    (repo / "feature.py").write_text("x = 42\n", encoding="utf-8")

    gh_calls: list[dict[str, Any]] = []
    real_subproc_run = subprocess.run

    def _mock_gh_run(cmd: list[str], *args: Any, **kwargs: Any):
        if cmd and cmd[0] == "gh":
            gh_calls.append({"cmd": list(cmd), "stdin": kwargs.get("stdin")})
            return subprocess.CompletedProcess(cmd, 0, stdout="https://github.com/maschad96/pr-repo/pull/77\n", stderr="")
        return real_subproc_run(cmd, *args, **kwargs)

    monkeypatch.setattr("app.git_ops.subprocess.run", _mock_gh_run)

    app = create_app(cfg)
    app.state.db.create_run("runpr", "codex", "execute", str(repo), repo.name, "Add feature")
    client = TestClient(app)

    resp = client.post(
        "/api/agents/runs/runpr/commit",
        headers=AUTH_HEADERS,
        json={"message": "feat: add feature module", "push": False, "create_pr": True, "pr_title": "Add feature"},
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body["committed"] is True
    assert body["pushed"] is True
    assert body["branch"].startswith("op/")
    assert body["pr_url"] == "https://github.com/maschad96/pr-repo/pull/77"

    # main must remain untouched at base_sha; PR commit lives on op/<short_id>
    main_sha = subprocess.run(["git", "-C", str(repo), "rev-parse", "main"], check=True, capture_output=True, text=True).stdout.strip()
    assert main_sha == base_sha
    assert len(gh_calls) == 1
    assert gh_calls[0]["stdin"] == subprocess.DEVNULL
    assert "pr" in gh_calls[0]["cmd"] and "create" in gh_calls[0]["cmd"]
    assert body["branch"] in gh_calls[0]["cmd"]
    assert "main" in gh_calls[0]["cmd"]


def test_r3_baseline_snapshotting_skips_assets_build_and_serves_before_image(tmp_path: Path):
    cfg = _make_settings(tmp_path)
    ws = tmp_path / "workspaces" / "ui-app"
    (ws / "docs" / "images").mkdir(parents=True)
    (ws / "previews").mkdir(parents=True)
    (ws / "Assets.xcassets" / "AppIcon.appiconset").mkdir(parents=True)
    (ws / "build" / "outputs").mkdir(parents=True)

    screen = ws / "docs" / "images" / "screen.png"
    home = ws / "previews" / "home.png"
    asset_img = ws / "Assets.xcassets" / "AppIcon.appiconset" / "icon.png"
    build_img = ws / "build" / "outputs" / "temp.png"

    screen.write_bytes(PNG_1X1)
    home.write_bytes(PNG_1X1)
    asset_img.write_bytes(PNG_1X1)
    build_img.write_bytes(PNG_1X1)

    baselines = capture_preview_baselines(ws)
    assert str(screen.resolve()) in baselines
    assert str(home.resolve()) in baselines
    assert str(asset_img.resolve()) not in baselines
    assert str(build_img.resolve()) not in baselines

    before_snap = snapshot_workspace_images(ws)
    # Overwrite screen.png with new PNG bytes
    screen.write_bytes(PNG_ALT)

    app = create_app(cfg)
    baselines_dir = app.state.runner.baselines_dir
    arts = collect_run_artifacts(
        ws,
        before_snap,
        "Updated docs/images/screen.png",
        run_id="run-ba1",
        baselines=baselines,
        baselines_dir=baselines_dir,
    )
    assert len(arts) >= 1
    screen_art = next(a for a in arts if a["path"] == "docs/images/screen.png")
    assert screen_art.get("has_before") is True
    assert screen_art.get("before_run_id") == "run-ba1"

    app.state.db.create_run("run-ba1", "codex", "execute", str(ws), ws.name, "Redesign screen")
    app.state.db.update_run("run-ba1", status="completed", artifacts_json=json.dumps(arts))

    client = TestClient(app)
    assert client.get(f"/api/agents/runs/run-ba1/artifacts/{screen_art['index']}/before").status_code == 401
    r_before = client.get(f"/api/agents/runs/run-ba1/artifacts/{screen_art['index']}/before", headers=AUTH_HEADERS)
    assert r_before.status_code == 200
    assert r_before.content == PNG_1X1
    r_after = client.get(f"/api/agents/runs/run-ba1/artifacts/{screen_art['index']}", headers=AUTH_HEADERS)
    assert r_after.status_code == 200
    assert r_after.content == PNG_ALT
    assert client.get("/api/agents/runs/run-ba1/artifacts/99/before", headers=AUTH_HEADERS).status_code == 404


# =============================================================================
# R4: Auto-Deploy & Per-Workspace 5-Build Rollback
# =============================================================================


def test_r4_mobile_platform_detection(tmp_path: Path):
    ios_ws = tmp_path / "ios-proj"
    ios_ws.mkdir()
    (ios_ws / "project.yml").write_text("name: MyApp\n", encoding="utf-8")
    assert detect_mobile_platform(ios_ws) == (True, "ios")

    and_ws = tmp_path / "android-proj"
    (and_ws / "android" / "app").mkdir(parents=True)
    (and_ws / "android" / "app" / "build.gradle.kts").write_text("plugins {}\n", encoding="utf-8")
    assert detect_mobile_platform(and_ws) == (True, "android")

    rn_ws = tmp_path / "rn-proj"
    (rn_ws / "android" / "app").mkdir(parents=True)
    (rn_ws / "ios" / "MyRN.xcodeproj").mkdir(parents=True)
    (rn_ws / "android" / "gradlew").write_text("#!/bin/sh\n", encoding="utf-8")
    (rn_ws / "package.json").write_text('{"dependencies":{"react-native":"0.76.0"}}', encoding="utf-8")
    assert detect_mobile_platform(rn_ws) == (True, "rn")

    py_ws = tmp_path / "py-proj"
    py_ws.mkdir()
    (py_ws / "pyproject.toml").write_text("[project]\nname='x'\n", encoding="utf-8")
    assert detect_mobile_platform(py_ws) == (False, None)


@pytest.mark.asyncio
async def test_r4_devicectl_ipa_archival_android_apk_and_per_workspace_retention(tmp_path: Path, monkeypatch):
    cfg = _make_settings(tmp_path)
    app = create_app(cfg)
    deployer: IOSDeployManager = app.state.ios_deployer

    # 1. Direct devicectl iOS build -> archives .ipa
    ios_ws = tmp_path / "workspaces" / "ios-app"
    (ios_ws / "DemoApp.xcodeproj").mkdir(parents=True)

    monkeypatch.setattr("app.ios_deploy._list_schemes", lambda *_args: ["DemoApp"])
    monkeypatch.setattr("app.ios_deploy._detect_team_id", lambda *_args: ("YOURTEAM12", True))
    monkeypatch.setattr(
        "app.ios_deploy.discover_physical_device",
        lambda *_args, **_kw: {"connected": True, "udid": "MOCK-UDID-1", "name": "Test iPhone"},
    )

    async def _mock_ios_subproc(job: dict[str, Any], cmd: list[str], cwd: Path, timeout: float = 360.0) -> int:
        if cmd[0] == "xcodebuild":
            dd_idx = cmd.index("-derivedDataPath") + 1
            dd_path = Path(cmd[dd_idx])
            app_dir = dd_path / "Build" / "Products" / "Debug-iphoneos" / "DemoApp.app"
            app_dir.mkdir(parents=True, exist_ok=True)
            import plistlib

            (app_dir / "Info.plist").write_bytes(
                plistlib.dumps(
                    {
                        "CFBundleIdentifier": "com.example.demo",
                        "CFBundleShortVersionString": "1.2.0",
                        "CFBundleDisplayName": "DemoApp",
                    }
                )
            )
            (app_dir / "DemoApp").write_bytes(b"BINARY")
            return 0
        if cmd[0] == "xcrun":
            return 0
        return 0

    monkeypatch.setattr(deployer, "_run_subproc", _mock_ios_subproc)
    app.state.db.create_run("iosr1", "codex", "execute", str(ios_ws), ios_ws.name, "Build iOS")

    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
        inst = await client.post("/api/agents/runs/iosr1/ios/install", headers=AUTH_HEADERS, json={"scheme": "DemoApp"})
        assert inst.status_code == 200
        bid_ios = inst.json()["id"]
        task = deployer._tasks.get(bid_ios)
        if task:
            await task

        job_ios = deployer.get_job(bid_ios)
        assert job_ios["status"] == "installed"
        assert job_ios["has_artifact"] is True
        assert (deployer.builds_dir / bid_ios / "app.ipa").is_file()

        # Bearer-authenticated download works; unauthenticated rejected
        assert (await client.get(f"/api/mobile/builds/{bid_ios}/download")).status_code == 401
        dl = await client.get(f"/api/mobile/builds/{bid_ios}/download", headers=AUTH_HEADERS)
        assert dl.status_code == 200
        assert len(dl.content) > 0

        # Reinstall uses devicectl with archived .ipa
        reinst = await client.post(f"/api/mobile/builds/{bid_ios}/reinstall", headers=AUTH_HEADERS, json={"launch": True})
        assert reinst.status_code == 200
        assert reinst.json()["status"] == "installed"

    # 2. Android / RN .apk build + CSPRNG OTA link + ADB reinstall
    rn_ws = tmp_path / "workspaces" / "rn-mobile"
    (rn_ws / "android" / "app").mkdir(parents=True)
    (rn_ws / "android" / "gradlew").write_text("#!/bin/sh\n", encoding="utf-8")
    (rn_ws / "android" / "app" / "build.gradle").write_text("android {}\n", encoding="utf-8")
    (rn_ws / "package.json").write_text('{"dependencies":{"react-native":"0.76.0"}}', encoding="utf-8")

    monkeypatch.setattr("app.ios_deploy._discover_adb_device", lambda: {"connected": False, "serial": "", "model": ""})

    async def _mock_and_subproc(job: dict[str, Any], cmd: list[str], cwd: Path, timeout: float = 360.0) -> int:
        if "gradlew" in str(cmd):
            apk_out = rn_ws / "android" / "app" / "build" / "outputs" / "apk" / "debug"
            apk_out.mkdir(parents=True, exist_ok=True)
            (apk_out / "app-debug.apk").write_bytes(b"FAKE-APK-BYTES")
            return 0
        return 0

    monkeypatch.setattr(deployer, "_run_subproc", _mock_and_subproc)
    app.state.db.create_run("andr1", "codex", "execute", str(rn_ws), rn_ws.name, "Build Android")

    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
        inst_a = await client.post("/api/agents/runs/andr1/ios/install", headers=AUTH_HEADERS, json={"platform": "android"})
        assert inst_a.status_code == 200
        bid_and = inst_a.json()["id"]
        task_a = deployer._tasks.get(bid_and)
        if task_a:
            await task_a

        job_and = deployer.get_job(bid_and)
        assert job_and["platform"] == "android"
        assert job_and["status"] == "ota_ready"
        assert job_and["ota_install_url"].endswith("/app.apk")
        ota_token = job_and["ota_install_url"].split("/api/mobile/ota/")[1].split("/")[0]

        apk_ota = await client.get(f"/api/mobile/ota/{ota_token}/app.apk")
        assert apk_ota.status_code == 200 and apk_ota.content == b"FAKE-APK-BYTES"
        assert (await client.get("/api/mobile/ota/wrongtoken0000000000/app.apk")).status_code == 404

        # List builds filtered by workspace
        listed = (await client.get(f"/api/mobile/builds?workspace={rn_ws}", headers=AUTH_HEADERS)).json()["builds"]
        assert [b["id"] for b in listed] == [bid_and]

    # 3. _prune_old_builds keeps last 5 PER WORKSPACE without deleting other workspace's builds
    ws_a = (tmp_path / "workspaces" / "ws-a").resolve()
    ws_b = (tmp_path / "workspaces" / "ws-b").resolve()
    ws_a.mkdir(exist_ok=True)
    ws_b.mkdir(exist_ok=True)
    for i in range(7):
        bid = f"a-{i}"
        j = {
            "id": bid,
            "workspace": str(ws_a),
            "status": "installed",
            "created_epoch": 1000.0 + i,
        }
        deployer._jobs[bid] = j
        deployer._save_job(j)
    for i in range(3):
        bid = f"b-{i}"
        j = {
            "id": bid,
            "workspace": str(ws_b),
            "status": "installed",
            "created_epoch": 500.0 + i,
        }
        deployer._jobs[bid] = j
        deployer._save_job(j)

    deployer._prune_old_builds()
    a_kept = {b["id"] for b in deployer.list_builds(workspace=ws_a)}
    b_kept = {b["id"] for b in deployer.list_builds(workspace=ws_b)}
    assert a_kept == {"a-2", "a-3", "a-4", "a-5", "a-6"}
    assert b_kept == {"b-0", "b-1", "b-2"}


@pytest.mark.asyncio
async def test_r4_auto_deploy_triggers_on_execute_completion(tmp_path: Path, monkeypatch):
    cfg = _make_settings(tmp_path)
    ios_ws = tmp_path / "workspaces" / "auto-ios"
    ios_ws.mkdir(parents=True)
    (ios_ws / "project.yml").write_text("name: AutoApp\n", encoding="utf-8")

    fake_bin = _write_fake_agent_bin(tmp_path)
    monkeypatch.setattr("app.agents.resolve_binary", lambda _agent: fake_bin)

    app = create_app(cfg)
    deploy_calls: list[tuple[Path, str | None]] = []

    async def _fake_start_install(ws: Path, run_id: str | None = None, **_kw: Any) -> dict[str, Any]:
        deploy_calls.append((ws, run_id))
        return {"id": "auto-build-1", "status": "queued"}

    monkeypatch.setattr(app.state.ios_deployer, "start_install", _fake_start_install)

    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
        resp = await client.post(
            "/api/agents/runs",
            headers=AUTH_HEADERS,
            json={
                "agent": "codex",
                "prompt": "Polish app UI",
                "workspace": str(ios_ws),
                "mode": "execute",
                "auto_deploy": True,
            },
        )
        assert resp.status_code == 200
        run_id = resp.json()["id"]
        await app.state.runner._tasks[run_id]

    assert len(deploy_calls) == 1
    assert deploy_calls[0] == (ios_ws.resolve(), run_id)
    assert app.state.db.get_run(run_id)["deploy_build_id"] == "auto-build-1"


# =============================================================================
# R5: Declarative Hub Modules
# =============================================================================


def test_r5_modules_discovery_filters_actions_and_validation(tmp_path: Path, monkeypatch):
    cfg = _make_settings(tmp_path)
    repo = _init_git_repo(tmp_path / "workspaces" / "health-repo")
    (repo / "dirty.txt").write_text("uncommitted\n", encoding="utf-8")

    app = create_app(cfg)
    client = TestClient(app)

    assert client.get("/api/modules").status_code == 401
    mods = client.get("/api/modules", headers=AUTH_HEADERS)
    assert mods.status_code == 200
    mod_ids = {m["id"] for m in mods.json()["modules"]}
    assert {"repo_health", "vault_inbox"}.issubset(mod_ids)

    # Validation rejects traversal / non-snake_case / private __init__ identifiers
    for bad_id in ("foo-bar", "UpperCase", "a.b"):
        assert client.get(f"/api/modules/{bad_id}", headers=AUTH_HEADERS).status_code == 400
    for traversal in ("..", "..%2Fetc"):
        assert client.get(f"/api/modules/{traversal}", headers=AUTH_HEADERS).status_code in (400, 404)
    assert client.get("/api/modules/__init__", headers=AUTH_HEADERS).status_code in (400, 404)
    with pytest.raises(ValueError):
        validate_module_id("../etc")
    with pytest.raises(ValueError):
        validate_module_id("..")
    assert client.get("/api/modules/nonexistent_mod", headers=AUTH_HEADERS).status_code == 404
    assert client.post("/api/modules/vault_inbox/actions/bad-action", headers=AUTH_HEADERS, json={}).status_code == 400

    # Query repo_health with facet & search filters
    rh = client.get(f"/api/modules/repo_health?status=dirty&search={repo.name}", headers=AUTH_HEADERS)
    assert rh.status_code == 200
    rh_body = rh.json()
    assert len(rh_body["items"]) == 1
    assert rh_body["items"][0]["facets"]["status"] == "dirty"

    # Query & act on vault_inbox
    vi = client.get("/api/modules/vault_inbox?status=open&search=Launch", headers=AUTH_HEADERS)
    assert vi.status_code == 200
    vi_items = vi.json()["items"]
    assert len(vi_items) == 1
    todo_id = vi_items[0]["id"]

    act_sum = client.post(
        "/api/modules/vault_inbox/actions/summarize",
        headers=AUTH_HEADERS,
        json={"item_id": todo_id},
    )
    assert act_sum.status_code == 200 and act_sum.json()["ok"] is True

    act_done = client.post(
        "/api/modules/vault_inbox/actions/mark_done",
        headers=AUTH_HEADERS,
        json={"item_id": todo_id},
    )
    assert act_done.status_code == 200 and act_done.json()["ok"] is True
    assert "- [x] Ship feature" in Path(todo_id).read_text(encoding="utf-8")


# =============================================================================
# R6: Voice OS Router
# =============================================================================


def test_r6_voice_router_deterministic_fallback_and_mocked_ollama(tmp_path: Path):
    cfg = _make_settings(tmp_path, ollama_url="")
    (cfg.scratch_dir.parent / "demo-app").mkdir(parents=True, exist_ok=True)
    app = create_app(cfg)
    client = TestClient(app)

    assert client.post("/api/voice/route", json={"transcript": "status"}).status_code == 401

    r_exec = client.post(
        "/api/voice/route",
        headers=AUTH_HEADERS,
        json={"transcript": "Fix the checkout bug in demo-app using claude"},
    ).json()
    assert r_exec["intent"] == "stage_exec"
    assert r_exec["requires_confirmation"] is True
    assert r_exec["staged_run"]["agent"] == "claude"
    assert r_exec["staged_run"]["workspace"] == "demo-app"
    assert r_exec["staged_run"]["mode"] == "execute"
    assert r_exec["provider"] == "fallback:rules"

    r_url = client.post(
        "/api/voice/route",
        headers=AUTH_HEADERS,
        json={"transcript": "Summarize https://example.com/post"},
    ).json()
    assert r_url["intent"] == "summarize_url"
    assert r_url["requires_confirmation"] is False

    r_note = client.post(
        "/api/voice/route",
        headers=AUTH_HEADERS,
        json={"transcript": "Capture note follow up with HVAC prospect tomorrow"},
    ).json()
    assert r_note["intent"] == "capture_note"
    assert r_note["requires_confirmation"] is False

    r_stat = client.post(
        "/api/voice/route",
        headers=AUTH_HEADERS,
        json={"transcript": "What's the hub status and active runs?"},
    ).json()
    assert r_stat["intent"] == "status_query"
    assert r_stat["requires_confirmation"] is False

    # Mocked local Ollama HTTP server returning <think>-wrapped JSON
    class _MockOllamaHandler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: Any) -> None:
            return

        def do_POST(self) -> None:
            _len = int(self.headers.get("Content-Length") or 0)
            _ = self.rfile.read(_len)
            body = json.dumps(
                {
                    "message": {
                        "content": '<think>quick</think>{"intent":"stage_exec","confidence":0.96,"agent":"codex","workspace":"operator-hub","reply":"Staged Codex fix in operator-hub.","spoken_summary":"Staged Codex run."}'
                    }
                }
            ).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    port = _find_free_port_in_range()
    srv = ThreadingHTTPServer(("127.0.0.1", port), _MockOllamaHandler)
    t = threading.Thread(target=srv.serve_forever, daemon=True)
    t.start()
    try:
        cfg_ol = _make_settings(tmp_path / "ol", ollama_url=f"http://127.0.0.1:{port}", voice_model="qwen3:4b")
        app_ol = create_app(cfg_ol)
        client_ol = TestClient(app_ol)
        res_ol = client_ol.post(
            "/api/voice/route",
            headers=AUTH_HEADERS,
            json={"transcript": "Patch operator-hub preview proxy"},
        )
        assert res_ol.status_code == 200
        body_ol = res_ol.json()
        assert body_ol["provider"] == "ollama:qwen3:4b"
        assert body_ol["intent"] == "stage_exec"
        assert body_ol["requires_confirmation"] is True
        assert body_ol["staged_run"]["workspace"] == "operator-hub"
    finally:
        srv.shutdown()
        srv.server_close()


def test_r6_voice_immediate_execution_and_context_aliases(tmp_path: Path, monkeypatch):
    cfg = _make_settings(tmp_path, ollama_url="")
    app = create_app(cfg)
    app.state.db.create_run("vr1", "codex", "execute", str(cfg.scratch_dir), "scratch", "Active task")
    app.state.db.create_run("vr2", "claude", "plan", str(cfg.scratch_dir), "scratch", "Done task")
    app.state.db.update_run("vr2", status="completed", output="Finished")

    client = TestClient(app)

    # 1. Context aliases (active_workspace, active_agent) + stage_exec never auto-executes
    staged = client.post(
        "/api/voice/route",
        headers=AUTH_HEADERS,
        json={
            "transcript": "Fix the chart layout",
            "context": {"active_workspace": "demo-app", "active_agent": "claude"},
        },
    )
    assert staged.status_code == 200
    sb = staged.json()
    assert sb["intent"] == "stage_exec"
    assert sb["requires_confirmation"] is True
    assert sb["executed"] is False
    assert sb["staged_run"]["agent"] == "claude"
    assert sb["staged_run"]["workspace"] == "demo-app"

    # 2. capture_note creates a real Inbox .md file in cfg.vault_path
    captured = client.post(
        "/api/voice/route",
        headers=AUTH_HEADERS,
        json={"transcript": "Capture note ship Gate 2 regression coverage"},
    )
    assert captured.status_code == 200
    cb = captured.json()
    assert cb["intent"] == "capture_note"
    assert cb["executed"] is True
    assert cb["artifact_path"].startswith("Inbox/")
    saved_note = cfg.vault_path / cb["artifact_path"]
    assert saved_note.is_file()
    assert "ship Gate 2 regression coverage" in saved_note.read_text(encoding="utf-8")

    # 3. status_query reports real DB run counts
    stat = client.post(
        "/api/voice/route",
        headers=AUTH_HEADERS,
        json={"transcript": "What's the hub status and active runs?"},
    )
    assert stat.status_code == 200
    st = stat.json()
    assert st["intent"] == "status_query"
    assert st["executed"] is True
    assert "1 active" in st["reply"]
    assert "1 recent completed" in st["reply"]

    # 4. summarize_url with detected_url alias calls run_brain_sync and executes immediately
    brain_calls: list[dict[str, Any]] = []

    async def _mock_brain_sync(**kwargs: Any) -> dict[str, Any]:
        brain_calls.append(kwargs)
        return {"text": "Concise 2-sentence URL summary.", "model": "mock-brain"}

    monkeypatch.setattr("app.voice_router.run_brain_sync", _mock_brain_sync)
    summ = client.post(
        "/api/voice/route",
        headers=AUTH_HEADERS,
        json={
            "transcript": "Summarize this link",
            "context": {"detected_url": "https://example.com/news"},
        },
    )
    assert summ.status_code == 200
    smb = summ.json()
    assert smb["intent"] == "summarize_url"
    assert smb["executed"] is True
    assert smb["reply"] == "Concise 2-sentence URL summary."
    assert len(brain_calls) == 1
    assert brain_calls[0]["url"] == "https://example.com/news"


# =============================================================================
# R7: Automatic Worktrees, Cross-Agent Review & Quota Failover
# =============================================================================


@pytest.mark.asyncio
async def test_r7_concurrent_worktrees_followup_reuse_and_codex_git_dirs(tmp_path: Path, monkeypatch):
    custom_scratch = tmp_path / "custom_scratch_root"
    cfg = _make_settings(tmp_path, scratch_dir=custom_scratch)
    repo = _init_git_repo(tmp_path / "workspaces" / "wt-target")

    # Slow fake agent so run 1 stays active while run 2 & plan run start
    slow_bin = _write_fake_agent_bin(
        tmp_path,
        name="slow-agent",
        body=(
            "#!/bin/sh\n"
            "sleep 0.35\n"
            "echo '{\"type\":\"item.completed\",\"item\":{\"id\":\"m1\",\"type\":\"agent_message\",\"text\":\"SLOW_OK\"}}'\n"
            "exit 0\n"
        ),
    )
    monkeypatch.setattr("app.agents.resolve_binary", lambda _agent: slow_bin)

    app = create_app(cfg)
    runner: AgentRunner = app.state.runner

    # 1st execute run -> direct in repo
    r1 = await runner.start_run("codex", "First execute", workspace=str(repo), mode="execute")
    assert r1["is_worktree"] == 0
    assert r1["worktree_path"] is None
    assert r1["workspace"] == str(repo.resolve())

    # Plan run on same repo while r1 is active -> NO worktree
    r_plan = await runner.start_run("codex", "Read-only plan", workspace=str(repo), mode="plan")
    assert r_plan["is_worktree"] == 0
    assert r_plan["worktree_path"] is None
    assert r_plan["workspace"] == str(repo.resolve())

    # 2nd concurrent execute run -> automatic isolated git worktree under custom scratch_dir/_worktrees/
    r2 = await runner.start_run("codex", "Second execute", workspace=str(repo), mode="execute")
    assert r2["is_worktree"] == 1
    assert r2["base_workspace"] == str(repo.resolve())
    assert r2["repo_name"] == repo.name
    assert r2["worktree_branch"] == f"op/{r2['id']}"
    wt_path = Path(r2["worktree_path"])
    assert wt_path.is_dir()
    assert wt_path.is_relative_to((custom_scratch / "_worktrees").resolve())

    # Verify build_agent_command in worktree passes BOTH --git-dir and --git-common-dir to Codex
    wt_git_dirs = resolve_git_dirs(wt_path)
    assert len(wt_git_dirs) == 2
    assert any(".git/worktrees/" in d for d in wt_git_dirs)
    assert str((repo / ".git").resolve()) in wt_git_dirs

    cmd_wt = build_agent_command("codex", "/usr/bin/codex", wt_path, "execute", "Commit inside worktree")
    for gd in wt_git_dirs:
        idx = [i for i, tok in enumerate(cmd_wt) if tok == "--add-dir"]
        add_vals = [cmd_wt[i + 1] for i in idx]
        assert gd in add_vals

    cmd_wt_resume = build_agent_command("codex", "/usr/bin/codex", wt_path, "execute", "Continue", resume_session_id="s1")
    wr_arg = next(a for a in cmd_wt_resume if "writable_roots=" in a)
    for gd in wt_git_dirs:
        assert gd in wr_arg

    # Wait for initial tasks to complete
    await asyncio.gather(runner._tasks[r1["id"]], runner._tasks[r_plan["id"]], runner._tasks[r2["id"]])

    # Followup on worktree run reuses worktree_path and preserves repo_name
    r2_follow = await runner.followup_run(r2["id"], "Followup in worktree", mode="execute")
    assert r2_follow["is_worktree"] == 1
    assert r2_follow["worktree_path"] == str(wt_path)
    assert r2_follow["workspace"] == str(wt_path)
    assert r2_follow["repo_name"] == repo.name
    await runner._tasks[r2_follow["id"]]


@pytest.mark.asyncio
async def test_r7_worktree_endpoints_review_handoff_and_quota_failover(tmp_path: Path, monkeypatch):
    cfg = _make_settings(tmp_path)
    repo = _init_git_repo(tmp_path / "workspaces" / "wt-api")
    wt = create_worktree(repo, cfg.scratch_dir, "wtapi1")
    wt_path = Path(wt["worktree_path"])

    # Make & commit a change inside the worktree
    (wt_path / "wt_feature.py").write_text("print('from worktree')\n", encoding="utf-8")
    commit_workspace(wt_path, "feat: add worktree feature", push=False)

    fake_bin = _write_fake_agent_bin(tmp_path)
    monkeypatch.setattr("app.agents.resolve_binary", lambda _agent: fake_bin)

    app = create_app(cfg)
    app.state.db.create_run(
        "wtapi1",
        "codex",
        "execute",
        str(wt_path),
        repo.name,
        "Worktree feature",
        base_workspace=str(repo.resolve()),
        worktree_path=str(wt_path),
        worktree_branch=wt["worktree_branch"],
        is_worktree=1,
    )
    app.state.db.update_run("wtapi1", status="completed", output="Implemented wt_feature.py")

    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
        # GET /worktree
        wt_info = (await client.get("/api/agents/runs/wtapi1/worktree", headers=AUTH_HEADERS)).json()
        assert wt_info["exists"] is True
        assert wt_info["ahead_commits"] == 1
        assert wt_info["branch"] == wt["worktree_branch"]

        # POST /review (read-only cross-agent plan run)
        rev = await client.post("/api/agents/runs/wtapi1/review", headers=AUTH_HEADERS, json={"target_agent": "claude"})
        assert rev.status_code == 200
        rev_run = rev.json()
        assert rev_run["agent"] == "claude"
        assert rev_run["mode"] == "plan"
        assert rev_run["review_of_run_id"] == "wtapi1"
        await app.state.runner._tasks[rev_run["id"]]

        # POST /handoff (transfers context & worktree to target_agent)
        ho = await client.post(
            "/api/agents/runs/wtapi1/handoff",
            headers=AUTH_HEADERS,
            json={"target_agent": "gemini", "prompt": "Finish tests"},
        )
        assert ho.status_code == 200
        ho_run = ho.json()
        assert ho_run["agent"] == "gemini"
        assert ho_run["handoff_from_run_id"] == "wtapi1"
        assert ho_run["worktree_path"] == str(wt_path)
        await app.state.runner._tasks[ho_run["id"]]

        # POST /worktree/merge with cleanup=True merges into main and deletes worktree
        merged = await client.post(
            "/api/agents/runs/wtapi1/worktree/merge",
            headers=AUTH_HEADERS,
            json={"cleanup": True},
        )
        assert merged.status_code == 200
        m_body = merged.json()
        assert m_body["merged"] is True
        assert m_body["cleaned_up"] is True
        assert (repo / "wt_feature.py").is_file()
        assert not wt_path.exists()

        # DELETE /worktree on another worktree run
        wt2 = create_worktree(repo, cfg.scratch_dir, "wtapi2")
        app.state.db.create_run(
            "wtapi2",
            "codex",
            "execute",
            wt2["worktree_path"],
            repo.name,
            "Discardable",
            base_workspace=str(repo.resolve()),
            worktree_path=wt2["worktree_path"],
            worktree_branch=wt2["worktree_branch"],
            is_worktree=1,
        )
        del_resp = await client.delete("/api/agents/runs/wtapi2/worktree", headers=AUTH_HEADERS)
        assert del_resp.status_code == 200 and del_resp.json()["removed"] is True
        assert not Path(wt2["worktree_path"]).exists()

    # Quota failover detection in app/usage.py
    USAGE_CACHE["ts"] = 0.0
    USAGE_CACHE["data"] = None
    monkeypatch.setattr(
        "app.usage._fetch_codex_usage_sync",
        lambda: {
            "available": True,
            "provider": "codex",
            "label": "Codex",
            "plan": "PRO",
            "buckets": [{"id": "c1", "name": "5h", "remaining_percent": 8.0, "used_percent": 92.0, "reset_time": None}],
            "extra_groups": [],
        },
    )
    monkeypatch.setattr(
        "app.usage._fetch_gemini_usage_sync",
        lambda: {
            "available": True,
            "provider": "gemini",
            "label": "Gemini",
            "plan": "AGY",
            "buckets": [{"id": "g1", "name": "5-Hour", "remaining_percent": 85.0, "used_percent": 15.0, "reset_time": None}],
            "extra_groups": [],
        },
    )
    usage = await fetch_usage_limits(force=True)
    assert "codex" in usage["low_quota_providers"]
    assert usage["recommended_fallback"] == "gemini"


# =============================================================================
# R8: operator up CLI & Security
# =============================================================================


def test_r8_cli_check_only_json_and_qr_never_leak_token_or_pairing_uri(tmp_path: Path, capsys, monkeypatch):
    secret_token = "super-sensitive-operator-token-987654321"
    cfg = _make_settings(tmp_path, bearer_token=secret_token, tailscale_url="https://mac.tail.ts.net:8787")

    monkeypatch.setattr("app.cli.load_settings", lambda: cfg)
    monkeypatch.setattr("app.cli._is_hub_listening", lambda _h, _p: True)
    monkeypatch.setattr(
        "app.cli._check_tailscale",
        lambda c: {"installed": True, "online": True, "serve_configured": True, "url": c.tailscale_url},
    )
    monkeypatch.setattr("app.cli._check_codesigning", lambda: {"available": True, "count": 1, "identities": ["Test Identity"]})
    monkeypatch.setattr("app.cli._check_ollama", lambda _c: {"online": True, "models_count": 3})
    monkeypatch.setattr("app.cli.resolve_binary", lambda name: f"/usr/local/bin/{name}" if name in ("codex", "claude") else None)

    # 1. --check-only --no-start --no-serve --json
    rc_json = cli_main(["up", "--check-only", "--no-start", "--no-serve", "--json"])
    assert rc_json == 0
    captured = capsys.readouterr()
    parsed = json.loads(captured.out)
    assert parsed["hub"]["listening"] is True
    assert parsed["tailscale"]["serve_configured"] is True
    assert parsed["token_configured"] is True
    assert parsed["qr_rendered"] is False
    assert secret_token not in captured.out and secret_token not in captured.err
    assert "operator://pair" not in captured.out and "operator://pair" not in captured.err

    # 2. --no-start --no-serve --qr prints Unicode QR while strictly hiding raw token and operator://pair?...
    rc_qr = cli_main(["up", "--no-start", "--no-serve", "--qr"])
    assert rc_qr == 0
    captured_qr = capsys.readouterr()
    assert any(ch in captured_qr.out for ch in ("█", "▀", "▄"))
    assert "https://mac.tail.ts.net:8787" in captured_qr.out
    assert secret_token not in captured_qr.out and secret_token not in captured_qr.err
    assert "operator://pair?" not in captured_qr.out and "operator://pair?" not in captured_qr.err

    # 3. QR matrix sanity & ISO 18004 format bits placement
    mat = generate_qr_matrix("operator://pair?url=https%3A%2F%2Fexample.ts.net&token=abc")
    size = len(mat)
    assert size >= 21 and all(len(row) == size for row in mat)

    bits_a = (
        [mat[i][8] for i in range(6)]
        + [mat[7][8], mat[8][8], mat[8][7]]
        + [mat[8][14 - i] for i in range(9, 15)]
    )
    bits_b = (
        [mat[8][size - 1 - i] for i in range(6)]
        + [mat[8][size - 7], mat[8][size - 8], mat[size - 7][8]]
        + [mat[size - 15 + i][8] for i in range(9, 15)]
    )
    fmt_a = sum(bit << i for i, bit in enumerate(bits_a))
    fmt_b = sum(bit << i for i, bit in enumerate(bits_b))
    assert fmt_a == fmt_b
    assert fmt_a in {_format_bits(m) for m in range(8)}

    rendered = render_qr_terminal("hello-operator")
    assert "█" in rendered
