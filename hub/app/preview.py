from __future__ import annotations

import asyncio
import hashlib
import hmac
import re
import secrets
import socket
import time
from typing import Any, Mapping

import httpx

from .config import Settings
from .db import OperatorDB, utc_now_iso
from .security import SecurityError

PREVIEW_PORTS: tuple[int, ...] = (3000, 5173, 3001, 4321, 5174, 4173, 8000)

PORT_FRAMEWORKS: dict[int, str] = {
    3000: "Next.js / React",
    5173: "Vite",
    3001: "React / Node",
    4321: "Astro",
    5174: "Vite",
    4173: "Vite Preview",
    8000: "Dev Server",
}

_BASE_EXCLUDED_PORTS: frozenset[int] = frozenset({8787, 11434, 8080, 8090})

_HOP_BY_HOP_HEADERS: frozenset[str] = frozenset(
    {
        "connection",
        "keep-alive",
        "proxy-authenticate",
        "proxy-authorization",
        "te",
        "trailers",
        "transfer-encoding",
        "upgrade",
        "host",
        "content-length",
        "accept-encoding",
    }
)

_HTML_ATTR_RE = re.compile(r"""(\b(?:src|href|action)\s*=\s*)(["'])/(?!/)([^"']*)""", re.IGNORECASE)
_HTML_HEAD_RE = re.compile(r"(<head\b[^>]*>)", re.IGNORECASE)
_HTML_BASE_RE = re.compile(r"<base\b", re.IGNORECASE)

_JS_FROM_RE = re.compile(r"""(\bfrom\s*)(["'])/(?!/)([^"']*)""")
_JS_DYN_IMPORT_RE = re.compile(r"""(\bimport\s*\(\s*)(["'])/(?!/)([^"']*)""")
_JS_SIDE_IMPORT_RE = re.compile(r"""(\bimport\s+)(["'])/(?!/)([^"']*)""")

_CSS_QUOTED_URL_RE = re.compile(r"""url\(\s*(["'])/(?!/)([^"']*)\1\s*\)""", re.IGNORECASE)
_CSS_UNQUOTED_URL_RE = re.compile(r"""url\(\s*/(?!/)([^)\s"']+)\s*\)""", re.IGNORECASE)


def excluded_ports(cfg: Settings | None = None) -> set[int]:
    excluded = set(_BASE_EXCLUDED_PORTS)
    if cfg is not None:
        excluded.add(int(cfg.port))
    return excluded


def validate_preview_port(port: int, cfg: Settings | None = None) -> int:
    try:
        port_int = int(port)
    except (TypeError, ValueError) as exc:
        raise SecurityError("Invalid preview port.") from exc
    if port_int in excluded_ports(cfg):
        raise SecurityError(f"Port {port_int} is an internal service port and cannot be proxied.")
    if port_int < 3000 or port_int > 9999:
        raise SecurityError(f"Preview port {port_int} must be between 3000 and 9999.")
    return port_int


def _is_port_listening_sync(port: int, timeout: float = 0.25) -> bool:
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.settimeout(timeout)
    try:
        return sock.connect_ex(("127.0.0.1", port)) == 0
    except OSError:
        return False
    finally:
        try:
            sock.close()
        except OSError:
            pass


async def probe_preview_ports(cfg: Settings | None = None) -> list[dict[str, Any]]:
    blocked = excluded_ports(cfg)
    candidate_ports = [p for p in PREVIEW_PORTS if p not in blocked]
    results = await asyncio.gather(*(asyncio.to_thread(_is_port_listening_sync, p) for p in candidate_ports))
    return [
        {
            "port": port,
            "framework": PORT_FRAMEWORKS.get(port, "Dev Server"),
            "listening": bool(listening),
        }
        for port, listening in zip(candidate_ports, results)
    ]


