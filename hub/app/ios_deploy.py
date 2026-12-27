from __future__ import annotations

import asyncio
import hmac
import json
import os
import plistlib
import re
import secrets
import shutil
import subprocess
import tempfile
import time
import urllib.parse
import uuid
import zipfile
from pathlib import Path
from typing import Any

from .config import Settings
from .system import FULL_PATH

_SKIP_DIRS = {".git", "build", "DerivedData", "Pods", "node_modules", ".venv", "venv", "Carthage", ".build"}
_NON_APP_SCHEME_RE = re.compile(r"(tests?|uitests?|share|widget|extension|intents?)$", re.IGNORECASE)
_OTA_TTL_SECONDS = 30 * 60
_OTA_MAX_DOWNLOADS = 6
_MAX_SAVED_BUILDS = 5

_LIST_CACHE: dict[str, tuple[float, list[str]]] = {}
_PROBE_CACHE: dict[str, tuple[float, dict[str, Any]]] = {}


def _env() -> dict[str, str]:
    env = os.environ.copy()
    env["PATH"] = FULL_PATH + ":" + env.get("PATH", "")
    return env


def _safe_slug(text: str) -> str:
    return re.sub(r"[^A-Za-z0-9._-]+", "-", (text or "app").strip()).strip("-_") or "app"


def _find_android_root(ws: Path) -> Path | None:
    android_sub = ws / "android"
    if android_sub.is_dir() and (
        (android_sub / "gradlew").is_file()
        or (android_sub / "app" / "build.gradle").is_file()
        or (android_sub / "app" / "build.gradle.kts").is_file()
    ):
        return android_sub.resolve()
    if (ws / "gradlew").is_file() and (
        (ws / "app" / "build.gradle").is_file()
        or (ws / "app" / "build.gradle.kts").is_file()
    ):
        return ws.resolve()
    return None


def _discover_adb_device() -> dict[str, Any]:
    adb = shutil.which("adb", path=FULL_PATH)
    if not adb:
        return {"connected": False, "serial": "", "model": ""}
    try:
        res = subprocess.run(
            [adb, "devices", "-l"],
            env=_env(),
            capture_output=True,
            text=True,
            timeout=5.0,
            check=False,
        )
        if res.returncode != 0:
            return {"connected": False, "serial": "", "model": ""}
        for line in (res.stdout or "").splitlines()[1:]:
            parts = line.strip().split()
            if len(parts) >= 2 and parts[1] == "device":
                serial = parts[0]
                model = ""
                for token in parts[2:]:
                    if token.startswith("model:"):
                        model = token.split(":", 1)[1].replace("_", " ")
                        break
                return {"connected": True, "serial": serial, "model": model or serial}
    except (subprocess.SubprocessError, OSError):
        pass
    return {"connected": False, "serial": "", "model": ""}


