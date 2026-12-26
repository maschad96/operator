from __future__ import annotations

import time
from pathlib import Path
from unittest.mock import patch

import httpx
import pytest
from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app
from app.security import (
    SecurityError,
    SlidingWindowRateLimiter,
    _is_forbidden_ip,
    fetch_url_text,
    safe_resolve_under,
    sanitize_filename,
    verify_bearer_token,
)


def _settings(tmp_path: Path) -> Settings:
    token_file = tmp_path / "token"
    token_file.write_text("s" * 32, encoding="utf-8")
    ws = tmp_path / "ws"
    ws.mkdir()
    scratch = ws / "scratch"
    scratch.mkdir()
    return Settings(
        host="127.0.0.1",
        port=8787,
        token_file=token_file,
        bearer_token="s" * 32,
        db_path=tmp_path / "op.sqlite",
        scratch_dir=scratch,
        tailscale_url="https://mac.example.ts.net:8787",
        tensorfold_url="http://127.0.0.1:9",
        ollama_url="http://127.0.0.1:9",
        noca_url="",
        vault_path=None,
        allowed_roots=(ws.resolve(),),
        github_owners=("example",),
        project_roots=("dev",),
    )


@pytest.mark.parametrize(
    ("header", "expected", "want"),
    [
        (None, "secret", False),
        ("", "secret", False),
        ("Bearer secret", "", False),
        ("Bearer ", "secret", False),
        ("Bearer    ", "secret", False),
        ("bearer secret", "secret", True),
        ("BEARER  secret  ", "secret", True),
        ("Basic secret", "secret", False),
        ("Bearer secret-extra", "secret", False),
        ("Bearer sécret", "secret", False),
    ],
)
def test_verify_bearer_token_edge_cases(header: str | None, expected: str, want: bool):
    assert verify_bearer_token(header, expected) is want


def test_sliding_window_rate_limiter_per_key_and_expiry():
    limiter = SlidingWindowRateLimiter()
    assert limiter.allow("alice", limit=2, window_seconds=0.05) is True
    assert limiter.allow("alice", limit=2, window_seconds=0.05) is True
    assert limiter.allow("alice", limit=2, window_seconds=0.05) is False
    # Distinct key is isolated
    assert limiter.allow("bob", limit=2, window_seconds=0.05) is True
    # Old entries expire after window elapses
    time.sleep(0.06)
    assert limiter.allow("alice", limit=2, window_seconds=0.05) is True


@pytest.mark.parametrize(
    ("ip", "forbidden"),
    [
        ("127.0.0.1", True),
        ("10.0.0.5", True),
        ("172.16.0.1", True),
        ("192.168.1.10", True),
        ("169.254.169.254", True),
        ("100.64.0.1", True),
        ("100.127.255.254", True),
        ("0.0.0.0", True),
        ("::1", True),
        ("fd00::1", True),
        ("93.184.216.34", False),
        ("1.1.1.1", False),
    ],
)
def test_is_forbidden_ip_ranges(ip: str, forbidden: bool):
    assert _is_forbidden_ip(ip) is forbidden


def test_safe_resolve_under_blocks_symlink_escape(tmp_path: Path):
    allowed = tmp_path / "allowed"
    outside = tmp_path / "outside"
    allowed.mkdir()
    outside.mkdir()
    secret = outside / "secret.txt"
    secret.write_text("nope", encoding="utf-8")
    link = allowed / "escape"
    link.symlink_to(secret)
    with pytest.raises(SecurityError):
        safe_resolve_under([allowed], link)


def test_sanitize_filename_fallback_and_length():
    assert sanitize_filename("!!!???...", fallback="untitled") == "untitled"
    assert len(sanitize_filename("a" * 120)) == 64


@pytest.mark.asyncio
async def test_fetch_url_text_rejects_redirect_to_private_ip():
    async def fake_validate(url: str) -> str:
        if "127.0.0.1" in url or "169.254.169.254" in url:
            raise SecurityError("blocked private target")
        return url

    class _FakeResp:
        status_code = 302
        headers = {"location": "http://169.254.169.254/latest/meta-data/"}

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

    class _FakeClient:
        def __init__(self, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

        def stream(self, method: str, url: str, headers=None):
            return _FakeResp()

    with (
        patch("app.security.validate_public_url", side_effect=fake_validate),
        patch.object(httpx, "AsyncClient", _FakeClient),
    ):
        with pytest.raises(SecurityError, match="blocked private target"):
            await fetch_url_text("https://example.com/start")


@pytest.mark.asyncio
async def test_fetch_url_text_enforces_max_redirects():
    class _LoopResp:
        status_code = 302
        headers = {"location": "https://example.com/next"}

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

    class _FakeClient:
        def __init__(self, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

        def stream(self, method: str, url: str, headers=None):
            return _LoopResp()

    async def allow_all(url: str) -> str:
        return url

    with (
        patch("app.security.validate_public_url", side_effect=allow_all),
        patch.object(httpx, "AsyncClient", _FakeClient),
    ):
        with pytest.raises(SecurityError, match="Too many redirects"):
            await fetch_url_text("https://example.com/start")


def test_health_no_auth_and_security_headers(tmp_path: Path):
    app = create_app(_settings(tmp_path))
    client = TestClient(app)
    r = client.get("/api/health")
    assert r.status_code == 200
    assert r.json()["status"] == "ok"
    assert r.headers["x-content-type-options"] == "nosniff"
    assert r.headers["x-frame-options"] == "DENY"
    assert client.get("/api/models").status_code == 401
