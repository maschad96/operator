from __future__ import annotations

import asyncio
import json
import re
import sqlite3
import time
from pathlib import Path
from typing import Any

import httpx

from .brain import run_brain_sync
from .config import Settings
from .system import collect_pulse
from .usage import fetch_usage_limits
from .vault import capture_to_inbox

VALID_INTENTS: tuple[str, ...] = (
    "stage_exec",
    "summarize_url",
    "capture_note",
    "status_query",
    "brain_ask",
)

VALID_AGENTS: frozenset[str] = frozenset({"codex", "claude", "gemini", "agy"})

_URL_RE = re.compile(r"https?://[^\s<>\"']+", re.IGNORECASE)
_THINK_RE = re.compile(r"<think>.*?</think>", re.DOTALL | re.IGNORECASE)

_SUMMARIZE_RE = re.compile(
    r"\b(?:summarize|summary|tldr|tl;dr|distill|digest|read this|what does this link|check this link)\b",
    re.IGNORECASE,
)
_CAPTURE_RE = re.compile(
    r"^(?:note|capture|remember|remind me|save(?: this)?(?: note)?|jot down|add to (?:inbox|vault)|inbox)\b|"
    r"\b(?:capture (?:a )?note|save to (?:vault|inbox)|add to (?:vault|inbox)|write down)\b",
    re.IGNORECASE,
)
_STATUS_RE = re.compile(
    r"\b(?:status|pulse|what(?:'s| is) running|active runs|any runs|quota|usage|dirty|repo health|health check|how are (?:my )?(?:runs|repos|servers))\b",
    re.IGNORECASE,
)
_EXEC_RE = re.compile(
    r"\b(?:fix|build|implement|refactor|ship|deploy|write|add|update|create|debug|test|patch|commit|push|stage|install|delete|remove|run\s+(?:codex|claude|gemini|agy|tests?))\b",
    re.IGNORECASE,
)


def _ctx_agent(context: dict[str, Any]) -> str:
    raw = str(context.get("agent") or context.get("active_agent") or "").strip().lower()
    return raw if raw in VALID_AGENTS else ""


def _ctx_workspace(context: dict[str, Any]) -> str:
    return str(context.get("workspace") or context.get("active_workspace") or "").strip()


def _ctx_url(context: dict[str, Any]) -> str:
    return str(context.get("url") or context.get("detected_url") or "").strip()


def _detect_agent(transcript: str, context: dict[str, Any]) -> str:
    low = transcript.lower()
    if "claude" in low:
        return "claude"
    if "gemini" in low:
        return "gemini"
    if "antigravity" in low or re.search(r"\bagy\b", low):
        return "agy"
    if "codex" in low:
        return "codex"
    return _ctx_agent(context) or "codex"


def _detect_workspace(transcript: str, context: dict[str, Any], cfg: Settings | None) -> str:
    low = transcript.lower()
    ctx_repos = context.get("repos") or []
    candidates: list[str] = []
    for r in ctx_repos:
        if isinstance(r, dict) and r.get("name"):
            candidates.append(str(r.get("path") or r.get("name")))
        elif isinstance(r, str) and r.strip():
            candidates.append(r.strip())
    if cfg is not None:
        candidates.extend(cfg.favorite_repos)
        for root in cfg.allowed_roots:
            try:
                if root.is_dir():
                    for child in sorted(root.iterdir(), key=lambda p: p.name.lower()):
                        if child.is_dir() and not child.name.startswith("."):
                            candidates.append(child.name)
            except OSError:
                continue

    for cand in candidates:
        name = cand.rsplit("/", 1)[-1].lower()
        if name and name in low:
            return cand

    return _ctx_workspace(context) or "scratch"


def _extract_note_content(transcript: str) -> tuple[str, str]:
    cleaned = re.sub(
        r"^(?:note|capture|remember|remind me|save(?: this)?(?: note)?|jot down|add to (?:inbox|vault))[:\s,-]*",
        "",
        transcript.strip(),
        flags=re.IGNORECASE,
    ).strip()
    body = cleaned or transcript.strip()
    first_line = body.splitlines()[0].strip() if body else "Voice Note"
    title = first_line[:60].strip(" .:-") or "Voice Note"
    return title, body


