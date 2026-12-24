from __future__ import annotations

import json
import re
import time
from typing import Any, AsyncIterator

import httpx

from .config import Settings
from .security import SecurityError, fetch_url_text
from .vault import search_vault

PLAYBOOKS: dict[str, dict[str, str]] = {
    "general": {
        "label": "Ask",
        "instruction": (
            "Be direct, sharp, and high-signal. No filler, no corporate fluff, no fake enthusiasm. "
            "Optimize for real execution in AI, B2B SaaS, engineering, and sales."
        ),
    },
    "lead_dossier": {
        "label": "Lead Dossier",
        "instruction": (
            "Build a tight B2B SaaS target dossier using any provided URL text, notes, or company info:\n"
            "1. What they do & likely size/ICP fit\n"
            "2. Likely operational pain points / buying triggers\n"
            "3. Best pitch angle (concrete ROI, not buzzwords)\n"
            "4. A sharp 3-line cold email opener\n"
            "5. One killer discovery question.\n"
            "Flag unknowns honestly instead of inventing facts."
        ),
    },
    "cold_reply": {
        "label": "Cold Reply",
        "instruction": (
            "Write a punchy, human, non-AI-sounding reply or outbound message. Keep it short (2-5 sentences unless asked). "
            "Offer 2 distinct angles: (1) Direct / high-conviction, (2) Soft / low-friction CTA. "
            "Zero exclamation-mark spam, zero 'Hope this finds you well'."
        ),
    },
    "distill_url": {
        "label": "Distill URL",
        "instruction": (
            "Distill the provided link or text into executive signal:\n"
            "- TL;DR (2 crisp bullets)\n"
            "- Key mechanics / numbers / claims\n"
            "- How to actually apply this in AI / B2B SaaS right now\n"
            "- What to ignore or verify."
        ),
    },
    "voice_docket": {
        "label": "Voice → Note",
        "instruction": (
            "Turn this raw voice dump into a clean, actionable operator note:\n"
            "- **Headline**\n"
            "- **Core decisions / takeaways**\n"
            "- **Next actions** (checkbox list, ordered by leverage)\n"
            "- **Open questions / blockers** (only if present)."
        ),
    },
    "audit_shot": {
        "label": "Audit Shot",
        "instruction": (
            "Analyze the attached screenshot or pasted metrics like a sharp founder/operator.\n"
            "Call out what's working, what's broken or leaking conversion/revenue/clarity, "
            "and give the top 3 highest-leverage fixes ranked by impact."
        ),
    },
}

_THINK_BLOCK_RE = re.compile(r"<think>.*?</think>", re.DOTALL)


def _system_prompt(playbook: str, vault_context: str, url_context: str) -> str:
    local_time = time.strftime("%A, %B %d, %Y at %I:%M %p %Z", time.localtime())
    pb = PLAYBOOKS.get(playbook, PLAYBOOKS["general"])["instruction"]
    parts = [
        "You are Operator Brain, a private local AI assistant running on the user's Mac.",
        f"Current local time: {local_time}.",
        "Hard safety rule: Never instruct or perform deletion of photos or videos.",
        pb,
    ]
    if vault_context:
        parts.append("\n[Relevant notes from the user's vault — cite paths when used]\n" + vault_context)
    if url_context:
        parts.append("\n[Fetched source content]\n" + url_context)
    return "\n\n".join(parts)


