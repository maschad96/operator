from __future__ import annotations

import json
import subprocess
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from app.agents import SAFETY_PREAMBLE, build_agent_command, parse_stream_line
from app.config import Settings
from app.git_ops import commit_workspace, remote_to_github_url, sanitize_commit_message
from app.main import create_app
from app.projects import normalize_project_slug
from app.security import SecurityError, safe_resolve_under, sanitize_filename, validate_public_url, verify_bearer_token
from app.vault import capture_to_inbox, search_vault


def _make_settings(tmp_path: Path, with_vault: bool = True) -> Settings:
    tmp_path.mkdir(parents=True, exist_ok=True)
    vault: Path | None = None
    roots: list[Path] = []
    if with_vault:
        vault = tmp_path / "vault"
        vault.mkdir()
        (vault / "Inbox").mkdir()
        (vault / "strategy.md").write_text(
            "# SaaS Strategy\nFocus on commercial contractors with recurring service agreements.",
            encoding="utf-8",
        )
        roots.append(vault.resolve())

    token_file = tmp_path / "token"
    token_file.write_text("test-secret-token-value-1234567890\n", encoding="utf-8")
    allowed = tmp_path / "workspaces"
    allowed.mkdir()
    scratch = allowed / "scratch"
    scratch.mkdir()
    roots.insert(0, allowed.resolve())

    return Settings(
        host="127.0.0.1",
        port=8787,
        token_file=token_file,
        bearer_token="test-secret-token-value-1234567890",
        db_path=tmp_path / "operator.sqlite",
        scratch_dir=scratch,
        tailscale_url="https://your-mac.example.ts.net:8787",
        tensorfold_url="http://127.0.0.1:9",
        ollama_url="http://127.0.0.1:9",
        noca_url="",
        vault_path=vault,
        allowed_roots=tuple(roots),
        github_owners=("example-user", "example-org"),
        project_roots=("dev", "repos"),
    )


def test_health_and_auth_boundary(tmp_path: Path):
    app = create_app(_make_settings(tmp_path))
    client = TestClient(app)

    r = client.get("/api/health")
    assert r.status_code == 200
    assert r.json()["status"] == "ok"
    assert r.headers["x-content-type-options"] == "nosniff"
    assert r.headers["x-frame-options"] == "DENY"

    assert client.get("/api/pulse").status_code == 401
    assert client.get("/api/threads", headers={"Authorization": "Bearer wrong"}).status_code == 401
    assert client.get("/api/money/subscriptions").status_code == 404
    assert client.get("/api/leads/search").status_code == 404

    headers = {"Authorization": "Bearer test-secret-token-value-1234567890"}
    assert client.get("/api/devices/check", headers=headers).status_code == 200
    assert verify_bearer_token("Bearer test-secret-token-value-1234567890", "test-secret-token-value-1234567890")
    assert not verify_bearer_token("Basic abc", "abc")


def test_vault_optional_and_capture(tmp_path: Path):
    # Disabled vault returns empty search and clear 400 on capture
    disabled_app = create_app(_make_settings(tmp_path / "no-vault", with_vault=False))
    disabled_client = TestClient(disabled_app)
    headers = {"Authorization": "Bearer test-secret-token-value-1234567890"}
    assert disabled_client.get("/api/vault/search?q=test", headers=headers).json()["results"] == []
    assert disabled_client.post("/api/vault/capture", headers=headers, json={"title": "A", "body": "B"}).status_code == 400

    cfg = _make_settings(tmp_path / "with-vault", with_vault=True)
    assert cfg.vault_path is not None
    app = create_app(cfg)
    client = TestClient(app)

    saved = client.post(
        "/api/vault/capture",
        headers=headers,
        json={"title": "Idea: ../../etc/passwd!", "body": "Ship iPhone voice operator.", "tags": ["saas", "ai"]},
    )
    assert saved.status_code == 200
    rel = saved.json()["path"]
    assert rel.startswith("Inbox/")
    assert ".." not in rel

    hits = client.get("/api/vault/search?q=contractors", headers=headers)
    assert hits.status_code == 200
    assert any("strategy.md" in h["path"] for h in hits.json()["results"])

    direct = capture_to_inbox(cfg.vault_path, "Duplicate Note", "First")
    second = capture_to_inbox(cfg.vault_path, "Duplicate Note", "Second")
    assert direct["path"] != second["path"]
    assert len(search_vault(cfg.vault_path, "Second")) == 1


