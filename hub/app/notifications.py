from __future__ import annotations

import asyncio
import base64
import hashlib
import json
import logging
import subprocess
import time
import uuid
from pathlib import Path
from typing import Any, AsyncIterator

from .config import Settings
from .db import OperatorDB, utc_now_iso

logger = logging.getLogger("operator_hub.notifications")

VALID_TOKEN_KINDS: frozenset[str] = frozenset({"apns", "live_activity_start", "live_activity_update"})
KNOWN_EVENT_TYPES: frozenset[str] = frozenset(
    {
        "run_started",
        "run_progress",
        "run_completed",
        "approval_required",
        "approval_resolved",
        "ios_build_update",
    }
)


def _b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _der_to_jose_es256(der: bytes) -> bytes:
    """Convert ASN.1 DER ECDSA signature (SEQUENCE { INTEGER r, INTEGER s }) to 64-byte raw R||S."""
    if len(der) < 8 or der[0] != 0x30:
        raise ValueError("Invalid DER signature header")
    idx = 1
    seq_len = der[idx]
    idx += 1
    if seq_len & 0x80:
        n_len_bytes = seq_len & 0x7F
        if n_len_bytes == 0 or idx + n_len_bytes > len(der):
            raise ValueError("Invalid DER length encoding")
        seq_len = int.from_bytes(der[idx : idx + n_len_bytes], "big")
        idx += n_len_bytes
    if idx + seq_len > len(der):
        raise ValueError("Truncated DER signature")

    def _read_int(pos: int) -> tuple[bytes, int]:
        if pos + 2 > len(der) or der[pos] != 0x02:
            raise ValueError("Expected DER INTEGER")
        ln = der[pos + 1]
        pos += 2
        if pos + ln > len(der):
            raise ValueError("Truncated DER INTEGER")
        raw = der[pos : pos + ln]
        val = int.from_bytes(raw, "big")
        return val.to_bytes(32, "big"), pos + ln

    r_bytes, idx = _read_int(idx)
    s_bytes, idx = _read_int(idx)
    return r_bytes + s_bytes


