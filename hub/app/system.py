from __future__ import annotations

import asyncio
import json
import os
import re
import shutil
import subprocess
import time
from pathlib import Path
from typing import Any

import httpx

from .config import Settings
from .vault import vault_stats

_NVM_BINS = sorted((str(p) for p in (Path.home() / ".nvm" / "versions" / "node").glob("*/bin")), reverse=True)
_BASE_PATH_ENTRIES = [
    str(Path.home() / ".local" / "bin"),
    str(Path.home() / ".nvm" / "versions" / "node" / "v20.20.1" / "bin"),
    "/opt/homebrew/bin",
    "/opt/homebrew/sbin",
    "/usr/local/bin",
    "/usr/bin",
    "/bin",
    "/usr/sbin",
    "/sbin",
]


def _discover_full_path() -> str:
    """Merge curated tool paths with the user's real login shell PATH (deduped, preserving order)."""
    entries: list[str] = list(_BASE_PATH_ENTRIES)
    existing = os.environ.get("PATH", "")
    if existing:
        entries.extend(p for p in existing.split(":") if p)
    try:
        res = subprocess.run(
            ["/bin/zsh", "-lc", 'printf %s "$PATH"'],
            capture_output=True,
            text=True,
            timeout=3.0,
            check=False,
        )
        if res.returncode == 0 and res.stdout.strip():
            entries.extend(p for p in res.stdout.strip().split(":") if p)
    except (subprocess.SubprocessError, OSError):
        pass
    deduped: list[str] = []
    seen: set[str] = set()
    for p in entries:
        if p and p not in seen:
            seen.add(p)
            deduped.append(p)
    return ":".join(deduped)


FULL_PATH = _discover_full_path()

_AGENT_CACHE: dict[str, Any] = {"ts": 0.0, "data": []}


def resolve_binary(name: str) -> str | None:
    found = shutil.which(name, path=FULL_PATH)
    return found


