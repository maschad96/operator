from __future__ import annotations

import re
from pathlib import Path
from typing import Any

from app.config import Settings
from app.modules_engine import ModuleAction, ModuleCard, ModuleItem, ModuleMeta
from app.security import safe_resolve_under

MODULE_META = ModuleMeta(
    id="vault_inbox",
    title="Vault Inbox",
    subtitle="Recent captures, open tasks & quick triage",
    icon="tray.full",
    accent="amber",
    facets=["category", "status"],
)

_OPEN_TASK_RE = re.compile(r"^\s*[-*]\s+\[\s\]\s+(.+)$", re.MULTILINE)
_DONE_TASK_RE = re.compile(r"^\s*[-*]\s+\[[xX]\]\s+(.+)$", re.MULTILINE)


def _allowed_note_roots(cfg: Settings) -> list[Path]:
    roots: list[Path] = []
    for p in (cfg.vault_path, cfg.scratch_dir):
        if p:
            roots.append(p.expanduser().resolve())
    return roots


def _collect_note_files(cfg: Settings, limit: int = 80) -> list[tuple[Path, str]]:
    candidates: list[tuple[float, Path, str]] = []
    seen: set[Path] = set()

    dirs: list[tuple[Path, str]] = []
    if cfg.vault_path is not None:
        vault = cfg.vault_path.expanduser().resolve()
        if vault.is_dir():
            for sub in ("Inbox", "brain_inbox", "notes"):
                d = vault / sub
                if d.is_dir():
                    dirs.append((d, "inbox" if "inbox" in sub.lower() else "note"))
            dirs.append((vault, "note"))
    else:
        vault = None
    scratch_notes = cfg.scratch_dir.expanduser().resolve() / "notes"
    if scratch_notes.is_dir():
        dirs.append((scratch_notes, "inbox"))

    for base_dir, default_cat in dirs:
        try:
            it = base_dir.glob("*.md") if vault is not None and base_dir == vault else base_dir.rglob("*.md")
            for p in it:
                if any(part.startswith(".") for part in p.relative_to(base_dir).parts):
                    continue
                resolved = p.resolve()
                if resolved in seen or not resolved.is_file():
                    continue
                seen.add(resolved)
                try:
                    mtime = resolved.stat().st_mtime
                except OSError:
                    continue
                candidates.append((mtime, resolved, default_cat))
        except OSError:
            continue

    candidates.sort(key=lambda item: item[0], reverse=True)
    return [(p, cat) for _, p, cat in candidates[:limit]]


def _parse_note(path: Path, default_cat: str) -> dict[str, Any]:
    try:
        text = path.read_text(encoding="utf-8", errors="ignore")
    except OSError:
        text = ""

    lines = text.splitlines()
    title = path.stem
    for ln in lines:
        s = ln.strip()
        if s.startswith("# "):
            title = s[2:].strip()[:100]
            break

    open_tasks = _OPEN_TASK_RE.findall(text)
    done_tasks = _DONE_TASK_RE.findall(text)
    low = text.lower()
    has_done_marker = "status: done" in low or "#done" in low or (", done" in low and "tags:" in low)

    if open_tasks and not has_done_marker:
        category = "task"
        status = "open"
    elif has_done_marker or (done_tasks and not open_tasks):
        category = "task" if done_tasks else default_cat
        status = "done"
    else:
        category = default_cat
        status = "open"

    # Clean snippet without frontmatter
    body = text
    if body.startswith("---"):
        end = body.find("\n---", 3)
        if end != -1:
            body = body[end + 4 :]
    snippet = re.sub(r"\s+", " ", body).strip()[:160]

    badge = f"{len(open_tasks)} open" if open_tasks else ("done" if status == "done" else category)
    tone = "good" if status == "done" else ("warn" if open_tasks else "neutral")

    return {
        "path": path,
        "title": title,
        "snippet": snippet,
        "category": category,
        "status": status,
        "open_count": len(open_tasks),
        "done_count": len(done_tasks),
        "badge": badge,
        "tone": tone,
        "detail_markdown": body.strip()[:6000] or "_Empty note_",
    }