async def list_models(settings: Settings) -> list[dict[str, Any]]:
    models: list[dict[str, Any]] = [
        {
            "id": "auto",
            "label": "Auto (Fastest + Vision)",
            "provider": "auto",
            "vision": True,
            "available": True,
        }
    ]

    async with httpx.AsyncClient(timeout=2.5) as client:
        try:
            r = await client.get(f"{settings.tensorfold_url}/v1/models")
            if r.status_code == 200:
                for m in r.json().get("data", []):
                    mid = str(m.get("id", "")).strip()
                    if mid:
                        models.append(
                            {
                                "id": f"tensorfold:{mid}",
                                "label": f"{mid} (TensorFold)",
                                "provider": "tensorfold",
                                "vision": False,
                                "available": True,
                            }
                        )
        except Exception:
            pass

        try:
            r = await client.get(f"{settings.ollama_url}/api/tags")
            if r.status_code == 200:
                for m in r.json().get("models", []):
                    name = str(m.get("name", "")).strip()
                    if not name:
                        continue
                    low = name.lower()
                    likely_vision = any(k in low for k in ("gemma4", "qwen3.5", "llava", "vl", "vision", "minicpm-v"))
                    size_gb = round((m.get("size", 0) or 0) / (1024**3), 1)
                    models.append(
                        {
                            "id": f"ollama:{name}",
                            "label": f"{name} ({size_gb} GB)",
                            "provider": "ollama",
                            "vision": likely_vision,
                            "available": True,
                        }
                    )
        except Exception:
            pass

    return models


async def _pick_model(settings: Settings, requested: str, has_image: bool) -> tuple[str, str]:
    available = await list_models(settings)
    tf_models = [m["id"] for m in available if m["provider"] == "tensorfold"]
    ol_models = [m["id"] for m in available if m["provider"] == "ollama"]

    if requested and requested != "auto":
        if ":" in requested:
            provider, name = requested.split(":", 1)
            if provider in ("tensorfold", "ollama") and name:
                return provider, name

    if has_image:
        for mid in ol_models:
            if any(k in mid.lower() for k in ("gemma4", "vl", "vision", "llava", "minicpm-v", "qwen3.5")):
                return "ollama", mid.split(":", 1)[1]

    if tf_models:
        return "tensorfold", tf_models[0].split(":", 1)[1]

    for pref in ("ollama:qwen3.5:9b", "ollama:llama3.2:latest"):
        if pref in ol_models:
            return "ollama", pref.split(":", 1)[1]

    if ol_models:
        return "ollama", ol_models[0].split(":", 1)[1]

    raise RuntimeError("No local LLM backends are currently online (TensorFold and Ollama are both unreachable).")


def _format_vault_context(vault_path, query: str) -> str:
    hits = search_vault(vault_path, query, limit=4)
    if not hits:
        return ""
    blocks = [f"### {h['path']}\n{h['snippet']}" for h in hits]
    return "\n\n".join(blocks)


def _strip_leading_think(buffer: str, in_think: bool) -> tuple[str, str, bool]:
    """Emit visible text while suppressing <think>...</think> blocks cleanly."""
    visible_parts: list[str] = []
    cur = buffer
    while cur:
        if in_think:
            end_idx = cur.find("</think>")
            if end_idx == -1:
                if len(cur) > 16:
                    cur = cur[-16:]
                return "".join(visible_parts), cur, True
            cur = cur[end_idx + len("</think>") :].lstrip("\n")
            in_think = False
        else:
            start_idx = cur.find("<think>")
            if start_idx == -1:
                # Hold back possible partial tag prefix
                partial = 0
                for k in range(1, min(len("<think>"), len(cur) + 1)):
                    if "<think>".startswith(cur[-k:]):
                        partial = k
                if partial:
                    visible_parts.append(cur[:-partial])
                    cur = cur[-partial:]
                else:
                    visible_parts.append(cur)
                    cur = ""
                return "".join(visible_parts), cur, False
            if start_idx > 0:
                visible_parts.append(cur[:start_idx])
            cur = cur[start_idx + len("<think>") :]
            in_think = True
    return "".join(visible_parts), cur, in_think


