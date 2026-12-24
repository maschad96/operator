# Operator Hub

FastAPI backend powering the Operator iOS app over a private Tailscale network.

## Features
- **Local LLM Streaming**: SSE streaming via TensorFold (`/v1/chat/completions`) and Ollama (`/api/chat`) with `<think>` stripping and effort controls.
- **Headless Coding Agents**: `codex`, `claude`, `agy`, and `gemini` with multi-turn chaining, native session resume, screenshot artifact capture, Conventional Commit auto-drafting, and kernel-enforced read-only-with-network `plan` mode on Codex.
- **Usage Limits**: `GET /api/usage` aggregates Gemini (`agy usage --json`) and Codex (`~/.codex/sessions/**/*.jsonl` `rate_limits`) with a 60s cache.
- **Optional Markdown Vault**: Set `OPERATOR_VAULT_PATH` to enable ranked search and atomic `Inbox/` capture (leave blank to disable).
- **Project Discovery & Scaffolding**: Concurrent scanner over `OPERATOR_PROJECT_ROOTS` plus `+ New Project` with optional `gh repo create`.

## Run

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -e ".[dev]"
uvicorn app.main:app --host 127.0.0.1 --port 8787
```

See [`.env.example`](.env.example) for all configuration options.