def query(filters: dict[str, str], search: str, cfg: Settings) -> dict[str, Any]:
    files = _collect_note_files(cfg)
    parsed = [_parse_note(p, cat) for p, cat in files]

    inbox_count = sum(1 for n in parsed if n["category"] == "inbox" and n["status"] == "open")
    open_tasks = sum(n["open_count"] for n in parsed)
    done_count = sum(1 for n in parsed if n["status"] == "done")

    cards = [
        ModuleCard(label="Inbox", value=str(inbox_count), tone="accent" if inbox_count else "neutral"),
        ModuleCard(label="Open Tasks", value=str(open_tasks), tone="warn" if open_tasks else "good"),
        ModuleCard(label="Notes", value=str(len(parsed)), tone="neutral"),
        ModuleCard(label="Done", value=str(done_count), tone="good"),
    ]

    all_cats = sorted({n["category"] for n in parsed})
    all_statuses = sorted({n["status"] for n in parsed})

    cat_filter = (filters.get("category") or "").strip().lower()
    status_filter = (filters.get("status") or "").strip().lower()
    q = (search or "").strip().lower()

    items: list[ModuleItem] = []
    for n in parsed:
        if cat_filter and n["category"].lower() != cat_filter:
            continue
        if status_filter and n["status"].lower() != status_filter:
            continue
        if q and q not in n["title"].lower() and q not in n["snippet"].lower() and q not in n["path"].name.lower():
            continue
        actions = [ModuleAction(id="summarize", label="Summarize", style="default")]
        if n["status"] != "done":
            actions.insert(0, ModuleAction(id="mark_done", label="Mark Done", style="primary"))
        items.append(
            ModuleItem(
                id=str(n["path"]),
                title=n["title"],
                subtitle=n["snippet"] or n["path"].name,
                badge=n["badge"],
                tone=n["tone"],
                facets={"category": n["category"], "status": n["status"]},
                detail_markdown=n["detail_markdown"],
                actions=actions,
            )
        )

    return {
        "cards": cards,
        "items": items,
        "facet_values": {
            "category": all_cats,
            "status": all_statuses,
        },
    }


def perform_action(action_id: str, item_id: str, payload: dict[str, Any], cfg: Settings) -> dict[str, Any]:
    note_path = safe_resolve_under(_allowed_note_roots(cfg), item_id)
    if not note_path.is_file() or note_path.suffix.lower() != ".md":
        raise ValueError("Target note not found.")

    text = note_path.read_text(encoding="utf-8", errors="ignore")

    if action_id == "mark_done":
        updated = re.sub(r"^(\s*[-*]\s+)\[\s\](\s+)", r"\1[x]\2", text, flags=re.MULTILINE)
        if updated.startswith("---"):
            end = updated.find("\n---", 3)
            if end != -1 and "status:" not in updated[:end].lower():
                updated = updated[:end] + "\nstatus: done" + updated[end:]
        elif "status: done" not in updated.lower():
            updated = "---\nstatus: done\n---\n\n" + updated
        tmp = note_path.with_suffix(".md.tmp")
        tmp.write_text(updated, encoding="utf-8")
        tmp.replace(note_path)
        return {"ok": True, "message": f"Marked '{note_path.stem}' done"}

    if action_id == "summarize":
        body = text
        if body.startswith("---"):
            end = body.find("\n---", 3)
            if end != -1:
                body = body[end + 4 :]
        lines = [ln.strip() for ln in body.splitlines() if ln.strip()]
        bullets = [ln for ln in lines if ln.startswith(("-", "*", "#"))][:8]
        if not bullets:
            bullets = lines[:5]
        summary_md = f"### Summary · {note_path.stem}\n\n" + "\n".join(bullets)
        return {"ok": True, "message": f"Summarized '{note_path.stem}'", "detail_markdown": summary_md}

    raise ValueError(f"Unsupported action '{action_id}'")