def test_path_confinement_and_ssrf_guard(tmp_path: Path):
    root = tmp_path / "allowed"
    root.mkdir()
    inside = root / "repo"
    inside.mkdir()
    assert safe_resolve_under([root], inside) == inside.resolve()
    with pytest.raises(SecurityError):
        safe_resolve_under([root], "/etc")
    assert ".." not in sanitize_filename("../bad/name?.md")


@pytest.mark.asyncio
async def test_ssrf_blocks_private_and_metadata_urls():
    for bad in [
        "http://127.0.0.1:8080/secret",
        "http://localhost/admin",
        "http://169.254.169.254/latest/meta-data/",
        "http://100.64.0.10:11434/api/tags",
        "https://host.example.ts.net:8787/",
        "file:///etc/passwd",
        "http://user:pass@example.com/",
    ]:
        with pytest.raises(SecurityError):
            await validate_public_url(bad)


def test_agent_command_builder_and_safety_preamble(tmp_path: Path):
    cmd_plan = build_agent_command("claude", "/usr/bin/claude", tmp_path, "plan", "Audit repo")
    assert "plan" in cmd_plan
    assert SAFETY_PREAMBLE.strip() in cmd_plan[2]
    assert "photos, videos" in SAFETY_PREAMBLE

    cmd_exec = build_agent_command("codex", "/usr/bin/codex", tmp_path, "execute", "Fix bug")
    assert "workspace-write" in cmd_exec
    assert 'approval_policy="never"' in cmd_exec
    assert "sandbox_workspace_write.network_access=true" in cmd_exec
    assert "--json" in cmd_exec
    assert "--skip-git-repo-check" in cmd_exec

    cmd_codex_plan = build_agent_command("codex", "/usr/bin/codex", tmp_path, "plan", "Audit bug")
    assert "sandbox_workspace_write.network_access=true" not in cmd_codex_plan
    assert "permissions.plan_net.network.enabled=true" in cmd_codex_plan
    assert 'default_permissions="plan_net"' in cmd_codex_plan
    assert 'permissions.plan_net.filesystem={ "/" = "read" }' in cmd_codex_plan

    cmd_resume_plan = build_agent_command(
        "codex", "/usr/bin/codex", tmp_path, "plan", "Check GitHub", resume_session_id="01a2-sess", effort="high"
    )
    assert "permissions.plan_net.network.enabled=true" in cmd_resume_plan
    assert 'default_permissions="plan_net"' in cmd_resume_plan
    assert 'sandbox_mode="workspace-write"' not in cmd_resume_plan

    cmd_resume = build_agent_command(
        "codex", "/usr/bin/codex", tmp_path, "execute", "Implement it", resume_session_id="01a2-sess", effort="high"
    )
    assert "resume" in cmd_resume
    assert 'sandbox_mode="workspace-write"' in cmd_resume
    assert 'approval_policy="never"' in cmd_resume
    assert 'model_reasoning_effort="high"' in cmd_resume
    assert "01a2-sess" in cmd_resume

    cmd_agy = build_agent_command("agy", "/usr/bin/agy", tmp_path, "plan", "Think hard", effort="xhigh")
    assert "--effort" in cmd_agy and "xhigh" in cmd_agy

    cmd_codex_persist = build_agent_command("codex", "/usr/bin/codex", tmp_path, "execute", "Go deep", effort="persistent")
    assert 'model_reasoning_effort="persistent"' in cmd_codex_persist

    cmd_agy_persist = build_agent_command("agy", "/usr/bin/agy", tmp_path, "plan", "Go deep", effort="persistent")
    assert "--effort" in cmd_agy_persist and "max" in cmd_agy_persist

    k_codex, _, s_codex = parse_stream_line("codex", '{"type":"thread.started","thread_id":"t-123"}')
    assert k_codex == "status"
    assert s_codex == "t-123"
    k_msg, t_msg, _ = parse_stream_line(
        "codex",
        '{"type":"item.completed","item":{"id":"i1","type":"agent_message","text":"Done!"}}',
    )
    assert k_msg == "result"
    assert t_msg == "Done!"

    kind, text, sid = parse_stream_line(
        "claude",
        '{"type":"assistant","session_id":"s1","message":{"content":[{"type":"text","text":"Working"}]}}',
    )
    assert kind == "text"
    assert text == "Working"
    assert sid == "s1"

    k2, t2, s2 = parse_stream_line(
        "agy",
        '{"event":"result","result":{"conversation_id":"c1","status":"SUCCESS","response":"AGY_OPERATOR_OK\\n"}}',
    )
    assert k2 == "result"
    assert t2 == "AGY_OPERATOR_OK"
    assert s2 == "c1"


