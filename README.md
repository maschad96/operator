<p align="center">
  <img src="docs/images/header.jpg" alt="Operator — Private iPhone command center for local Mac AI models and coding agents" width="100%" />
</p>

<h1 align="center">Operator</h1>

<p align="center">
  <strong>Turn your iPhone into a private, zero-cloud command center for local Mac LLMs, headless coding agents, and your entire repo workspace — over Tailscale.</strong>
</p>

<p align="center">
  <a href="https://github.com/maschad96/operator/actions/workflows/ci.yml"><img src="https://github.com/maschad96/operator/actions/workflows/ci.yml/badge.svg" alt="Hub CI" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-34D399?style=flat-square" alt="MIT License" /></a>
  <img src="https://img.shields.io/badge/iOS-18%2B%20SwiftUI-111827?style=flat-square&logo=apple&logoColor=white" alt="iOS 18+ SwiftUI" />
  <img src="https://img.shields.io/badge/Hub-FastAPI%20%2B%20Python%203.11%2B-111827?style=flat-square&logo=fastapi&logoColor=34D399" alt="FastAPI Python 3.11+" />
  <img src="https://img.shields.io/badge/Network-Tailscale%20Private%20HTTPS-111827?style=flat-square&logo=tailscale&logoColor=white" alt="Tailscale Private HTTPS" />
  <img src="https://img.shields.io/badge/Agents-Codex%20%7C%20Claude%20%7C%20AGY%20%7C%20Gemini-F59E0B?style=flat-square" alt="Supported Agents" />
</p>

---

**Operator combines local Mac models (TensorFold / Ollama), private Tailscale HTTPS, and 1-tap signed iOS build/install/rollback straight to your iPhone** — alongside live dev-server previews with pin annotations, drop-in SwiftUI Hub modules, Action Button Voice OS, and zero third-party relay.

It is an MIT-licensed, forkable codebase (FastAPI + SQLite WAL + SwiftUI) built to run on your own Mac and fit in your pocket.

## 22-Second Live Flow

Prompt to signed, installed iOS app — recorded continuously from the real SwiftUI app on an iPhone 17 Pro Max simulator against a sample `demo-app` workspace:

<p align="center">
  <img src="docs/images/demo.gif" alt="Operator live iPhone 17 Pro Max demo: switch to Agent Execute, toggle Install on phone when done, type prompt, watch live SSE BUILD SUCCEEDED stream and screenshot artifacts, compare Before/After, then push Release build bld-103 with rollback history" width="460" />
</p>

<p align="center">
  <sub><strong>Live walkthrough:</strong> <code>Agent</code> <code>Execute</code> + <em>Install on phone when done</em> → typed prompt → live SSE stream &amp; screenshot artifacts → <code>Before / After</code> compare → <code>Release</code> push (<code>preparing</code> → <code>installing</code> → <code>Installed DemoApp 1.2.1</code>) &amp; rollback history · <a href="docs/images/demo.mp4">Watch full-resolution MP4 (660×1434, 1,070 KB)</a></sub>
</p>

## Fast-Path Setup (~2 Minutes)

Try Operator in the **iOS Simulator first** — no Apple Developer signing or Team ID required:

```bash
# 1. Start the Hub, run diagnostics, and print a pairing QR code (from repo root)
cd hub && python3 -m venv .venv && .venv/bin/pip install -e ".[dev]"
.venv/bin/operator up

# 2. Build for the iOS Simulator (unsigned, no Apple Developer account needed)
cd ../ios && xcodegen generate
xcodebuild -project Operator.xcodeproj -scheme Operator \
  -configuration Debug -destination "generic/platform=iOS Simulator" \
  CODE_SIGNING_ALLOWED=NO build
```