async def stream_brain(
    settings: Settings,
    messages: list[dict[str, str]],
    model: str = "auto",
    playbook: str = "general",
    use_vault: bool = True,
    url: str | None = None,
    image_base64: str | None = None,
    effort: str = "medium",
) -> AsyncIterator[dict[str, Any]]:
    has_image = bool(image_base64 and len(image_base64.strip()) > 32)
    last_user = next((m["content"] for m in reversed(messages) if m.get("role") == "user"), "")

    vault_ctx = ""
    vault_sources: list[str] = []
    if use_vault and settings.vault_path is not None and last_user:
        hits = search_vault(settings.vault_path, last_user, limit=4)
        vault_sources = [h["path"] for h in hits]
        vault_ctx = "\n\n".join(f"### {h['path']}\n{h['snippet']}" for h in hits)

    url_ctx = ""
    fetched_url_meta: dict[str, str] | None = None
    if url and url.strip():
        try:
            fetched = await fetch_url_text(url.strip(), max_chars=14000, timeout_s=10.0)
            fetched_url_meta = {"url": fetched["url"], "title": fetched["title"]}
            url_ctx = f"Title: {fetched['title']}\nURL: {fetched['url']}\n\n{fetched['text']}"
        except SecurityError as exc:
            yield {"event": "meta", "data": {"url_warning": str(exc)}}

    provider, resolved_model = await _pick_model(settings, model, has_image)
    sys_prompt = _system_prompt(playbook, vault_ctx, url_ctx)

    yield {
        "event": "meta",
        "data": {
            "provider": provider,
            "model": f"{provider}:{resolved_model}",
            "playbook": playbook,
            "vault_sources": vault_sources,
            "fetched_url": fetched_url_meta,
        },
    }

    full_text: list[str] = []
    buf = ""
    in_think = False

    if provider == "tensorfold":
        oai_messages = [{"role": "system", "content": sys_prompt}] + [
            {"role": m["role"], "content": m["content"]} for m in messages if m.get("role") in ("user", "assistant")
        ]
        tf_effort = "high" if effort in ("xhigh", "persistent") else (effort if effort in ("low", "medium", "high") else "medium")
        payload = {
            "model": resolved_model,
            "messages": oai_messages,
            "stream": True,
            "max_tokens": 3072 if tf_effort == "high" else 2048,
            "temperature": 0.4,
            "reasoning_effort": tf_effort,
        }
        try:
            async with httpx.AsyncClient(timeout=httpx.Timeout(120.0, connect=5.0)) as client:
                async with client.stream("POST", f"{settings.tensorfold_url}/v1/chat/completions", json=payload) as resp:
                    if resp.status_code >= 400:
                        err_body = (await resp.aread()).decode("utf-8", errors="ignore")[:300]
                        raise RuntimeError(f"TensorFold HTTP {resp.status_code}: {err_body}")
                    async for line in resp.aiter_lines():
                        if not line or not line.startswith("data:"):
                            continue
                        data_str = line[5:].strip()
                        if data_str == "[DONE]":
                            break
                        try:
                            chunk = json.loads(data_str)
                        except json.JSONDecodeError:
                            continue
                        delta_obj = (chunk.get("choices") or [{}])[0].get("delta") or {}
                        piece = delta_obj.get("content") or ""
                        if not piece:
                            continue
                        visible, buf, in_think = _strip_leading_think(buf + piece, in_think)
                        if visible:
                            full_text.append(visible)
                            yield {"event": "delta", "data": {"text": visible}}
        except Exception as exc:
            # Clean fallback to Ollama if TensorFold hiccups before emitting text
            if not full_text:
                yield {"event": "meta", "data": {"fallback": f"Switched from TensorFold ({exc.__class__.__name__}) to Ollama"}}
                provider, resolved_model = await _pick_model(settings, "auto", has_image)
                if provider == "ollama":
                    yield {"event": "meta", "data": {"provider": provider, "model": f"{provider}:{resolved_model}"}}
                    async for ev in _stream_ollama(settings, resolved_model, sys_prompt, messages, image_base64 if has_image else None, effort=effort):
                        if ev["event"] == "delta":
                            full_text.append(ev["data"]["text"])
                        yield ev
                    yield {"event": "done", "data": {"text": "".join(full_text).strip(), "model": f"{provider}:{resolved_model}"}}
                    return
            yield {"event": "error", "data": {"message": str(exc)}}
            return
    else:
        try:
            async for ev in _stream_ollama(settings, resolved_model, sys_prompt, messages, image_base64 if has_image else None, effort=effort):
                if ev["event"] == "delta":
                    full_text.append(ev["data"]["text"])
                yield ev
        except Exception as exc:
            yield {"event": "error", "data": {"message": str(exc)}}
            return

    if buf and not in_think:
        full_text.append(buf)
        yield {"event": "delta", "data": {"text": buf}}

    yield {"event": "done", "data": {"text": "".join(full_text).strip(), "model": f"{provider}:{resolved_model}"}}