def _read_runs_readonly(db_path: Path, limit: int = 10) -> list[dict[str, Any]]:
    try:
        conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=1.0)
        conn.row_factory = sqlite3.Row
        try:
            rows = conn.execute(
                "SELECT id, agent, status, repo_name FROM runs ORDER BY created_at DESC LIMIT ?",
                (limit,),
            ).fetchall()
            return [dict(r) for r in rows]
        finally:
            conn.close()
    except sqlite3.Error:
        return []


def _rule_classify(transcript: str, context: dict[str, Any], cfg: Settings | None) -> dict[str, Any]:
    text = (transcript or "").strip()
    url_match = _URL_RE.search(text)
    ctx_url = _ctx_url(context)
    agent = _detect_agent(text, context)
    workspace = _detect_workspace(text, context, cfg)

    intent = "brain_ask"
    confidence = 0.72
    staged_run: dict[str, Any] | None = None
    reply = ""
    spoken = ""

    if url_match and (_SUMMARIZE_RE.search(text) or len(text.split()) <= 6):
        intent = "summarize_url"
        confidence = 0.92
        target_url = url_match.group(0)
        reply = f"Summarizing {target_url}"
        spoken = "Summarizing link."
    elif _SUMMARIZE_RE.search(text) and (url_match or ctx_url):
        intent = "summarize_url"
        confidence = 0.88
        target_url = url_match.group(0) if url_match else ctx_url
        reply = f"Summarizing {target_url}"
        spoken = "Summarizing link."
    elif _CAPTURE_RE.search(text):
        intent = "capture_note"
        confidence = 0.9
        _, body = _extract_note_content(text)
        reply = f"Captured note: {body[:120]}"
        spoken = "Captured to your inbox."
    elif _STATUS_RE.search(text):
        intent = "status_query"
        confidence = 0.89
        reply = "Checking hub pulse, active runs, and usage limits."
        spoken = "Checking hub status now."
    elif _EXEC_RE.search(text):
        intent = "stage_exec"
        confidence = 0.86
        staged_run = {
            "agent": agent,
            "workspace": workspace,
            "prompt": text,
            "mode": "execute",
        }
        repo_label = workspace.rsplit("/", 1)[-1]
        reply = f"Staged {agent} EXEC run in {repo_label}. Tap Confirm to start."
        spoken = f"Staged {agent} run in {repo_label}. Confirm to execute."
    else:
        intent = "brain_ask"
        confidence = 0.75
        reply = "Routing question to Operator Brain."
        spoken = "Asking Operator Brain."

    return {
        "intent": intent,
        "confidence": confidence,
        "requires_confirmation": intent == "stage_exec",
        "staged_run": staged_run,
        "reply": reply,
        "spoken_summary": spoken,
        "provider": "fallback:rules",
    }


def _extract_json_object(raw: str) -> dict[str, Any] | None:
    cleaned = _THINK_RE.sub("", raw or "").strip()
    start = cleaned.find("{")
    end = cleaned.rfind("}")
    if start == -1 or end == -1 or end <= start:
        return None
    try:
        parsed = json.loads(cleaned[start : end + 1])
        return parsed if isinstance(parsed, dict) else None
    except json.JSONDecodeError:
        return None