When you are ready for your physical iPhone (1-tap signed installs, Tailscale HTTPS, and Action Button Voice OS), jump to [Quick Start (Humans)](#quick-start-humans) or hand the [Agent Setup Guide](#agent-setup-guide-for-ai-coding-agents) to your coding agent.

## How It Differs from Coding-Only Tools

Coding-only clients like [T3 Code](https://github.com/pingdotgg/t3code) focus on steering coding CLIs across desktop, web, iOS, and Android via store-installed apps. Operator is narrower and Mac-native, built around a different scope:

| Scope | Operator | Coding-only tools (e.g., T3 Code) |
|---|---|---|
| **Local Mac LLMs + Vault RAG** | Direct TensorFold / Ollama streaming (vision, playbooks, optional Markdown RAG) alongside `codex`, `claude`, `agy`, `gemini` | Focused on coding CLIs |
| **Signed mobile builds & rollback** | 1-tap build, sign, `devicectl` push or expiring Ad-Hoc `.ipa`/`.apk` OTA with 5-build rollback history | — |
| **Visual mobile UI loop** | Expiring dev-server preview proxy, before/after screenshot slider, pin/draw follow-up annotations | — |
| **Extensible non-coding screens** | Drop Python files into `hub/modules/` to render native SwiftUI dashboards without rebuilding Xcode | — |
| **Native iOS ergonomics** | Action Button Voice OS (`AppIntents`), Share Sheet extension, Widgets, Live Activities, `Allow`/`Deny` cards | Cross-platform UI |
| **Network & install** | `127.0.0.1:8787` behind private `tailscale serve` HTTPS (zero third-party relay); Xcode / Simulator build | Desktop, web, iOS, Android (app store install) |

If your priority is cross-platform access with App Store install and no local Mac Hub or Xcode step, a coding-only tool like T3 Code fits that scope cleanly.

---

## Screenshots

Every screenshot below is captured directly from the open-source SwiftUI app running in the iOS Simulator against sample data.

<table>
  <tr>
    <th width="33%">Command · Local Brain</th>
    <th width="33%">Command · Agent Dispatch</th>
    <th width="33%">Runs & Saved Threads</th>
  </tr>
  <tr>
    <td align="center"><img src="docs/images/command.png" alt="Operator Command Brain mode" width="260" /></td>
    <td align="center"><img src="docs/images/agent.png" alt="Operator Agent dispatch mode" width="260" /></td>
    <td align="center"><img src="docs/images/runs.png" alt="Operator Runs and Threads list" width="260" /></td>
  </tr>
  <tr>
    <td><sub>1-tap model switcher (TensorFold &amp; Ollama), reasoning effort control, optional Vault RAG toggle, 6 playbooks, clipboard/photo attach, and voice dictation.</sub></td>
    <td><sub>Headless <strong>Codex</strong>, <strong>Claude Code</strong>, <strong>Antigravity</strong>, or <strong>Gemini CLI</strong> runs with <code>PLAN</code> / <code>EXEC</code> modes, effort tiers up to <code>PERSIST</code>, and workspace picker.</sub></td>
    <td><sub>Grouped multi-turn agent chats with live status badges, screenshot counts, and saved Brain threads synced in SQLite WAL.</sub></td>
  </tr>
</table>

<table>
  <tr>
    <th width="33%">Multi-Turn Chat &amp; Artifacts</th>
    <th width="33%">Pulse &amp; Live Usage Limits</th>
    <th width="33%">Project Tree Explorer</th>
  </tr>
  <tr>
    <td align="center"><img src="docs/images/run-detail.png" alt="Operator multi-turn agent chat with screenshot artifacts and commit button" width="260" /></td>
    <td align="center"><img src="docs/images/pulse.png" alt="Operator Pulse telemetry and live Gemini and Codex usage limits" width="260" /></td>
    <td align="center"><img src="docs/images/projects.png" alt="Operator project tree explorer" width="260" /></td>
  </tr>
  <tr>
    <td><sub>Resume native agent sessions, flip <code>PLAN</code> ↔ <code>EXEC</code> mid-thread, open repo on GitHub, auto-draft Conventional Commits, and pinch-zoom/pan captured screenshots.</sub></td>
    <td><sub>Host RAM/disk/load/uptime, quick actions, live <strong>Gemini</strong> (AGY) &amp; <strong>Codex</strong> quota bars with reset countdowns, and service health probes.</sub></td>
    <td><sub>Fast concurrent repo scanner across configurable roots with branch/dirty badges, filter toggles, and <code>+ New Project</code> scaffolding via <code>gh</code>.</sub></td>
  </tr>
</table>

---

## Why Operator?

- **Local-first, zero public exposure:** The FastAPI hub binds strictly to `127.0.0.1:8787` and is exposed solely inside your private tailnet via `tailscale serve`. Works from anywhere on cellular as long as your Mac stays awake.
- **Full agent power in your pocket:** Switch between **Codex**, **Claude Code**, **Antigravity (`agy`)**, and **Gemini CLI** with multi-turn session resume, per-turn plan execution (`reference_run_id`), and reasoning effort controls (`low`, `medium`, `high`, `xhigh`, `persistent`).
- **Kernel-enforced `PLAN` mode with live network:** Codex `plan` runs use an inline read-only permission profile with outbound network enabled (`permissions.plan_net`), so agents can check live GitHub (`git ls-remote`, `gh api`) and docs while filesystem writes stay blocked by the sandbox.
- **Visual proof after every UI run:** Any `.png`, `.jpg`, `.jpeg`, or `.webp` created or referenced during a run is automatically captured, served through an authenticated endpoint, and viewable in a native `UIScrollView` pinch-zoom/pan/swipe lightbox.
- **Ship from your thumb:** 1-tap `Commit (N)` auto-drafts concise, specific lowercase Conventional Commits using a fast non-thinking local Ollama model (`qwen3.5:9b`, falling back gracefully if unavailable) and optionally pushes upstream.
- **1-tap signed iOS build & install + rollback:** When an agent finishes working on a mobile workspace (`project.yml`, `.xcodeproj`, `.xcworkspace`, Android, or React Native), toggle **`Install when done`** on `EXEC` runs or tap **`Install`** right inside the chat to build, sign (automatically injecting `OPERATOR_APPLE_TEAM_ID` if omitted), push over USB/Wi-Fi via `devicectl` or serve an expiring Ad-Hoc `itms-services://` OTA `.ipa` / `.apk` — keeping the last 5 builds for 1-tap rollback.
- **Live Preview + visual annotation loop:** Proxy a local dev server (`:3000`, `:5173`, etc.) over an expiring tailnet route straight inside `RunDetailView`, drop numbered pins/drawings onto screenshots or live previews, and send them right back to the agent as follow-up context.
- **Lock-screen loop & approval gates:** Live SSE notifications + optional APNs/Live Activities (Dynamic Island progress), plus interactive **`Allow` / `Deny`** approval cards for risky operations (`push`, `delete`, `deploy`, `migration`).
- **Inline diffs, before/after compare & 1-tap PR:** Review per-file unified diffs inside `CommitSheet`, drag a before/after slider across UI screenshots when baseline images exist, and open a PR directly via `gh pr create`.
- **Declarative Hub modules (zero Xcode):** Drop a lightweight Python module into `hub/modules/` (schema: KPI cards, searchable lists, multi-facet filters, actions, detail sheets) and it renders natively in SwiftUI without rebuilding the iOS app. Includes `repo_health` and `vault_inbox` out of the box.
- **Action Button Voice OS:** Routes spoken commands via a fast local Ollama model (with deterministic rule fallback) straight to `stage_exec` (1-tap confirm), `summarize_url`, `capture_note`, `status_query`, or `brain_ask`.
- **Cross-agent review, quota failover & automatic worktrees:** 1-tap **`Review diff`** with another agent, quota-aware handoffs when a provider nears 0% left, and automatic isolated Git worktrees when concurrent `EXEC` runs target the same repo.
- **5-second setup (`operator up` + QR pairing):** Single CLI command checks dependencies, starts the Hub, configures `tailscale serve`, checks agent CLIs & signing certs, and prints an ISO 18004 Unicode QR code to scan right inside **PairingSheet**.
- **One-press Action Button & Extensions:** Includes `Ask Operator (Voice)` (`AppIntents`), a **Share Sheet extension** (send URLs, text, or screenshots straight to the Hub), and **Home/Lock Screen widgets**.
- **Built-in guardrails:** Read-only `PhotosPicker` access (no media library deletion APIs anywhere), safety preamble injected on every agent run, constant-time bearer auth, sliding-window rate limits, path confinement, and SSRF-guarded URL previews.

---

## Architecture

```mermaid
flowchart LR
    subgraph iPhone["iPhone (iOS 18+ · SwiftUI)"]
        App["Operator App<br/>(Command · Runs · Pulse)"]
        Ext["Share Extension<br/>Widget · Action Button"]
    end

    TS["Tailscale Serve<br/>Private HTTPS :8787<br/>(tailnet-only)"]

    subgraph Mac["Your Mac (Operator Hub · 127.0.0.1:8787)"]
        API["FastAPI + Uvicorn<br/>Bearer Auth · Rate Limits"]
        DB[("SQLite WAL<br/>threads · runs · events")]
        LLM["TensorFold (:8080)<br/>Ollama (:11434)"]
        Agents["CLI Agents<br/>codex · claude · agy · gemini"]
        Vault["Optional Markdown Vault<br/>(OPERATOR_VAULT_PATH)"]
        Git["Project Scanner &<br/>Git / gh Scaffolding"]
        Usage["Usage Collector<br/>agy usage · ~/.codex/sessions"]
    end

    App & Ext -->|"HTTPS + Bearer Token"| TS --> API
    API --> DB
    API -->|"SSE /v1/chat/completions & /api/chat"| LLM
    API -->|"Subprocess + JSONL Stream"| Agents
    API --> Vault
    API --> Git
    API --> Usage
```

---

## Repository Layout

```text
operator/
├── docs/images/       # Header banner and Simulator screenshots
├── hub/               # FastAPI + SQLite WAL backend (runs on macOS)
│   ├── app/
│   │   ├── main.py        # REST & SSE routes, auth, security headers
│   │   ├── config.py      # Env-driven Settings & token bootstrap
│   │   ├── agents.py      # Headless runner, session resume, plan_net, artifact capture
│   │   ├── brain.py       # Playbooks, TensorFold/Ollama SSE streaming, <think> stripping
│   │   ├── git_ops.py        # Remote URL normalization, Conventional Commit auto-draft, PRs
│   │   ├── ios_deploy.py     # Signed iOS/Android build/install, OTA, 5-build rollback
│   │   ├── preview.py        # Expiring tailnet proxy for local web dev servers
│   │   ├── notifications.py  # SSE event stream, optional APNs/Live Activities, approvals
│   │   ├── modules_engine.py # Declarative Hub module loader & query/action runner
│   │   ├── voice_router.py   # Fast local Voice OS intent router & fallback rules
│   │   ├── worktrees.py      # Concurrent EXEC Git worktree isolation & merge/cleanup
│   │   ├── cli.py            # `operator up` onboarding CLI + Unicode QR pairing code
│   │   ├── projects.py    # Concurrent workspace scanner & + New Project scaffolding
│   │   ├── usage.py       # Live Gemini (agy) & Codex rate-limit usage aggregator
│   │   ├── vault.py       # Optional ranked Markdown/Obsidian search & Inbox/ capture
│   │   ├── system.py      # Host metrics, service probes, CLI binary discovery
│   │   ├── security.py    # Constant-time auth, rate limiter, path confinement, SSRF guard
│   │   └── db.py          # SQLite WAL persistence & idempotent migrations
│   ├── hub/modules/          # Drop-in declarative SwiftUI modules (repo_health, vault_inbox)
│   ├── tests/                # Pytest suite (auth, SSRF, security edges, R1–R8 features)
│   ├── .env.example
│   ├── Dockerfile
│   └── pyproject.toml
├── ios/               # SwiftUI iOS 18+ app, Share Extension & Widget
│   ├── project.yml        # XcodeGen spec (Info.plist keys embedded cleanly)
│   ├── Shared/            # OperatorConfig (Keychain), Models, HubClient (byte-level SSE), Theme
│   ├── Operator/          # AppIntents, SpeechDictation, OperatorStore, Views
│   ├── OperatorShare/     # iOS Share Sheet extension
│   └── OperatorWidget/    # Home & Lock Screen WidgetKit extension
├── LICENSE            # MIT
└── README.md
```

---

## Quick Start (Humans)

### Prerequisites

- **Mac:** macOS 14+, Python 3.11+, [Tailscale](https://tailscale.com/), and optionally [TensorFold](https://github.com/ml-explore/mlx-lm) / [Ollama](https://ollama.com/)
- **CLI agents (install whichever you use):** `codex`, `claude`, `agy`, `gemini` (plus `gh` for `+ New Project` GitHub repo creation)
- **iOS:** Xcode 16+ (or newer), [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`), and an Apple Developer account (free or paid; paid lasts 1 year per provisioning profile)

### 1. Start the Hub

```bash
git clone https://github.com/maschad96/operator.git
cd operator/hub

python3 -m venv .venv
source .venv/bin/activate
pip install -e ".[dev]"

cp .env.example .env
# Optional: edit .env to set OPERATOR_TAILSCALE_URL, OPERATOR_VAULT_PATH, etc.

# Verify tests pass
pytest -q

# Start locally on loopback
uvicorn app.main:app --host 127.0.0.1 --port 8787
```

On first launch, the Hub automatically creates a 256-bit bearer token at `~/.config/operator-hub/token` (mode `0600`).

### 2. Expose Privately Over Tailscale

Never expose port `8787` to the public internet. Use Tailscale Serve:

```bash
tailscale serve --bg --https=8787 http://127.0.0.1:8787
tailscale serve status
```

Grab your Tailscale HTTPS URL (e.g., `https://your-mac.your-tailnet.ts.net:8787`) and print your token when pairing:

```bash
cat ~/.config/operator-hub/token
```

### 3. (Optional) Run the Hub Always-On with `launchd`

Create `~/Library/LaunchAgents/com.operator.hub.plist` (replace `/PATH/TO/operator` with your clone path):

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.operator.hub</string>
  <key>WorkingDirectory</key><string>/PATH/TO/operator/hub</string>
  <key>ProgramArguments</key>
  <array>
    <string>/PATH/TO/operator/hub/.venv/bin/uvicorn</string>
    <string>app.main:app</string>
    <string>--host</string><string>127.0.0.1</string>
    <string>--port</string><string>8787</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>/tmp/operator-hub.log</string>
  <key>StandardErrorPath</key><string>/tmp/operator-hub.log</string>
</dict>
</plist>
```

Load it:

```bash
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.operator.hub.plist
curl -sf http://127.0.0.1:8787/api/health
```

> **Gemini CLI under `launchd`:** `launchd` does not inherit your interactive shell environment. Store your key in `~/.config/operator-hub/gemini.env` (`chmod 600`) as `GEMINI_API_KEY=...`; the Hub loads it automatically for Gemini runs without logging it.

### 4. Build & Install the iOS App

1. Update the signing placeholders in two files:
   - `ios/project.yml`: replace `YOUR_TEAM_ID` with your Apple Team ID and `com.example.operator*` with your bundle identifier prefix.
   - `ios/Shared/OperatorConfig.swift`: match `appGroupID` (`group.<your-prefix>.operator`) and `keychainService` (`<your-prefix>.operator.auth`).
2. Generate the Xcode project and run on your iPhone:

```bash
cd ../ios
xcodegen generate
open Operator.xcodeproj
```

3. Select your iPhone as the run destination, ensure Automatic Signing is active for **Operator**, **OperatorShare**, and **OperatorWidget**, and hit **Run**.
4. On first launch, enter your Tailscale HTTPS URL and bearer token, then tap **Test & Save Connection**.

### 5. Bind the Action Button (Optional)

On iPhone 15 Pro / 16 Pro / 17 Pro:
**Settings → Action Button → Shortcut → Operator → Ask Operator (Voice)**

One press anywhere opens Operator directly into live speech-to-text dictation.

---

## Agent Setup Guide (For AI Coding Agents)

If you are an autonomous agent (Codex, Claude Code, Antigravity, Gemini CLI, etc.) deploying Operator for a user, follow this deterministic sequence and verify every postcondition:

```bash
# 1. Inspect host environment
python3 --version          # require >= 3.11
which tailscale xcodegen gh codex claude agy gemini || true

# 2. Set up Hub venv & verify unit tests
cd hub
python3 -m venv .venv
.venv/bin/pip install -e ".[dev]"
.venv/bin/pytest -q        # expect: 59 passed

# 3. Configure environment (never commit .env or secrets)
cp -n .env.example .env || true
# Populate OPERATOR_TAILSCALE_URL from `tailscale status --json` Self.DNSName (strip trailing dot)
# Keep OPERATOR_HOST=127.0.0.1 and OPERATOR_PORT=8787
# Optional: set OPERATOR_VAULT_PATH only if the user wants Markdown/Obsidian vault search

# 4. If user uses Gemini CLI and GEMINI_API_KEY is in shell env, persist privately for launchd:
# umask 077 && mkdir -p ~/.config/operator-hub && printf 'GEMINI_API_KEY=%s\n' "$GEMINI_API_KEY" > ~/.config/operator-hub/gemini.env

# 5. Start Hub bound strictly to loopback & verify health + auth boundary
.venv/bin/uvicorn app.main:app --host 127.0.0.1 --port 8787 &
sleep 1
curl -sf http://127.0.0.1:8787/api/health
# Expect: {"status":"ok","version":"1.0.0"}
test "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8787/api/pulse)" = "401"

# 6. Expose tailnet-only via Tailscale Serve
tailscale serve --bg --https=8787 http://127.0.0.1:8787
TOKEN="$(cat ~/.config/operator-hub/token)"
curl -sf -H "Authorization: Bearer $TOKEN" "http://127.0.0.1:8787/api/devices/check"

# 7. Build iOS app with XcodeGen (verify Simulator first if no Team ID yet)
cd ../ios
xcodegen generate
xcodebuild -project Operator.xcodeproj -scheme Operator \
  -configuration Debug -destination "generic/platform=iOS Simulator" \
  CODE_SIGNING_ALLOWED=NO build
```

### Key Implementation Contracts & Gotchas

- **Do NOT replace `HubClient.consumeSSE` with `URLSession.AsyncBytes.lines`:** Swift's `AsyncLineSequence` drops blank lines, which breaks SSE `\n\n` event framing.
- **Edit `ios/project.yml`, never generated `Info.plist` files:** `xcodegen generate` regenerates plists from `info.properties` on all 3 targets.
- **Swift 6 `@MainActor` callbacks:** Non-main OS callbacks (`SFSpeechRecognizer.requestAuthorization`, `AVAudioInputNode.installTap`, `recognitionTask`) live inside the non-isolated `SpeechBridge` enum in `SpeechDictation.swift` to prevent `_dispatch_assert_queue_fail` (`SIGTRAP`).
- **Codex sandbox rules:**
  - `plan` mode uses inline `-c permissions.plan_net.network.enabled=true -c 'permissions.plan_net.filesystem={ "/" = "read" }' -c 'default_permissions="plan_net"'` (read-only filesystem + live network).
  - `execute` mode passes `sandbox_workspace_write.network_access=true` and adds `.git/` as writable (`--add-dir` on `exec`, `sandbox_workspace_write.writable_roots` on `resume`).
- **Optional USB bootstrap pairing (physical iPhone):** You can push a temporary `Documents/pairing.json` (`{"url":"https://...","token":"..."}`) via `xcrun devicectl device copy to`. `OperatorConfig.importBootstrapPairingIfPresent()` stores credentials in Keychain/App Group and immediately deletes `pairing.json`.

---

## Configuration Reference

| Variable | Default | Description |
|---|---|---|
| `OPERATOR_HOST` | `127.0.0.1` | Bind address (keep loopback behind `tailscale serve`). |
| `OPERATOR_PORT` | `8787` | Hub HTTP port. |
| `OPERATOR_TOKEN_FILE` | `~/.config/operator-hub/token` | Auto-generated `0600` bearer token file. |
| `OPERATOR_BEARER_TOKEN` | _(unset)_ | Optional explicit token override (prefer `TOKEN_FILE`). |
| `OPERATOR_TAILSCALE_URL` | `""` | Your tailnet HTTPS URL returned in `/api/pairing` & `/api/pulse`. |
| `OPERATOR_TENSORFOLD_URL` | `http://127.0.0.1:8080` | OpenAI-compatible TensorFold endpoint. |
| `OPERATOR_OLLAMA_URL` | `http://127.0.0.1:11434` | Ollama REST API endpoint (also used for fast commit drafts). |
| `OPERATOR_NOCA_URL` | `""` | Optional NOCA service health probe URL. |
| `OPERATOR_VAULT_PATH` | `""` | Optional Markdown/Obsidian vault directory (`Inbox/` capture + search). |
| `OPERATOR_PROJECT_ROOTS` | `dev,saas,repos` | Comma-separated workspace dirs relative to `$HOME`. |
| `OPERATOR_FAVORITE_REPOS` | `""` | Comma-separated repo names pinned at the top of Project Explorer. |
| `OPERATOR_GITHUB_OWNERS` | `""` | Allowlist for `+ New Project`; auto-detected via `gh` when blank. |
| `OPERATOR_IOS_DEVICE_UDID` | `""` | Optional physical iPhone UDID pin so `devicectl` installs always target your phone. |
| `OPERATOR_APPLE_TEAM_ID` | `""` | Fallback Apple Developer Team ID injected when a project omits `DEVELOPMENT_TEAM` (also required for Ad-Hoc OTA exports). |
| `OPERATOR_APNS_KEY_PATH` | `""` | Optional `.p8` APNs auth key path (leave blank for SSE/local notifications only). |
| `OPERATOR_APNS_KEY_ID` | `""` | Optional Apple APNs Key ID. |
| `OPERATOR_APNS_TEAM_ID` | `""` | Optional Apple Developer Team ID for APNs JWT signing. |
| `OPERATOR_APNS_TOPIC` | `com.example.operator` | App bundle ID used for APNs & Live Activity topics. |
| `OPERATOR_APNS_USE_SANDBOX` | `true` | Route APNs pushes to `api.sandbox.push.apple.com` vs production. |
| `OPERATOR_MODULES_DIR` | `./hub/modules` | Directory scanned for drop-in declarative Hub modules. |
| `OPERATOR_VOICE_MODEL` | `qwen3:4b` | Fast local Ollama model used by `/api/voice/route`. |
| `OPERATOR_VOICE_TIMEOUT_S` | `2.5` | Timeout before falling back to deterministic voice routing rules. |
| `OPERATOR_ALLOWED_ROOTS` | _(derived)_ | Absolute path confinement roots for git/commit/artifact endpoints. |
| `OPERATOR_DB_PATH` | `./data/operator.sqlite` | SQLite WAL database path. |
| `OPERATOR_SCRATCH_DIR` | `./scratch` | Default sandbox workspace for ad-hoc agent runs. |

---

## API Reference

All routes except `GET /api/health` require `Authorization: Bearer <token>`.

| Method & Path | Purpose |
|---|---|
| `GET /api/health` | Public minimal liveness check (`{"status":"ok","version":"1.0.0"}`). |
| `GET /api/devices/check` | Auth test + playbook list. |
| `GET /api/pairing` | Returns configured Hub URL & token (authenticated). |
| `GET /api/pulse` | Host RAM/disk/load/uptime, service probes, CLI agent inventory, repos. |
| `GET /api/usage?refresh=false` | Live Gemini (`agy`) & Codex quota limits (60s cache). |
| `GET /api/models` | Discovers available TensorFold and Ollama models. |
| `POST /api/brain/stream` | SSE local LLM chat streaming with optional vault RAG, URL fetch, vision image. |
| `POST /api/brain/sync` | Synchronous Brain endpoint (used by Siri/AppIntents). |
| `GET /api/threads` · `GET/DELETE /api/threads/{id}` | Brain conversation CRUD. |
| `POST /api/agents/run` | Starts a headless `codex`, `claude`, `agy`, or `gemini` run. |
| `GET /api/agents/threads` · `GET /api/agents/runs` | Lists grouped multi-turn agent chats or individual runs. |
| `GET /api/agents/runs/{id}` · `GET /api/agents/runs/{id}/thread` | Run detail + full multi-turn chain and events. |
| `GET /api/agents/runs/{id}/stream?after_seq=0` | Live SSE event stream for an active run. |
| `POST /api/agents/runs/{id}/followup` | Resumes session with mode/effort override or `reference_run_id`. |
| `POST /api/agents/runs/{id}/stop` | Terminates a running agent process group. |
| `GET /api/agents/runs/{id}/artifacts/{index}` | Authenticated image serving for captured run screenshots. |
| `GET /api/agents/runs/{id}/git` | Git branch, dirty files, and normalized GitHub URL. |
| `POST /api/agents/runs/{id}/commit/draft` | Auto-drafts a lowercase Conventional Commit message. |
| `POST /api/agents/runs/{id}/commit` | Stages all changes, commits, and optionally pushes. |
| `GET /api/agents/runs/{id}/ios` | Detects iOS workspace, schemes, paired iPhone status, and `Apple Distribution` cert availability. |
| `POST /api/agents/runs/{id}/ios/install` | Queues signed build/install (`devicectl` push or Ad-Hoc OTA fallback); rate-limited. |
| `GET /api/ios/builds/{build_id}` | Polls build progress, log tail, and expiring `itms-services://` OTA URL. |
| `GET/HEAD /api/ios/ota/{token}/manifest.plist` · `app.ipa` | Token-gated OTA manifest & `.ipa` (no Bearer header because `itunesstored` can't send one; 192-bit token, 30m TTL, max 6 downloads). |
| `GET/HEAD /api/mobile/ota/{token}/app.apk` | Token-gated expiring Android `.apk` OTA download. |
| `GET /api/agents/runs/{id}/builds` · `GET /api/mobile/builds` · `POST /api/mobile/builds/{id}/reinstall` | Per-workspace 5-build history & 1-tap rollback reinstall. |
| `GET/POST/DELETE /api/agents/runs/{id}/preview` · `/api/preview/{token}` | Expiring live dev-server preview session & reverse proxy. |
| `GET /api/agents/runs/{id}/artifacts/{index}/before` | Baseline screenshot for before/after drag slider comparison. |
| `POST /api/devices/push-token` · `GET /api/notifications/stream` | Register APNs/Live Activity tokens & subscribe to SSE lifecycle stream. |
| `GET /api/approvals` · `POST /api/agents/runs/{id}/approvals` · `POST /api/approvals/{id}/decide` | Interactive Allow/Deny approval gates for risky actions. |
| `GET/DELETE /api/agents/runs/{id}/worktree` · `POST .../worktree/merge` | Inspect, merge, or clean up isolated concurrent `EXEC` Git worktrees. |
| `POST /api/agents/runs/{id}/review` · `POST .../handoff` | Cross-agent diff review & quota-aware session handoff. |
| `GET /api/modules` · `GET /api/modules/{id}` · `POST /api/modules/{id}/actions/{action_id}` | Declarative Hub module discovery, multi-facet queries & actions. |
| `POST /api/voice/route` | Fast local Voice OS intent classifier & immediate safe-action executor. |
| `GET/POST /api/agents/codex/effort` | Reads/updates global `model_reasoning_effort` in `~/.codex/config.toml`. |
| `GET /api/projects` · `POST /api/projects` | Concurrent project tree scan & `+ New Project` scaffold (`gh` optional). |
| `GET /api/vault/search` · `POST /api/vault/capture` | Ranked search & atomic `Inbox/` capture (when `OPERATOR_VAULT_PATH` is set). |
| `GET /api/url/preview` | SSRF-guarded URL metadata & text extraction. |

---

## Security Model

- **Network boundary:** Loopback bind (`127.0.0.1`) + private `tailscale serve` HTTPS. No port forwarding, no public ingress.
- **Auth & headers:** Constant-time `hmac.compare_digest` bearer checks, `12 MB` body cap, `nosniff` / `DENY` / `no-referrer` / `no-store` headers, and per-IP sliding-window rate limiting.
- **Filesystem safety:** `safe_resolve_under` confines git, commit, vault, and artifact endpoints strictly inside configured workspace roots; path traversal in project slugs or filenames raises `400`.
- **SSRF protection:** `/api/url/preview` and Brain URL distillation block private, loopback, link-local, CGNAT (`100.64.0.0/10`), `.ts.net`, credentialed, and non-HTTP(S) URLs, re-validating redirects.
- **Photo library safety:** Strictly read-only `PhotosPicker` import; no delete or write permissions requested.

---

## Troubleshooting

| Symptom | Fix |
|---|---|
| iPhone says **Tailscale Off** | Ensure Tailscale is connected on both iPhone and Mac, and verify `tailscale serve status`. |
| `401 Unauthorized` | Re-copy `~/.config/operator-hub/token` into **Pulse → Connection & Token**. |
| Gemini exits `41` under `launchd` | Add `GEMINI_API_KEY=...` to `~/.config/operator-hub/gemini.env` (`chmod 600`) and restart the Hub. |
| `claude` returns auth error | Run `claude auth login` in a terminal on your Mac. |
| `xcodebuild` complains about missing `NSExtension` | Run `xcodegen generate` from `ios/` so plists regenerate from `project.yml`. |
| Usage limits show unavailable | Gemini quotas require `agy usage --json` logged in; Codex quotas read `~/.codex/sessions/**/*.jsonl`. |

---

## License

Released under the [MIT License](LICENSE).