class NotificationService:
    def __init__(self, cfg: Settings, db: OperatorDB) -> None:
        self.cfg = cfg
        self.db = db
        self._subscribers: set[asyncio.Queue[dict[str, Any]]] = set()
        self._jwt_cache: tuple[float, str] | None = None
        self._ensure_table()

    def _ensure_table(self) -> None:
        with self.db._lock:
            self.db._conn.execute(
                """
                CREATE TABLE IF NOT EXISTS device_tokens (
                    id TEXT PRIMARY KEY,
                    token TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    run_id TEXT,
                    bundle_id TEXT NOT NULL,
                    sandbox INTEGER NOT NULL DEFAULT 1,
                    updated_at TEXT NOT NULL
                )
                """
            )
            self.db._conn.commit()

    def subscribe(self) -> asyncio.Queue[dict[str, Any]]:
        q: asyncio.Queue[dict[str, Any]] = asyncio.Queue(maxsize=250)
        self._subscribers.add(q)
        return q

    def unsubscribe(self, q: asyncio.Queue[dict[str, Any]]) -> None:
        self._subscribers.discard(q)

    async def stream_events(self) -> AsyncIterator[str]:
        q = self.subscribe()
        try:
            while True:
                try:
                    ev = await asyncio.wait_for(q.get(), timeout=15.0)
                    event_name = str(ev.get("type") or "message")
                    yield f"event: {event_name}\ndata: {json.dumps(ev, ensure_ascii=False)}\n\n"
                except asyncio.TimeoutError:
                    yield ": keepalive\n\n"
        finally:
            self.unsubscribe(q)

    def register_device_token(
        self,
        token: str,
        kind: str = "apns",
        run_id: str | None = None,
        bundle_id: str | None = None,
        sandbox: bool = True,
    ) -> dict[str, Any]:
        clean_token = (token or "").strip()
        if not clean_token or len(clean_token) > 512:
            raise ValueError("Invalid device token")
        if any(ch.isspace() or ord(ch) < 32 for ch in clean_token):
            raise ValueError("Invalid device token")
        clean_kind = (kind or "apns").strip()
        if clean_kind not in VALID_TOKEN_KINDS:
            raise ValueError(f"Unsupported token kind: {clean_kind}")
        resolved_bundle = (bundle_id or self.cfg.apns_topic or "com.example.operator").strip()

        if hasattr(self.db, "upsert_device_token"):
            row = self.db.upsert_device_token(
                token=clean_token,
                kind=clean_kind,
                bundle_id=resolved_bundle,
                run_id=run_id,
                sandbox=sandbox,
            )
            if isinstance(row, dict):
                return {
                    "id": row.get("id"),
                    "kind": row.get("kind", clean_kind),
                    "run_id": row.get("run_id", run_id),
                    "bundle_id": row.get("bundle_id", resolved_bundle),
                    "sandbox": bool(row.get("sandbox", sandbox)),
                    "updated_at": row.get("updated_at", utc_now_iso()),
                }

        token_id = hashlib.sha256(f"{clean_kind}:{run_id or ''}:{clean_token}".encode("utf-8")).hexdigest()[:24]
        now = utc_now_iso()
        with self.db._lock:
            self.db._conn.execute(
                """
                INSERT INTO device_tokens (id, token, kind, run_id, bundle_id, sandbox, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    token = excluded.token,
                    bundle_id = excluded.bundle_id,
                    sandbox = excluded.sandbox,
                    updated_at = excluded.updated_at
                """,
                (token_id, clean_token, clean_kind, run_id, resolved_bundle, 1 if sandbox else 0, now),
            )
            self.db._conn.commit()
        return {
            "id": token_id,
            "kind": clean_kind,
            "run_id": run_id,
            "bundle_id": resolved_bundle,
            "sandbox": bool(sandbox),
            "updated_at": now,
        }

    def list_device_tokens(self, kind: str | None = None, run_id: str | None = None) -> list[dict[str, Any]]:
        if hasattr(self.db, "list_device_tokens"):
            return self.db.list_device_tokens(kind=kind, run_id=run_id)
        clauses: list[str] = []
        params: list[Any] = []
        if kind:
            clauses.append("kind = ?")
            params.append(kind)
        if run_id:
            clauses.append("run_id = ?")
            params.append(run_id)
        where = f"WHERE {' AND '.join(clauses)}" if clauses else ""
        with self.db._lock:
            rows = self.db._conn.execute(
                f"SELECT * FROM device_tokens {where} ORDER BY updated_at DESC",
                params,
            ).fetchall()
            return [dict(r) for r in rows]

    def apns_configured(self) -> bool:
        key_path = self.cfg.apns_key_path
        return bool(
            key_path
            and Path(key_path).is_file()
            and (self.cfg.apns_key_id or "").strip()
            and (self.cfg.apns_team_id or "").strip()
        )

    def _build_apns_jwt(self) -> str | None:
        if not self.apns_configured():
            return None
        now = time.time()
        if self._jwt_cache and (now - self._jwt_cache[0]) < 2700.0:
            return self._jwt_cache[1]

        header = _b64url(json.dumps({"alg": "ES256", "kid": self.cfg.apns_key_id}, separators=(",", ":")).encode("utf-8"))
        claims = _b64url(json.dumps({"iss": self.cfg.apns_team_id, "iat": int(now)}, separators=(",", ":")).encode("utf-8"))
        signing_input = f"{header}.{claims}".encode("ascii")

        try:
            proc = subprocess.run(
                ["openssl", "dgst", "-sha256", "-sign", str(self.cfg.apns_key_path)],
                input=signing_input,
                capture_output=True,
                timeout=5.0,
                check=False,
            )
            if proc.returncode != 0 or not proc.stdout:
                logger.warning("APNs JWT signing failed with exit code %s", proc.returncode)
                return None
            raw_sig = _der_to_jose_es256(proc.stdout)
        except (subprocess.SubprocessError, OSError, ValueError) as exc:
            logger.warning("APNs JWT signing error: %s", type(exc).__name__)
            return None

        jwt_token = f"{header}.{claims}.{_b64url(raw_sig)}"
        self._jwt_cache = (now, jwt_token)
        return jwt_token

    def send_apns_sync(
        self,
        device_token: str,
        payload: dict[str, Any],
        *,
        push_type: str = "alert",
        topic: str | None = None,
        sandbox: bool | None = None,
        priority: int = 10,
    ) -> bool:
        if not self.apns_configured():
            return False
        clean_token = (device_token or "").strip()
        if not clean_token or not clean_token.replace("-", "").isalnum():
            return False
        jwt_token = self._build_apns_jwt()
        if not jwt_token:
            return False

        use_sandbox = self.cfg.apns_use_sandbox if sandbox is None else bool(sandbox)
        host = "api.sandbox.push.apple.com" if use_sandbox else "api.push.apple.com"
        resolved_topic = (topic or self.cfg.apns_topic or "com.example.operator").strip()
        if push_type == "liveactivity" and not resolved_topic.endswith(".push-type.liveactivity"):
            resolved_topic = f"{resolved_topic}.push-type.liveactivity"

        url = f"https://{host}/3/device/{clean_token}"
        body_bytes = json.dumps(payload, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
        cmd = [
            "curl",
            "--http2",
            "-sS",
            "-o",
            "/dev/null",
            "-w",
            "%{http_code}",
            "-X",
            "POST",
            "-H",
            f"authorization: bearer {jwt_token}",
            "-H",
            f"apns-topic: {resolved_topic}",
            "-H",
            f"apns-push-type: {push_type}",
            "-H",
            f"apns-priority: {int(priority)}",
            "-H",
            "content-type: application/json",
            "--data-binary",
            "@-",
            url,
        ]
        try:
            res = subprocess.run(
                cmd,
                input=body_bytes,
                capture_output=True,
                timeout=8.0,
                check=False,
            )
            status_code = (res.stdout or b"").decode("utf-8", errors="ignore").strip()
            if res.returncode == 0 and status_code == "200":
                return True
            logger.warning("APNs push rejected (rc=%s, status=%s)", res.returncode, status_code or "unknown")
            return False
        except (subprocess.SubprocessError, OSError):
            return False

    async def send_apns(
        self,
        device_token: str,
        payload: dict[str, Any],
        *,
        push_type: str = "alert",
        topic: str | None = None,
        sandbox: bool | None = None,
        priority: int = 10,
    ) -> bool:
        return await asyncio.to_thread(
            self.send_apns_sync,
            device_token,
            payload,
            push_type=push_type,
            topic=topic,
            sandbox=sandbox,
            priority=priority,
        )

    def _dispatch_apns_for_event_sync(self, event_type: str, payload: dict[str, Any]) -> None:
        if not self.apns_configured():
            return

        run_id = payload.get("run_id")
        if event_type == "approval_required":
            tokens = self.list_device_tokens(kind="apns")
            if not tokens:
                return
            title = str(payload.get("title") or "Approval Required")
            risk = str(payload.get("risk_category") or "action")
            preview = str(payload.get("command_preview") or "")[:140]
            apns_body = {
                "aps": {
                    "alert": {"title": f"Approve {risk}: {title}"[:80], "body": preview or "Tap to Allow or Deny"},
                    "sound": "default",
                    "category": "OPERATOR_APPROVAL",
                    "interruption-level": "time-sensitive",
                },
                "event_type": event_type,
                "approval_id": payload.get("approval_id"),
                "run_id": run_id,
                "risk_category": risk,
            }
            for row in tokens:
                self.send_apns_sync(
                    row["token"],
                    apns_body,
                    push_type="alert",
                    topic=row.get("bundle_id"),
                    sandbox=bool(row.get("sandbox", 1)),
                )
            return

        if event_type == "run_completed":
            tokens = self.list_device_tokens(kind="apns")
            agent = str(payload.get("agent") or "Agent")
            repo = str(payload.get("repo_name") or "workspace")
            st = str(payload.get("status") or "completed")
            shots = int(payload.get("screenshot_count") or 0)
            dirty = int(payload.get("dirty_count") or 0)
            summary = str(payload.get("summary") or f"{agent} {st} in {repo}")[:140]
            detail = f"{summary} ({shots} shots · {dirty} dirty)"
            apns_body = {
                "aps": {
                    "alert": {"title": f"{agent} · {repo} ({st})", "body": detail},
                    "sound": "default",
                },
                "event_type": event_type,
                "run_id": run_id,
                "status": st,
                "screenshot_count": shots,
                "dirty_count": dirty,
            }
            for row in tokens:
                self.send_apns_sync(
                    row["token"],
                    apns_body,
                    push_type="alert",
                    topic=row.get("bundle_id"),
                    sandbox=bool(row.get("sandbox", 1)),
                )

        if event_type in ("run_progress", "run_completed", "ios_build_update") and run_id:
            la_tokens = self.list_device_tokens(kind="live_activity_update", run_id=str(run_id))
            if la_tokens:
                now_ts = int(time.time())
                is_end = event_type == "run_completed"
                status_val = str(payload.get("status") or ("completed" if is_end else "running"))
                default_phase = "Done" if is_end else ("Building" if event_type == "ios_build_update" else "Running")
                phase_val = str(payload.get("phase") or default_phase)[:48]
                raw_progress = payload.get("progress")
                if raw_progress is not None:
                    try:
                        progress_val = max(0.0, min(1.0, float(raw_progress)))
                    except (TypeError, ValueError):
                        progress_val = 1.0 if is_end else 0.5
                else:
                    progress_val = 1.0 if (is_end or status_val in ("completed", "failed", "stopped", "installed", "ota_ready")) else 0.5
                try:
                    elapsed_val = max(0, int(payload.get("elapsedSeconds") if payload.get("elapsedSeconds") is not None else (payload.get("elapsed_seconds") or 0)))
                except (TypeError, ValueError):
                    elapsed_val = 0
                last_line_val = str(
                    payload.get("lastLine")
                    or payload.get("last_line")
                    or payload.get("step_text")
                    or payload.get("summary")
                    or event_type
                )[:120]

                la_payload = {
                    "aps": {
                        "timestamp": now_ts,
                        "event": "end" if is_end else "update",
                        "content-state": {
                            "status": status_val,
                            "phase": phase_val,
                            "progress": progress_val,
                            "elapsedSeconds": elapsed_val,
                            "screenshotCount": max(0, int(payload.get("screenshotCount") if payload.get("screenshotCount") is not None else (payload.get("screenshot_count") or 0))),
                            "dirtyCount": max(0, int(payload.get("dirtyCount") if payload.get("dirtyCount") is not None else (payload.get("dirty_count") or 0))),
                            "lastLine": last_line_val,
                        },
                        **({"dismissal-date": now_ts + 14400} if is_end else {}),
                    }
                }
                for row in la_tokens:
                    self.send_apns_sync(
                        row["token"],
                        la_payload,
                        push_type="liveactivity",
                        topic=row.get("bundle_id"),
                        sandbox=bool(row.get("sandbox", 1)),
                    )

    async def emit_event(self, event_type: str, payload: dict[str, Any] | None = None) -> None:
        clean_type = str(event_type or "message")
        data = dict(payload or {})
        envelope = {
            "id": uuid.uuid4().hex[:12],
            "type": clean_type,
            "payload": data,
            "timestamp": utc_now_iso(),
        }
        for q in list(self._subscribers):
            if q.full():
                try:
                    q.get_nowait()
                except asyncio.QueueEmpty:
                    pass
            try:
                q.put_nowait(envelope)
            except asyncio.QueueFull:
                pass

        if self.apns_configured():
            await asyncio.to_thread(self._dispatch_apns_for_event_sync, clean_type, data)

    emit = emit_event