def hash_preview_token(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def _prefix_for_token(token: str) -> str:
    return f"/api/preview/{token}"


def _already_prefixed(rest: str, token: str) -> bool:
    marker = f"api/preview/{token}/"
    return rest == f"api/preview/{token}" or rest.startswith(marker)


def rewrite_html(html: str, token: str) -> str:
    prefix = _prefix_for_token(token)

    def _sub_attr(m: re.Match[str]) -> str:
        attr_prefix, quote, rest = m.group(1), m.group(2), m.group(3)
        if _already_prefixed(rest, token):
            return m.group(0)
        return f"{attr_prefix}{quote}{prefix}/{rest}"

    out = _HTML_ATTR_RE.sub(_sub_attr, html)
    if not _HTML_BASE_RE.search(out):
        base_tag = f'<base href="{prefix}/">'
        if _HTML_HEAD_RE.search(out):
            out = _HTML_HEAD_RE.sub(lambda m: f"{m.group(1)}{base_tag}", out, count=1)
    return out


def rewrite_js(js: str, token: str) -> str:
    prefix = _prefix_for_token(token)

    def _sub_imp(m: re.Match[str]) -> str:
        lead, quote, rest = m.group(1), m.group(2), m.group(3)
        if _already_prefixed(rest, token):
            return m.group(0)
        return f"{lead}{quote}{prefix}/{rest}"

    out = _JS_FROM_RE.sub(_sub_imp, js)
    out = _JS_DYN_IMPORT_RE.sub(_sub_imp, out)
    out = _JS_SIDE_IMPORT_RE.sub(_sub_imp, out)
    return out


def rewrite_css(css: str, token: str) -> str:
    prefix = _prefix_for_token(token)

    def _sub_quoted(m: re.Match[str]) -> str:
        quote, rest = m.group(1), m.group(2)
        if _already_prefixed(rest, token):
            return m.group(0)
        return f"url({quote}{prefix}/{rest}{quote})"

    def _sub_unquoted(m: re.Match[str]) -> str:
        rest = m.group(1)
        if _already_prefixed(rest, token):
            return m.group(0)
        return f"url({prefix}/{rest})"

    out = _CSS_QUOTED_URL_RE.sub(_sub_quoted, css)
    out = _CSS_UNQUOTED_URL_RE.sub(_sub_unquoted, out)
    return out


def rewrite_response_body(content_type: str, body: bytes, token: str) -> bytes:
    ct = (content_type or "").split(";", 1)[0].strip().lower()
    if ct in ("text/html", "application/xhtml+xml"):
        text = body.decode("utf-8", errors="replace")
        return rewrite_html(text, token).encode("utf-8")
    if ct in ("application/javascript", "text/javascript", "application/x-javascript"):
        text = body.decode("utf-8", errors="replace")
        return rewrite_js(text, token).encode("utf-8")
    if ct == "text/css":
        text = body.decode("utf-8", errors="replace")
        return rewrite_css(text, token).encode("utf-8")
    return body


class PreviewManager:
    def __init__(self, cfg: Settings, db: OperatorDB) -> None:
        self.cfg = cfg
        self.db = db
        self._live_tokens: dict[str, str] = {}
        self._ensure_table()

    def _ensure_table(self) -> None:
        with self.db._lock:
            self.db._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS preview_sessions (
                    token_hash TEXT PRIMARY KEY,
                    run_id TEXT NOT NULL,
                    port INTEGER NOT NULL,
                    target_url TEXT NOT NULL,
                    expires_at REAL NOT NULL,
                    revoked INTEGER NOT NULL DEFAULT 0,
                    created_at TEXT NOT NULL
                )
                """
            )
            self.db._conn.commit()

    def _prune_live_tokens(self) -> None:
        if len(self._live_tokens) > 256:
            # Drop expired hashes from in-memory map
            now = time.time()
            with self.db._lock:
                rows = self.db._conn.execute(
                    "SELECT token_hash FROM preview_sessions WHERE revoked = 0 AND expires_at > ?",
                    (now,),
                ).fetchall()
            active_hashes = {r["token_hash"] for r in rows}
            for h in list(self._live_tokens.keys()):
                if h not in active_hashes:
                    self._live_tokens.pop(h, None)

    def create_session(self, run_id: str, port: int = 3000, ttl_seconds: int = 1800) -> dict[str, Any]:
        valid_port = validate_preview_port(port, self.cfg)
        ttl = max(60, min(int(ttl_seconds), 86400))
        self.revoke_run_sessions(run_id)

        token = secrets.token_urlsafe(24)  # 192-bit CSPRNG token
        token_hash = hash_preview_token(token)
        expires_at = time.time() + ttl
        target_url = f"http://127.0.0.1:{valid_port}"

        if hasattr(self.db, "create_preview_session"):
            self.db.create_preview_session(token_hash, run_id, valid_port, target_url, expires_at)
        else:
            with self.db._lock:
                self.db._conn.execute(
                    """
                    INSERT INTO preview_sessions (token_hash, run_id, port, target_url, expires_at, revoked, created_at)
                    VALUES (?, ?, ?, ?, ?, 0, ?)
                    """,
                    (token_hash, run_id, valid_port, target_url, expires_at, utc_now_iso()),
                )
                self.db._conn.commit()

        self._live_tokens[token_hash] = token
        self._prune_live_tokens()
        return {
            "preview_url": f"{self.cfg.tailscale_url}/api/preview/{token}/",
            "port": valid_port,
            "expires_at": expires_at,
            "token_id": token_hash[:12],
        }

    def revoke_run_sessions(self, run_id: str) -> int:
        with self.db._lock:
            rows = self.db._conn.execute(
                "SELECT token_hash FROM preview_sessions WHERE run_id = ? AND revoked = 0",
                (run_id,),
            ).fetchall()
        for r in rows:
            self._live_tokens.pop(r["token_hash"], None)
        if hasattr(self.db, "revoke_preview_sessions"):
            res = self.db.revoke_preview_sessions(run_id)
            return int(res) if isinstance(res, int) else len(rows)
        with self.db._lock:
            cur = self.db._conn.execute(
                "UPDATE preview_sessions SET revoked = 1 WHERE run_id = ? AND revoked = 0",
                (run_id,),
            )
            self.db._conn.commit()
            return int(cur.rowcount)

    def get_active_session(self, run_id: str) -> dict[str, Any] | None:
        now = time.time()
        row: dict[str, Any] | None = None
        if hasattr(self.db, "get_active_preview_session"):
            row = self.db.get_active_preview_session(run_id)
        else:
            with self.db._lock:
                r = self.db._conn.execute(
                    """
                    SELECT * FROM preview_sessions
                    WHERE run_id = ? AND revoked = 0 AND expires_at > ?
                    ORDER BY created_at DESC LIMIT 1
                    """,
                    (run_id, now),
                ).fetchone()
                row = dict(r) if r else None
        if not row or row.get("revoked") or float(row.get("expires_at", 0)) <= now:
            return None
        token = self._live_tokens.get(row["token_hash"])
        if not token:
            return None
        return {
            "preview_url": f"{self.cfg.tailscale_url}/api/preview/{token}/",
            "port": int(row["port"]),
            "expires_at": float(row["expires_at"]),
        }

    def verify_token(self, token: str) -> dict[str, Any] | None:
        if not token or len(token) < 16 or len(token) > 128:
            return None
        candidate_hash = hash_preview_token(token)
        row: dict[str, Any] | None = None
        if hasattr(self.db, "get_preview_session_by_hash"):
            row = self.db.get_preview_session_by_hash(candidate_hash)
        else:
            with self.db._lock:
                r = self.db._conn.execute(
                    "SELECT * FROM preview_sessions WHERE token_hash = ?",
                    (candidate_hash,),
                ).fetchone()
                row = dict(r) if r else None
        if not row:
            return None
        stored_hash = str(row.get("token_hash") or "")
        if not hmac.compare_digest(stored_hash.encode("utf-8"), candidate_hash.encode("utf-8")):
            return None
        if int(row.get("revoked", 0)) != 0:
            return None
        if float(row.get("expires_at", 0.0)) <= time.time():
            return None
        try:
            validate_preview_port(int(row["port"]), self.cfg)
        except SecurityError:
            return None
        return row

    async def get_preview_state(self, run_id: str) -> dict[str, Any]:
        ports = await probe_preview_ports(self.cfg)
        active = self.get_active_session(run_id)
        return {
            "available": any(p["listening"] for p in ports),
            "ports": ports,
            "active_session": active,
        }

    async def proxy_request(
        self,
        token: str,
        subpath: str,
        method: str,
        headers: Mapping[str, str],
        query_string: str = "",
        body: bytes = b"",
    ) -> tuple[int, dict[str, str], bytes]:
        session = self.verify_token(token)
        if not session:
            raise PermissionError("Preview session invalid, expired, or revoked")

        from urllib.parse import unquote

        decoded_subpath = unquote(subpath or "")
        if any(part == ".." for part in decoded_subpath.replace("\\", "/").split("/")):
            raise SecurityError("Invalid preview subpath.")

        port = validate_preview_port(int(session["port"]), self.cfg)
        clean_subpath = (subpath or "").lstrip("/")
        target_url = f"http://127.0.0.1:{port}/{clean_subpath}"
        if query_string:
            target_url = f"{target_url}?{query_string}"

        fwd_headers: dict[str, str] = {}
        for k, v in headers.items():
            kl = k.lower()
            if kl in _HOP_BY_HOP_HEADERS or kl == "authorization":
                continue
            fwd_headers[k] = v

        async with httpx.AsyncClient(timeout=20.0, follow_redirects=False) as client:
            resp = await client.request(
                method=method.upper(),
                url=target_url,
                headers=fwd_headers,
                content=body if method.upper() not in ("GET", "HEAD") else None,
            )

        content_type = resp.headers.get("content-type", "")
        raw_body = resp.content
        rewritten = rewrite_response_body(content_type, raw_body, token)

        out_headers: dict[str, str] = {}
        for k, v in resp.headers.items():
            kl = k.lower()
            if kl in (
                "content-length",
                "content-encoding",
                "transfer-encoding",
                "connection",
                "x-frame-options",
                "cache-control",
            ):
                continue
            if kl == "location":
                loc = v.strip()
                prefix = _prefix_for_token(token)
                local_prefix = f"http://127.0.0.1:{port}"
                localhost_prefix = f"http://localhost:{port}"
                if loc.startswith(local_prefix):
                    loc = prefix + loc[len(local_prefix) :]
                elif loc.startswith(localhost_prefix):
                    loc = prefix + loc[len(localhost_prefix) :]
                elif loc.startswith("/") and not loc.startswith("//") and not loc.startswith(prefix):
                    loc = prefix + loc
                out_headers["Location"] = loc
                continue
            out_headers[k] = v

        out_headers["X-Frame-Options"] = "SAMEORIGIN"
        out_headers["Cache-Control"] = "no-store"
        return resp.status_code, out_headers, rewritten