def test_thread_crud_persistence(tmp_path: Path):
    cfg = _make_settings(tmp_path)
    app = create_app(cfg)
    db = app.state.db
    tid = db.ensure_thread(None, "Pitch ideas", "lead_dossier", "auto")
    db.add_message(tid, "user", "Draft pitch")
    db.add_message(tid, "assistant", "Here is the pitch.", model="tensorfold:qwen")

    client = TestClient(app)
    headers = {"Authorization": "Bearer test-secret-token-value-1234567890"}
    lst = client.get("/api/threads", headers=headers)
    assert lst.status_code == 200
    assert lst.json()["threads"][0]["id"] == tid

    det = client.get(f"/api/threads/{tid}", headers=headers)
    assert det.status_code == 200
    assert len(det.json()["messages"]) == 2

    deleted = client.delete(f"/api/threads/{tid}", headers=headers)
    assert deleted.status_code == 200
    assert client.get(f"/api/threads/{tid}", headers=headers).status_code == 404


def test_agent_run_chain_and_threads(tmp_path: Path):
    cfg = _make_settings(tmp_path)
    app = create_app(cfg)
    db = app.state.db
    r1 = db.create_run("r1", "codex", "plan", str(cfg.scratch_dir), "demo-app", "First question")
    db.update_run("r1", status="completed", output="First answer")
    r2 = db.create_run("r2", "codex", "execute", str(cfg.scratch_dir), "demo-app", "Now implement", parent_run_id="r1", root_run_id="r1")
    db.update_run("r2", status="completed", output="Implemented it")
    assert r1["root_run_id"] == "r1"
    assert r2["root_run_id"] == "r1"

    client = TestClient(app)
    headers = {"Authorization": "Bearer test-secret-token-value-1234567890"}
    threads = client.get("/api/agents/threads", headers=headers)
    assert threads.status_code == 200
    tlist = threads.json()["threads"]
    assert len(tlist) == 1
    assert tlist[0]["turn_count"] == 2
    assert tlist[0]["mode"] == "execute"
    assert tlist[0]["title"] == "First question"

    chain = client.get("/api/agents/runs/r2/thread", headers=headers)
    assert chain.status_code == 200
    assert [r["id"] for r in chain.json()["runs"]] == ["r1", "r2"]


def test_codex_effort_endpoint_auth(tmp_path: Path):
    cfg = _make_settings(tmp_path)
    app = create_app(cfg)
    client = TestClient(app)
    assert client.get("/api/agents/codex/effort").status_code == 401
    assert client.post("/api/agents/codex/effort", json={"effort": "low"}).status_code == 401
    headers = {"Authorization": "Bearer test-secret-token-value-1234567890"}
    assert client.get("/api/agents/codex/effort", headers=headers).status_code == 200
    assert client.post("/api/agents/codex/effort", headers=headers, json={"effort": "invalid"}).status_code == 422


def test_projects_validation_and_auth(tmp_path: Path):
    assert normalize_project_slug("My Cool App!") == "My-Cool-App"
    with pytest.raises(SecurityError):
        normalize_project_slug("../escape")
    with pytest.raises(SecurityError):
        normalize_project_slug("..hidden")

    cfg = _make_settings(tmp_path)
    app = create_app(cfg)
    client = TestClient(app)
    assert client.get("/api/projects").status_code == 401
    assert client.post("/api/projects", json={"name": "test-app"}).status_code == 401

    headers = {"Authorization": "Bearer test-secret-token-value-1234567890"}
    resp = client.get("/api/projects", headers=headers)
    assert resp.status_code == 200
    body = resp.json()
    assert "groups" in body
    assert body["github_owners"] == ["example-user", "example-org"]
    assert client.post(
        "/api/projects",
        headers=headers,
        json={"name": "bad", "owner": "unlisted-owner"},
    ).status_code == 400


