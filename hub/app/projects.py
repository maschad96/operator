from __future__ import annotations

import os
import re
import subprocess
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any

from .config import Settings
from .security import SecurityError
from .system import FULL_PATH

PROJECT_MANIFESTS = (
    ("package.json", "Node"),
    ("pyproject.toml", "Python"),
    ("Cargo.toml", "Rust"),
    ("Package.swift", "Swift"),
    ("project.yml", "iOS"),
    ("go.mod", "Go"),
    ("Gemfile", "Ruby"),
    ("composer.json", "PHP"),
    ("Dockerfile", "Docker"),
    ("docker-compose.yml", "Compose"),
    ("Makefile", "Make"),
    ("README.md", "Docs"),
)

SKIP_DIR_NAMES = {
    "node_modules",
    "__pycache__",
    ".venv",
    "venv",
    "dist",
    "build",
    ".cache",
}

_SLUG_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
_OWNER_CACHE: dict[str, Any] = {"ts": 0.0, "owners": []}

_CACHE: dict[bool, dict[str, Any]] = {}
_CACHE_TTL = 15.0


def resolve_github_owners(settings: Settings) -> list[str]:
    if settings.github_owners:
        return list(settings.github_owners)
    now = time.monotonic()
    if _OWNER_CACHE["owners"] and (now - _OWNER_CACHE["ts"] < 300.0):
        return list(_OWNER_CACHE["owners"])
    env = os.environ.copy()
    env["PATH"] = FULL_PATH + ":" + env.get("PATH", "")
    owners: list[str] = []
    try:
        u = subprocess.run(["gh", "api", "user", "--jq", ".login"], env=env, capture_output=True, text=True, timeout=4.0, check=False)
        if u.returncode == 0 and u.stdout.strip():
            owners.append(u.stdout.strip())
        o = subprocess.run(["gh", "api", "user/orgs", "--jq", ".[].login"], env=env, capture_output=True, text=True, timeout=4.0, check=False)
        if o.returncode == 0 and o.stdout.strip():
            for ln in o.stdout.splitlines():
                val = ln.strip()
                if val and val not in owners:
                    owners.append(val)
    except (subprocess.SubprocessError, OSError):
        pass
    _OWNER_CACHE["ts"] = now
    _OWNER_CACHE["owners"] = owners
    return list(owners)


def invalidate_projects_cache() -> None:
    _CACHE.clear()


def detect_mobile_platform(path: Path) -> tuple[bool, str | None]:
    """Return (is_mobile, mobile_platform) where platform is 'ios' | 'android' | 'rn' | None."""
    has_ios = (path / "project.yml").is_file()
    if not has_ios:
        try:
            has_ios = any(p.suffix in (".xcodeproj", ".xcworkspace") for p in path.iterdir() if p.is_dir())
        except OSError:
            has_ios = False
    if not has_ios and (path / "ios").is_dir():
        ios_sub = path / "ios"
        has_ios = (ios_sub / "project.yml").is_file()
        if not has_ios:
            try:
                has_ios = any(p.suffix in (".xcodeproj", ".xcworkspace") for p in ios_sub.iterdir() if p.is_dir())
            except OSError:
                pass

    has_android = (
        (path / "android" / "app" / "build.gradle").is_file()
        or (path / "android" / "app" / "build.gradle.kts").is_file()
        or (path / "android" / "gradlew").is_file()
        or (
            (path / "gradlew").is_file()
            and ((path / "app" / "build.gradle").is_file() or (path / "app" / "build.gradle.kts").is_file())
        )
    )

    is_rn = False
    pkg = path / "package.json"
    if pkg.is_file() and (has_android or (path / "ios").is_dir()):
        try:
            pkg_text = pkg.read_text(encoding="utf-8", errors="ignore")[:32768]
            if '"react-native"' in pkg_text or '"expo"' in pkg_text:
                is_rn = True
        except OSError:
            pass
        if not is_rn and has_android and (path / "ios").is_dir():
            is_rn = True

    if is_rn:
        return True, "rn"
    if has_ios and has_android:
        return True, "rn"
    if has_ios:
        return True, "ios"
    if has_android:
        return True, "android"
    return False, None


def _detect_markers(path: Path) -> tuple[bool, bool, list[str]]:
    """Return (is_git, is_project, marker_labels)."""
    is_git = (path / ".git").exists()
    labels: list[str] = []
    for filename, tag in PROJECT_MANIFESTS:
        if (path / filename).exists():
            labels.append(tag)
    try:
        if any(p.suffix in (".xcodeproj", ".xcworkspace") for p in path.iterdir() if p.is_dir()):
            if "iOS" not in labels:
                labels.append("Xcode")
    except OSError:
        pass
    is_mobile, mobile_platform = detect_mobile_platform(path)
    if is_mobile:
        if mobile_platform == "rn" and "RN" not in labels:
            labels.append("RN")
        elif mobile_platform == "android" and "Android" not in labels:
            labels.append("Android")
    is_project = is_git or bool(labels) or is_mobile
    return is_git, is_project, labels[:3]