def _run_cmd_sync(args: list[str], timeout: float = 3.0, cwd: str | None = None) -> tuple[int, str]:
    env = os.environ.copy()
    env["PATH"] = FULL_PATH + ":" + env.get("PATH", "")
    try:
        res = subprocess.run(
            args,
            cwd=cwd,
            env=env,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        return res.returncode, (res.stdout or res.stderr).strip()
    except (subprocess.SubprocessError, OSError):
        return 1, ""


async def _run_cmd(args: list[str], timeout: float = 3.0, cwd: str | None = None) -> tuple[int, str]:
    return await asyncio.to_thread(_run_cmd_sync, args, timeout, cwd)


def _parse_memory_sync() -> dict[str, Any]:
    rc, total_raw = _run_cmd_sync(["sysctl", "-n", "hw.memsize"])
    total_bytes = int(total_raw) if rc == 0 and total_raw.isdigit() else 0
    total_gb = round(total_bytes / (1024**3), 1)

    rc, vm_out = _run_cmd_sync(["vm_stat"])
    used_gb = 0.0
    if rc == 0 and vm_out:
        page_match = re.search(r"page size of (\d+) bytes", vm_out)
        page_size = int(page_match.group(1)) if page_match else 16384
        stats: dict[str, int] = {}
        for line in vm_out.splitlines()[1:]:
            if ":" in line:
                k, v = line.split(":", 1)
                num = v.strip().rstrip(".")
                if num.isdigit():
                    stats[k.strip()] = int(num)
        active = stats.get("Pages active", 0)
        wired = stats.get("Pages wired down", 0)
        compressed = stats.get("Pages occupied by compressor", 0)
        used_bytes = (active + wired + compressed) * page_size
        used_gb = round(used_bytes / (1024**3), 1)
    return {"used_gb": used_gb, "total_gb": total_gb, "percent": round((used_gb / total_gb) * 100) if total_gb else 0}


def _host_metrics_sync() -> dict[str, Any]:
    mem = _parse_memory_sync()
    disk = shutil.disk_usage("/")
    disk_total_gb = round(disk.total / (1024**3), 1)
    disk_free_gb = round(disk.free / (1024**3), 1)
    load1, load5, load15 = os.getloadavg()
    rc, chip = _run_cmd_sync(["sysctl", "-n", "machdep.cpu.brand_string"])
    rc_host, hostname = _run_cmd_sync(["scutil", "--get", "ComputerName"])
    rc_boot, boot_raw = _run_cmd_sync(["sysctl", "-n", "kern.boottime"])
    uptime_s = 0
    if rc_boot == 0:
        m = re.search(r"sec\s*=\s*(\d+)", boot_raw)
        if m:
            uptime_s = max(0, int(time.time()) - int(m.group(1)))
    return {
        "hostname": hostname if rc_host == 0 and hostname else "MacBook Pro",
        "chip": chip if rc == 0 and chip else "Apple Silicon",
        "memory": mem,
        "disk": {"free_gb": disk_free_gb, "total_gb": disk_total_gb},
        "load": [round(load1, 2), round(load5, 2), round(load15, 2)],
        "uptime_seconds": uptime_s,
    }


async def probe_services(settings: Settings) -> list[dict[str, Any]]:
    async def check_http(service_id: str, name: str, url: str, detail_fn=None) -> dict[str, Any]:
        t0 = time.monotonic()
        try:
            async with httpx.AsyncClient(timeout=2.5) as client:
                r = await client.get(url)
            ms = round((time.monotonic() - t0) * 1000)
            ok = r.status_code < 400
            detail = detail_fn(r) if (ok and detail_fn) else f"HTTP {r.status_code}"
            return {"id": service_id, "name": name, "online": ok, "detail": detail, "latency_ms": ms}
        except Exception:
            return {"id": service_id, "name": name, "online": False, "detail": "Offline", "latency_ms": None}

    def tf_detail(r: httpx.Response) -> str:
        try:
            data = r.json().get("data", [])
            if data:
                return str(data[0].get("id", "Ready"))
        except Exception:
            pass
        return "Ready"

    def ollama_detail(r: httpx.Response) -> str:
        try:
            models = r.json().get("models", [])
            return f"{len(models)} models ready"
        except Exception:
            return "Online"

    def noca_detail(r: httpx.Response) -> str:
        try:
            j = r.json()
            return f"{j.get('routes', 0)} routes · {j.get('uptime', 'ok')}"
        except Exception:
            return "Online"

    tf_task = check_http("tensorfold", "TensorFold", f"{settings.tensorfold_url}/v1/models", tf_detail)
    ol_task = check_http("ollama", "Ollama", f"{settings.ollama_url}/api/tags", ollama_detail)
    ts_task = _run_cmd(["tailscale", "status", "--json"], timeout=2.5)
    vault_task = asyncio.to_thread(vault_stats, settings.vault_path) if settings.vault_path else asyncio.sleep(0, result={"online": False, "notes": 0, "inbox": 0})
    noca_task = check_http("noca", "NOCA", f"{settings.noca_url}/health", noca_detail) if settings.noca_url else asyncio.sleep(0, result=None)

    tf, ol, (ts_rc, ts_out), vstats, noca = await asyncio.gather(
        tf_task, ol_task, ts_task, vault_task, noca_task
    )

    ts_online = False
    ts_detail = "Offline"
    if ts_rc == 0 and ts_out:
        try:
            ts_json = json.loads(ts_out)
            self_ips = ts_json.get("Self", {}).get("TailscaleIPs", [])
            peers = ts_json.get("Peer") or {}
            iphone_online = any(
                (p.get("OS") or "").lower() == "ios" and bool(p.get("Online"))
                for p in (peers.values() if isinstance(peers, dict) else peers)
            )
            ts_online = bool(self_ips)
            ip = self_ips[0] if self_ips else "connected"
            ts_detail = f"{ip} · iPhone {'online' if iphone_online else 'idle'}"
        except Exception:
            ts_online = False

    services: list[dict[str, Any]] = [
        tf,
        ol,
        {
            "id": "tailscale",
            "name": "Tailscale",
            "online": ts_online,
            "detail": ts_detail,
            "latency_ms": None,
        },
    ]
    if settings.vault_path is not None:
        services.append(
            {
                "id": "obsidian",
                "name": "Notes Vault",
                "online": bool(vstats.get("online")),
                "detail": f"{vstats.get('notes', 0)} notes · {vstats.get('inbox', 0)} inbox",
                "latency_ms": None,
            }
        )
    if noca is not None:
        services.append(noca)
    return services


def _detect_agents_sync() -> list[dict[str, Any]]:
    now = time.monotonic()
    if now - _AGENT_CACHE["ts"] < 120.0 and _AGENT_CACHE["data"]:
        return _AGENT_CACHE["data"]

    specs = [
        ("claude", "Claude Code", ["--version"]),
        ("codex", "Codex", ["--version"]),
        ("agy", "Antigravity", ["--version"]),
        ("gemini", "Gemini CLI", ["--version"]),
    ]
    out: list[dict[str, Any]] = []
    for agent_id, label, ver_args in specs:
        path = resolve_binary(agent_id)
        version = ""
        if path:
            rc, ver_out = _run_cmd_sync([path, *ver_args], timeout=3.0)
            if rc == 0 and ver_out:
                version = ver_out.splitlines()[0].strip()[:48]
        out.append({"id": agent_id, "name": label, "available": bool(path), "path": path or "", "version": version})
    _AGENT_CACHE["ts"] = now
    _AGENT_CACHE["data"] = out
    return out


def _scan_repos_sync(settings: Settings) -> list[dict[str, Any]]:
    from .projects import scan_projects

    data = scan_projects(settings, include_all_folders=False)
    pinned = next((g["projects"] for g in data["groups"] if g["id"] == "pinned"), [])
    dev_items = next((g["projects"] for g in data["groups"] if g["id"] == "dev"), [])
    seen: set[str] = set()
    out: list[dict[str, Any]] = []
    for p in pinned + dev_items:
        if p["path"] in seen:
            continue
        seen.add(p["path"])
        out.append(p)
    return out


async def collect_pulse(settings: Settings, active_runs: int) -> dict[str, Any]:
    host_task = asyncio.to_thread(_host_metrics_sync)
    services_task = probe_services(settings)
    agents_task = asyncio.to_thread(_detect_agents_sync)
    repos_task = asyncio.to_thread(_scan_repos_sync, settings)
    host, services, agents, repos = await asyncio.gather(host_task, services_task, agents_task, repos_task)

    return {
        "status": "ok",
        "version": settings.version,
        "timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "tailscale_url": settings.tailscale_url,
        "active_runs": active_runs,
        "host": host,
        "services": services,
        "agents": agents,
        "repos": repos,
        "safety": {
            "photos_access": "read-only-picker",
            "media_deletion": "blocked",
            "auth": "bearer-tailnet-only",
        },
    }
