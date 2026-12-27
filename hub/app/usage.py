from __future__ import annotations

import asyncio
import datetime
import json
import os
import subprocess
import time
from pathlib import Path
from typing import Any

from .system import FULL_PATH, resolve_binary

_CACHE: dict[str, Any] = {"ts": 0.0, "data": None}
_CACHE_TTL = 60.0


def _iso_from_epoch(val: Any) -> str | None:
    try:
        ts = float(val)
        if ts <= 0:
            return None
        return datetime.datetime.fromtimestamp(ts, tz=datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    except (TypeError, ValueError):
        return None


def _window_label(minutes: Any) -> str:
    try:
        m = int(minutes)
    except (TypeError, ValueError):
        return "Quota"
    if m >= 10000:
        return "Weekly"
    if m >= 1400:
        return f"{round(m / 1440)}d"
    if m >= 60:
        return f"{round(m / 60)}h"
    return f"{m}m"


def _fetch_codex_usage_sync() -> dict[str, Any]:
    sessions_dir = Path.home() / ".codex" / "sessions"
    if not sessions_dir.exists():
        return {"available": False, "provider": "codex", "label": "Codex", "plan": "", "buckets": [], "error": "No Codex sessions found"}

    try:
        candidates = sorted(
            sessions_dir.rglob("*.jsonl"),
            key=lambda p: p.stat().st_mtime,
            reverse=True,
        )[:10]
    except OSError:
        candidates = []

    latest_rl: dict[str, Any] | None = None
    updated_at: str | None = None
    for path in candidates:
        try:
            with path.open("rb") as f:
                f.seek(0, os.SEEK_END)
                size = f.tell()
                read_len = min(size, 512 * 1024)
                f.seek(max(0, size - read_len))
                tail = f.read().decode("utf-8", errors="ignore")
            for raw_line in reversed(tail.splitlines()):
                if '"rate_limits"' not in raw_line:
                    continue
                try:
                    obj = json.loads(raw_line)
                except json.JSONDecodeError:
                    continue
                payload = obj.get("payload") if isinstance(obj.get("payload"), dict) else {}
                rl = payload.get("rate_limits") or obj.get("rate_limits")
                if isinstance(rl, dict) and (rl.get("primary") or rl.get("secondary")):
                    latest_rl = rl
                    updated_at = obj.get("timestamp") or _iso_from_epoch(path.stat().st_mtime)
                    break
            if latest_rl:
                break
        except OSError:
            continue

    if not latest_rl:
        return {"available": False, "provider": "codex", "label": "Codex", "plan": "", "buckets": [], "error": "No rate-limit data yet"}

    buckets: list[dict[str, Any]] = []
    for key in ("primary", "secondary"):
        b = latest_rl.get(key)
        if not isinstance(b, dict):
            continue
        used = float(b.get("used_percent") or 0.0)
        remaining = round(max(0.0, min(100.0, 100.0 - used)), 1)
        buckets.append(
            {
                "id": f"codex-{key}",
                "name": _window_label(b.get("window_minutes")),
                "remaining_percent": remaining,
                "used_percent": round(used, 1),
                "reset_time": _iso_from_epoch(b.get("resets_at")),
            }
        )

    plan = str(latest_rl.get("plan_type") or "").upper()
    return {
        "available": True,
        "provider": "codex",
        "label": "Codex",
        "plan": plan,
        "updated_at": updated_at,
        "buckets": buckets,
        "extra_groups": [],
    }


def _fetch_gemini_usage_sync() -> dict[str, Any]:
    agy = resolve_binary("agy")
    if not agy:
        return {"available": False, "provider": "gemini", "label": "Gemini", "plan": "", "buckets": [], "error": "agy CLI not found"}

    env = os.environ.copy()
    env["PATH"] = FULL_PATH + ":" + env.get("PATH", "")
    env["NO_COLOR"] = "1"
    try:
        res = subprocess.run(
            [agy, "usage", "--json"],
            env=env,
            capture_output=True,
            text=True,
            timeout=10.0,
            check=False,
        )
    except (subprocess.SubprocessError, OSError) as exc:
        return {"available": False, "provider": "gemini", "label": "Gemini", "plan": "", "buckets": [], "error": str(exc)[:120]}

    if res.returncode != 0 or not res.stdout.strip():
        return {"available": False, "provider": "gemini", "label": "Gemini", "plan": "", "buckets": [], "error": (res.stderr or "Usage unavailable").strip()[:120]}

    try:
        raw = json.loads(res.stdout.strip().splitlines()[-1])
        groups = (((raw.get("command") or {}).get("data") or {}).get("groups")) or []
    except (json.JSONDecodeError, AttributeError, IndexError):
        return {"available": False, "provider": "gemini", "label": "Gemini", "plan": "", "buckets": [], "error": "Invalid usage JSON"}

    gemini_buckets: list[dict[str, Any]] = []
    extra_groups: list[dict[str, Any]] = []

    for g in groups:
        gname = str(g.get("name") or "")
        parsed_buckets: list[dict[str, Any]] = []
        for b in g.get("buckets") or []:
            frac = b.get("remaining_fraction")
            if frac is None:
                continue
            rem = round(max(0.0, min(100.0, float(frac) * 100.0)), 1)
            win = str(b.get("window") or "")
            label = "Weekly" if win == "weekly" else ("5-Hour" if win == "5h" else str(b.get("name") or "Quota"))
            parsed_buckets.append(
                {
                    "id": str(b.get("id") or f"{gname}-{win}"),
                    "name": label,
                    "remaining_percent": rem,
                    "used_percent": round(100.0 - rem, 1),
                    "reset_time": b.get("reset_time"),
                }
            )
        if "gemini" in gname.lower():
            gemini_buckets.extend(parsed_buckets)
        elif parsed_buckets:
            extra_groups.append({"name": gname, "buckets": parsed_buckets})

    return {
        "available": bool(gemini_buckets or extra_groups),
        "provider": "gemini",
        "label": "Gemini",
        "plan": "AGY",
        "updated_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "buckets": gemini_buckets,
        "extra_groups": extra_groups,
    }


_LOW_QUOTA_THRESHOLD = 15.0


def _annotate_provider_quota(provider: dict[str, Any]) -> dict[str, Any]:
    buckets = provider.get("buckets") or []
    rems = [float(b["remaining_percent"]) for b in buckets if b.get("remaining_percent") is not None]
    min_rem = round(min(rems), 1) if rems else None
    low_quota = min_rem is not None and min_rem <= _LOW_QUOTA_THRESHOLD
    provider["min_remaining_percent"] = min_rem
    provider["low_quota"] = low_quota
    provider["low_quota_threshold"] = _LOW_QUOTA_THRESHOLD
    provider["recommended_fallback"] = None
    return provider


def _pick_fallback(provider_name: str, other_provider: dict[str, Any]) -> str:
    other_name = str(other_provider.get("provider") or "")
    other_ok = bool(other_provider.get("available")) and not bool(other_provider.get("low_quota"))
    if other_ok and other_name and other_name != provider_name:
        return other_name
    return "claude"


async def fetch_usage_limits(force: bool = False) -> dict[str, Any]:
    now = time.monotonic()
    if not force and _CACHE["data"] is not None and (now - _CACHE["ts"] < _CACHE_TTL):
        return _CACHE["data"]

    gemini, codex = await asyncio.gather(
        asyncio.to_thread(_fetch_gemini_usage_sync),
        asyncio.to_thread(_fetch_codex_usage_sync),
    )
    _annotate_provider_quota(gemini)
    _annotate_provider_quota(codex)

    if gemini["low_quota"]:
        gemini["recommended_fallback"] = _pick_fallback("gemini", codex)
    if codex["low_quota"]:
        codex["recommended_fallback"] = _pick_fallback("codex", gemini)

    providers = [gemini, codex]
    low_providers = [p["provider"] for p in providers if p.get("low_quota")]
    top_fallback = next((p["recommended_fallback"] for p in providers if p.get("recommended_fallback")), None)

    data = {
        "updated_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "providers": providers,
        "low_quota_threshold": _LOW_QUOTA_THRESHOLD,
        "low_quota_providers": low_providers,
        "recommended_fallback": top_fallback,
    }
    _CACHE["ts"] = now
    _CACHE["data"] = data
    return data