def test_run_artifacts_detection_and_serving(tmp_path: Path):
    from app.agents import collect_run_artifacts, snapshot_workspace_images

    cfg = _make_settings(tmp_path)
    ws = cfg.scratch_dir
    img_dir = ws / "docs" / "images"
    img_dir.mkdir(parents=True)
    png_bytes = bytes.fromhex(
        "89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c489"
        "0000000a49444154789c63000100000500010d0a2db40000000049454e44ae426082"
    )
    existing = img_dir / "old.png"
    existing.write_bytes(png_bytes)
    before = snapshot_workspace_images(ws)

    fresh = img_dir / "preview.png"
    fresh.write_bytes(png_bytes)

    artifacts = collect_run_artifacts(ws, before, "See [Old](docs/images/old.png) and previews.")
    paths = [a["path"] for a in artifacts]
    assert "docs/images/old.png" in paths
    assert "docs/images/preview.png" in paths

    app = create_app(cfg)
    db = app.state.db
    db.create_run("art1", "codex", "execute", str(ws), "scratch", "Redesign")
    db.update_run("art1", status="completed", artifacts_json=json.dumps(artifacts))

    client = TestClient(app)
    assert client.get("/api/agents/runs/art1/artifacts/0").status_code == 401
    headers = {"Authorization": "Bearer test-secret-token-value-1234567890"}
    r = client.get("/api/agents/runs/art1/artifacts/0", headers=headers)
    assert r.status_code == 200
    assert r.headers["content-type"] == "image/png"
    assert r.content == png_bytes

    db.update_run("art1", artifacts_json=json.dumps([{"index": 0, "name": "x.png", "path": "../../etc/passwd"}]))
    assert client.get("/api/agents/runs/art1/artifacts/0", headers=headers).status_code == 400


def test_git_commit_and_conventional_sanitizer(tmp_path: Path):
    assert sanitize_commit_message("Feat: Add hot contracts.", "chore: x") == "feat: Add hot contracts"
    assert sanitize_commit_message("`Update sidebar`", "chore: x") == "chore: update sidebar"
    assert remote_to_github_url("git@github.com:example-user/demo-app.git") == "https://github.com/example-user/demo-app"
    assert remote_to_github_url("https://github.com/example-org/operator.git") == "https://github.com/example-org/operator"
    assert remote_to_github_url("https://gitlab.com/foo/bar.git") is None

    cfg = _make_settings(tmp_path)
    repo = cfg.scratch_dir / "repo"
    repo.mkdir()
    subprocess.run(["git", "init", "-b", "main"], cwd=repo, check=True, capture_output=True)
    subprocess.run(["git", "config", "user.email", "test@example.com"], cwd=repo, check=True)
    subprocess.run(["git", "config", "user.name", "Test"], cwd=repo, check=True)
    (repo / "app.py").write_text("print('v1')\n", encoding="utf-8")

    res = commit_workspace(repo, "feat: add initial script", push=False)
    assert res["committed"] is True
    assert res["subject"] == "feat: add initial script"
    assert res["pushed"] is False
    assert len(res["hash"]) >= 7

    cmd_exec_git = build_agent_command("codex", "/usr/bin/codex", repo, "execute", "Commit it")
    assert "--add-dir" in cmd_exec_git
    assert str((repo / ".git").resolve()) in cmd_exec_git

    cmd_resume_git = build_agent_command("codex", "/usr/bin/codex", repo, "execute", "Commit it", resume_session_id="s1")
    assert any("writable_roots" in arg for arg in cmd_resume_git)


def test_usage_endpoint_auth_and_schema(tmp_path: Path):
    cfg = _make_settings(tmp_path)
    app = create_app(cfg)
    client = TestClient(app)
    assert client.get("/api/usage").status_code == 401
    headers = {"Authorization": "Bearer test-secret-token-value-1234567890"}
    resp = client.get("/api/usage", headers=headers)
    assert resp.status_code == 200
    body = resp.json()
    assert "providers" in body
    assert {p["provider"] for p in body["providers"]} == {"gemini", "codex"}


