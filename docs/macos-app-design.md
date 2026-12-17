# macOS Native App Design (`CCRec.app`)

English | [日本語](macos-app-design.ja.md)

Architecture, engine integration, native CLI, UI/UX, security, and packaging design for the macOS native application (`CCRec.app`) of `claude-code-recorder` (`ccrec`). For the existing CLI and browser UI specifications, see the [reference](reference.md) and [manual](manual.md).

- [1. Overview and Goals](#1-overview-and-goals)
- [2. Confirmed Design Decisions](#2-confirmed-design-decisions)
- [3. Architecture Decision Record (ADR)](#3-architecture-decision-record-adr)
- [4. System Architecture](#4-system-architecture)
- [5. Engine Extensions (`engine/`)](#5-engine-extensions-engine)
- [6. Native Swift CLI (`ccrec`)](#6-native-swift-cli-ccrec)
- [7. macOS UI / UX Design](#7-macos-ui--ux-design)
- [8. Project and Module Layout (Swift 6)](#8-project-and-module-layout-swift-6)
- [9. Security, Privacy, and Entitlements](#9-security-privacy-and-entitlements)
- [10. Build, Packaging, Signing, and Distribution](#10-build-packaging-signing-and-distribution)
- [11. Phased Implementation Roadmap](#11-phased-implementation-roadmap)

---

## 1. Overview and Goals

The current `claude-code-recorder` (v1.4.0) runs as a zero-dependency Node.js CLI/hook launcher, a Java 17 recording engine backed by ScalarDB, and a local HTTP browser UI.
This document defines **`CCRec.app`**, a native macOS application that preserves **100% compatibility with `~/.ccrec` data, ScalarDB multi-database storage, and the `prompt-coach` skill**, while delivering a zero-setup, resident, native macOS experience.

### Problems Solved

| Current Pain Point | Solution in `CCRec.app` |
|---|---|
| Requires pre-installed Node.js 18+ and Java 17+; switching Node via nvm breaks hooks | **Bundles a minimal custom JRE** and replaces Node hooks/CLI with a **native Swift binary** — zero external runtime dependencies |
| Browsing requires manually running `ccrec ui` in a terminal and stopping it with Ctrl-C | Menu bar presence + standard macOS windows for instant browsing and search |
| Recording health and stuck queues are invisible until running `ccrec doctor` | Menu bar status indicator + native macOS notifications on failure or stuck queue |
| Editing `config.json`, `.ccrec-ignore`, `database.properties`, or pausing requires manual edits | Native Settings window (`Cmd+,`) and one-click pause/resume from the menu bar |
| Distribution requires `gh release download` + `npm install -g` | Signed & notarized `.dmg` / Homebrew Cask + Sparkle auto-updates |

---

## 2. Confirmed Design Decisions

| Area | Decision |
|---|---|
| **Minimum OS** | macOS 14.0 (Sonoma) and later |
| **Target Architectures** | Both Apple Silicon (`arm64`) and Intel (`x86_64`) simultaneously (per-architecture DMGs + Homebrew Cask auto-selection) |
| **Distribution** | Direct Distribution (Developer ID Application signing + Apple Notarization + Hardened Runtime, non-sandboxed). Mac App Store is out of scope |
| **Engine Lifecycle Mode** | **Low-memory mode (auto-sleep after idle once main window closes) is the default**, with a setting to switch to **always-resident mode** |
| **Compatibility** | 100% compatible with existing `~/.ccrec` (SQLite / PostgreSQL via ScalarDB, `config.json`, `spool/`, `drivers/`, `prompt-coach/`), `ccrec` CLI, and `prompt-coach` skill |

---

## 3. Architecture Decision Record (ADR)

The central architectural decision is how to handle the recording and storage engine.

### Option Comparison

| Dimension | Option A: SwiftUI UI + Swift CLI + Bundled JRE Engine (Chosen) | Option B: WKWebView Wrapper | Option C: Full Swift Rewrite (Direct SQLite / GRDB) |
|---|---|---|---|
| **ScalarDB / Enterprise DB Compatibility** | Excellent — reuses `ScalarDbRecordStore` (PostgreSQL, DynamoDB, etc. via config swap) | Excellent | Poor — breaks ScalarDB transaction columns & schema compatibility |
| **Single Source of Truth** | Excellent — shares `TranscriptParser`, `Redactor`, `NetworkUse`, `SessionSummary`, `Pricing` | Excellent | Poor — dual maintenance and drift risk |
| **Native macOS Experience** | Excellent — SwiftUI, Swift Charts, MenuBarExtra, fast scrolling, Settings, notifications | Fair — retains web look and feel | Excellent |
| **Node.js / External Java Required** | None (bundled JRE + Swift CLI) | None (with bundled JRE) | None |
| **App Size (DMG / Installed)** | Good — ~55–75 MB / ~110–140 MB | Good — ~55–75 MB | Excellent — ~10–15 MB |
| **Memory (RSS)** | Excellent — ~35–45 MB UI-only when engine sleeps; +80–120 MB while active | Fair — WebContent + JVM ~200 MB+ | Excellent — ~35–50 MB |
| **Hook Latency** | Excellent — ~5–10 ms (native Swift binary) | Excellent — ~5–10 ms | Excellent — ~5–10 ms |

### Rationale: Option A (Swift Front + Bundled Java Core)

The core identity of `claude-code-recorder` is ScalarDB abstraction (local SQLite for individuals, RDBMS/NoSQL for company-wide collection) paired with the battle-tested Java engine. Building the UI, OS integration, and CLI/hook binary natively in Swift while reusing `engine/` inside a bundled minimal JRE preserves full compatibility and eliminates duplication. Defaulting to low-memory mode keeps background footprint minimal while allowing users to opt into always-resident mode for sub-50ms hook ingestion.

---

## 4. System Architecture

```mermaid
flowchart TB
    subgraph Claude["Claude Code"]
        CC["Claude Code Process"]
        JSONL["~/.claude/projects/**/*.jsonl"]
        Settings["~/.claude/settings.json"]
        CC -->|writes| JSONL
        CC -->|reads hooks| Settings
    end

    subgraph Bundle["CCRec.app (Native macOS Application)"]
        direction TB
        App["CCRec (SwiftUI + AppKit)<br/>MenuBarExtra / MainWindow / Settings"]
        CLI["ccrec (Swift Native Binary)<br/>hook / CLI / prompt-coach compatible"]
        Daemon["Bundled Engine (jlink JRE 17 + ccrec-engine.jar)<br/>On-demand sleep (default) / Always-resident (setting)"]
        App <-->|"Loopback HTTP/JSON + SSE<br/>(ephemeral port + Bearer token)"| Daemon
        App -->|spawns & supervises| Daemon
    end

    subgraph Data["~/.ccrec/ (mode 0700)"]
        Spool["spool/*.json, *.done, *.ignored"]
        Lock["ingest.lock"]
        Run["run/daemon.json & summary-cache.json"]
        DB["ccrec.sqlite3<br/>(or PostgreSQL via database.properties)"]
        Conf["config.json / database.properties / paused"]
        Coach["prompt-coach/reports & runs"]
    end

    CC -->|"SessionStart / Stop /<br/>SubagentStop / SessionEnd"| CLI
    CLI -->|"atomic write (~5ms)"| Spool
    CLI -.->|"When engine active: POST /api/ingest"| Daemon
    CLI -.->|"When sleeping / app closed: detached ingest"| Daemon
    Daemon -->|FileLock| Lock
    Daemon -->|read| JSONL
    Daemon -->|ScalarDB| DB
    Daemon <--> Conf
    Daemon <--> Run
    App -->|read reports & cache| Coach
    App -->|read cache / watch| Run
    App -->|install/check hooks| Settings
```

### App Bundle Layout (`CCRec.app`)

```text
CCRec.app/
└── Contents/
    ├── Info.plist
    ├── MacOS/
    │   └── CCRec                        # SwiftUI + AppKit main app
    ├── Frameworks/
    │   └── Sparkle.framework            # Auto-update framework
    └── Resources/
        ├── AppIcon.icns                 # macOS squircle icon derived from icon.svg
        ├── bin/
        │   └── ccrec                    # Native Swift CLI & hook binary (avoids case-insensitive APFS collision)
        ├── engine/
        │   ├── ccrec-engine.jar         # Existing shadowJar (native libs extracted)
        │   ├── ccrec.jsa                # AppCDS shared archive (fast JVM startup)
        │   └── native/
        │       └── libsqlitejdbc.dylib  # Extracted for signing & notarization
        └── runtime/                     # Minimal custom JRE via jlink (~45MB)
            ├── bin/java
            └── lib/...
```

### Recording and Live-Update Sequence

```mermaid
sequenceDiagram
    participant CC as Claude Code
    participant Hook as ccrec hook (Swift)
    participant Spool as ~/.ccrec/spool
    participant Engine as Bundled Engine (Java)
    participant UI as CCRec.app (SwiftUI)

    CC->>Hook: Hook Event (stdin JSON)
    alt paused marker present or .ccrec-ignore
        Hook-->>CC: exit 0 (< 3ms)
    else Normal recording
        Hook->>Spool: atomic write <session>.json
        alt Engine active (run/daemon.json exists & reachable)
            Hook->>Engine: POST /api/ingest?session=<id> (timeout 200ms)
            Hook-->>CC: exit 0 (~8ms)
            Engine->>Engine: Acquire IngestLock -> incremental parse & ScalarDB write (~30ms)
            Engine-->>UI: SSE event: session_updated / queue_changed
            UI->>UI: Immediately refresh session list, detail, and menu bar
        else Engine sleeping or app closed (default low-memory path)
            Hook->>Engine: detached spawn (bundled JRE + AppCDS ingest --session <id>)
            Hook-->>CC: exit 0 (~10ms)
            Engine->>Engine: Acquire IngestLock -> record -> update summary-cache.json
            Engine-->>UI: Darwin Notification (dev.ccrec.ingest.completed)
            UI->>UI: Refresh menu bar summary cache without waking JVM
        end
    end
```

---

## 5. Engine Extensions (`engine/`)

All existing Java classes and tests remain intact. A lightweight `daemon` mode and additional endpoints are added to support the native app safely and with minimal latency.

### 5.1 New `daemon` Command (`dev.ccrec.cli.Main`)

```text
java [JVM options] -cp ccrec-engine.jar:~/.ccrec/drivers/* dev.ccrec.cli.Main daemon --home ~/.ccrec
```

- **Ephemeral port binding**: Binds `127.0.0.1:0` to eliminate port conflicts.
- **Handshake**: Prints a single JSON line to stdout and flushes once ready:
  ```json
  {"port":54321,"token":"<48-hex-chars>","pid":12345,"protocolVersion":1}
  ```
- **Runtime discovery**: Writes `{port, token, pid}` to `~/.ccrec/run/daemon.json` (`mode 0600`) and removes it on clean shutdown/sleep. `ccrec hook` inspects this file to decide between notifying the active engine or spawning a detached ingest.
- **Orphan prevention**: A dedicated thread reads stdin from the parent (`CCRec.app`); on EOF (parent exit or crash), the engine immediately stops the server, closes `RecordStore`, removes `daemon.json`, and exits.
- **Authentication**:
  - Accepts `Authorization: Bearer <token>` using constant-time comparison (`MessageDigest.isEqual`).
  - Retains strict `Host: 127.0.0.1:<port>` validation.
  - Tokens are never placed in URLs, logs, or command-line arguments.
- **Lightweight menu bar cache (`~/.ccrec/run/summary-cache.json`)**:
  - Updated after every `ingest` and write operation with today's session count, tokens, estimated cost, and the 5 most recent session summaries (`mode 0600`).
  - Allows the menu bar popover to render up-to-date stats **without waking the JVM** in low-memory mode.

### 5.2 API Endpoints (Existing + Native App Additions)

All existing `UiServer` endpoints (`/api/accounts`, `/api/sessions`, `/api/sessions/{id}`, `/api/sessions/{id}/records`, `/api/sessions/{id}/network`, `/api/sessions/{id}/export.md`, `/api/content/{hash}`, `/api/status`, `/api/sessions/delete`) are reused directly, plus:

| Method & Path | Purpose | Notes |
|---|---|---|
| `GET /api/health` | Health check, heap usage, uptime | Used by `EngineSupervisor` |
| `GET /api/events` | **Server-Sent Events (SSE)** | Streams `ingest_started`, `ingest_finished`, `session_updated`, `session_deleted`, `queue_changed`, `error` |
| `POST /api/ingest` | Trigger immediate queue ingestion | `{ "sessionId": "..." }` (optional). Serialized & debounced on a single worker thread |
| `POST /api/import` | Import existing transcripts | `{ "paths": ["..."] }`. Reports progress via SSE or JSON response |
| `POST /api/sessions/delete-by-age` | Retention-based bulk deletion | `{ "olderThanDays": 90, "before": "...", "accountId": "...", "dryRun": true }` |
| `POST /api/database/purge` | Scoped database purge | `scope` (`older_than` / `date_range` / `all`), `from`/`to`, `accountId` (`*` for all), `projectPath`, `vacuum`, `dryRun` |
| `GET /api/config` / `PUT /api/config` | Read / atomically update `~/.ccrec/config.json` | Preserves `0600` permissions and validates schema |
| `POST /api/maintenance/vacuum` | Run SQLite `VACUUM` | Acquires `IngestLock`; returns `400` for non-SQLite backends |
| `GET /api/network/summary` | Cross-session external communication summary | Powers the global audit view (`account`, `days`) |
| `GET /api/usage/by-skill` | Token usage and estimated USD cost by skill | Hybrid attribution (`attributionSkill` + inferred `Skill` tool/slash command fallback; `account`, `days`, `inferred=1\|0`) |
| `GET /api/extensions` | Installed skills, commands, rules, CLAUDE.md files and subagents with their state | Read from Claude Code's folders at each request, kept in memory only; nothing of this Mac for another account (`account`) |
| `GET /api/extensions/usage` | Recorded use of each of them, and items only the recordings have | Reads every session of the period, so it comes after the list; the client waits up to 300 s (`account`, `days`) |
| `GET /api/extensions/detail` | One item with its text | Takes the `id` of a listed item, never a path |
| `POST /api/coach/analyze` | Quantitative `prompt-coach` analysis JSON | Read-only session analysis with secret masking and baseline comparison for in-app review execution |
| `POST /api/optimize/analyze` | Recordings compared with the Claude Code setup: candidates with evidence and drafts | Read-only, masked; reads every session of the period, so the client waits up to 300 s. [What it returns](reference.md#the-setup-optimizer) |

### 5.3 JVM Tuning and Lifecycle Modes

- **JVM flags**:
  ```text
  -Xms24m -Xmx512m
  -XX:+UseSerialGC
  -XX:SharedArchiveFile=<Bundle>/Resources/engine/ccrec.jsa
  -Dorg.sqlite.lib.path=<Bundle>/Resources/engine/native
  -Djava.awt.headless=true
  ```
  - 512 MB is a ceiling, not what is in use: totals over all sessions hold one whole session at a time, and a session can have tens of thousands of records.
  - `SerialGC` minimizes thread and RSS overhead for small heaps.
  - `AppCDS` brings on-demand startup time down to **~300–500 ms**.
  - `java.awt.headless=true` prevents the JVM from spawning a Dock icon.
- **Lifecycle modes (configurable in Settings)**:
  - **Low-Memory Mode (Default)**:
    - Engine runs while the main window is open.
    - Automatically shuts down gracefully after **10 minutes** (configurable) of idle time once the main window is closed (engine RSS = 0 MB).
    - While sleeping, `ccrec hook` spawns a fast detached ingest using the bundled JRE + AppCDS, updates `summary-cache.json`, and posts a Darwin Notification.
    - Reopening the main window transparently starts the engine in under 0.5 s.
  - **Always-Resident Mode (Opt-in)**:
    - Keeps the engine running while the app resides in the menu bar (RSS ~80–120 MB).
    - Hook ingestion completes in ~30 ms with zero JVM cold start and instant SSE updates.
- **Crash supervision**: `EngineSupervisor` (Swift Actor) restarts unexpected exits with exponential backoff (1s → 2s → 5s; surfaces an error notification after 3 consecutive failures).

---

## 6. Native Swift CLI (`ccrec`)

The zero-dependency Node.js launcher (`src/*.js`) is ported to a single native Swift executable at `CCRec.app/Contents/Resources/bin/ccrec`.

### 6.1 Full CLI Compatibility

Retains every command from `bin/ccrec.js` (`init`, `install-hooks`, `uninstall-hooks`, `doctor`, `whoami`, `hook`, `import`, `ingest`, `sessions`, `show`, `summary`, `usage`, `export`, `delete`, `ui`, `version`, `help`).

- **`prompt-coach` compatibility**: Settings offers one-click symlink installation to `/usr/local/bin/ccrec` (or `~/.local/bin/ccrec`) so the existing `skills/prompt-coach` scripts work unmodified.
- **Hook entry format**:
  ```json
  { "type": "command", "command": "\"/Applications/CCRec.app/Contents/Resources/bin/ccrec\" hook", "timeout": 10 }
  ```
  Matches the existing `install.js` regex `/ccrec(\.js)?"? hook$/`, ensuring seamless migration from and cleanup of legacy Node-based hooks.
- **Relocation self-healing**: If the user moves `CCRec.app` (e.g., from `~/Downloads` to `/Applications`), the app detects stale hook paths in `~/.claude/settings.json` on launch and offers one-click repair.

### 6.2 Pause Marker

In addition to `CCREC_DISABLE=1`, if `~/.ccrec/paused` exists, `ccrec hook` exits `0` immediately. This enables instant global pause/resume from the menu bar across all active Claude Code sessions. The file holds the time the pause began; resuming appends the interval to `~/.ccrec/pauses.log`, and the engine leaves out transcript lines written during one, so a session that goes on after the pause does not bring it in. The hook of the npm `ccrec` honours the same file.

---

## 7. macOS UI / UX Design

### 7.1 Platform and Design System

- **Minimum OS**: macOS 14.0 (Sonoma) (`@Observable`, `NavigationSplitView`, `MenuBarExtra`, `Swift Charts`, `SMAppService`).
- **Color Palette**: Adapts the existing **Warm Charcoal & Paper + Terracotta Accent** palette from `app.css` into macOS adaptive color assets paired with native materials and SF Symbols:
  - Canvas: `#fbfaf8` (Light) / `#181715` (Dark)
  - Surface: `#ffffff` / `#201f1c`
  - Accent (record light & prompts): `#b4532a` / `#e08a5f`
  - Response: `#2f7d4f` / `#6fbf8c`
  - Error / Diff Removed: `#b3261e` / `#f08a80`
  - Command / Info: `#2f6f8f` / `#7fb6d3`
- **Typography**: System UI font (`SF Pro` / `Hiragino Sans`) for prose; `SF Mono` + `.monospacedDigit()` for code, token counts, timestamps, and IDs.
- **Localization**: Full **English / Japanese** support via `Localizable.xcstrings` (follows system locale with in-app override).
- **Iconography**: macOS squircle `AppIcon` derived from `icon.svg` (`>` prompt + record lamp), plus monochrome template menu bar icon with colored status dot.

### 7.2 Menu Bar Extra (`MenuBarExtra`)

```text
┌──────────────────────────────────────────┐
│ ● Recording (Claude Code hooks active)[⏸]│
├──────────────────────────────────────────┤
│ Today         $4.28  ·  128K out  ·  6   │
├──────────────────────────────────────────┤
│ Recent Sessions                          │
│  Fix order list pagination       2m ago  │
│  web-shop (main) · Opus 4.5             │
│  Implement webhook retries       1h ago  │
│  api-server (feat/retry) · Sonnet 4.5   │
│  ... (up to 5)                           │
├──────────────────────────────────────────┤
│ ↻ Ingest Now                 Waiting: 0  │
│ ↗ Open Main Window                  ⌘0   │
│ ⚙ Settings…                         ⌘,   │
│ Quit                                ⌘Q   │
└──────────────────────────────────────────┘
```

- **Status states**: Idle (monochrome), ingesting (pulsing orange lamp), paused (slashed gray), alert (red badge + actionable warning banner).
- **Zero-wake rendering**: In low-memory mode, reads `summary-cache.json` and `spool/` metadata without starting the JVM.

### 7.3 Main Window (`NavigationSplitView`)

```text
┌──────────────┬─────────────────────────────────────────────────────────┐
│ Sidebar      │ Toolbar: [Search ⌘K] [Period ▾] [Project ▾] [Refresh]   │
│              ├─────────────────────────────────────────────────────────┤
│ Navigation   │                                                         │
│ ▸ Sessions   │  Main Content Area                                      │
│ ▸ Usage      │  - Sessions: Sortable Table ⇄ Detail (5 tabs)           │
│ ▸ Network    │  - Usage: Swift Charts + Model / Project breakdowns     │
│ ▸ Coach      │  - Network: Cross-session outbound destination audit    │
│ ▸ DB Purge   │  - Coach: prompt-coach reports & trend charts           │
│ ▸ Status     │  - Database Purge: Range selection with a dry run       │
│ ▸ Extensions │  - Status: Doctor checks + Queue + Live ingest log      │
│ ▸ Optimizer  │  - Extensions: Sortable Table ⇄ Detail                  │
│              │  - Optimizer: setup-optimizer reports & drafts          │
│ ──────────── │                                                         │
│ Account ▾    │                                                         │
│ [alice@...]  │                                                         │
└──────────────┴─────────────────────────────────────────────────────────┘
```

1. **Sessions (List & Detail)**:
   - Filter by period (7/30/90d/All), project, model, and title search. Summary bar at top. Multi-select deletion (up to 50 sessions, with confirmation sheet) and context menu (Export Markdown, Copy Session ID, Reveal Project in Finder, Delete).
   - Detail view with KPI header and 5 tabs matching the web UI: **Conversation** (virtualized lazy scrolling, sort order, kind filter chips with counts, agent filter, `Cmd+F` in-session search, color-coded left borders, Markdown + raw toggle, lazy full-content loading, native `Edit`/`Write` diff viewer, `Bash`/MCP inspectors, `↗ host` badges), **Network**, **Usage**, **Tools**, and **Details**.
2. **Usage Dashboard**:
   - Interactive **Swift Charts** stacked bar chart by day and model with hover tooltips.
   - Metric switcher (Output tokens / Input tokens / Est. Cost / API Messages), Model / Project breakdown tables, and a **By Skill** chart + table combining explicit `attributionSkill` with optional turn-level inference from `Skill` tool calls and slash commands.
3. **External Network (Cross-Session Audit)**:
   - Aggregates outbound hosts and MCP servers across all sessions in the selected period, with direct drill-down into matching sessions.
4. **Prompt Coach (In-App Execution & Viewer)**:
   - Runs prompt reviews directly inside the app via `POST /api/coach/analyze` + the user's Keychain Anthropic API key & selected model, saving `prompt-review-*.md` and `runs/*.json` (`0600`) in full compatibility with the Claude Code `prompt-coach` skill (also launchable from any session's detail header).
   - Renders saved reports natively, plots finding trends from `runs/*.json`, and retains a `/ccrec:prompt-coach` CLI command copier.
5. **Database Purge (Range Selection)**:
   - Flexible purge by time range (older than N days, inclusive date range `from`–`to`, or all time), account (all or specific), and project path, with mandatory dry-run session preview and optional post-purge SQLite `VACUUM`.
6. **Status & Diagnostics (Doctor)**:
   - Live health checklist matching `ccrec doctor` with one-click repair buttons (Install Hooks, Ingest Now, Reveal Bad Queue, Install CLI).
   - Active hook spool table and trailing 60-line ingest log viewer.
7. **Extensions**:
   - Lists Claude Code's skills, commands, rules, CLAUDE.md files and subagents with three separate states: installed, enabled, used. What is enabled and has no recorded use comes first. Search, filters and column sorting.
   - The list appears first and the usage follows. The detail pane shows the text, the reason for the state, the use, and the sessions, which open on a click. [What the states mean](reference.md#extensions-of-claude-code).
   - Every change goes through a confirmation with the target, the scope, and the command or the difference in the settings. Plugins are changed only with `claude plugin … --json`, a project's in that project's folder, and never with `-y`.
   - In a settings file only the one value is replaced in the text, so that order and layout stay. A copy is kept, links and modes are preserved, and nothing is written when the file is not valid JSON or changed after the confirmation. Automatic updates are set in `extraKnownMarketplaces` when the marketplace is declared there, otherwise in `known_marketplaces.json`.
   - Personal and project skills, commands, subagents and rules can be made, edited, copied, moved and put into the Trash, only where Claude Code reads them.
   - Making starts from a candidate of `/api/optimize/analyze` or from the person's request (`about`). The model's answer opens as a draft in the editor, and the person saves it.
   - A package is a marketplace folder with its plugins, and a ZIP. Lines that look like secrets, home paths and email addresses are shown and have to be confirmed.
8. **Setup Optimizer**:
   - Runs for all sessions, a project or a session, over a period and a category, with the same backend, key and model as Prompt Coach. Reports and runs are the same files as the `setup-optimizer` skill's (`0600`), so each goes on from the other's runs.
   - Markdown preview and raw text, copying, and deletion of reports. A draft is saved after a confirmation, only to a file of Claude Code's setup, since its path comes from a model, and never over a file that exists.

### 7.4 Settings Window (`Settings` / `Cmd+,`)

| Tab | Controls |
|---|---|
| **General** | Launch at login (`SMAppService.mainApp`), menu bar mode, Dock visibility, **Engine Mode (Low-Memory [default] / Always-Resident + idle timeout)**, language (System / English / Japanese), appearance, Touch ID lock, `ccrec` CLI PATH symlink |
| **API Keys** | Review execution backend (Auto [API key first, fallback to `claude -p`] / Anthropic API only / `claude -p`), Anthropic API key entry/masked display/removal (macOS Keychain, `ThisDeviceOnly`), zero-token connection test (`GET /v1/models`), model selector, and `claude` CLI path / `--model` toggle |
| **Recording** | `recordThinking`, `redact`, `exclude` (presets such as `context/hook_success` + custom entries), `localMcpServers`, project `.ccrec-ignore` manager |
| **Hooks** | Install/uninstall `~/.claude/settings.json` hooks with diff preview, restore `.ccrec-bak`, project-level hooks |
| **Database** | Masked `database.properties` summary, SQLite size + **Run VACUUM**, open `~/.ccrec/drivers/` in Finder, PostgreSQL switch template + connection test |
| **Data** | Import wizard for `~/.claude/projects/`, age-based bulk deletion (`--older-than` / `--before`) with dry-run preview |

### 7.5 First-Run Onboarding (3 Steps)

1. **Welcome & Environment**: Automatically initializes `~/.ccrec` (`0700`) or detects existing data and Claude Code installation.
2. **Enable Recording**: Shows exact diff for `~/.claude/settings.json` and installs native hooks in one click (migrating legacy Node hooks cleanly).
3. **Import History & CLI**: Detects existing transcripts in `~/.claude/projects/` for one-click import and optionally installs the `ccrec` CLI symlink.

### 7.6 Keyboard Shortcuts

| Shortcut | Action |
|---|---|
| `⌘0` | Open the main window, or bring it to the front |
| `⌘K` | Focus session search |
| `⌘F` | Find within open session |
| `⌘1` – `⌘8` | Switch sidebar section (Sessions / Usage / Network / Coach / Database Purge / Status / Extensions / Setup Optimizer) |
| `⌘R` | Refresh view / inspect queue |
| `⇧⌘E` | Export selected session as Markdown |
| `⌘⌫` | Delete selected session(s) (with confirmation) |
| `⌘,` | Open Settings |
| `Space` | Expand / collapse focused tool row |

---

## 8. Project and Module Layout (Swift 6)

Organized inside the existing monorepo under `macos/`:

```text
claude-code-recorder/
├── engine/                       # Existing Java engine (daemon mode + API additions)
├── src/                          # Existing Node.js CLI (kept for Linux / npm users)
├── skills/prompt-coach/          # Existing Claude Code skill
├── skills/setup-optimizer/       # Claude Code skill behind the Setup Optimizer screen
└── macos/                        # Native macOS app project
    ├── Package.swift             # SwiftPM (Swift 6 Strict Concurrency)
    ├── project.yml               # XcodeGen (CCRec.app bundle generation)
    ├── Scripts/
    │   ├── build-runtime.sh      # jlink JRE + AppCDS + sqlite-jdbc extraction (arm64 & x86_64)
    │   ├── sign-and-notarize.sh  # Bottom-up codesign & notarytool submission
    │   └── create-dmg.sh         # DMG packaging & Sparkle appcast generation
    ├── Sources/
    │   ├── CCRecCore/            # Shared core library (App + CLI)
    │   │   ├── Paths.swift
    │   │   ├── Identity.swift
    │   │   ├── HookInstaller.swift
    │   │   ├── SpoolQueue.swift
    │   │   ├── EngineClient.swift     # Actor: HTTP/JSON + SSE client
    │   │   ├── SummaryCache.swift     # Low-memory menu bar cache reader
    │   │   ├── Models/
    │   │   └── PromptCoachStore.swift
    │   ├── CCRecCLI/             # Executable target: ccrec
    │   │   ├── main.swift
    │   │   ├── HookCommand.swift
    │   │   └── DoctorCommand.swift
    │   └── CCRecApp/             # Executable target: CCRec.app
    │       ├── CCRecApp.swift
    │       ├── Engine/
    │       │   └── EngineSupervisor.swift # Actor: start, idle sleep, monitor, restart
    │       ├── State/
    │       │   └── AppStore.swift
    │       ├── Views/
    │       │   ├── MenuBar/
    │       │   ├── Sessions/
    │       │   ├── Usage/
    │       │   ├── Audit/
    │       │   ├── PromptCoach/
    │       │   ├── Status/
    │       │   ├── Settings/
    │       │   └── Onboarding/
    │       └── Resources/
    │           ├── Assets.xcassets
    │           └── Localizable.xcstrings
    └── Tests/
        ├── CCRecCoreTests/
        └── CCRecCLITests/
```

---

## 9. Security, Privacy, and Entitlements

### 9.1 Hardened Runtime and Entitlements

Because the app requires transparent access to `~/.claude/`, `~/.ccrec/`, project `.ccrec-ignore` files, and the bundled JRE, App Sandbox is disabled. Hardened Runtime, Developer ID signing, and Apple Notarization are strictly enforced.

- **`CCRec.app` (`CCRec`) and `ccrec` (Swift binaries)**:
  - Hardened Runtime enabled; **no** JIT entitlements.
- **Bundled JRE (`runtime/bin/java` and JVM libraries)**:
  - `com.apple.security.cs.allow-jit = true`
  - `com.apple.security.cs.allow-unsigned-executable-memory = true`
  - `com.apple.security.cs.disable-library-validation = true` (allows loading user-supplied JDBC drivers from `~/.ccrec/drivers/`)

### 9.2 Data Protection

1. **No browser attack surface**: Eliminates CSRF, XSS, DNS rebinding, and URL token leakage inherent to browser-hosted UIs.
2. **Local IPC protection**: Loopback ephemeral port + `Authorization: Bearer <256-bit token>`. `~/.ccrec/run/daemon.json` is `0600`. An `EngineTransport` Swift protocol keeps a future switch to Unix Domain Sockets (`~/.ccrec/run/engine.sock`, `0600`) localized.
3. **Filesystem permissions**: `~/.ccrec` is `0700`; config, DB, spool, cache, and reports are `0600`.
4. **Optional biometric lock**: `LAContext` (Touch ID / Apple Watch / macOS password) lock for viewing recordings.
5. **Zero telemetry**: No analytics or external reporting (Sparkle update checks can be opted out).

---

## 10. Build, Packaging, Signing, and Distribution

### 10.1 Minimal JRE and `sqlite-jdbc` Extraction (Notarization Requirement)

`sqlite-jdbc` embeds an unsigned `libsqlitejdbc.dylib` inside `ccrec-engine.jar`. Apple's `notarytool` inspects Mach-O binaries recursively inside JARs and rejects unsigned libraries. `macos/Scripts/build-runtime.sh` automates:

1. **Custom JRE**: Runs `jdeps --multi-release 17 --print-module-deps` and `jlink --strip-debug --no-man-pages --no-header-files --compress=zip-6` to create a ~45 MB per-architecture JRE.
2. **Native library extraction**: Extracts the target architecture's `libsqlitejdbc.dylib` (`arm64` or `x86_64`) into `Resources/engine/native/`, strips all native binaries from the bundled JAR, and launches Java with `-Dorg.sqlite.lib.path=...`.
3. **AppCDS archive**: Runs `java -Xshare:dump` on the target architecture to produce `ccrec.jsa`.
4. **Bottom-up signing** (never `codesign --deep`), with hardened runtime and secure timestamps:
   1. `Resources/engine/native/*.dylib`
   2. `Resources/runtime/lib/**/*.dylib` and `runtime/lib/jspawnhelper`
   3. `Resources/runtime/bin/java` (with JRE entitlements)
   4. `Frameworks/Sparkle.framework` (including XPC services & Updater)
   5. `Resources/bin/ccrec`
   6. `CCRec.app`
5. **Notarize & staple**: `xcrun notarytool submit --wait` → `xcrun stapler staple CCRec.app` → create, sign, notarize, and staple the DMG.

### 10.2 Simultaneous `arm64` & `x86_64` Builds and Channels

To avoid doubling bundle size with dual-architecture JREs, separate per-architecture artifacts are built and released together:

- **Artifacts**:
  - `CCRec-<version>-arm64.dmg` / `.zip` (Apple Silicon)
  - `CCRec-<version>-x86_64.dmg` / `.zip` (Intel)
- **CI integration (`.github/workflows/release.yml`)**: Adds an `arm64` / `x86_64` build, sign, and notarize matrix alongside the existing `npm pack` release job, attaching all artifacts to the same GitHub Release.
- **Homebrew Cask**: Uses `on_arm` / `on_intel` stanzas for automatic architecture selection (`brew install --cask wfukatsu/tap/ccrec`).
- **Sparkle 2**: Publishes an EdDSA-signed `appcast.xml` with per-architecture enclosures tied to GitHub Releases.

---

## 11. Phased Implementation Roadmap

```mermaid
flowchart LR
    P1["Phase 1: Core & MVP<br/>- engine daemon mode<br/>- Swift CLI (ccrec)<br/>- Sessions list & detail<br/>- Menu bar & low-memory sleep"]
    P2["Phase 2: Feature Parity<br/>- Network tab<br/>- Usage (Swift Charts)<br/>- Status / Doctor<br/>- Markdown export & delete<br/>- Settings window"]
    P3["Phase 3: Native Enhancements<br/>- Onboarding flow<br/>- Live SSE updates<br/>- prompt-coach integration<br/>- Cross-session network audit<br/>- In-session search & Diff<br/>- Touch ID lock"]
    P4["Phase 4: Distribution<br/>- jlink + AppCDS tuning<br/>- arm64 & x86_64 CI builds<br/>- Signing & Notarization<br/>- DMG / Homebrew Cask<br/>- Sparkle auto-updates"]
    P1 --> P2 --> P3 --> P4
```

### Exit Criteria

- **Phase 1 (Core & MVP)**:
  - `engine/` supports `daemon`, Bearer auth, `POST /api/ingest`, and `summary-cache.json` with passing Java tests.
  - `CCRecCore` and `CCRecCLI` pass parity tests (hook, `.ccrec-ignore`, `paused`, doctor, identity).
  - `CCRec.app` starts and idle-sleeps the bundled engine on demand, renders session list/detail, and provides the menu bar popover.
- **Phase 2 (Full Web UI Parity)**:
  - Swift Charts usage dashboard, Network tab, Tools/Details tabs, Status/Doctor view, Markdown export, single/bulk delete, 5-tab Settings window (including Low-Memory vs Always-Resident toggle), and EN/JA localization.
- **Phase 3 (Native Enhancements)**:
  - Live SSE updates, 3-step onboarding, `prompt-coach` report viewer and trend charts, cross-session network audit, native `Edit`/`Write` diff view, `Cmd+F` search, failure notifications, and Touch ID lock.
- **Phase 4 (Distribution & Release Automation)**:
  - End-to-end verified `arm64` & `x86_64` `build-runtime.sh`, Developer ID signing & Apple Notarization, `.github/workflows/release.yml` integration, Homebrew Cask, and Sparkle updates.
