from __future__ import annotations

import json
import sqlite3
import threading
import time
import uuid
from pathlib import Path
from typing import Any


def utc_now_iso() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


class OperatorDB:
    def __init__(self, path: Path) -> None:
        self.path = path
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.Lock()
        self._conn = sqlite3.connect(str(self.path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._init_schema()

    def _init_schema(self) -> None:
        with self._lock:
            cur = self._conn.cursor()
            cur.executescript(
                """
                PRAGMA journal_mode=WAL;
                PRAGMA synchronous=NORMAL;
                PRAGMA busy_timeout=5000;
                PRAGMA foreign_keys=ON;

                CREATE TABLE IF NOT EXISTS threads (
                    id TEXT PRIMARY KEY,
                    title TEXT NOT NULL,
                    playbook TEXT NOT NULL DEFAULT 'general',
                    model TEXT NOT NULL DEFAULT 'auto',
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS messages (
                    id TEXT PRIMARY KEY,
                    thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
                    role TEXT NOT NULL,
                    content TEXT NOT NULL,
                    model TEXT,
                    meta_json TEXT,
                    created_at TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_messages_thread ON messages(thread_id, created_at);

                CREATE TABLE IF NOT EXISTS runs (
                    id TEXT PRIMARY KEY,
                    agent TEXT NOT NULL,
                    mode TEXT NOT NULL,
                    workspace TEXT NOT NULL,
                    repo_name TEXT NOT NULL,
                    prompt TEXT NOT NULL,
                    status TEXT NOT NULL,
                    summary TEXT NOT NULL DEFAULT '',
                    output TEXT NOT NULL DEFAULT '',
                    git_status TEXT NOT NULL DEFAULT '',
                    exit_code INTEGER,
                    parent_run_id TEXT,
                    root_run_id TEXT,
                    session_id TEXT,
                    error TEXT,
                    created_at TEXT NOT NULL,
                    started_at TEXT,
                    finished_at TEXT
                );
                CREATE INDEX IF NOT EXISTS idx_runs_created ON runs(created_at DESC);

                CREATE TABLE IF NOT EXISTS run_events (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    run_id TEXT NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
                    seq INTEGER NOT NULL,
                    kind TEXT NOT NULL,
                    text TEXT NOT NULL,
                    created_at TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_run_events_run ON run_events(run_id, seq);
                """
            )
            # Idempotent migration for existing DBs created before root_run_id
            cols = {r[1] for r in cur.execute("PRAGMA table_info(runs)").fetchall()}
            if "root_run_id" not in cols:
                cur.execute("ALTER TABLE runs ADD COLUMN root_run_id TEXT")
            if "effort" not in cols:
                cur.execute("ALTER TABLE runs ADD COLUMN effort TEXT DEFAULT 'medium'")
            if "artifacts_json" not in cols:
                cur.execute("ALTER TABLE runs ADD COLUMN artifacts_json TEXT DEFAULT '[]'")
            cur.execute("CREATE INDEX IF NOT EXISTS idx_runs_root ON runs(root_run_id, created_at ASC)")
            self._conn.commit()
            self._backfill_root_run_ids_locked()

    def _backfill_root_run_ids_locked(self) -> None:
        rows = self._conn.execute("SELECT id, parent_run_id, root_run_id FROM runs").fetchall()
        parent_map = {r["id"]: r["parent_run_id"] for r in rows}
        updates: list[tuple[str, str]] = []
        for r in rows:
            if r["root_run_id"]:
                continue
            cur_id = r["id"]
            seen: set[str] = set()
            while parent_map.get(cur_id) and parent_map[cur_id] in parent_map and cur_id not in seen:
                seen.add(cur_id)
                cur_id = parent_map[cur_id]
            updates.append((cur_id, r["id"]))
        if updates:
            self._conn.executemany("UPDATE runs SET root_run_id = ? WHERE id = ?", updates)
            self._conn.commit()

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    # --- Threads & Messages ---
    def ensure_thread(self, thread_id: str | None, title: str, playbook: str, model: str) -> str:
        now = utc_now_iso()
        with self._lock:
            if thread_id:
                row = self._conn.execute("SELECT id FROM threads WHERE id = ?", (thread_id,)).fetchone()
                if row:
                    self._conn.execute(
                        "UPDATE threads SET updated_at = ?, model = ?, playbook = ? WHERE id = ?",
                        (now, model, playbook, thread_id),
                    )
                    self._conn.commit()
                    return thread_id
            tid = thread_id or uuid.uuid4().hex[:16]
            clean_title = (title or "Operator Chat").strip().splitlines()[0][:80]
            self._conn.execute(
                "INSERT INTO threads (id, title, playbook, model, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
                (tid, clean_title, playbook, model, now, now),
            )
            self._conn.commit()
            return tid

    def add_message(
        self,
        thread_id: str,
        role: str,
        content: str,
        model: str | None = None,
        meta: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        mid = uuid.uuid4().hex[:16]
        now = utc_now_iso()
        meta_json = json.dumps(meta) if meta else None
        with self._lock:
            self._conn.execute(
                "INSERT INTO messages (id, thread_id, role, content, model, meta_json, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
                (mid, thread_id, role, content, model, meta_json, now),
            )
            self._conn.execute("UPDATE threads SET updated_at = ? WHERE id = ?", (now, thread_id))
            self._conn.commit()
        return {"id": mid, "thread_id": thread_id, "role": role, "content": content, "model": model, "created_at": now}

    def list_threads(self, limit: int = 40) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                """
                SELECT t.id, t.title, t.playbook, t.model, t.created_at, t.updated_at,
                       (SELECT content FROM messages m WHERE m.thread_id = t.id ORDER BY m.created_at DESC LIMIT 1) AS preview,
                       (SELECT COUNT(*) FROM messages m WHERE m.thread_id = t.id) AS message_count
                FROM threads t
                ORDER BY t.updated_at DESC
                LIMIT ?
                """,
                (min(max(limit, 1), 100),),
            ).fetchall()
            return [dict(r) for r in rows]

    def get_thread(self, thread_id: str) -> dict[str, Any] | None:
        with self._lock:
            t = self._conn.execute("SELECT * FROM threads WHERE id = ?", (thread_id,)).fetchone()
            if not t:
                return None
            msgs = self._conn.execute(
                "SELECT id, role, content, model, meta_json, created_at FROM messages WHERE thread_id = ? ORDER BY created_at ASC",
                (thread_id,),
            ).fetchall()
            out = dict(t)
            out["messages"] = [
                {
                    "id": m["id"],
                    "role": m["role"],
                    "content": m["content"],
                    "model": m["model"],
                    "meta": json.loads(m["meta_json"]) if m["meta_json"] else None,
                    "created_at": m["created_at"],
                }
                for m in msgs
            ]
            return out

    def delete_thread(self, thread_id: str) -> bool:
        with self._lock:
            cur = self._conn.execute("DELETE FROM threads WHERE id = ?", (thread_id,))
            self._conn.commit()
            return cur.rowcount > 0

    # --- Runs & Events ---
    def create_run(
        self,
        run_id: str,
        agent: str,
        mode: str,
        workspace: str,
        repo_name: str,
        prompt: str,
        parent_run_id: str | None = None,
        root_run_id: str | None = None,
        effort: str = "medium",
    ) -> dict[str, Any]:
        now = utc_now_iso()
        resolved_root = root_run_id or run_id
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO runs (id, agent, mode, effort, workspace, repo_name, prompt, status, parent_run_id, root_run_id, created_at, started_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, 'running', ?, ?, ?, ?)
                """,
                (run_id, agent, mode, effort, workspace, repo_name, prompt, parent_run_id, resolved_root, now, now),
            )
            self._conn.commit()
        return self.get_run(run_id) or {}

    def append_run_event(self, run_id: str, seq: int, kind: str, text: str) -> dict[str, Any]:
        now = utc_now_iso()
        with self._lock:
            self._conn.execute(
                "INSERT INTO run_events (run_id, seq, kind, text, created_at) VALUES (?, ?, ?, ?, ?)",
                (run_id, seq, kind, text, now),
            )
            self._conn.commit()
        return {"seq": seq, "kind": kind, "text": text, "created_at": now}

    def update_run(self, run_id: str, **fields: Any) -> None:
        allowed = {
            "status",
            "summary",
            "output",
            "git_status",
            "exit_code",
            "session_id",
            "error",
            "finished_at",
            "artifacts_json",
        }
        clean = {k: v for k, v in fields.items() if k in allowed}
        if not clean:
            return
        cols = ", ".join(f"{k} = ?" for k in clean)
        vals = list(clean.values()) + [run_id]
        with self._lock:
            self._conn.execute(f"UPDATE runs SET {cols} WHERE id = ?", vals)
            self._conn.commit()

    def list_runs(self, status: str | None = None, limit: int = 50) -> list[dict[str, Any]]:
        with self._lock:
            if status == "active":
                rows = self._conn.execute(
                    "SELECT * FROM runs WHERE status IN ('queued','running') ORDER BY created_at DESC LIMIT ?",
                    (min(max(limit, 1), 100),),
                ).fetchall()
            elif status in ("completed", "failed", "stopped"):
                rows = self._conn.execute(
                    "SELECT * FROM runs WHERE status = ? ORDER BY created_at DESC LIMIT ?",
                    (status, min(max(limit, 1), 100)),
                ).fetchall()
            else:
                rows = self._conn.execute(
                    "SELECT * FROM runs ORDER BY created_at DESC LIMIT ?",
                    (min(max(limit, 1), 100),),
                ).fetchall()
            return [dict(r) for r in rows]

    def get_run(self, run_id: str) -> dict[str, Any] | None:
        with self._lock:
            r = self._conn.execute("SELECT * FROM runs WHERE id = ?", (run_id,)).fetchone()
            return dict(r) if r else None

    def get_run_root_id(self, run_id: str) -> str:
        with self._lock:
            row = self._conn.execute("SELECT id, parent_run_id, root_run_id FROM runs WHERE id = ?", (run_id,)).fetchone()
            if not row:
                return run_id
            if row["root_run_id"]:
                return row["root_run_id"]
            cur_id = row["id"]
            seen: set[str] = set()
            while True:
                p = self._conn.execute("SELECT parent_run_id FROM runs WHERE id = ?", (cur_id,)).fetchone()
                if not p or not p["parent_run_id"] or cur_id in seen:
                    return cur_id
                seen.add(cur_id)
                cur_id = p["parent_run_id"]

    def get_run_chain(self, run_id: str) -> list[dict[str, Any]]:
        root_id = self.get_run_root_id(run_id)
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM runs WHERE root_run_id = ? OR id = ? ORDER BY created_at ASC, rowid ASC",
                (root_id, root_id),
            ).fetchall()
            return [dict(r) for r in rows]

    def list_run_threads(self, status: str | None = None, limit: int = 50) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM runs ORDER BY created_at ASC, rowid ASC"
            ).fetchall()
        grouped: dict[str, list[dict[str, Any]]] = {}
        for r in rows:
            d = dict(r)
            rid = d.get("root_run_id") or d["id"]
            grouped.setdefault(rid, []).append(d)

        threads: list[dict[str, Any]] = []
        for root_id, turns in grouped.items():
            latest = turns[-1]
            root = turns[0]
            if status == "active" and not any(t["status"] in ("queued", "running") for t in turns):
                continue
            if status in ("completed", "failed", "stopped") and latest["status"] != status:
                continue
            threads.append(
                {
                    "root_id": root_id,
                    "title": root["prompt"],
                    "agent": latest["agent"],
                    "repo_name": latest["repo_name"],
                    "workspace": latest["workspace"],
                    "mode": latest["mode"],
                    "effort": latest.get("effort") or "medium",
                    "status": "running" if any(t["status"] in ("queued", "running") for t in turns) else latest["status"],
                    "turn_count": len(turns),
                    "latest_run": latest,
                    "created_at": root["created_at"],
                    "updated_at": latest["created_at"],
                }
            )
        threads.sort(key=lambda t: t["updated_at"], reverse=True)
        return threads[: min(max(limit, 1), 100)]

    def get_run_events(self, run_id: str, after_seq: int = 0) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT seq, kind, text, created_at FROM run_events WHERE run_id = ? AND seq > ? ORDER BY seq ASC",
                (run_id, after_seq),
            ).fetchall()
            return [dict(r) for r in rows]

    def mark_orphaned_runs_stopped(self) -> None:
        with self._lock:
            self._conn.execute(
                "UPDATE runs SET status = 'stopped', error = 'Hub restarted while run was active', finished_at = ? WHERE status IN ('queued','running')",
                (utc_now_iso(),),
            )
            self._conn.commit()
