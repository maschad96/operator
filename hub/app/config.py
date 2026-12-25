from __future__ import annotations

import os
import secrets
from dataclasses import dataclass, field
from pathlib import Path


def _env(key: str, default: str = "") -> str:
    val = os.getenv(key)
    return val.strip() if val and val.strip() else default


def _env_int(key: str, default: int) -> int:
    raw = os.getenv(key)
    if not raw:
        return default
    try:
        return int(raw.strip())
    except ValueError:
        return default


def _env_csv(key: str) -> tuple[str, ...]:
    raw = os.getenv(key, "")
    return tuple(item.strip() for item in raw.split(",") if item.strip())


def _load_or_create_token(token_file: Path) -> str:
    env_token = os.getenv("OPERATOR_BEARER_TOKEN", "").strip()
    if env_token:
        return env_token
    if token_file.exists():
        token = token_file.read_text(encoding="utf-8").strip()
        if len(token) >= 24:
            return token
    token_file.parent.mkdir(parents=True, exist_ok=True)
    os.chmod(token_file.parent, 0o700)
    token = secrets.token_urlsafe(32)
    token_file.write_text(token + "\n", encoding="utf-8")
    os.chmod(token_file, 0o600)
    return token


@dataclass(frozen=True)
class Settings:
    host: str
    port: int
    token_file: Path
    bearer_token: str
    db_path: Path
    scratch_dir: Path
    tailscale_url: str
    tensorfold_url: str
    ollama_url: str
    noca_url: str
    vault_path: Path | None
    allowed_roots: tuple[Path, ...]
    max_body_bytes: int = 12 * 1024 * 1024
    version: str = "1.0.0"
    favorite_repos: tuple[str, ...] = field(default_factory=tuple)
    github_owners: tuple[str, ...] = field(default_factory=tuple)
    project_roots: tuple[str, ...] = field(default_factory=lambda: ("dev", "saas", "repos"))
    ios_device_udid: str = ""
    apple_team_id: str = ""


def load_settings() -> Settings:
    home = Path.home()
    hub_root = Path(_env("OPERATOR_HOME", str(Path(__file__).resolve().parent.parent))).expanduser()
    token_file = Path(_env("OPERATOR_TOKEN_FILE", str(home / ".config" / "operator-hub" / "token"))).expanduser()

    project_roots = _env_csv("OPERATOR_PROJECT_ROOTS") or ("dev", "saas", "repos")
    vault_raw = _env("OPERATOR_VAULT_PATH", "")
    vault_path = Path(vault_raw).expanduser() if vault_raw else None

    default_roots = [str(home / r) for r in project_roots]
    if vault_path is not None:
        default_roots.append(str(vault_path))
    raw_roots = _env("OPERATOR_ALLOWED_ROOTS", ",".join(default_roots))
    allowed_roots = tuple(
        Path(p.strip()).expanduser().resolve() for p in raw_roots.split(",") if p.strip()
    )

    db_path = Path(_env("OPERATOR_DB_PATH", str(hub_root / "data" / "operator.sqlite"))).expanduser()
    scratch_dir = Path(_env("OPERATOR_SCRATCH_DIR", str(hub_root / "scratch"))).expanduser()
    db_path.parent.mkdir(parents=True, exist_ok=True)
    scratch_dir.mkdir(parents=True, exist_ok=True)

    return Settings(
        host=_env("OPERATOR_HOST", "127.0.0.1"),
        port=_env_int("OPERATOR_PORT", 8787),
        token_file=token_file,
        bearer_token=_load_or_create_token(token_file),
        db_path=db_path,
        scratch_dir=scratch_dir,
        tailscale_url=_env("OPERATOR_TAILSCALE_URL", "").rstrip("/"),
        tensorfold_url=_env("OPERATOR_TENSORFOLD_URL", "http://127.0.0.1:8080").rstrip("/"),
        ollama_url=_env("OPERATOR_OLLAMA_URL", "http://127.0.0.1:11434").rstrip("/"),
        noca_url=_env("OPERATOR_NOCA_URL", "").rstrip("/"),
        vault_path=vault_path,
        allowed_roots=allowed_roots,
        favorite_repos=_env_csv("OPERATOR_FAVORITE_REPOS"),
        github_owners=_env_csv("OPERATOR_GITHUB_OWNERS"),
        project_roots=project_roots,
        ios_device_udid=_env("OPERATOR_IOS_DEVICE_UDID", ""),
        apple_team_id=_env("OPERATOR_APPLE_TEAM_ID", ""),
    )
