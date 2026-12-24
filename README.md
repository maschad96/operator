# Operator

A private, Tailscale-backed mobile command center connecting an iPhone app (`ios/`) to a self-hosted FastAPI hub (`hub/`) running on your Mac.

- **Local Brain Streaming**: Stream responses from TensorFold or Ollama with reasoning-effort controls, vision/screenshot analysis, URL distillation (SSRF-guarded), and an optional Markdown/Obsidian notes vault.
- **Coding Agents & Chat History**: Run headless **Codex**, **Claude Code**, **Antigravity (`agy`)**, or **Gemini CLI** sessions from your phone with multi-turn history, live `PLAN` ↔ `EXEC` mode switching, effort controls (`low`, `medium`, `high`, `xhigh`, `persistent`), and per-turn plan execution.
- **Visual Artifact Lightbox**: Automatic capture and authenticated serving of workspace screenshots created during runs, with native pinch-zoom/pan preview on iPhone.
- **Project Explorer & Git Workflows**: Tree explorer across configurable workspace roots, `+ New Project` scaffolding (`git init -b main` + optional GitHub repo via `gh`), GitHub shortcut icon, and 1-tap Conventional Commit auto-drafting.
- **Usage Limits & Voice**: Live **Gemini** and **Codex** quota bars in Pulse, plus Action Button voice dictation (`Ask Operator (Voice)`), Share Sheet extension, and Home/Lock Screen widgets.

## Repository Layout

```text
operator-oss/
├── hub/   # FastAPI + SQLite WAL backend (runs on macOS, exposed over Tailscale Serve)
└── ios/   # SwiftUI iOS 18+ app, Share Extension, and Widget (XcodeGen project.yml)
```

## Quick Start

### 1. Start the Hub (`hub/`)

```bash
cd hub
python3 -m venv .venv
source .venv/bin/activate
pip install -e ".[dev]"
cp .env.example .env
# Edit .env as needed (e.g., OPERATOR_TAILSCALE_URL, optional OPERATOR_VAULT_PATH)
uvicorn app.main:app --host 127.0.0.1 --port 8787
```

Expose privately to your tailnet (never the public internet):

```bash
tailscale serve --bg --https=8787 http://127.0.0.1:8787
```

The Hub auto-generates a bearer token at `~/.config/operator-hub/token` (mode `0600`) on first startup. For Gemini CLI headless runs under `launchd`, store `GEMINI_API_KEY=...` in `~/.config/operator-hub/gemini.env` (mode `0600`).

### 2. Build the iOS App (`ios/`)

1. Edit `ios/project.yml` and `ios/Shared/OperatorConfig.swift` to replace:
   - `YOUR_TEAM_ID` with your Apple Developer Team ID
   - `com.example.operator*` with your bundle identifier prefix
   - `group.com.example.operator` with your App Group ID
2. Generate the Xcode project and install onto your iPhone:

```bash
cd ios
xcodegen generate
open Operator.xcodeproj
```

3. On first launch, tap **Pair Mac Hub** and enter your Tailscale HTTPS URL plus the contents of `~/.config/operator-hub/token`.

## Security Defaults

- Hub binds to `127.0.0.1:8787` by default; pair with tailnet-only `tailscale serve`.
- Constant-time bearer-token authentication on all endpoints except minimal `/api/health`.
- Sliding-window rate limits, strict request-size limits, security headers, path confinement, and SSRF-guarded URL fetching.
- Strictly read-only `PhotosPicker` access; agent safety preamble blocks photo/video deletion and destructive commands.

## Tests

```bash
cd hub
pytest -q
```

## License

MIT — see [LICENSE](LICENSE).
