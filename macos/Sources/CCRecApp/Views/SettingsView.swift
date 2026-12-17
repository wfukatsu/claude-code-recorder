import AppKit
import CCRecCore
import SwiftUI

struct SettingsView: View {
    @Bindable var store: AppStore

    var body: some View {
        let l = store.l
        TabView(selection: $store.selectedSettingsTab) {
            GeneralSettingsTab(store: store)
                .tabItem { Label(l.t("一般", "General"), systemImage: "gearshape") }
                .tag(SettingsTab.general)
            APIKeySettingsTab(store: store)
                .tabItem { Label(l.t("API キー", "API Keys"), systemImage: "key.fill") }
                .tag(SettingsTab.apiKeys)
            RecordingSettingsTab(store: store)
                .tabItem { Label(l.t("記録", "Recording"), systemImage: "record.circle") }
                .tag(SettingsTab.recording)
            HooksSettingsTab(store: store)
                .tabItem { Label(l.t("フック", "Hooks"), systemImage: "link") }
                .tag(SettingsTab.hooks)
            DatabaseSettingsTab(store: store)
                .tabItem { Label(l.t("データベース", "Database"), systemImage: "cylinder") }
                .tag(SettingsTab.database)
            DataManagementSettingsTab(store: store)
                .tabItem { Label(l.t("データ管理", "Data"), systemImage: "archivebox") }
                .tag(SettingsTab.data)
        }
        .frame(width: 620, height: 520)
        .onAppear {
            store.refreshLocalIndicators()
            store.refreshAPIKeyStatus()
            store.refreshClaudeCLIStatus()
            Task { await store.loadConfig() }
        }
    }
}

// MARK: Tab 2 — Anthropic API Key (Keychain)

private struct APIKeySettingsTab: View {
    @Bindable var store: AppStore
    @State private var apiKeyInput = ""
    @State private var revealKey = false
    @State private var isVerifying = false
    @State private var verifyResult: AnthropicAPIKey.VerifyResult?
    @State private var confirmDelete = false
    @State private var customModelInput = ""

    private var isCustomModel: Bool {
        !AnthropicAPIKey.defaultModels.contains(store.analysisModel)
    }