async def _stream_ollama(
    settings: Settings,
    model_name: str,
    sys_prompt: str,
    messages: list[dict[str, str]],
    image_base64: str | None,
    effort: str = "medium",
) -> AsyncIterator[dict[str, Any]]:
    ol_messages: list[dict[str, Any]] = [{"role": "system", "content": sys_prompt}]
    for idx, m in enumerate(messages):
        if m.get("role") not in ("user", "assistant"):
            continue
        item: dict[str, Any] = {"role": m["role"], "content": m["content"]}
        if image_base64 and idx == len(messages) - 1 and m["role"] == "user":
            clean_b64 = image_base64.split(",", 1)[-1].strip()
            item["images"] = [clean_b64]
        ol_messages.append(item)

    payload = {
        "model": model_name,
        "messages": ol_messages,
        "stream": True,
        "think": effort in ("high", "xhigh", "persistent"),
        "options": {"temperature": 0.4},
    }
    buf = ""
    in_think = False
    async with httpx.AsyncClient(timeout=httpx.Timeout(180.0, connect=5.0)) as client:
        async with client.stream("POST", f"{settings.ollama_url}/api/chat", json=payload) as resp:
            if resp.status_code >= 400:
                err_body = (await resp.aread()).decode("utf-8", errors="ignore")[:300]
                raise RuntimeError(f"Ollama HTTP {resp.status_code}: {err_body}")
            async for line in resp.aiter_lines():
                if not line:
                    continue
                try:
                    chunk = json.loads(line)
                except json.JSONDecodeError:
                    continue
                piece = (chunk.get("message") or {}).get("content") or ""
                if piece:
                    visible, buf, in_think = _strip_leading_think(buf + piece, in_think)
                    if visible:
                        yield {"event": "delta", "data": {"text": visible}}
                if chunk.get("done"):
                    break
    if buf and not in_think:
        yield {"event": "delta", "data": {"text": buf}}


async def run_brain_sync(
    settings: Settings,
    prompt: str,
    model: str = "auto",
    playbook: str = "general",
    use_vault: bool = True,
    url: str | None = None,
    image_base64: str | None = None,
    effort: str = "medium",
) -> dict[str, Any]:
    out_text = ""
    used_model = model
    vault_sources: list[str] = []
    error_msg: str | None = None
    async for ev in stream_brain(
        settings=settings,
        messages=[{"role": "user", "content": prompt}],
        model=model,
        playbook=playbook,
        use_vault=use_vault,
        url=url,
        image_base64=image_base64,
        effort=effort,
    ):
        if ev["event"] == "meta":
            used_model = ev["data"].get("model", used_model)
            if ev["data"].get("vault_sources"):
                vault_sources = ev["data"]["vault_sources"]
        elif ev["event"] == "done":
            out_text = ev["data"].get("text", "")
            used_model = ev["data"].get("model", used_model)
        elif ev["event"] == "error":
            error_msg = ev["data"].get("message", "Unknown error")
    if error_msg and not out_text:
        raise RuntimeError(error_msg)
    return {"text": out_text, "model": used_model, "vault_sources": vault_sources}