def _run_git(path: Path, args: list[str], timeout: float = 1.2) -> tuple[int, str]:
    env = os.environ.copy()
    env["PATH"] = FULL_PATH + ":" + env.get("PATH", "")
    try:
        res = subprocess.run(
            ["git", "-C", str(path), *args],
            env=env,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        return res.returncode, res.stdout.strip()
    except (subprocess.SubprocessError, OSError):
        return 1, ""


def _inspect_candidate(
    path: Path,
    group_id: str,
    rel_path: str,
    deprecated: bool,
    favorite_set: set[str],
    include_all_folders: bool,
) -> dict[str, Any] | None:
    if not path.is_dir():
        return None
    is_git, is_project, markers = _detect_markers(path)
    is_mobile, mobile_platform = detect_mobile_platform(path)
    is_fav = path.name in favorite_set and group_id == "dev"
    if not (is_project or is_fav or include_all_folders):
        return None

    branch = ""
    dirty = 0
    last_commit = ""
    if is_git:
        rc_b, b_out = _run_git(path, ["branch", "--show-current"])
        if rc_b == 0:
            branch = b_out or "detached"
        rc_s, s_out = _run_git(path, ["status", "--short"], timeout=1.5)
        if rc_s == 0 and s_out:
            dirty = len([ln for ln in s_out.splitlines() if ln.strip()])
        rc_l, l_out = _run_git(path, ["log", "-1", "--format=%s"])
        if rc_l == 0:
            last_commit = l_out[:90]

    try:
        mtime = path.stat().st_mtime
    except OSError:
        mtime = 0.0

    return {
        "name": path.name,
        "path": str(path.resolve()),
        "relative_path": rel_path,
        "group": group_id,
        "is_git": is_git,
        "is_project": is_project or is_fav,
        "is_mobile": is_mobile,
        "mobile_platform": mobile_platform,
        "markers": markers,
        "branch": branch or ("workspace" if not is_git else "detached"),
        "dirty": dirty,
        "last_commit": last_commit,
        "favorite": is_fav,
        "deprecated": deprecated,
        "mtime": mtime,
    }


def scan_projects(settings: Settings, include_all_folders: bool = False, force_refresh: bool = False) -> dict[str, Any]:
    now = time.monotonic()
    cached = _CACHE.get(include_all_folders)
    if cached and not force_refresh and (now - cached["ts"] < _CACHE_TTL):
        return cached["payload"]

    home = Path.home()
    fav_set = set(settings.favorite_repos)
    root_specs = [
        (r, r, home / r, idx > 0, False, set())
        for idx, r in enumerate(settings.project_roots)
    ]

    jobs: list[tuple[Path, str, str, bool]] = []
    for group_id, _label, root_path, _collapsed, deprecated, skip_names in root_specs:
        if not root_path.exists() or not root_path.is_dir():
            continue
        try:
            children = sorted(root_path.iterdir(), key=lambda p: p.name.lower())
        except OSError:
            continue
        for child in children:
            if not child.is_dir() or child.name.startswith("."):
                continue
            if child.name in SKIP_DIR_NAMES or child.name in skip_names:
                continue
            rel = f"{group_id}/{child.name}"
            jobs.append((child, group_id, rel, deprecated))

    with ThreadPoolExecutor(max_workers=8) as pool:
        results = list(
            pool.map(
                lambda j: _inspect_candidate(j[0], j[1], j[2], j[3], fav_set, include_all_folders),
                jobs,
            )
        )

    projects = [r for r in results if r is not None]
    # Sort: favorites in configured order first, then most recently modified
    fav_rank = {name: i for i, name in enumerate(settings.favorite_repos)}

    pinned = sorted(
        [p for p in projects if p["favorite"]],
        key=lambda p: fav_rank.get(p["name"], 999),
    )

    by_group: dict[str, list[dict[str, Any]]] = {}
    for p in projects:
        by_group.setdefault(p["group"], []).append(p)
    for g_items in by_group.values():
        g_items.sort(key=lambda p: (not p["is_git"], -p["mtime"], p["name"].lower()))

    groups: list[dict[str, Any]] = []
    if pinned:
        groups.append(
            {
                "id": "pinned",
                "label": "Pinned",
                "path": "~/dev",
                "collapsed_by_default": False,
                "deprecated": False,
                "count": len(pinned),
                "projects": pinned,
            }
        )

    meta_order = [
        (r, f"~/{r}", idx > 0, False)
        for idx, r in enumerate(settings.project_roots)
    ]
    for gid, label, collapsed, deprecated in meta_order:
        items = by_group.get(gid, [])
        if not items:
            continue
        groups.append(
            {
                "id": gid,
                "label": label,
                "path": label,
                "collapsed_by_default": collapsed,
                "deprecated": deprecated,
                "count": len(items),
                "projects": items,
            }
        )

    payload = {
        "total": len(projects),
        "include_all": include_all_folders,
        "github_owners": resolve_github_owners(settings),
        "parent_roots": list(settings.project_roots),
        "groups": groups,
        "projects": sorted(projects, key=lambda p: (not p["favorite"], -p["mtime"], p["name"].lower())),
    }
    _CACHE[include_all_folders] = {"ts": now, "payload": payload}
    return payload


def normalize_project_slug(name: str) -> str:
    raw = name.strip()
    if not raw or ".." in raw or "/" in raw or "\\" in raw or raw.startswith("."):
        raise SecurityError("Project name cannot contain '/', '\\', '..', or start with '.'.")
    cleaned = re.sub(r"\s+", "-", raw)
    cleaned = re.sub(r"[^A-Za-z0-9._-]+", "", cleaned).strip("-_")
    if not cleaned or ".." in cleaned or not _SLUG_RE.match(cleaned):
        raise SecurityError("Project name must start with a letter/number and contain only letters, numbers, '.', '_', or '-' (max 64 chars).")
    return cleaned


def create_project(
    settings: Settings,
    name: str,
    parent: str = "dev",
    owner: str = "",
    visibility: str = "private",
    create_github: bool = True,
) -> dict[str, Any]:
    slug = normalize_project_slug(name)
    if parent not in settings.project_roots:
        raise SecurityError(f"Invalid parent directory: {parent}")
    owners = resolve_github_owners(settings)
    chosen_owner = owner.strip()
    if create_github:
        if not chosen_owner and owners:
            chosen_owner = owners[0]
        if owners and chosen_owner not in owners:
            raise SecurityError(f"Invalid GitHub owner: {chosen_owner}")
        if not chosen_owner or not re.match(r"^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})$", chosen_owner):
            raise SecurityError("Invalid or unconfigured GitHub owner.")
    vis = visibility.lower().strip()
    if vis not in ("private", "public"):
        raise SecurityError("Visibility must be 'private' or 'public'.")

    base = (Path.home() / parent).resolve()
    base.mkdir(parents=True, exist_ok=True)
    target = (base / slug).resolve()
    if not target.is_relative_to(base) or target == base:
        raise SecurityError("Resolved project path escapes target directory.")
    if target.exists():
        raise FileExistsError(f"Folder already exists: ~/{parent}/{slug}")

    target.mkdir(parents=False, exist_ok=False)
    (target / ".gitignore").write_text(
        ".DS_Store\n.env\n.env.*\n!.env.example\nnode_modules/\n__pycache__/\n.venv/\ndist/\nbuild/\n",
        encoding="utf-8",
    )
    (target / "README.md").write_text(f"# {slug}\n\nCreated from Operator.\n", encoding="utf-8")

    env = os.environ.copy()
    env["PATH"] = FULL_PATH + ":" + env.get("PATH", "")

    def run_checked(cmd: list[str], timeout: float = 15.0) -> subprocess.CompletedProcess[str]:
        return subprocess.run(cmd, cwd=str(target), env=env, capture_output=True, text=True, timeout=timeout, check=False)

    git_init = run_checked(["git", "init", "-b", "main"])
    if git_init.returncode != 0:
        raise RuntimeError(f"git init failed: {(git_init.stderr or git_init.stdout).strip()[:240]}")
    run_checked(["git", "add", "."])
    git_commit = run_checked(["git", "commit", "-m", "Initial commit"])
    if git_commit.returncode != 0:
        raise RuntimeError(f"Initial git commit failed: {(git_commit.stderr or git_commit.stdout).strip()[:240]}")

    github_url: str | None = None
    github_error: str | None = None
    if create_github:
        repo_slug = f"{chosen_owner}/{slug}"
        gh_res = run_checked(
            [
                "gh",
                "repo",
                "create",
                repo_slug,
                f"--{vis}",
                "--source=.",
                "--remote=origin",
                "--push",
            ],
            timeout=30.0,
        )
        if gh_res.returncode == 0:
            github_url = f"https://github.com/{repo_slug}"
        else:
            github_error = (gh_res.stderr or gh_res.stdout).strip()[:300]

    invalidate_projects_cache()
    project_info = _inspect_candidate(target, parent, f"{parent}/{slug}", False, set(settings.favorite_repos), True)
    return {
        "created": True,
        "project": project_info,
        "github_url": github_url,
        "github_error": github_error,
        "visibility": vis,
        "owner": chosen_owner,
    }