def test_ios_deploy_detection_auth_and_ota(tmp_path: Path):
    import time
    from app.ios_deploy import _signing_overrides, build_ota_manifest

    cfg = _make_settings(tmp_path)
    ios_ws = cfg.scratch_dir / "sample-ios"
    ios_ws.mkdir()
    (ios_ws / "project.yml").write_text("name: SampleApp\n", encoding="utf-8")

    app = create_app(cfg)
    db = app.state.db
    db.create_run("ios1", "codex", "execute", str(ios_ws), "sample-ios", "Build app")
    client = TestClient(app)

    assert client.get("/api/agents/runs/ios1/ios").status_code == 401
    assert client.post("/api/agents/runs/ios1/ios/install", json={}).status_code == 401
    assert client.get("/api/ios/builds/missing123").status_code == 401

    headers = {"Authorization": "Bearer test-secret-token-value-1234567890"}
    det = client.get("/api/agents/runs/ios1/ios", headers=headers)
    assert det.status_code == 200
    body = det.json()
    assert body["is_ios"] is True
    assert body["project_type"] == "xcodegen"
    assert body["has_project_yml"] is True

    plain_ws = cfg.scratch_dir / "plain-py"
    plain_ws.mkdir()
    db.create_run("py1", "codex", "plan", str(plain_ws), "plain-py", "Audit")
    assert client.get("/api/agents/runs/py1/ios", headers=headers).json() == {"is_ios": False}

    manifest_bytes = build_ota_manifest(
        "https://example.ts.net:8787/api/ios/ota/tok123/app.ipa",
        "com.example.sample",
        "1.2.3",
        "Sample App",
    )
    assert b"software-package" in manifest_bytes
    assert b"com.example.sample" in manifest_bytes
    assert b"https://example.ts.net:8787/api/ios/ota/tok123/app.ipa" in manifest_bytes

    deployer = app.state.ios_deployer
    bdir = deployer.builds_dir / "ota-test"
    bdir.mkdir(parents=True)
    mpath = bdir / "manifest.plist"
    ipath = bdir / "app.ipa"
    mpath.write_bytes(manifest_bytes)
    ipath.write_bytes(b"FAKE-IPA-BYTES")

    valid_tok = "aB3dE5fG7hI9jK1lM3nO5pQ7rS9tU1vW"
    deployer._jobs["ota-test"] = {
        "id": "ota-test",
        "workspace": str(ios_ws.resolve()),
        "app_name": "Sample App",
        "status": "ota_ready",
        "ota_token": valid_tok,
        "ota_expires_at": time.time() + 300,
        "ota_downloads": 0,
        "manifest_path": str(mpath),
        "ipa_path": str(ipath),
        "created_epoch": time.time(),
    }

    assert client.get(f"/api/ios/ota/{'wrong' * 6}/manifest.plist").status_code == 404
    assert client.get(f"/api/ios/ota/{valid_tok}/manifest.plist").status_code == 200
    assert client.head(f"/api/ios/ota/{valid_tok}/app.ipa").status_code == 200
    assert deployer._jobs["ota-test"]["ota_downloads"] == 0
    ipa_resp = client.get(f"/api/ios/ota/{valid_tok}/app.ipa")
    assert ipa_resp.status_code == 200
    assert ipa_resp.content == b"FAKE-IPA-BYTES"
    assert deployer._jobs["ota-test"]["ota_downloads"] == 1

    pub = client.get("/api/ios/builds/ota-test", headers=headers).json()
    assert "ota_token" not in pub
    assert "ipa_path" not in pub
    assert "manifest_path" not in pub

    deployer._jobs["ota-test"]["ota_downloads"] = 6
    assert client.get(f"/api/ios/ota/{valid_tok}/app.ipa").status_code == 404

    deployer._jobs["ota-test"]["ota_expires_at"] = time.time() - 10
    assert client.get(f"/api/ios/ota/{valid_tok}/manifest.plist").status_code == 404
    assert client.get(f"/api/ios/ota/{valid_tok}/app.ipa").status_code == 404

    assert _signing_overrides("YOURTEAM12", False) == ["DEVELOPMENT_TEAM=YOURTEAM12", "CODE_SIGN_STYLE=Automatic"]
    assert _signing_overrides("CUSTOMTEAM", True) == []