async def _execute_immediate_intent(
    result: dict[str, Any],
    transcript: str,
    context: dict[str, Any],
    cfg: Settings | None,
    db: Any,
) -> dict[str, Any]:
    intent = result["intent"]
    if intent == "stage_exec":
        result["requires_confirmation"] = True
        result["executed"] = False
        return result

    if intent == "capture_note":
        title, body = _extract_note_content(transcript)
        src_url = _ctx_url(context) or None
        if cfg is not None and cfg.vault_path and cfg.vault_path.exists():
            try:
                saved = await asyncio.to_thread(
                    capture_to_inbox,
                    cfg.vault_path,
                    title,
                    body,
                    src_url,
                    ["voice"],
                )
                saved_path = saved["path"]
                result["reply"] = f"Saved note to {saved_path}"
                result["spoken_summary"] = f"Saved note to {saved_path}."
                result["executed"] = True
                result["artifact_path"] = saved_path
                return result
            except Exception:
                pass
        result["executed"] = False
        return result

    if intent == "summarize_url":
        url_match = _URL_RE.search(transcript)
        target_url = url_match.group(0) if url_match else _ctx_url(context)
        if cfg is not None and target_url:
            try:
                res = await asyncio.wait_for(
                    run_brain_sync(
                        settings=cfg,
                        prompt=f"Summarize this URL concisely in 2-3 sentences: {target_url}",
                        url=target_url,
                        playbook="quick_brief",
                    ),
                    timeout=8.0,
                )
                summary_text = str(res.get("text") or "").strip()
                if summary_text:
                    result["reply"] = summary_text
                    result["spoken_summary"] = summary_text[:220]
                    result["executed"] = True
                    return result
            except Exception:
                pass
        result["executed"] = False
        if target_url:
            result["reply"] = f"Model offline — queued URL summary fallback for {target_url}"
            result["spoken_summary"] = "Model offline; could not fetch live summary."
        return result

    if intent == "status_query":
        runs: list[dict[str, Any]] = []
        if db is not None and hasattr(db, "list_runs"):
            try:
                runs = db.list_runs(limit=10)
            except Exception:
                runs = []
        elif cfg is not None and cfg.db_path and Path(cfg.db_path).is_file():
            runs = await asyncio.to_thread(_read_runs_readonly, Path(cfg.db_path), 10)

        active_count = sum(1 for r in runs if r.get("status") in ("queued", "running"))
        completed_count = sum(1 for r in runs if r.get("status") == "completed")

        low_alerts: list[str] = []
        try:
            usage = await asyncio.wait_for(fetch_usage_limits(), timeout=2.0)
            for prov in usage.get("providers") or []:
                if prov.get("low_quota"):
                    rem = prov.get("min_remaining_percent")
                    label = prov.get("label") or prov.get("provider")
                    low_alerts.append(f"{label} {rem}%")
        except Exception:
            pass

        online_services: int | None = None
        total_services: int | None = None
        if cfg is not None:
            try:
                pulse = await asyncio.wait_for(collect_pulse(cfg, active_count), timeout=1.5)
                svcs = pulse.get("services") or []
                total_services = len(svcs)
                online_services = sum(1 for s in svcs if s.get("online"))
            except Exception:
                pass

        parts = [f"{active_count} active", f"{completed_count} recent completed"]
        if total_services is not None and online_services is not None:
            parts.append(f"{online_services}/{total_services} services online")
        if low_alerts:
            parts.append(f"Low quota: {', '.join(low_alerts)}")
        else:
            parts.append("quotas healthy")

        summary_line = "Status: " + " · ".join(parts) + "."
        result["reply"] = summary_line
        result["spoken_summary"] = summary_line
        result["executed"] = True
        return result

    if intent == "brain_ask":
        if cfg is not None:
            try:
                res = await asyncio.wait_for(
                    run_brain_sync(
                        settings=cfg,
                        prompt=transcript.strip(),
                        playbook="quick_brief",
                    ),
                    timeout=8.0,
                )
                answer = str(res.get("text") or "").strip()
                if answer:
                    result["reply"] = answer
                    result["spoken_summary"] = answer[:220]
                    result["executed"] = True
                    return result
            except Exception:
                pass
        result["executed"] = False
        result["reply"] = "Operator Brain is currently offline."
        result["spoken_summary"] = "Operator Brain is offline."
        return result

    return result