    var body: some View {
        let l = store.l
        Form {
            Section(l.t("振り返りの実行方式", "Prompt Review Execution Backend")) {
                Picker(l.t("実行方式", "Backend"), selection: $store.coachExecutionMode) {
                    Text(l.t("自動（API キー優先、未設定時は claude -p）", "Auto (API key first, fallback to claude -p)"))
                        .tag(CoachExecutionMode.auto)
                    Text(l.t("Anthropic API キーのみ", "Anthropic API Key only"))
                        .tag(CoachExecutionMode.anthropicAPI)
                    Text(l.t("Claude Code CLI (claude -p)", "Claude Code CLI (claude -p)"))
                        .tag(CoachExecutionMode.claudeCLI)
                }
                .pickerStyle(.radioGroup)

                HStack(spacing: 6) {
                    Image(systemName: store.effectiveCoachBackend == .unavailable ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(store.effectiveCoachBackend == .unavailable ? CCRecTheme.accent : CCRecTheme.good)
                    Text(activeBackendDescription(l))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section(l.t("Anthropic API キー", "Anthropic API Key")) {
                HStack(spacing: 8) {
                    Image(systemName: store.hasAnthropicAPIKey ? "checkmark.shield.fill" : "key.slash")
                        .foregroundStyle(store.hasAnthropicAPIKey ? CCRecTheme.good : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.hasAnthropicAPIKey
                             ? l.t("設定済み（macOS キーチェーンに保存）", "Configured (stored in macOS Keychain)")
                             : l.t("未設定", "Not configured"))
                            .fontWeight(.medium)
                        if let masked = store.anthropicAPIKeyMasked {
                            Text(masked)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if store.hasAnthropicAPIKey {
                        Button(l.t("削除", "Remove"), role: .destructive) {
                            confirmDelete = true
                        }
                    }
                }

                HStack(spacing: 6) {
                    Group {
                        if revealKey {
                            TextField(l.t("sk-ant-api03-… を入力", "Enter sk-ant-api03-…"), text: $apiKeyInput)
                        } else {
                            SecureField(l.t("sk-ant-api03-… を入力", "Enter sk-ant-api03-…"), text: $apiKeyInput)
                        }
                    }
                    .font(.system(.body, design: .monospaced))
                    .textFieldStyle(.roundedBorder)

                    Button {
                        revealKey.toggle()
                    } label: {
                        Image(systemName: revealKey ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(revealKey ? l.t("隠す", "Hide") : l.t("表示", "Show"))
                }

                let trimmedInput = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedInput.isEmpty && !AnthropicAPIKey.hasExpectedPrefix(trimmedInput) {
                    Label(
                        l.t("一般的な Anthropic API キーは \"sk-ant-\" で始まります（プロキシ用キー等の場合はそのまま保存できます）。",
                            "Standard Anthropic API keys start with \"sk-ant-\" (you can still save custom/proxy keys)."),
                        systemImage: "info.circle"
                    )
                    .font(.caption)
                    .foregroundStyle(CCRecTheme.accent)
                }

                HStack(spacing: 10) {
                    Button(l.t("キーチェーンに保存", "Save to Keychain")) {
                        if store.saveAnthropicAPIKey(apiKeyInput) {
                            apiKeyInput = ""
                            revealKey = false
                            verifyResult = nil
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(trimmedInput.isEmpty)

                    Button(isVerifying ? l.t("確認中…", "Verifying…") : l.t("接続テスト", "Test Connection")) {
                        isVerifying = true
                        verifyResult = nil
                        let candidate = trimmedInput.isEmpty ? nil : trimmedInput
                        Task {
                            verifyResult = await store.verifyAnthropicAPIKey(candidate)
                            isVerifying = false
                        }
                    }
                    .disabled(isVerifying || (trimmedInput.isEmpty && !store.hasAnthropicAPIKey))

                    Spacer()
                }

                if let result = verifyResult {
                    verifyStatusView(result, l: l)
                }

                Text(l.t(
                    "API キーは macOS キーチェーン（この端末限定）に暗号化保存され、~/.ccrec のファイルやデータベースには書き込まれません。接続テストおよびアプリ内の分析機能を実行したときのみ Anthropic API へ送信されます。",
                    "Your API key is encrypted in the local macOS Keychain (this device only) and never written to ~/.ccrec or the database. It is sent only when testing the connection or running in-app analysis."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section(l.t("分析・振り返り用モデル", "Analysis & Prompt Coach Model")) {
                Picker(l.t("モデル", "Model"), selection: Binding(
                    get: { isCustomModel ? "__custom__" : store.analysisModel },
                    set: { value in
                        if value == "__custom__" {
                            customModelInput = store.analysisModel
                        } else {
                            store.analysisModel = value
                        }
                    }
                )) {
                    ForEach(AnthropicAPIKey.defaultModels, id: \.self) { model in
                        Text(model).tag(model)
                    }
                    Text(l.t("カスタム…", "Custom…")).tag("__custom__")
                }

                if isCustomModel || !customModelInput.isEmpty {
                    HStack {
                        TextField("claude-…", text: $customModelInput)
                            .font(.system(.caption, design: .monospaced))
                        Button(l.t("適用", "Apply")) {
                            let m = customModelInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !m.isEmpty {
                                store.analysisModel = m
                            }
                        }
                        .disabled(customModelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }

            Section(l.t("Claude Code CLI (claude -p) 設定", "Claude Code CLI (claude -p) Settings")) {
                HStack(spacing: 8) {
                    Image(systemName: store.resolvedClaudeCLIURL != nil ? "terminal.fill" : "exclamationmark.triangle")
                        .foregroundStyle(store.resolvedClaudeCLIURL != nil ? CCRecTheme.good : CCRecTheme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.resolvedClaudeCLIURL != nil
                             ? l.t("claude コマンドを検出しました", "claude CLI detected")
                             : l.t("claude コマンドが見つかりません", "claude CLI not found"))
                            .fontWeight(.medium)
                        Text(store.resolvedClaudeCLIURL?.path ?? l.t("PATH または下のカスタムパスで指定してください", "Install Claude Code or choose its path below"))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(l.t("再検出", "Re-scan")) {
                        store.refreshClaudeCLIStatus()
                    }
                }

                HStack(spacing: 6) {
                    TextField(l.t("空欄で自動検出（例: /opt/homebrew/bin/claude）", "Leave blank to auto-detect (e.g. ~/.local/bin/claude)"), text: $store.claudeCLIPath)
                        .font(.system(.caption, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                    Button(l.t("選択…", "Browse…")) {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = true
                        panel.canChooseDirectories = false
                        panel.showsHiddenFiles = true
                        if panel.runModal() == .OK, let url = panel.url {
                            store.claudeCLIPath = url.path
                        }
                    }
                    if !store.claudeCLIPath.isEmpty {
                        Button(l.t("自動に戻す", "Auto")) {
                            store.claudeCLIPath = ""
                        }
                    }
                }

                Toggle(
                    l.t("claude -p 実行時に --model で上の分析モデルを指定する", "Pass selected analysis model to claude -p via --model"),
                    isOn: $store.claudeCLIPassModel
                )

                Text(l.t(
                    "claude -p は CCREC_DISABLE=1 付きの一時ディレクトリで実行されるため、振り返り処理自体が記録に混ざることはありません。",
                    "claude -p runs with CCREC_DISABLE=1 in an isolated temp directory so coaching runs are never recorded back into ccrec."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            store.refreshAPIKeyStatus()
            store.refreshClaudeCLIStatus()
            if isCustomModel { customModelInput = store.analysisModel }
        }
        .confirmationDialog(
            l.t("保存済みの Anthropic API キーを削除しますか？", "Remove the saved Anthropic API key?"),
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button(l.t("削除する", "Remove"), role: .destructive) {
                store.deleteAnthropicAPIKey()
                verifyResult = nil
            }
            Button(l.t("キャンセル", "Cancel"), role: .cancel) {}
        }
    }

    private func activeBackendDescription(_ l: L10n) -> String {
        switch store.effectiveCoachBackend {
        case .anthropicAPI:
            return l.t("現在の実行先: Anthropic API (\(store.analysisModel))", "Active backend: Anthropic API (\(store.analysisModel))")
        case .claudeCLI(let url):
            return l.t("現在の実行先: claude -p (\(url.path))", "Active backend: claude -p (\(url.path))")
        case .unavailable:
            return l.t("現在の実行先: 未設定（API キーまたは claude コマンドが必要）", "Active backend: Unavailable (configure API key or claude CLI)")
        }
    }

    @ViewBuilder
    private func verifyStatusView(_ result: AnthropicAPIKey.VerifyResult, l: L10n) -> some View {
        switch result {
        case .valid:
            Label(
                l.t("接続成功: 有効な Anthropic API キーです。", "Success: Anthropic API key is valid."),
                systemImage: "checkmark.circle.fill"
            )
            .font(.caption)
            .foregroundStyle(CCRecTheme.good)
        case .unauthorized:
            Label(
                l.t("認証失敗: API キーが無効または権限がありません (401/403)。", "Authentication failed: invalid API key (401/403)."),
                systemImage: "xmark.octagon.fill"
            )
            .font(.caption)
            .foregroundStyle(CCRecTheme.bad)
        case .httpError(let code, let body):
            Label("HTTP \(code): \(body)", systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(CCRecTheme.bad)
        case .networkError(let msg):
            Label(l.t("通信エラー: \(msg)", "Network error: \(msg)"), systemImage: "wifi.exclamationmark")
                .font(.caption)
                .foregroundStyle(CCRecTheme.bad)
        }
    }
}

// MARK: Tab 1 — General

private struct GeneralSettingsTab: View {
    @Bindable var store: AppStore
    @State private var launchAtLogin = false

    var body: some View {
        let l = store.l
        Form {
            Section(l.t("エンジン稼働モード", "Engine Lifecycle")) {
                Picker(l.t("モード", "Mode"), selection: $store.engineMode) {
                    ForEach(EngineMode.allCases) { mode in
                        Text(mode.title(l)).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
                Text(store.engineMode.subtitle(l))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if store.engineMode == .lowMemory {
                    Stepper(
                        l.t("ウィンドウ閉鎖後の自動休止: \(store.idleSleepMinutes) 分", "Auto-sleep after closing window: \(store.idleSleepMinutes) min"),
                        value: $store.idleSleepMinutes,
                        in: 1...60
                    )
                }
            }

            Section(l.t("アプリとセキュリティ", "App & Security")) {
                Toggle(l.t("ログイン時に自動で起動", "Launch at login"), isOn: $launchAtLogin)
                    .onAppear { launchAtLogin = store.launchAtLoginEnabled }
                    .onChange(of: launchAtLogin) { _, newValue in
                        store.setLaunchAtLogin(newValue)
                        launchAtLogin = store.launchAtLoginEnabled
                    }

                Picker(l.t("表示言語", "Language"), selection: $store.language) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }

                Picker(l.t("外観", "Appearance"), selection: $store.appearance) {
                    ForEach(AppAppearance.allCases) { app in
                        Text(app.title(l)).tag(app)
                    }
                }

                Toggle(l.t("閲覧時に Touch ID / パスワードでロック", "Require Touch ID / password to view"), isOn: $store.biometricLockEnabled)
            }

            Section(l.t("コマンドライン (ccrec)", "Command Line (ccrec)")) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.cliInstallStatus.isInstalled
                             ? l.t("インストール済み", "Installed")
                             : l.t("未インストール", "Not installed"))
                        Text(store.cliInstallStatus.installedPath?.path ?? "~/.local/bin/ccrec")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.cliInstallStatus.isInstalled {
                        Button(l.t("解除", "Uninstall"), role: .destructive) {
                            store.uninstallCLISymlink()
                        }
                    } else {
                        Button(l.t("PATH に設置", "Install CLI")) {
                            store.installCLISymlink()
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Tab 2 — Recording (`config.json` & `.ccrec-ignore`)

private struct RecordingSettingsTab: View {
    @Bindable var store: AppStore
    @State private var draft = RecorderConfig()
    @State private var newExclude = ""
    @State private var newLocalMcp = ""

    var body: some View {
        let l = store.l
        Form {
            Section(l.t("記録内容 (config.json)", "Recording Rules (config.json)")) {
                Toggle(l.t("記録を一時停止する (~/.ccrec/paused)", "Pause recording (~/.ccrec/paused)"), isOn: Binding(
                    get: { store.isPaused },
                    set: { _ in store.togglePause() }
                ))
                Toggle(l.t("thinking ブロックを記録する", "Record thinking blocks"), isOn: $draft.recordThinking)
                Toggle(l.t("保存前に認証情報を [REDACTED] に伏せる", "Redact known credentials before saving"), isOn: $draft.redact)
            }

            Section(l.t("除外する種別 (exclude)", "Excluded Kinds (exclude)")) {
                HStack {
                    TextField("context/hook_success", text: $newExclude)
                    Button(l.t("追加", "Add")) {
                        let trimmed = newExclude.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty && !draft.exclude.contains(trimmed) {
                            draft.exclude.append(trimmed)
                            newExclude = ""
                        }
                    }
                }
                if !draft.exclude.contains("context/hook_success") {
                    Button(l.t("プリセット追加: context/hook_success", "Add preset: context/hook_success")) {
                        draft.exclude.append("context/hook_success")
                    }
                    .font(.caption)
                }
                ForEach(draft.exclude, id: \.self) { item in
                    HStack {
                        Text(item).font(.system(.caption, design: .monospaced))
                        Spacer()
                        Button(role: .destructive) {
                            draft.exclude.removeAll { $0 == item }
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                    }
                }
            }

            Section(l.t("ローカル MCP サーバー (外部通信から除外)", "Local MCP Servers (excluded from Network audit)")) {
                HStack {
                    TextField("my-local-mcp", text: $newLocalMcp)
                    Button(l.t("追加", "Add")) {
                        let trimmed = newLocalMcp.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty && !draft.localMcpServers.contains(trimmed) {
                            draft.localMcpServers.append(trimmed)
                            newLocalMcp = ""
                        }
                    }
                }
                ForEach(draft.localMcpServers, id: \.self) { srv in
                    HStack {
                        Text(srv).font(.system(.caption, design: .monospaced))
                        Spacer()
                        Button(role: .destructive) {
                            draft.localMcpServers.removeAll { $0 == srv }
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                    }
                }
            }

            Section(l.t("プロジェクト除外 (.ccrec-ignore)", "Project Opt-Out (.ccrec-ignore)")) {
                Button(l.t("フォルダを選んで .ccrec-ignore を配置…", "Choose folder to place .ccrec-ignore…")) {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    if panel.runModal() == .OK, let dir = panel.url {
                        try? SystemTools.setProjectIgnored(dir, ignored: true)
                        store.noticeMessage = l.t("\(dir.lastPathComponent) に .ccrec-ignore を配置しました。", "Placed .ccrec-ignore in \(dir.lastPathComponent).")
                    }
                }
            }

            HStack {
                Spacer()
                Button(l.t("設定を保存", "Save Settings")) {
                    Task { await store.saveConfig(draft) }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .formStyle(.grouped)
        .onAppear { draft = store.recorderConfig }
        .onChange(of: store.recorderConfig) { _, val in draft = val }
    }
}

// MARK: Tab 3 — Hooks

private struct HooksSettingsTab: View {
    @Bindable var store: AppStore

    var body: some View {
        let l = store.l
        Form {
            Section(l.t("ユーザーフック (~/.claude/settings.json)", "User Hooks (~/.claude/settings.json)")) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(store.hooksInstalled ? l.t("有効", "Installed") : l.t("未導入", "Not installed"))
                            .fontWeight(.semibold)
                            .foregroundStyle(store.hooksInstalled ? CCRecTheme.good : CCRecTheme.bad)
                        Text(store.paths.userSettingsFile.path)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.hooksInstalled {
                        Button(l.t("解除", "Uninstall"), role: .destructive) { store.uninstallHooks() }
                    } else {
                        Button(l.t("導入", "Install")) { store.installHooks() }
                            .buttonStyle(.borderedProminent)
                    }
                }

                if store.hookPathMismatch {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(CCRecTheme.accent)
                        Text(l.t("アプリの移動によりフックのパスが古くなっています。", "Hook path points to an older app location."))
                            .font(.caption)
                        Spacer()
                        Button(l.t("修復", "Repair")) { store.installHooks() }
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(l.t("登録コマンド", "Hook Command")).font(.caption).foregroundStyle(.secondary)
                    Text(HookInstaller.defaultHookCommand(cliExecutable: store.resolveCLIExecutableURL()))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
            }

            Section(l.t("対象イベント", "Events")) {
                Text(HookInstaller.hookEvents.joined(separator: ", "))
                    .font(.system(.caption, design: .monospaced))
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Tab 4 — Database

private struct DatabaseSettingsTab: View {
    @Bindable var store: AppStore
    @State private var isVacuuming = false

    var body: some View {
        let l = store.l
        Form {
            Section("ScalarDB (database.properties)") {
                if let db = store.databaseSummary {
                    LabeledContent(l.t("ストレージ", "Storage"), value: db.storage)
                    LabeledContent(l.t("接続先", "Contact Points")) {
                        Text(db.maskedContactPoints)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    if let size = db.sqliteSizeBytes {
                        LabeledContent(l.t("SQLite サイズ", "SQLite Size"), value: Formatters.bytes(size))
                    }
                }
                HStack {
                    Button(l.t("database.properties を開く", "Open database.properties")) {
                        NSWorkspace.shared.open(store.paths.databaseProperties)
                    }
                    Button(l.t("drivers/ を Finder で開く", "Open drivers/ in Finder")) {
                        NSWorkspace.shared.open(store.paths.driversDir)
                    }
                }
            }

            if store.databaseSummary?.isSQLite == true {
                Section(l.t("メンテナンス", "Maintenance")) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("SQLite VACUUM")
                            Text(l.t("削除後の空き領域を回収してファイルサイズを縮小します。", "Reclaims disk space freed by deleted sessions."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(isVacuuming ? l.t("実行中…", "Running…") : l.t("VACUUM 実行", "Run VACUUM")) {
                            isVacuuming = true
                            Task {
                                _ = await store.runVacuum()
                                isVacuuming = false
                            }
                        }
                        .disabled(isVacuuming)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Tab 5 — Data Management (Import & Age-based Bulk Delete)

private struct DataManagementSettingsTab: View {
    @Bindable var store: AppStore
    @State private var olderThanDays = 90
    @State private var preview: DeleteByAgeResponse?
    @State private var isWorking = false
    @State private var confirmDeleteByAge = false

    var body: some View {
        let l = store.l
        Form {
            Section(l.t("過去のトランスクリプトを取り込む", "Import Existing Transcripts")) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("~/.claude/projects/")
                        Text(l.t("\(store.discoveredTranscriptCount) 件のトランスクリプトを検出", "\(store.discoveredTranscriptCount) transcript(s) found"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(l.t("すべて取り込む", "Import All")) {
                        isWorking = true
                        Task {
                            _ = await store.importPaths([SystemTools.claudeProjectsDirectory(paths: store.paths).path])
                            isWorking = false
                        }
                    }
                    .disabled(isWorking || store.discoveredTranscriptCount == 0)

                    Button(l.t("フォルダ選択…", "Choose…")) {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = true
                        panel.allowsMultipleSelection = true
                        if panel.runModal() == .OK {
                            let paths = panel.urls.map(\.path)
                            isWorking = true
                            Task {
                                _ = await store.importPaths(paths)
                                isWorking = false
                            }
                        }
                    }
                    .disabled(isWorking)
                }
            }

            Section(l.t("データベース パージ（範囲指定）", "Database Purge (Range Selection)")) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l.t("期間・日付範囲・アカウント・プロジェクトを指定してパージ", "Purge by period, date range, account, or project"))
                        Text(l.t("メインウィンドウの「DB パージ」画面でプレビュー確認後に実行できます。", "Preview matching sessions and purge safely in the Database Purge screen."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(l.t("DB パージ画面を開く", "Open Purge Screen")) {
                        store.selectedSection = .purge
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
            }

            Section(l.t("古いセッションを一括削除", "Bulk Delete Old Sessions")) {
                Stepper(
                    l.t("\(olderThanDays) 日以上前のセッションを対象", "Sessions older than \(olderThanDays) days"),
                    value: $olderThanDays,
                    in: 1...3650
                )
                HStack {
                    Button(l.t("対象をプレビュー (Dry-Run)", "Preview (Dry-Run)")) {
                        isWorking = true
                        Task {
                            if let client = try? await store.supervisor.ensureClient() {
                                preview = try? await client.deleteByAge(
                                    olderThanDays: olderThanDays,
                                    accountId: store.selectedAccountId,
                                    dryRun: true
                                )
                            }
                            isWorking = false
                        }
                    }
                    .disabled(isWorking)

                    if let p = preview, p.count > 0 {
                        Button(l.t("\(p.count) 件を削除", "Delete \(p.count) sessions"), role: .destructive) {
                            confirmDeleteByAge = true
                        }
                        .disabled(isWorking)
                    }
                }
                if let p = preview {
                    Text(l.t("該当: \(p.count) 件（基準: \(p.cutoff)）", "Matched: \(p.count) session(s) before \(p.cutoff)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            l.t("古いセッション \(preview?.count ?? 0) 件を削除しますか？", "Delete \(preview?.count ?? 0) old sessions?"),
            isPresented: $confirmDeleteByAge,
            titleVisibility: .visible
        ) {
            Button(l.t("削除する", "Delete"), role: .destructive) {
                isWorking = true
                Task {
                    if let client = try? await store.supervisor.ensureClient() {
                        let res = try? await client.deleteByAge(
                            olderThanDays: olderThanDays,
                            accountId: store.selectedAccountId,
                            dryRun: false
                        )
                        preview = res
                        await store.loadSessions()
                    }
                    isWorking = false
                }
            }
            Button(l.t("キャンセル", "Cancel"), role: .cancel) {}
        }
    }
}
