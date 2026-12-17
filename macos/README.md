# CCRec for macOS

macOS 14+ native application (`CCRec.app`) and native Swift CLI (`ccrec`) for `claude-code-recorder`.
See [docs/macos-app-design.md](../docs/macos-app-design.md) ([日本語](../docs/macos-app-design.ja.md)) for the full design.

## Features

- **Zero external runtime dependencies**: Bundles a minimal ~34 MB custom JRE (`jlink`), AppCDS archive (`ccrec.jsa`), and extracted `libsqlitejdbc.dylib` (Notarization-ready), plus a native Swift `ccrec` CLI/hook binary.
- **Low-Memory Mode (default)**: Sleeps the bundled Java engine automatically after the main window is closed and idle, while the menu bar stays up to date via `summary-cache.json`. Switchable to Always-Resident mode in Settings.
- **Full Web UI parity + native macOS UX**: Menu bar popover, 5-tab session inspector (Conversation with `⌘F` search & native `Edit`/`Write` diff, Network, Usage, Tools, Details), Swift Charts usage dashboard (including hybrid **By Skill** token & cost breakdown), cross-session External Network audit, in-app `prompt-coach` execution (Keychain Anthropic API key with automatic `claude -p` CLI fallback) + trend charts, range-based Database Purge screen with dry-run & SQLite VACUUM, an Extensions screen that sets Claude Code's installed skills, commands, rules, CLAUDE.md files and subagents against their recorded use and can make them from past exchanges, change them, manage plugins and marketplaces, and package them for sharing, a Setup Optimizer screen that proposes changes to that setup with drafts, 3-step onboarding, 6-tab Settings, SSE live updates, optional Touch ID lock, and EN/JA localization.

## Prerequisites (Development)

- macOS 14.0 (Sonoma) or later
- Swift 6 toolchain (Xcode or Command Line Tools)
- Java 17+ and built engine JAR (`npm run build` at repository root)

## Build & Test

```bash
# 1. Build the Java engine JAR (from repository root)
npm run build

# 2. Run Swift unit tests + real Java engine daemon integration tests
swift test --package-path macos

# 3. Build self-contained CCRec.app bundle (arm64 or x86_64)
macos/Scripts/build-app.sh --arch arm64 --out macos/dist

# 4. (Optional) Sign & notarize with Developer ID
CODESIGN_IDENTITY="Developer ID Application: ..." \
APPLE_NOTARY_PROFILE="..." \
macos/Scripts/sign-and-notarize.sh macos/dist/CCRec.app

# 5. Create compressed DMG + ZIP + SHA-256
macos/Scripts/create-dmg.sh --app macos/dist/CCRec.app --arch arm64 --version 1.6.1 --out macos/dist/artifacts
```

> Note: If `xcode-select` points to Command Line Tools instead of Xcode.app, pass Xcode's SwiftUI macro plugin directory when invoking `swift test` directly:
>
> ```bash
> swift test --package-path macos -Xswiftc -plugin-path -Xswiftc /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins
> ```