async def route_voice(
    transcript: str,
    context: dict[str, Any] | None = None,
    cfg: Settings | None = None,
    db: Any = None,
) -> dict[str, Any]:
    started_at = time.monotonic()
    ctx = dict(context or {})
    clean_text = (transcript or "").strip()
    if not clean_text:
        return {
            "intent": "brain_ask",
            "confidence": 0.5,
            "requires_confirmation": False,
            "staged_run": None,
            "reply": "Empty transcript.",
            "spoken_summary": "I didn't catch that.",
            "provider": "fallback:rules",
            "executed": False,
            "latency_ms": 1,
        }

    ollama_url = (cfg.ollama_url if cfg is not None else "").strip().rstrip("/")
    timeout_budget = float(cfg.voice_timeout_s if cfg is not None else 2.5)
    primary_model = (cfg.voice_model if cfg is not None else "qwen3:4b").strip() or "qwen3:4b"

    classified: dict[str, Any] | None = None

    if ollama_url:
        models_to_try: list[str] = []
        for m in (primary_model, "mistral:latest", "qwen3.5:9b"):
            if m and m not in models_to_try:
                models_to_try.append(m)

        default_ws = _detect_workspace(clean_text, ctx, cfg)
        default_agent = _detect_agent(clean_text, ctx)
        system_prompt = (
            "Classify the user's voice command into strictly one JSON object with keys: "
            '{"intent": "stage_exec|summarize_url|capture_note|status_query|brain_ask", '
            '"confidence": 0.0-1.0, "agent": "codex|claude|gemini|agy", '
            '"workspace": "repo or scratch", "reply": "short 1-sentence response", '
            '"spoken_summary": "short spoken readout <= 14 words"}.\n'
            "Use stage_exec for code changes, fixes, builds, deploys, or agent task execution. "
            "Use summarize_url if a URL should be summarized. Use capture_note for saving a note/todo/idea. "
            "Use status_query for checking runs, repos, or server status. Use brain_ask for general Q&A."
        )
        user_payload = json.dumps(
            {
                "transcript": clean_text[:1500],
                "default_agent": default_agent,
                "default_workspace": default_ws,
                "has_url": bool(_URL_RE.search(clean_text) or _ctx_url(ctx)),
            },
            ensure_ascii=False,
        )

        deadline = started_at + max(0.5, timeout_budget)
        for model_name in models_to_try:
            remaining = deadline - time.monotonic()
            if remaining <= 0.15:
                break
            try:
                async with httpx.AsyncClient(timeout=remaining) as client:
                    resp = await client.post(
                        f"{ollama_url}/api/chat",
                        json={
                            "model": model_name,
                            "stream": False,
                            "think": False,
                            "keep_alive": "30m",
                            "format": "json",
                            "options": {"num_predict": 160, "temperature": 0.1},
                            "messages": [
                                {"role": "system", "content": system_prompt},
                                {"role": "user", "content": user_payload},
                            ],
                        },
                    )
                if resp.status_code != 200:
                    continue
                body = resp.json()
                content = str(((body.get("message") or {}).get("content")) or "")
                parsed = _extract_json_object(content)
                if not parsed:
                    continue
                raw_intent = str(parsed.get("intent") or "").strip()
                if raw_intent not in VALID_INTENTS:
                    continue

                chosen_agent = str(parsed.get("agent") or default_agent).strip().lower()
                if chosen_agent not in VALID_AGENTS:
                    chosen_agent = default_agent
                chosen_ws = str(parsed.get("workspace") or default_ws).strip() or default_ws

                try:
                    confidence = max(0.0, min(1.0, float(parsed.get("confidence", 0.85))))
                except (TypeError, ValueError):
                    confidence = 0.85

                staged_run: dict[str, Any] | None = None
                if raw_intent == "stage_exec":
                    staged_run = {
                        "agent": chosen_agent,
                        "workspace": chosen_ws,
                        "prompt": clean_text,
                        "mode": "execute",
                    }

                reply = str(parsed.get("reply") or "").strip()
                spoken = str(parsed.get("spoken_summary") or reply).strip()
                if not reply:
                    fb = _rule_classify(clean_text, ctx, cfg)
                    reply = fb["reply"]
                    spoken = spoken or fb["spoken_summary"]

                classified = {
                    "intent": raw_intent,
                    "confidence": round(confidence, 3),
                    "requires_confirmation": raw_intent == "stage_exec",
                    "staged_run": staged_run,
                    "reply": reply[:280],
                    "spoken_summary": spoken[:160],
                    "provider": f"ollama:{model_name}",
                }
                break
            except Exception:
                continue

    if classified is None:
        classified = _rule_classify(clean_text, ctx, cfg)

    executed = await _execute_immediate_intent(classified, clean_text, ctx, cfg, db)
    executed["latency_ms"] = max(1, round((time.monotonic() - started_at) * 1000))
    return executed