def _package_app_to_ipa(app_bundle: Path, ipa_dest: Path) -> bool:
    if not app_bundle.is_dir():
        return False
    ipa_dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="op_ipa_") as tmp_dir:
        tmp_path = Path(tmp_dir)
        payload_dir = tmp_path / "Payload"
        payload_dir.mkdir(parents=True, exist_ok=True)
        shutil.copytree(app_bundle, payload_dir / app_bundle.name, symlinks=True)
        ditto = shutil.which("ditto", path=FULL_PATH)
        if ditto:
            res = subprocess.run(
                [ditto, "-c", "-k", "--sequesterRsrc", "--keepParent", str(payload_dir), str(ipa_dest)],
                env=_env(),
                capture_output=True,
                text=True,
                timeout=60.0,
                check=False,
            )
            if res.returncode == 0 and ipa_dest.is_file():
                return True
        # Fallback pure-Python zip
        with zipfile.ZipFile(ipa_dest, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for root, _dirs, files in os.walk(payload_dir):
                for fname in files:
                    fpath = Path(root) / fname
                    zf.write(fpath, fpath.relative_to(tmp_path))
        return ipa_dest.is_file()


def _find_ios_root(ws: Path) -> tuple[Path | None, Path | None, str, bool]:
    """Return (project_dir, project_file, project_type, has_project_yml)."""
    candidates = [ws]
    try:
        for child in sorted(ws.iterdir(), key=lambda p: p.name.lower()):
            if child.is_dir() and child.name not in _SKIP_DIRS and not child.name.startswith("."):
                candidates.append(child)
    except OSError:
        pass

    for directory in candidates:
        has_yml = (directory / "project.yml").is_file()
        workspaces = sorted(p for p in directory.glob("*.xcworkspace") if p.is_dir() and p.name != "project.xcworkspace")
        if workspaces:
            return directory, workspaces[0], "xcworkspace", has_yml
        projects = sorted(p for p in directory.glob("*.xcodeproj") if p.is_dir())
        if projects:
            return directory, projects[0], "xcodeproj", has_yml
        if has_yml:
            return directory, directory / "project.yml", "xcodegen", True
    return None, None, "", False


def _list_schemes(project_dir: Path, project_file: Path, project_type: str) -> list[str]:
    if project_type == "xcodegen":
        return []
    key = str(project_file)
    now = time.monotonic()
    cached = _LIST_CACHE.get(key)
    if cached and (now - cached[0] < 30.0):
        return cached[1]
    flag = "-workspace" if project_type == "xcworkspace" else "-project"
    try:
        res = subprocess.run(
            ["xcodebuild", flag, str(project_file), "-list", "-json"],
            cwd=str(project_dir),
            env=_env(),
            capture_output=True,
            text=True,
            timeout=15.0,
            check=False,
        )
        if res.returncode != 0 or not res.stdout.strip():
            return []
        raw = json.loads(res.stdout)
        section = raw.get("workspace") or raw.get("project") or {}
        schemes = [str(s) for s in (section.get("schemes") or []) if str(s).strip()]
        _LIST_CACHE[key] = (now, schemes)
        return schemes
    except (subprocess.SubprocessError, OSError, json.JSONDecodeError):
        return []


def _pick_default_scheme(schemes: list[str], project_file: Path | None) -> str:
    if not schemes:
        return ""
    stem = project_file.stem.lower() if project_file else ""
    for s in schemes:
        if s.lower() == stem:
            return s
    app_like = [s for s in schemes if not _NON_APP_SCHEME_RE.search(s)]
    return app_like[0] if app_like else schemes[0]


def has_distribution_cert() -> bool:
    try:
        res = subprocess.run(
            ["security", "find-identity", "-v", "-p", "codesigning"],
            env=_env(),
            capture_output=True,
            text=True,
            timeout=5.0,
            check=False,
        )
        out = res.stdout or ""
        return ("Apple Distribution:" in out) or ("iPhone Distribution:" in out)
    except (subprocess.SubprocessError, OSError):
        return False


def _probe_device_tunnel(udid: str, timeout_s: int = 5, force: bool = False) -> dict[str, Any] | None:
    """Wake CoreDevice's lazy localNetwork tunnel for a paired iPhone."""
    now = time.monotonic()
    cached = _PROBE_CACHE.get(udid)
    if not force and cached and (now - cached[0] < 10.0):
        return cached[1]
    fd, tmp_path = tempfile.mkstemp(prefix="op_probe_", suffix=".json")
    os.close(fd)
    try:
        res = subprocess.run(
            ["xcrun", "devicectl", "device", "info", "details", "--device", udid, "--timeout", str(timeout_s), "--json-output", tmp_path],
            env=_env(),
            capture_output=True,
            text=True,
            timeout=float(timeout_s + 4),
            check=False,
        )
        if res.returncode != 0 or not Path(tmp_path).exists():
            _PROBE_CACHE[udid] = (now, {})
            return None
        raw = json.loads(Path(tmp_path).read_text(encoding="utf-8", errors="ignore"))
        result = raw.get("result") or {}
        cp = result.get("connectionProperties") or {}
        dp = result.get("deviceProperties") or {}
        probed = {
            "udid": udid,
            "name": str(dp.get("name") or "iPhone"),
            "os_version": str(dp.get("osVersionNumber") or ""),
            "transport": str(cp.get("transportType") or ""),
            "connected": str(cp.get("tunnelState") or "").lower() == "connected",
        }
        _PROBE_CACHE[udid] = (now, probed)
        return probed
    except (subprocess.SubprocessError, OSError, json.JSONDecodeError):
        return None
    finally:
        try:
            Path(tmp_path).unlink(missing_ok=True)
        except OSError:
            pass


def discover_physical_device(preferred_udid: str = "", force_probe: bool = False) -> dict[str, Any]:
    """Return physical iPhone status via `xcrun devicectl`, waking idle paired tunnels."""
    fd, tmp_path = tempfile.mkstemp(prefix="op_devicectl_", suffix=".json")
    os.close(fd)
    try:
        res = subprocess.run(
            ["xcrun", "devicectl", "list", "devices", "--json-output", tmp_path],
            env=_env(),
            capture_output=True,
            text=True,
            timeout=8.0,
            check=False,
        )
        if res.returncode != 0 or not Path(tmp_path).exists():
            return {"connected": False, "udid": preferred_udid, "name": "", "transport": ""}
        data = json.loads(Path(tmp_path).read_text(encoding="utf-8", errors="ignore"))
        devices = (data.get("result") or {}).get("devices") or []
        physical: list[dict[str, Any]] = []
        for dev in devices:
            hp = dev.get("hardwareProperties") or {}
            cp = dev.get("connectionProperties") or {}
            dp = dev.get("deviceProperties") or {}
            if hp.get("reality") != "physical":
                continue
            udid = str(hp.get("udid") or "")
            tunnel = str(cp.get("tunnelState") or "").lower()
            physical.append(
                {
                    "udid": udid,
                    "name": str(dp.get("name") or "iPhone"),
                    "os_version": str(dp.get("osVersionNumber") or ""),
                    "transport": str(cp.get("transportType") or ""),
                    "pairing_state": str(cp.get("pairingState") or "").lower(),
                    "last_connection": str(cp.get("lastConnectionDate") or ""),
                    "connected": tunnel == "connected",
                }
            )
        if not physical:
            return {"connected": False, "udid": preferred_udid, "name": "", "transport": ""}

        if preferred_udid:
            candidate = next((p for p in physical if p["udid"] == preferred_udid), None)
            if not candidate:
                return {"connected": False, "udid": preferred_udid, "name": "", "transport": ""}
        else:
            connected = next((p for p in physical if p["connected"]), None)
            if connected:
                return connected
            paired = sorted(
                (p for p in physical if p.get("pairing_state") == "paired"),
                key=lambda p: p.get("last_connection") or "",
                reverse=True,
            )
            candidate = paired[0] if paired else physical[0]

        if not candidate["connected"] and candidate.get("pairing_state") == "paired" and candidate.get("udid"):
            probed = _probe_device_tunnel(candidate["udid"], timeout_s=5, force=force_probe)
            if probed:
                candidate = probed
        return candidate
    except (subprocess.SubprocessError, OSError, json.JSONDecodeError):
        return {"connected": False, "udid": preferred_udid, "name": "", "transport": ""}
    finally:
        try:
            Path(tmp_path).unlink(missing_ok=True)
        except OSError:
            pass


def build_ota_manifest(ipa_url: str, bundle_id: str, bundle_version: str, title: str) -> bytes:
    manifest = {
        "items": [
            {
                "assets": [
                    {
                        "kind": "software-package",
                        "url": ipa_url,
                    }
                ],
                "metadata": {
                    "bundle-identifier": bundle_id,
                    "bundle-version": bundle_version or "1.0.0",
                    "kind": "software",
                    "title": title or bundle_id,
                },
            }
        ]
    }
    return plistlib.dumps(manifest, fmt=plistlib.FMT_XML)


def _read_app_plist(app_bundle: Path) -> tuple[str, str, str]:
    info_path = app_bundle / "Info.plist"
    if not info_path.is_file():
        return "", "1.0.0", app_bundle.stem
    try:
        info = plistlib.loads(info_path.read_bytes())
        bundle_id = str(info.get("CFBundleIdentifier") or "")
        version = str(info.get("CFBundleShortVersionString") or info.get("CFBundleVersion") or "1.0.0")
        name = str(info.get("CFBundleDisplayName") or info.get("CFBundleName") or app_bundle.stem)
        return bundle_id, version, name
    except Exception:
        return "", "1.0.0", app_bundle.stem


def _detect_team_id(settings: Settings, project_file: Path | None, project_dir: Path, scheme: str) -> tuple[str, bool]:
    """Return (team_id, found_in_project)."""
    if project_file and project_file.suffix in (".xcodeproj", ".xcworkspace") and scheme:
        flag = "-workspace" if project_file.suffix == ".xcworkspace" else "-project"
        try:
            res = subprocess.run(
                ["xcodebuild", flag, str(project_file), "-scheme", scheme, "-showBuildSettings"],
                cwd=str(project_dir),
                env=_env(),
                capture_output=True,
                text=True,
                timeout=12.0,
                check=False,
            )
            if res.returncode == 0:
                m = re.search(r"^\s*DEVELOPMENT_TEAM\s*=\s*([A-Z0-9]{10})\s*$", res.stdout, flags=re.MULTILINE)
                if m:
                    return m.group(1), True
        except (subprocess.SubprocessError, OSError):
            pass
    return settings.apple_team_id, False


def _signing_overrides(team_id: str, found_in_project: bool) -> list[str]:
    """Inject default team & automatic signing only when the project doesn't declare one."""
    if found_in_project or not team_id:
        return []
    return [f"DEVELOPMENT_TEAM={team_id}", "CODE_SIGN_STYLE=Automatic"]


class IOSDeployManager:
    def __init__(self, settings: Settings, notifier: Any = None) -> None:
        self.settings = settings
        self.notifier = notifier
        self.builds_dir = (settings.db_path.parent / "ios_builds").resolve()
        self.builds_dir.mkdir(parents=True, exist_ok=True)
        self._jobs: dict[str, dict[str, Any]] = {}
        self._tasks: dict[str, asyncio.Task[None]] = {}
        self._load_persisted_jobs()

    def set_notifier(self, notifier: Any) -> None:
        self.notifier = notifier

    async def _notify_build_update(self, job: dict[str, Any]) -> None:
        if not self.notifier:
            return
        payload = self._public_job(job)
        try:
            fn = getattr(self.notifier, "emit_event", None) or getattr(self.notifier, "emit", None)
            if fn:
                res = fn("ios_build_update", payload)
                if asyncio.iscoroutine(res):
                    await res
        except Exception:
            pass

    def _load_persisted_jobs(self) -> None:
        now = time.time()
        for meta in sorted(self.builds_dir.glob("*/meta.json")):
            try:
                job = json.loads(meta.read_text(encoding="utf-8"))
                if job.get("status") in ("queued", "preparing", "generating", "building", "archiving", "installing"):
                    job["status"] = "failed"
                    job["error"] = "Interrupted by Hub restart"
                # Drop expired OTA URLs cleanly
                if job.get("ota_expires_at") and float(job["ota_expires_at"]) < now and job.get("status") == "ota_ready":
                    job["status"] = "expired"
                    job["ota_install_url"] = None
                self._jobs[job["id"]] = job
            except Exception:
                continue
        self._prune_old_builds()

    def _save_job(self, job: dict[str, Any]) -> None:
        bdir = self.builds_dir / job["id"]
        bdir.mkdir(parents=True, exist_ok=True)
        tmp = bdir / "meta.json.tmp"
        tmp.write_text(json.dumps(job, indent=2), encoding="utf-8")
        tmp.replace(bdir / "meta.json")

    def _append_log(self, job: dict[str, Any], line: str) -> None:
        clean = line.strip()[:300]
        if not clean:
            return
        logs: list[str] = job.setdefault("logs", [])
        logs.append(clean)
        if len(logs) > 80:
            del logs[:-80]

    def _prune_old_builds(self) -> None:
        by_workspace: dict[str, list[tuple[float, Path]]] = {}
        active_statuses = {"queued", "preparing", "generating", "building", "archiving", "installing"}
        for p in self.builds_dir.iterdir():
            if not p.is_dir() or p.name == "dd":
                continue
            job = self._jobs.get(p.name)
            if job is None and (p / "meta.json").is_file():
                try:
                    job = json.loads((p / "meta.json").read_text(encoding="utf-8"))
                except Exception:
                    job = None
            if job and job.get("status") in active_statuses:
                continue
            ws_key = ""
            created_ts = p.stat().st_mtime
            if job:
                raw_ws = str(job.get("workspace") or "").strip()
                ws_key = str(Path(raw_ws).resolve()) if raw_ws else ""
                if job.get("created_epoch"):
                    created_ts = float(job["created_epoch"])
            by_workspace.setdefault(ws_key, []).append((created_ts, p))

        for _ws_key, entries in by_workspace.items():
            entries.sort(key=lambda item: item[0], reverse=True)
            for _ts, old in entries[_MAX_SAVED_BUILDS:]:
                self._jobs.pop(old.name, None)
                shutil.rmtree(old, ignore_errors=True)

    def _latest_for_workspace(self, ws: Path) -> dict[str, Any] | None:
        ws_str = str(ws.resolve())
        matches = [j for j in self._jobs.values() if j.get("workspace") == ws_str]
        if not matches:
            return None
        matches.sort(key=lambda j: float(j.get("created_epoch") or 0), reverse=True)
        return self._public_job(matches[0])

    @staticmethod
    def _public_job(job: dict[str, Any]) -> dict[str, Any]:
        # Never leak raw OTA token or internal local filesystem paths
        out = {k: v for k, v in job.items() if k not in ("ota_token", "manifest_path", "ipa_path", "apk_path")}
        ipa_p = job.get("ipa_path")
        apk_p = job.get("apk_path")
        out["platform"] = job.get("platform") or ("android" if apk_p else "ios")
        out["has_artifact"] = bool(
            (ipa_p and Path(str(ipa_p)).is_file()) or (apk_p and Path(str(apk_p)).is_file())
        )
        return out

    def get_job(self, build_id: str) -> dict[str, Any] | None:
        job = self._jobs.get(build_id)
        if not job:
            return None
        if job.get("status") == "ota_ready" and float(job.get("ota_expires_at") or 0) < time.time():
            job["status"] = "expired"
            job["ota_install_url"] = None
            self._save_job(job)
        return self._public_job(job)

    def list_builds(
        self,
        workspace: str | Path | None = None,
        run_id: str | None = None,
        limit: int = 20,
    ) -> list[dict[str, Any]]:
        now = time.time()
        ws_filter = str(Path(workspace).expanduser().resolve()) if workspace else None
        matches: list[dict[str, Any]] = []
        for job in self._jobs.values():
            if ws_filter and str(job.get("workspace") or "") != ws_filter:
                continue
            if run_id and str(job.get("run_id") or "") != run_id:
                continue
            if job.get("status") == "ota_ready" and float(job.get("ota_expires_at") or 0) < now:
                job["status"] = "expired"
                job["ota_install_url"] = None
                self._save_job(job)
            matches.append(job)
        matches.sort(key=lambda j: float(j.get("created_epoch") or 0), reverse=True)
        return [self._public_job(j) for j in matches[: max(1, min(limit, 50))]]

    def get_build_file(self, build_id: str) -> tuple[Path, str, str] | None:
        job = self._jobs.get(build_id)
        if not job:
            return None
        slug = _safe_slug(str(job.get("app_name") or job.get("project_name") or "app"))
        apk_path = Path(str(job.get("apk_path") or ""))
        if job.get("apk_path") and apk_path.is_file():
            return apk_path, "application/vnd.android.package-archive", f"{slug}.apk"
        ipa_path = Path(str(job.get("ipa_path") or ""))
        if job.get("ipa_path") and ipa_path.is_file():
            return ipa_path, "application/octet-stream", f"{slug}.ipa"
        return None

    def detect_state(self, ws: Path) -> dict[str, Any]:
        ws_resolved = ws.resolve()
        proj_dir, proj_file, proj_type, has_yml = _find_ios_root(ws_resolved)
        android_dir = _find_android_root(ws_resolved)

        if (not proj_dir or not proj_file) and not android_dir:
            return {"is_ios": False}

        builds = self.list_builds(workspace=ws_resolved, limit=5)

        if not proj_dir or not proj_file:
            adb_dev = _discover_adb_device()
            is_rn = (ws_resolved / "package.json").is_file()
            return {
                "is_ios": False,
                "is_android": True,
                "is_mobile": True,
                "mobile_platform": "rn" if is_rn else "android",
                "android_dir": str(android_dir),
                "adb_connected": bool(adb_dev.get("connected")),
                "adb_device": str(adb_dev.get("model") or adb_dev.get("serial") or ""),
                "latest_build": self._latest_for_workspace(ws_resolved),
                "builds": builds,
            }

        schemes = _list_schemes(proj_dir, proj_file, proj_type)
        scheme = _pick_default_scheme(schemes, proj_file)
        dev = discover_physical_device(self.settings.ios_device_udid)
        dist_cert = has_distribution_cert()
        is_rn = bool(android_dir) or (
            (ws_resolved / "package.json").is_file() and (ws_resolved / "ios").is_dir()
        )
        return {
            "is_ios": True,
            "is_android": bool(android_dir),
            "is_mobile": True,
            "mobile_platform": "rn" if is_rn else "ios",
            "project_dir": str(proj_dir),
            "project_file": proj_file.name,
            "project_type": proj_type,
            "has_project_yml": has_yml,
            "android_dir": str(android_dir) if android_dir else None,
            "scheme": scheme,
            "schemes": schemes,
            "device_connected": bool(dev.get("connected")),
            "device_name": str(dev.get("name") or ""),
            "device_udid": str(dev.get("udid") or ""),
            "distribution_cert": dist_cert,
            "ota_capable": bool(dist_cert and self.settings.tailscale_url.startswith("https://")),
            "latest_build": self._latest_for_workspace(ws_resolved),
            "builds": builds,
        }

    def _match_ota_job(self, token: str) -> dict[str, Any] | None:
        if not token or len(token) < 16:
            return None
        now = time.time()
        matched: dict[str, Any] | None = None
        for job in self._jobs.values():
            tok = str(job.get("ota_token") or "")
            if tok and hmac.compare_digest(tok, token):
                matched = job
                break
        if not matched:
            return None
        if float(matched.get("ota_expires_at") or 0) < now:
            matched["status"] = "expired"
            matched["ota_install_url"] = None
            self._save_job(matched)
            return None
        return matched

    def resolve_ota_artifact(self, token: str, kind: str, consume_download: bool = True) -> tuple[Path, str, str] | None:
        """Validate expiring tailnet OTA token in constant time. Return (path, media_type, filename)."""
        if kind not in ("manifest", "ipa", "apk"):
            return None
        matched = self._match_ota_job(token)
        if not matched:
            return None
        if kind == "ipa":
            downloads = int(matched.get("ota_downloads") or 0)
            if consume_download and downloads >= _OTA_MAX_DOWNLOADS:
                return None
            ipa_path = Path(str(matched.get("ipa_path") or ""))
            if not ipa_path.is_file():
                return None
            if consume_download:
                matched["ota_downloads"] = downloads + 1
                self._save_job(matched)
            return ipa_path, "application/octet-stream", f"{_safe_slug(matched.get('app_name') or 'app')}.ipa"
        if kind == "apk":
            downloads = int(matched.get("ota_downloads") or 0)
            if consume_download and downloads >= _OTA_MAX_DOWNLOADS:
                return None
            apk_path = Path(str(matched.get("apk_path") or ""))
            if not apk_path.is_file():
                return None
            if consume_download:
                matched["ota_downloads"] = downloads + 1
                self._save_job(matched)
            return apk_path, "application/vnd.android.package-archive", f"{_safe_slug(matched.get('app_name') or 'app')}.apk"

        manifest_path = Path(str(matched.get("manifest_path") or ""))
        if not manifest_path.is_file():
            return None
        return manifest_path, "application/xml", "manifest.plist"

    def resolve_apk_ota(self, token: str, consume_download: bool = True) -> tuple[Path, str, str] | None:
        return self.resolve_ota_artifact(token, "apk", consume_download=consume_download)

    async def start_install(
        self,
        ws: Path,
        run_id: str | None = None,
        scheme: str | None = None,
        configuration: str = "Debug",
        launch: bool = True,
        platform: str | None = None,
    ) -> dict[str, Any]:
        ws_resolved = ws.resolve()
        # Reuse active build if already running on this workspace
        for j in self._jobs.values():
            if j.get("workspace") == str(ws_resolved) and j.get("status") in (
                "queued",
                "preparing",
                "generating",
                "building",
                "archiving",
                "installing",
            ):
                return self._public_job(j)

        proj_dir, proj_file, proj_type, has_yml = await asyncio.to_thread(_find_ios_root, ws_resolved)
        android_dir = await asyncio.to_thread(_find_android_root, ws_resolved)

        want_android = (platform or "").strip().lower() == "android"
        if want_android and android_dir:
            use_android = True
        elif proj_dir and proj_file and not want_android:
            use_android = False
        elif android_dir:
            use_android = True
        else:
            raise ValueError("No iOS or Android project (project.yml, .xcodeproj, .xcworkspace, or android/gradlew) found in workspace.")

        build_id = uuid.uuid4().hex[:12]
        safe_cfg = "Release" if configuration.lower() == "release" else "Debug"
        job: dict[str, Any] = {
            "id": build_id,
            "run_id": run_id or "",
            "workspace": str(ws_resolved),
            "platform": "android" if use_android else "ios",
            "project_dir": str(android_dir if use_android else proj_dir),
            "project_name": ws_resolved.name if use_android else proj_file.stem,
            "scheme": (scheme or "").strip(),
            "configuration": safe_cfg,
            "status": "queued",
            "method": "",
            "step": "Queued…",
            "app_name": "",
            "bundle_id": "",
            "version": "",
            "device_name": "",
            "ota_install_url": None,
            "ota_expires_at": None,
            "ota_downloads": 0,
            "summary": "",
            "error": None,
            "logs": [],
            "created_epoch": time.time(),
            "finished_epoch": None,
        }
        self._jobs[build_id] = job
        self._save_job(job)
        await self._notify_build_update(job)
        if use_android:
            assert android_dir is not None
            task = asyncio.create_task(self._run_android_job(job, android_dir))
        else:
            assert proj_dir is not None and proj_file is not None
            task = asyncio.create_task(self._run_job(job, proj_dir, proj_file, proj_type, has_yml, launch))
        self._tasks[build_id] = task
        return self._public_job(job)

    async def reinstall_build(self, build_id: str, launch: bool = True) -> dict[str, Any]:
        job = self._jobs.get(build_id)
        if not job:
            raise ValueError("Build not found.")
        platform = str(job.get("platform") or ("android" if job.get("apk_path") else "ios"))

        if platform == "android":
            apk_path = Path(str(job.get("apk_path") or ""))
            if not apk_path.is_file():
                raise ValueError("Archived .apk file is no longer available for this build.")

            token = secrets.token_urlsafe(24)
            expires_at = time.time() + _OTA_TTL_SECONDS
            base_url = self.settings.tailscale_url.rstrip("/")
            apk_url = f"{base_url}/api/mobile/ota/{token}/app.apk"
            job["ota_token"] = token
            job["ota_expires_at"] = expires_at
            job["ota_downloads"] = 0
            job["ota_install_url"] = apk_url

            adb_dev = await asyncio.to_thread(_discover_adb_device)
            if adb_dev.get("connected") and adb_dev.get("serial"):
                adb_bin = shutil.which("adb", path=FULL_PATH) or "adb"
                rc = await self._run_subproc(
                    job,
                    [adb_bin, "-s", str(adb_dev["serial"]), "install", "-r", str(apk_path)],
                    apk_path.parent,
                    timeout=120.0,
                )
                if rc == 0:
                    job["method"] = "adb"
                    job["device_name"] = str(adb_dev.get("model") or adb_dev.get("serial") or "Android")
                    job["status"] = "installed"
                    job["step"] = "Reinstalled"
                    job["summary"] = f"Reinstalled {job.get('app_name') or 'APK'} on {job['device_name']}"
                    job["finished_epoch"] = time.time()
                    self._save_job(job)
                    await self._notify_build_update(job)
                    return self._public_job(job)

            job["method"] = "ota"
            job["status"] = "ota_ready"
            job["step"] = "Ready to download"
            job["summary"] = f"APK download ready for {job.get('app_name') or job.get('project_name')} (valid 30m)"
            job["finished_epoch"] = time.time()
            self._save_job(job)
            await self._notify_build_update(job)
            return self._public_job(job)

        # iOS reinstall from archived .ipa
        ipa_path = Path(str(job.get("ipa_path") or ""))
        if not ipa_path.is_file():
            raise ValueError("Archived .ipa file is no longer available for this build.")

        dev = await asyncio.to_thread(discover_physical_device, self.settings.ios_device_udid, True)
        if dev.get("connected") and dev.get("udid"):
            udid = str(dev["udid"])
            job["device_name"] = str(dev.get("name") or "iPhone")
            job["method"] = "devicectl"
            job["status"] = "installing"
            job["step"] = f"Reinstalling {job.get('app_name') or 'app'} on {job['device_name']}…"
            self._save_job(job)
            rc_inst = await self._run_subproc(
                job,
                ["xcrun", "devicectl", "device", "install", "app", "--device", udid, str(ipa_path)],
                ipa_path.parent,
                timeout=180.0,
            )
            if rc_inst != 0:
                raise RuntimeError(f"devicectl reinstall failed (exit {rc_inst}).")
            bundle_id = str(job.get("bundle_id") or "")
            if launch and bundle_id:
                await self._run_subproc(
                    job,
                    ["xcrun", "devicectl", "device", "process", "launch", "--device", udid, "--terminate-existing", bundle_id],
                    ipa_path.parent,
                    timeout=30.0,
                )
            job["status"] = "installed"
            job["step"] = "Reinstalled"
            job["summary"] = f"Reinstalled {job.get('app_name') or 'App'} {job.get('version') or ''} on {job['device_name']}"
            job["finished_epoch"] = time.time()
            self._save_job(job)
            await self._notify_build_update(job)
            return self._public_job(job)

        # Mint fresh 30-min OTA link from archived .ipa without rebuilding
        if not self.settings.tailscale_url.startswith("https://"):
            raise RuntimeError("OPERATOR_TAILSCALE_URL must use HTTPS for iOS OTA installs.")
        token = secrets.token_urlsafe(24)
        expires_at = time.time() + _OTA_TTL_SECONDS
        base_url = self.settings.tailscale_url.rstrip("/")
        ipa_url = f"{base_url}/api/ios/ota/{token}/app.ipa"
        manifest_url = f"{base_url}/api/ios/ota/{token}/manifest.plist"
        manifest_path = ipa_path.parent / "manifest.plist"
        manifest_path.write_bytes(
            build_ota_manifest(
                ipa_url,
                str(job.get("bundle_id") or "com.example.app"),
                str(job.get("version") or "1.0.0"),
                str(job.get("app_name") or job.get("project_name") or "App"),
            )
        )
        job["ota_token"] = token
        job["manifest_path"] = str(manifest_path)
        job["ota_expires_at"] = expires_at
        job["ota_downloads"] = 0
        job["ota_install_url"] = f"itms-services://?action=download-manifest&url={urllib.parse.quote(manifest_url, safe='')}"
        job["method"] = "ota"
        job["status"] = "ota_ready"
        job["step"] = "Ready to install"
        job["summary"] = f"OTA link ready for {job.get('app_name') or 'App'} {job.get('version') or ''} (valid 30m)"
        job["finished_epoch"] = time.time()
        self._save_job(job)
        await self._notify_build_update(job)
        return self._public_job(job)

    async def _run_subproc(self, job: dict[str, Any], cmd: list[str], cwd: Path, timeout: float = 360.0) -> int:
        proc = await asyncio.create_subprocess_exec(
            *cmd,
            cwd=str(cwd),
            env=_env(),
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.STDOUT,
            limit=1024 * 1024,
        )
        try:
            assert proc.stdout is not None
            async def drain() -> None:
                while True:
                    raw = await proc.stdout.readline()
                    if not raw:
                        break
                    line = raw.decode("utf-8", errors="replace").strip()
                    if line and any(
                        tok in line
                        for tok in (
                            "BUILD SUCCEEDED",
                            "BUILD FAILED",
                            "ARCHIVE SUCCEEDED",
                            "ARCHIVE FAILED",
                            "EXPORT SUCCEEDED",
                            "EXPORT FAILED",
                            "error:",
                            "Error:",
                            "Signing Identity:",
                            "Provisioning Profile:",
                            "App installed",
                            "Launched application",
                            "Created project",
                        )
                    ):
                        self._append_log(job, line)

            await asyncio.wait_for(drain(), timeout=timeout)
            return await proc.wait()
        except asyncio.TimeoutError:
            proc.kill()
            await proc.wait()
            self._append_log(job, "Command timed out.")
            return 124

    async def _run_job(
        self,
        job: dict[str, Any],
        proj_dir: Path,
        proj_file: Path,
        proj_type: str,
        has_yml: bool,
        launch: bool,
    ) -> None:
        try:
            job["status"] = "preparing"
            job["step"] = "Checking device & signing…"
            self._save_job(job)

            # 1. Regenerate Xcode project via xcodegen if needed
            needs_gen = proj_type == "xcodegen"
            if not needs_gen and has_yml and proj_type == "xcodeproj":
                pbx = proj_file / "project.pbxproj"
                if pbx.is_file() and (proj_dir / "project.yml").stat().st_mtime > pbx.stat().st_mtime:
                    needs_gen = True
            if needs_gen:
                if not shutil.which("xcodegen", path=FULL_PATH):
                    raise RuntimeError("xcodegen is required to generate project from project.yml.")
                job["status"] = "generating"
                job["step"] = "Running xcodegen…"
                self._save_job(job)
                rc = await self._run_subproc(job, ["xcodegen", "generate"], proj_dir, timeout=60.0)
                if rc != 0:
                    raise RuntimeError("xcodegen generate failed.")
                proj_dir2, proj_file2, proj_type2, _ = await asyncio.to_thread(_find_ios_root, proj_dir)
                if proj_dir2 and proj_file2:
                    proj_dir, proj_file, proj_type = proj_dir2, proj_file2, proj_type2
                    _LIST_CACHE.pop(str(proj_file), None)

            if proj_type == "xcodegen":
                raise RuntimeError("No .xcodeproj or .xcworkspace generated.")

            # 2. Pick scheme
            schemes = await asyncio.to_thread(_list_schemes, proj_dir, proj_file, proj_type)
            scheme = job["scheme"] or _pick_default_scheme(schemes, proj_file)
            if not scheme:
                raise RuntimeError(f"No build schemes found in {proj_file.name}.")
            job["scheme"] = scheme

            # 3. Resolve signing team (fallback to configured Apple Team ID when project omits it)
            team_id, team_from_project = await asyncio.to_thread(_detect_team_id, self.settings, proj_file, proj_dir, scheme)
            signing_args = _signing_overrides(team_id, team_from_project)
            if signing_args:
                self._append_log(job, f"No DEVELOPMENT_TEAM in project — using {team_id} (Automatic signing)")

            # 4. Choose delivery path: direct devicectl push -> cellular Tailscale OTA fallback
            dev = await asyncio.to_thread(discover_physical_device, self.settings.ios_device_udid, True)
            job["device_name"] = str(dev.get("name") or "")
            flag = "-workspace" if proj_type == "xcworkspace" else "-project"

            if dev.get("connected") and dev.get("udid"):
                udid = str(dev["udid"])
                job["method"] = "devicectl"
                job["status"] = "building"
                job["step"] = f"Building & signing {scheme}…"
                self._save_job(job)

                dd_dir = self.builds_dir / "dd" / _safe_slug(proj_file.stem)
                dd_dir.mkdir(parents=True, exist_ok=True)
                rc = await self._run_subproc(
                    job,
                    [
                        "xcodebuild",
                        flag,
                        str(proj_file),
                        "-scheme",
                        scheme,
                        "-configuration",
                        job["configuration"],
                        "-destination",
                        f"id={udid}",
                        "-derivedDataPath",
                        str(dd_dir),
                        "-allowProvisioningUpdates",
                        *signing_args,
                        "build",
                    ],
                    proj_dir,
                    timeout=360.0,
                )
                if rc != 0:
                    raise RuntimeError(f"xcodebuild failed for {scheme} (exit {rc}).")

                prod_dir = dd_dir / "Build" / "Products" / f"{job['configuration']}-iphoneos"
                apps = [p for p in prod_dir.glob("*.app") if p.is_dir()]
                if not apps:
                    raise RuntimeError("Build succeeded but no .app bundle found.")
                app_bundle = sorted(apps, key=lambda p: p.stat().st_mtime, reverse=True)[0]
                bundle_id, version, app_name = _read_app_plist(app_bundle)
                job["bundle_id"] = bundle_id
                job["version"] = version
                job["app_name"] = app_name

                job["status"] = "installing"
                job["step"] = f"Installing {app_name} on {job['device_name'] or 'iPhone'}…"
                self._save_job(job)
                rc_inst = await self._run_subproc(
                    job,
                    ["xcrun", "devicectl", "device", "install", "app", "--device", udid, str(app_bundle)],
                    proj_dir,
                    timeout=180.0,
                )
                if rc_inst != 0:
                    raise RuntimeError(f"devicectl install failed (exit {rc_inst}).")

                if launch and bundle_id:
                    await self._run_subproc(
                        job,
                        ["xcrun", "devicectl", "device", "process", "launch", "--device", udid, "--terminate-existing", bundle_id],
                        proj_dir,
                        timeout=30.0,
                    )

                bdir = self.builds_dir / job["id"]
                ipa_final = bdir / "app.ipa"
                if await asyncio.to_thread(_package_app_to_ipa, app_bundle, ipa_final):
                    job["ipa_path"] = str(ipa_final)

                job["status"] = "installed"
                job["step"] = "Installed"
                job["summary"] = f"Installed {app_name} {version} on {job['device_name'] or 'iPhone'}"
                job["finished_epoch"] = time.time()
                self._save_job(job)
                await asyncio.to_thread(self._prune_old_builds)
                await self._notify_build_update(job)
                return

            # Path B: Tailscale HTTPS OTA Ad-Hoc export
            dist_cert = await asyncio.to_thread(has_distribution_cert)
            if not dist_cert:
                job["method"] = "unavailable"
                raise RuntimeError(
                    "iPhone isn't reachable over USB/Wi-Fi right now, and no Apple Distribution certificate was found in Keychain for cellular OTA. "
                    "Add one in Xcode → Settings → Accounts → Manage Certificates (one-time), or connect over USB/Wi-Fi."
                )
            if not self.settings.tailscale_url.startswith("https://"):
                raise RuntimeError("OPERATOR_TAILSCALE_URL must use HTTPS for iOS OTA installs.")

            job["method"] = "ota"
            job["status"] = "archiving"
            job["step"] = f"Archiving {scheme} for OTA…"
            self._save_job(job)

            bdir = self.builds_dir / job["id"]
            bdir.mkdir(parents=True, exist_ok=True)
            archive_path = bdir / f"{_safe_slug(scheme)}.xcarchive"
            export_dir = bdir / "export"
            export_dir.mkdir(parents=True, exist_ok=True)

            rc_arch = await self._run_subproc(
                job,
                [
                    "xcodebuild",
                    flag,
                    str(proj_file),
                    "-scheme",
                    scheme,
                    "-configuration",
                    "Release",
                    "-destination",
                    "generic/platform=iOS",
                    "-archivePath",
                    str(archive_path),
                    "-allowProvisioningUpdates",
                    *signing_args,
                    "archive",
                ],
                proj_dir,
                timeout=420.0,
            )
            if rc_arch != 0 or not archive_path.is_dir():
                raise RuntimeError(f"xcodebuild archive failed (exit {rc_arch}).")

            arch_apps = list((archive_path / "Products" / "Applications").glob("*.app"))
            if not arch_apps:
                raise RuntimeError("Archive missing .app bundle.")
            bundle_id, version, app_name = _read_app_plist(arch_apps[0])
            opts_path = bdir / "ExportOptions.plist"
            opts_path.write_bytes(
                plistlib.dumps(
                    {
                        "method": "ad-hoc",
                        "signingStyle": "automatic",
                        "teamID": team_id,
                        "compileBitcode": False,
                    }
                )
            )

            job["step"] = "Signing Ad-Hoc IPA…"
            self._save_job(job)
            rc_exp = await self._run_subproc(
                job,
                [
                    "xcodebuild",
                    "-exportArchive",
                    "-archivePath",
                    str(archive_path),
                    "-exportPath",
                    str(export_dir),
                    "-exportOptionsPlist",
                    str(opts_path),
                    "-allowProvisioningUpdates",
                ],
                proj_dir,
                timeout=180.0,
            )
            ipas = list(export_dir.glob("*.ipa"))
            if rc_exp != 0 or not ipas:
                raise RuntimeError(f"Ad-Hoc IPA export failed (exit {rc_exp}).")

            ipa_final = bdir / "app.ipa"
            ipas[0].replace(ipa_final)
            shutil.rmtree(archive_path, ignore_errors=True)
            shutil.rmtree(export_dir, ignore_errors=True)

            token = secrets.token_urlsafe(24)
            expires_at = time.time() + _OTA_TTL_SECONDS
            base_url = self.settings.tailscale_url.rstrip("/")
            ipa_url = f"{base_url}/api/ios/ota/{token}/app.ipa"
            manifest_url = f"{base_url}/api/ios/ota/{token}/manifest.plist"
            manifest_path = bdir / "manifest.plist"
            manifest_path.write_bytes(build_ota_manifest(ipa_url, bundle_id, version, app_name))

            job["bundle_id"] = bundle_id
            job["version"] = version
            job["app_name"] = app_name
            job["ota_token"] = token
            job["ipa_path"] = str(ipa_final)
            job["manifest_path"] = str(manifest_path)
            job["ota_expires_at"] = expires_at
            job["ota_install_url"] = f"itms-services://?action=download-manifest&url={urllib.parse.quote(manifest_url, safe='')}"
            job["status"] = "ota_ready"
            job["step"] = "Ready to install"
            job["summary"] = f"Signed {app_name} {version} — tap Install (valid 30m)"
            job["finished_epoch"] = time.time()
            self._save_job(job)
            await asyncio.to_thread(self._prune_old_builds)
            await self._notify_build_update(job)
        except Exception as exc:
            job["status"] = "failed"
            job["error"] = str(exc)[:600]
            job["step"] = "Failed"
            job["summary"] = f"Failed: {str(exc)[:140]}"
            job["finished_epoch"] = time.time()
            self._append_log(job, str(exc))
            self._save_job(job)
            await self._notify_build_update(job)
        finally:
            self._tasks.pop(job["id"], None)

    async def _run_android_job(self, job: dict[str, Any], android_dir: Path) -> None:
        try:
            job["status"] = "preparing"
            job["step"] = "Checking Gradle & Android device…"
            self._save_job(job)

            gradlew = android_dir / "gradlew"
            if not gradlew.is_file():
                raise RuntimeError("android/gradlew not found in workspace.")

            task_name = "assembleRelease" if job["configuration"] == "Release" else "assembleDebug"
            job["status"] = "building"
            job["step"] = f"Running {task_name}…"
            self._save_job(job)

            rc = await self._run_subproc(
                job,
                ["bash", str(gradlew), task_name],
                android_dir,
                timeout=420.0,
            )
            if rc != 0:
                raise RuntimeError(f"Gradle {task_name} failed (exit {rc}).")

            apk_root = android_dir / "app" / "build" / "outputs" / "apk"
            apks = sorted(
                apk_root.rglob("*.apk") if apk_root.is_dir() else [],
                key=lambda p: p.stat().st_mtime,
                reverse=True,
            )
            if not apks:
                raise RuntimeError("Gradle succeeded but no .apk artifact was produced.")

            bdir = self.builds_dir / job["id"]
            bdir.mkdir(parents=True, exist_ok=True)
            apk_final = bdir / "app.apk"
            shutil.copy2(apks[0], apk_final)

            app_name = job.get("project_name") or Path(job["workspace"]).name
            token = secrets.token_urlsafe(24)
            expires_at = time.time() + _OTA_TTL_SECONDS
            base_url = self.settings.tailscale_url.rstrip("/")
            apk_url = f"{base_url}/api/mobile/ota/{token}/app.apk"

            job["app_name"] = app_name
            job["apk_path"] = str(apk_final)
            job["ota_token"] = token
            job["ota_expires_at"] = expires_at
            job["ota_install_url"] = apk_url

            adb_dev = await asyncio.to_thread(_discover_adb_device)
            if adb_dev.get("connected") and adb_dev.get("serial"):
                job["method"] = "adb"
                job["device_name"] = str(adb_dev.get("model") or adb_dev.get("serial") or "Android")
                job["status"] = "installing"
                job["step"] = f"Installing APK on {job['device_name']}…"
                self._save_job(job)
                adb_bin = shutil.which("adb", path=FULL_PATH) or "adb"
                rc_adb = await self._run_subproc(
                    job,
                    [adb_bin, "-s", str(adb_dev["serial"]), "install", "-r", str(apk_final)],
                    android_dir,
                    timeout=120.0,
                )
                if rc_adb != 0:
                    raise RuntimeError(f"adb install failed (exit {rc_adb}).")
                job["status"] = "installed"
                job["step"] = "Installed"
                job["summary"] = f"Installed {app_name}.apk on {job['device_name']}"
            else:
                job["method"] = "ota"
                job["status"] = "ota_ready"
                job["step"] = "Ready to download"
                job["summary"] = f"Built {app_name}.apk — download link valid 30m"

            job["finished_epoch"] = time.time()
            self._save_job(job)
            await asyncio.to_thread(self._prune_old_builds)
            await self._notify_build_update(job)
        except Exception as exc:
            job["status"] = "failed"
            job["error"] = str(exc)[:600]
            job["step"] = "Failed"
            job["summary"] = f"Failed: {str(exc)[:140]}"
            job["finished_epoch"] = time.time()
            self._append_log(job, str(exc))
            self._save_job(job)
            await self._notify_build_update(job)
        finally:
            self._tasks.pop(job["id"], None)
