from __future__ import annotations

import asyncio
import importlib.util
import re
from dataclasses import asdict, dataclass, field
from pathlib import Path
from types import ModuleType
from typing import Any

from .config import Settings
from .security import SecurityError

MODULE_ID_RE = re.compile(r"^[a-z0-9_]+$")
ACTION_ID_RE = re.compile(r"^[a-z0-9_]+$")


@dataclass
class ModuleAction:
    id: str
    label: str
    style: str = "default"  # default | primary | destructive
    confirm_text: str | None = None

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


@dataclass
class ModuleCard:
    label: str
    value: str
    tone: str = "neutral"  # neutral | good | warn | bad | accent

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


@dataclass
class ModuleItem:
    id: str
    title: str
    subtitle: str = ""
    badge: str = ""
    tone: str = "neutral"
    facets: dict[str, str] = field(default_factory=dict)
    detail_markdown: str = ""
    actions: list[ModuleAction] = field(default_factory=list)

    def to_dict(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "title": self.title,
            "subtitle": self.subtitle,
            "badge": self.badge,
            "tone": self.tone,
            "facets": dict(self.facets),
            "detail_markdown": self.detail_markdown,
            "actions": [a.to_dict() if hasattr(a, "to_dict") else dict(a) for a in self.actions],
        }


@dataclass
class ModuleMeta:
    id: str
    title: str
    subtitle: str = ""
    icon: str = "square.grid.2x2"
    accent: str = "blue"
    facets: list[str] = field(default_factory=list)

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


def validate_module_id(module_id: str) -> str:
    clean = (module_id or "").strip()
    if not clean or clean.startswith("_") or not MODULE_ID_RE.fullmatch(clean):
        raise SecurityError("Invalid module identifier.")
    return clean


def validate_action_id(action_id: str) -> str:
    clean = (action_id or "").strip()
    if not ACTION_ID_RE.fullmatch(clean):
        raise SecurityError("Invalid module action identifier.")
    return clean


def _resolve_modules_dir(cfg: Settings) -> Path:
    return Path(cfg.modules_dir).expanduser().resolve()


def _load_module_from_path(module_id: str, path: Path) -> ModuleType:
    spec = importlib.util.spec_from_file_location(f"operator_hub_mod_{module_id}", str(path))
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Could not load module '{module_id}'")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _serialize_meta(raw_meta: Any, fallback_id: str) -> dict[str, Any]:
    if hasattr(raw_meta, "to_dict"):
        d = raw_meta.to_dict()
    elif isinstance(raw_meta, dict):
        d = dict(raw_meta)
    else:
        d = {"id": fallback_id, "title": fallback_id.replace("_", " ").title()}
    d.setdefault("id", fallback_id)
    d.setdefault("title", fallback_id.replace("_", " ").title())
    d.setdefault("subtitle", "")
    d.setdefault("icon", "square.grid.2x2")
    d.setdefault("accent", "blue")
    d.setdefault("facets", [])
    return d


def _normalize_query_result(meta: dict[str, Any], raw: dict[str, Any]) -> dict[str, Any]:
    raw_cards = raw.get("cards") or []
    cards = [c.to_dict() if hasattr(c, "to_dict") else dict(c) for c in raw_cards]
    raw_items = raw.get("items") or []
    items = [it.to_dict() if hasattr(it, "to_dict") else dict(it) for it in raw_items]

    facet_values: dict[str, list[str]] = {}
    if isinstance(raw.get("facet_values"), dict):
        facet_values = {str(k): [str(x) for x in v] for k, v in raw["facet_values"].items()}
    else:
        for fkey in meta.get("facets") or []:
            vals: list[str] = []
            seen: set[str] = set()
            for it in items:
                val = str((it.get("facets") or {}).get(fkey) or "").strip()
                if val and val not in seen:
                    seen.add(val)
                    vals.append(val)
            facet_values[str(fkey)] = vals

    return {
        "meta": meta,
        "cards": cards,
        "items": items,
        "facet_values": facet_values,
    }


def discover_modules(cfg: Settings) -> list[dict[str, Any]]:
    mdir = _resolve_modules_dir(cfg)
    if not mdir.is_dir():
        return []
    metas: list[dict[str, Any]] = []
    for p in sorted(mdir.glob("*.py")):
        if p.name.startswith("_"):
            continue
        stem = p.stem
        if not MODULE_ID_RE.fullmatch(stem):
            continue
        try:
            mod = _load_module_from_path(stem, p)
        except Exception:
            continue
        if not callable(getattr(mod, "query", None)):
            continue
        raw_meta = getattr(mod, "MODULE_META", None)
        if raw_meta is None and callable(getattr(mod, "get_meta", None)):
            raw_meta = mod.get_meta(cfg)
        metas.append(_serialize_meta(raw_meta, stem))
    return metas


def _get_loaded_module(module_id: str, cfg: Settings) -> tuple[ModuleType, dict[str, Any]]:
    raw = (module_id or "").strip()
    if raw.startswith("_"):
        raise FileNotFoundError(f"Module '{raw}' not found")
    clean_id = validate_module_id(raw)
    mdir = _resolve_modules_dir(cfg)
    target = (mdir / f"{clean_id}.py").resolve()
    if target.name.startswith("_") or not target.is_relative_to(mdir) or not target.is_file():
        raise FileNotFoundError(f"Module '{clean_id}' not found")
    mod = _load_module_from_path(clean_id, target)
    if not callable(getattr(mod, "query", None)):
        raise RuntimeError(f"Module '{clean_id}' missing query() entrypoint")
    raw_meta = getattr(mod, "MODULE_META", None)
    if raw_meta is None and callable(getattr(mod, "get_meta", None)):
        raw_meta = mod.get_meta(cfg)
    return mod, _serialize_meta(raw_meta, clean_id)


def list_modules(cfg: Settings) -> list[dict[str, Any]]:
    return discover_modules(cfg)


async def query_module(
    module_id: str,
    filters: dict[str, str] | None,
    search: str,
    cfg: Settings,
) -> dict[str, Any]:
    mod, meta = await asyncio.to_thread(_get_loaded_module, module_id, cfg)
    raw = await asyncio.to_thread(mod.query, dict(filters or {}), (search or "").strip(), cfg)
    return _normalize_query_result(meta, dict(raw or {}))


async def execute_module_action(
    module_id: str,
    action_id: str,
    item_id: str,
    payload: dict[str, Any] | None,
    cfg: Settings,
) -> dict[str, Any]:
    clean_action = validate_action_id(action_id)
    mod, _ = await asyncio.to_thread(_get_loaded_module, module_id, cfg)
    fn = getattr(mod, "perform_action", None)
    if not callable(fn):
        raise ValueError(f"Module '{module_id}' does not support actions")
    res = await asyncio.to_thread(fn, clean_action, item_id, dict(payload or {}), cfg)
    return dict(res or {"ok": True})
