from __future__ import annotations

import re
import time
from pathlib import Path
from typing import Any

from .security import sanitize_filename


def _iter_notes(vault_path: Path) -> list[Path]:
    if not vault_path.exists():
        return []
    notes: list[Path] = []
    for p in vault_path.rglob("*.md"):
        if any(part.startswith(".") for part in p.relative_to(vault_path).parts):
            continue
        notes.append(p)
    return notes


def vault_stats(vault_path: Path) -> dict[str, Any]:
    if not vault_path.exists():
        return {"online": False, "notes": 0, "path": str(vault_path)}
    notes = _iter_notes(vault_path)
    inbox_dir = vault_path / "Inbox"
    inbox_count = len(list(inbox_dir.glob("*.md"))) if inbox_dir.exists() else 0
    return {
        "online": True,
        "notes": len(notes),
        "inbox": inbox_count,
        "path": str(vault_path),
    }


def search_vault(vault_path: Path, query: str, limit: int = 6) -> list[dict[str, str]]:
    if not vault_path.exists():
        return []
    terms = [t.lower() for t in re.findall(r"[A-Za-z0-9]{2,}", query) if t.lower() not in {"the", "and", "for", "with", "that", "this", "from", "what", "how"}]
    if not terms:
        return []

    scored: list[tuple[int, float, dict[str, str]]] = []
    for note in _iter_notes(vault_path):
        try:
            text = note.read_text(encoding="utf-8", errors="ignore")
        except OSError:
            continue
        rel = str(note.relative_to(vault_path))
        low_text = text.lower()
        low_rel = rel.lower()
        score = 0
        first_pos = -1
        for term in terms:
            title_hits = low_rel.count(term)
            body_hits = low_text.count(term)
            score += title_hits * 6 + min(body_hits, 8)
            if first_pos == -1 and body_hits > 0:
                first_pos = low_text.find(term)
        if score <= 0:
            continue
        start = max(0, first_pos - 160) if first_pos >= 0 else 0
        snippet = re.sub(r"\s+", " ", text[start : start + 520]).strip()
        mtime = note.stat().st_mtime
        scored.append((score, mtime, {"path": rel, "title": note.stem, "snippet": snippet}))

    scored.sort(key=lambda item: (item[0], item[1]), reverse=True)
    return [item[2] for item in scored[: min(max(limit, 1), 15)]]


def capture_to_inbox(
    vault_path: Path,
    title: str,
    body: str,
    source_url: str | None = None,
    tags: list[str] | None = None,
) -> dict[str, str]:
    inbox = (vault_path / "Inbox").resolve()
    inbox.mkdir(parents=True, exist_ok=True)
    date_prefix = time.strftime("%Y-%m-%d", time.localtime())
    timestamp = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime())
    slug = sanitize_filename(title, fallback="capture")
    candidate = inbox / f"{date_prefix}-{slug}.md"
    idx = 2
    while candidate.exists():
        candidate = inbox / f"{date_prefix}-{slug}-{idx}.md"
        idx += 1

    # Strict confinement check
    if not candidate.resolve().is_relative_to(inbox):
        raise ValueError("Resolved note path escapes Inbox directory.")

    tag_list = ["operator", "inbox"] + [sanitize_filename(t, "") for t in (tags or []) if sanitize_filename(t, "")]
    tag_list = list(dict.fromkeys(tag_list))
    frontmatter = [
        "---",
        f"created: {timestamp}",
        f"tags: [{', '.join(tag_list)}]",
    ]
    if source_url:
        frontmatter.append(f"source: {source_url.strip()}")
    frontmatter.extend(["---", "", f"# {title.strip() or 'Operator Capture'}", ""])
    if source_url:
        frontmatter.extend([f"Source: {source_url.strip()}", ""])
    frontmatter.append(body.strip())
    frontmatter.append("")
    content = "\n".join(frontmatter)

    tmp = candidate.with_suffix(".md.tmp")
    tmp.write_text(content, encoding="utf-8")
    tmp.replace(candidate)
    return {
        "path": str(candidate.relative_to(vault_path.resolve())),
        "title": candidate.stem,
        "saved_at": timestamp,
    }
