import AppKit
import CCRecCore
import SwiftUI

struct SessionsWorkspaceView: View {
    @Bindable var store: AppStore

    var body: some View {
        HSplitView {
            SessionListPane(store: store)
                .frame(minWidth: 290, idealWidth: 340, maxWidth: 460)
            SessionDetailPane(store: store)
                .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Left Pane: Session List + Multi-Select Bulk Delete

private struct SessionListPane: View {
    @Bindable var store: AppStore
    @FocusState private var searchFocused: Bool
    @State private var confirmBulkDelete = false

    var body: some View {
        let l = store.l
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(l.t("タイトル・プロジェクトで検索 (⌘K)", "Search title or project (⌘K)"), text: $store.searchText)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                    if !store.searchText.isEmpty {
                        Button { store.searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(CCRecTheme.codeBg, in: RoundedRectangle(cornerRadius: 7))

                HStack(spacing: 6) {
                    Picker(l.t("期間", "Period"), selection: $store.periodFilter) {
                        ForEach(PeriodFilter.allCases) { period in
                            Text(period.label(l)).tag(period)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)

                    Picker(l.t("プロジェクト", "Project"), selection: $store.selectedProject) {
                        Text(l.t("すべて", "All projects")).tag("")
                        ForEach(store.availableProjects, id: \.self) { proj in
                            Text(proj).tag(proj)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)

                    Button {
                        store.isMultiSelectMode.toggle()
                        if !store.isMultiSelectMode {
                            store.multiSelectedSessionIds.removeAll()
                        }
                    } label: {
                        Image(systemName: store.isMultiSelectMode ? "checklist.checked" : "checklist")
                    }
                    .buttonStyle(.bordered)
                    .help(l.t("複数選択して削除", "Multi-select to delete"))
                }

                // Bulk delete bar when items selected
                if store.isMultiSelectMode {
                    HStack {
                        Text(l.t("\(store.multiSelectedSessionIds.count) 件選択中", "\(store.multiSelectedSessionIds.count) selected"))
                            .font(.caption)
                        Spacer()
                        if !store.multiSelectedSessionIds.isEmpty {
                            Button(l.t("選択解除", "Clear")) {
                                store.multiSelectedSessionIds.removeAll()
                            }
                            .font(.caption)
                            .buttonStyle(.borderless)
                            Button(l.t("削除", "Delete"), role: .destructive) {
                                confirmBulkDelete = true
                            }
                            .font(.caption)
                            .buttonStyle(.borderedProminent)
                            .tint(CCRecTheme.bad)
                        }
                    }
                    .padding(.vertical, 2)
                }

                // Totals strip
                let listed = store.filteredSessions
                let totalOut = listed.reduce(Int64(0)) { $0 + ($1.usage?.outputTokens ?? 0) }
                let totalCost = listed.compactMap { $0.costUsd ?? $0.estCostUsd }.reduce(0, +)
                HStack {
                    Text(l.t("\(listed.count) 件", "\(listed.count) sessions"))
                    Spacer()
                    Text("\(Formatters.tokens(totalOut)) out")
                    Text("·")
                    Text(Formatters.usd(totalCost > 0 ? totalCost : nil))
                }
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
            .padding(10)

            Divider()

            if store.isLoadingSessions && store.sessions.isEmpty {
                Spacer()
                ProgressView(l.t("読み込み中…", "Loading…"))
                Spacer()
            } else if store.filteredSessions.isEmpty {
                Spacer()
                ContentUnavailableView(
                    l.t("セッションがありません", "No Sessions"),
                    systemImage: "tray",
                    description: Text(store.sessions.isEmpty
                        ? l.t("Claude Code を使うか「今すぐ取り込む」を実行してください。", "Use Claude Code or click Ingest Now.")
                        : l.t("絞り込み条件に一致するセッションがありません。", "No sessions match the current filters."))
                )
                Spacer()
            } else {
                List(store.filteredSessions, selection: Binding(
                    get: { store.selectedSessionId },
                    set: { newId in
                        if let newId { store.selectSession(newId) }
                    }
                )) { session in
                    HStack(spacing: 8) {
                        if store.isMultiSelectMode {
                            let isChecked = store.multiSelectedSessionIds.contains(session.sessionId)
                            Button {
                                if isChecked {
                                    store.multiSelectedSessionIds.remove(session.sessionId)
                                } else if store.multiSelectedSessionIds.count < 50 {
                                    store.multiSelectedSessionIds.insert(session.sessionId)
                                }
                            } label: {
                                Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(isChecked ? CCRecTheme.accent : .secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        SessionRowView(session: session, l: l)
                    }
                    .tag(session.sessionId)
                    .contextMenu {
                        Button(l.t("Markdown で書き出す…", "Export Markdown…")) {
                            Task { await store.exportMarkdown(sessionId: session.sessionId, title: session.displayTitle) }
                        }
                        Button(l.t("セッション ID をコピー", "Copy Session ID")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(session.sessionId, forType: .string)
                        }
                        if let proj = session.projectPath, !proj.isEmpty {
                            Button(l.t("Finder でプロジェクトを開く", "Reveal Project in Finder")) {
                                NSWorkspace.shared.open(URL(fileURLWithPath: proj))
                            }
                        }
                        Divider()
                        Button(l.t("削除", "Delete"), role: .destructive) {
                            Task { await store.deleteSession(session.sessionId) }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .background(CCRecTheme.surface)
        .onChange(of: store.focusSearchTrigger) { _, _ in
            searchFocused = true
        }
        .confirmationDialog(
            l.t("選択した \(store.multiSelectedSessionIds.count) 件を削除しますか？", "Delete \(store.multiSelectedSessionIds.count) selected sessions?"),
            isPresented: $confirmBulkDelete,
            titleVisibility: .visible
        ) {
            Button(l.t("削除する", "Delete"), role: .destructive) {
                let ids = Array(store.multiSelectedSessionIds)
                Task { await store.deleteSessions(ids) }
            }
            Button(l.t("キャンセル", "Cancel"), role: .cancel) {}
        } message: {
            Text(l.t("記録、使用量、ほかのセッションが使っていない本文を削除します。元に戻せません。", "Deletes recordings, usage, and unshared content. Cannot be undone."))
        }
    }
}

private struct SessionRowView: View {
    let session: SessionItem
    let l: L10n

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(session.displayTitle)
                    .font(.body)
                    .fontWeight(.medium)
                    .lineLimit(1)
                Spacer()
                Text(Formatters.relativeDate(session.lastActivityDate, l))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            HStack(spacing: 6) {
                Text(session.projectName)
                    .foregroundStyle(CCRecTheme.accent)
                if let branch = session.gitBranch, !branch.isEmpty {
                    Text(branch)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let out = session.usage?.outputTokens, out > 0 {
                    Text("\(Formatters.tokens(out)) out")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                if let cost = session.costUsd ?? session.estCostUsd {
                    Text(Formatters.usd(cost))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .lineLimit(1)
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Right Pane: Session Detail (5 Tabs)

private struct SessionDetailPane: View {
    @Bindable var store: AppStore
    @State private var confirmDelete = false
    @State private var showExportSheet = false
    @State private var exportTools = true
    @State private var exportThinking = true
    @FocusState private var findFocused: Bool

    private var selectedSession: SessionItem? {
        store.sessions.first { $0.sessionId == store.selectedSessionId }
    }

    var body: some View {
        let l = store.l
        if let sessionId = store.selectedSessionId {
            VStack(spacing: 0) {
                // Header + KPI + 5-Tab Picker
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(store.selectedSummary?.title ?? selectedSession?.displayTitle ?? sessionId)
                                .font(.title2)
                                .fontWeight(.semibold)
                            HStack(spacing: 10) {
                                if let proj = store.selectedSummary?.projectPath ?? selectedSession?.projectPath {
                                    Button {
                                        NSWorkspace.shared.open(URL(fileURLWithPath: proj))
                                    } label: {
                                        Label(proj, systemImage: "folder").lineLimit(1)
                                    }
                                    .buttonStyle(.link)
                                }
                                if let branch = store.selectedSummary?.gitBranch ?? selectedSession?.gitBranch, !branch.isEmpty {
                                    Label(branch, systemImage: "arrow.triangle.branch")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 8) {
                            Button {
                                store.openCoachForSession(sessionId)
                            } label: {
                                Label(l.t("振り返る", "Coach"), systemImage: "sparkles")
                            }
                            .help(l.t("このセッションのプロンプトを振り返る", "Review prompts in this session"))
                            Button { showExportSheet = true } label: {
                                Label(l.t("Markdown 書き出し", "Export Markdown"), systemImage: "square.and.arrow.up")
                            }
                            Button(role: .destructive) { confirmDelete = true } label: {
                                Label(l.t("削除", "Delete"), systemImage: "trash")
                            }
                        }
                    }

                    if let summary = store.selectedSummary {
                        HStack(spacing: 14) {
                            kpi(l.t("プロンプト", "Prompts"), "\(summary.prompts ?? 0)")
                            kpi(l.t("ターン", "Turns"), "\(summary.turns ?? 0)")
                            kpi(l.t("所要時間", "Duration"), Formatters.duration(ms: summary.turnDurationMs))
                            let outTokens = summary.usage?.reduce(Int64(0)) { $0 + $1.outputTokens } ?? 0
                            kpi(l.t("出力トークン", "Output"), Formatters.tokens(outTokens))
                            let toolCalls = summary.tools?.reduce(Int64(0)) { $0 + $1.calls } ?? 0
                            let toolErrors = summary.tools?.reduce(Int64(0)) { $0 + $1.errors } ?? 0
                            kpi(l.t("ツール", "Tools"), toolErrors > 0 ? "\(toolCalls) (\(toolErrors) err)" : "\(toolCalls)")
                            if let netCalls = store.sessionNetwork?.calls, netCalls > 0 {
                                kpi(l.t("外部通信", "Network"), "\(netCalls)")
                            }
                            kpi(l.t("金額", "Cost"), Formatters.usd(summary.costUsd ?? selectedSession?.estCostUsd))
                        }
                    }

                    Picker("", selection: $store.detailTab) {
                        ForEach(SessionDetailTab.allCases) { tab in
                            Text(tab.title(l)).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: store.detailTab) { _, newTab in
                        if newTab == .network {
                            Task { await store.loadSessionNetworkRecords(sessionId: sessionId) }
                        }
                    }
                }
                .padding(14)
                .background(CCRecTheme.surface)

                Divider()

                switch store.detailTab {
                case .conversation:
                    conversationTab(sessionId: sessionId, l: l)
                case .network:
                    sessionNetworkTab(sessionId: sessionId, l: l)
                case .usage:
                    sessionUsageTab(l: l)
                case .tools:
                    sessionToolsTab(l: l)
                case .details:
                    sessionDetailsTab(l: l)
                }
            }
            .onChange(of: store.focusFindTrigger) { _, _ in
                store.detailTab = .conversation
                findFocused = true
            }
            .sheet(isPresented: $showExportSheet) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(l.t("Markdown で書き出す", "Export as Markdown"))
                        .font(.headline)
                    Toggle(l.t("ツール呼び出しとその結果を含める", "Include tool calls and results"), isOn: $exportTools)
                    Toggle(l.t("思考 (thinking) を含める", "Include thinking blocks"), isOn: $exportThinking)
                    Text(l.t("本文は記録したとおりです（認証情報の伏せ字も記録時のまま）。", "Content is exported as recorded, preserving redactions."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Spacer()
                        Button(l.t("キャンセル", "Cancel")) { showExportSheet = false }
                        Button(l.t("書き出す…", "Export…")) {
                            showExportSheet = false
                            Task {
                                await store.exportMarkdown(
                                    sessionId: sessionId,
                                    title: store.selectedSummary?.title ?? selectedSession?.displayTitle ?? sessionId,
                                    includeTools: exportTools,
                                    includeThinking: exportThinking
                                )
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(18)
                .frame(width: 380)
            }
            .confirmationDialog(
                l.t("このセッションを削除しますか？", "Delete this session?"),
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button(l.t("削除する", "Delete"), role: .destructive) {
                    Task { await store.deleteSession(sessionId) }
                }
                Button(l.t("キャンセル", "Cancel"), role: .cancel) {}
            } message: {
                Text(l.t("記録、使用量、ほかのセッションが使っていない本文を削除します。元に戻せません。", "Deletes recordings, usage, and unshared content. Cannot be undone."))
            }
        } else {
            ContentUnavailableView(
                l.t("セッションを選択してください", "Select a Session"),
                systemImage: "sidebar.left",
                description: Text(l.t("左の一覧からセッションを選ぶと、やりとりと詳細が表示されます。", "Choose a session on the left to inspect its conversation and metrics."))
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CCRecTheme.canvas)
        }
    }

    // MARK: Tab 1 — Conversation
    @ViewBuilder
    private func conversationTab(sessionId: String, l: L10n) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("", selection: $store.recordOrder) {
                    Text(l.t("新しい順", "Newest")).tag("desc")
                    Text(l.t("古い順", "Oldest")).tag("asc")
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
                .onChange(of: store.recordOrder) { _, _ in
                    Task { await store.loadSessionDetail(sessionId: sessionId) }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(RecordGroup.allCases) { group in
                            let count = group.kinds.reduce(0) { $0 + (store.selectedSummary?.kinds?[$1] ?? 0) }
                            let isOn = store.activeGroups.contains(group)
                            Button {
                                if isOn { store.activeGroups.remove(group) }
                                else { store.activeGroups.insert(group) }
                                Task { await store.loadSessionDetail(sessionId: sessionId) }
                            } label: {
                                Text("\(group.label(l)) (\(count))")
                                    .font(.caption)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(isOn ? CCRecTheme.accent.opacity(0.18) : CCRecTheme.codeBg, in: Capsule())
                                    .foregroundStyle(isOn ? CCRecTheme.accent : .secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if let agents = store.selectedSummary?.agents, agents.count > 1 {
                    Picker("", selection: $store.selectedAgent) {
                        Text(l.t("すべて", "All agents")).tag("")
                        ForEach(agents, id: \.self) { agent in
                            Text(agent == "main" ? l.t("メイン", "main") : agent).tag(agent)
                        }
                    }
                    .frame(width: 110)
                    .onChange(of: store.selectedAgent) { _, _ in
                        Task { await store.loadSessionDetail(sessionId: sessionId) }
                    }
                }

                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
                    TextField(l.t("会話内検索 (⌘F)", "Find (⌘F)"), text: $store.inSessionSearchText)
                        .textFieldStyle(.plain)
                        .font(.caption)
                        .focused($findFocused)
                        .frame(width: 130)
                    if !store.inSessionSearchText.isEmpty {
                        Button { store.inSessionSearchText = "" } label: {
                            Image(systemName: "xmark.circle.fill").font(.caption).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(CCRecTheme.codeBg, in: RoundedRectangle(cornerRadius: 6))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(CCRecTheme.surface)

            Divider()

            if store.isLoadingDetail && store.records.isEmpty {
                Spacer()
                ProgressView(l.t("やりとりを読み込み中…", "Loading conversation…"))
                Spacer()
            } else if store.filteredRecords.isEmpty {
                Spacer()
                ContentUnavailableView(l.t("表示するレコードがありません", "No matching records"), systemImage: "text.bubble")
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(store.filteredRecords) { record in
                            RecordCardView(record: record, store: store)
                        }
                        if store.records.count < store.recordsTotal && store.inSessionSearchText.isEmpty {
                            HStack {
                                Spacer()
                                Button(l.t("続きを読み込む（\(store.records.count) / \(store.recordsTotal)）", "Load more (\(store.records.count) / \(store.recordsTotal))")) {
                                    Task { await store.loadMoreRecords() }
                                }
                                .buttonStyle(.bordered)
                                Spacer()
                            }
                            .padding(.vertical, 8)
                        }
                    }
                    .padding(14)
                }
                .background(CCRecTheme.canvas)
            }
        }
    }

    // MARK: Tab 2 — Session Network
    @ViewBuilder
    private func sessionNetworkTab(sessionId: String, l: L10n) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(l.t(
                    "この端末と Claude 以外に届いたツール呼び出しです。ツール名・宛先アドレス・シェルコマンドから判定しています。",
                    "Tool calls reaching beyond this machine and Claude, inferred from tool inputs and shell commands."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    ForEach(["web", "shell", "mcp"], id: \.self) { cat in
                        let isOn = store.activeNetworkCategories.contains(cat)
                        Button {
                            if isOn { store.activeNetworkCategories.remove(cat) }
                            else { store.activeNetworkCategories.insert(cat) }
                            Task { await store.loadSessionNetworkRecords(sessionId: sessionId) }
                        } label: {
                            let label = cat == "web" ? "Web" : cat == "shell" ? l.t("シェル", "Shell") : "MCP"
                            let count = store.sessionNetwork?.categories[cat] ?? 0
                            Text("\(label) (\(count))")
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(isOn ? CCRecTheme.info.opacity(0.18) : CCRecTheme.codeBg, in: Capsule())
                                .foregroundStyle(isOn ? CCRecTheme.info : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    if let host = store.selectedNetworkHost {
                        Button {
                            store.selectedNetworkHost = nil
                            Task { await store.loadSessionNetworkRecords(sessionId: sessionId) }
                        } label: {
                            Label(host, systemImage: "xmark.circle.fill")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                    }
                }

                if let net = store.sessionNetwork, !net.hosts.isEmpty {
                    GroupBox(l.t("送信先一覧（クリックで絞り込み）", "Destinations (click to filter)")) {
                        VStack(spacing: 0) {
                            ForEach(net.hosts) { row in
                                let selected = store.selectedNetworkHost == row.host
                                Button {
                                    store.selectedNetworkHost = selected ? nil : row.host
                                    Task { await store.loadSessionNetworkRecords(sessionId: sessionId) }
                                } label: {
                                    HStack {
                                        Text(row.host)
                                            .fontWeight(selected ? .semibold : .regular)
                                            .foregroundStyle(selected ? CCRecTheme.accent : .primary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Text(row.category.uppercased())
                                            .font(.caption2)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(CCRecTheme.info.opacity(0.15), in: Capsule())
                                        Text("\(row.calls) calls").frame(width: 72, alignment: .trailing)
                                        Text("↑ \(Formatters.bytes(row.sentBytes))").frame(width: 82, alignment: .trailing)
                                        Text("↓ \(Formatters.bytes(row.receivedBytes))").frame(width: 82, alignment: .trailing)
                                        if row.errors > 0 {
                                            Text("\(row.errors) err").foregroundStyle(CCRecTheme.bad).frame(width: 54, alignment: .trailing)
                                        }
                                    }
                                    .font(.system(.caption, design: .monospaced))
                                    .padding(.vertical, 6)
                                    .padding(.horizontal, 6)
                                    .background(selected ? CCRecTheme.accent.opacity(0.1) : .clear)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Divider()
                            }
                        }
                    }

                    Text(l.t("該当する呼び出し (\(store.sessionNetworkRecords.count))", "Matching Calls (\(store.sessionNetworkRecords.count))"))
                        .font(.headline)
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(store.sessionNetworkRecords) { record in
                            RecordCardView(record: record, store: store)
                        }
                    }
                } else {
                    ContentUnavailableView(
                        l.t("外部通信はありません", "No External Network Calls"),
                        systemImage: "network.slash"
                    )
                    .padding(.vertical, 40)
                }
            }
            .padding(14)
        }
        .background(CCRecTheme.canvas)
    }

    // MARK: Tab 3 — Session Usage
    @ViewBuilder
    private func sessionUsageTab(l: L10n) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let usage = store.selectedSummary?.usage, !usage.isEmpty {
                    GroupBox(l.t("モデル別使用量", "Usage by Model")) {
                        VStack(spacing: 0) {
                            HStack {
                                Text(l.t("モデル", "Model")).frame(maxWidth: .infinity, alignment: .leading)
                                Text(l.t("応答", "Msgs")).frame(width: 60, alignment: .trailing)
                                Text(l.t("入力", "Input")).frame(width: 74, alignment: .trailing)
                                Text(l.t("出力", "Output")).frame(width: 74, alignment: .trailing)
                                Text("thinking").frame(width: 74, alignment: .trailing)
                                Text(l.t("キャッシュ読", "Cache R")).frame(width: 82, alignment: .trailing)
                                Text(l.t("キャッシュ書", "Cache W")).frame(width: 82, alignment: .trailing)
                                Text("Web").frame(width: 48, alignment: .trailing)
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(6)
                            Divider()
                            ForEach(usage, id: \.model) { row in
                                HStack {
                                    Text(row.model ?? "unknown").frame(maxWidth: .infinity, alignment: .leading)
                                    Text("\(row.messages)").frame(width: 60, alignment: .trailing)
                                    Text(Formatters.tokens(row.inputTokens)).frame(width: 74, alignment: .trailing)
                                    Text(Formatters.tokens(row.outputTokens)).frame(width: 74, alignment: .trailing)
                                    Text(Formatters.tokens(row.thinkingTokens)).frame(width: 74, alignment: .trailing)
                                    Text(Formatters.tokens(row.cacheReadTokens)).frame(width: 82, alignment: .trailing)
                                    Text(Formatters.tokens(row.cacheCreationTokens)).frame(width: 82, alignment: .trailing)
                                    Text("\(row.webSearchRequests + row.webFetchRequests)").frame(width: 48, alignment: .trailing)
                                }
                                .font(.system(.caption, design: .monospaced))
                                .monospacedDigit()
                                .padding(6)
                                Divider()
                            }
                        }
                    }
                } else {
                    ContentUnavailableView(l.t("使用量データがありません", "No usage data"), systemImage: "chart.bar")
                }
            }
            .padding(14)
        }
        .background(CCRecTheme.canvas)
    }

    // MARK: Tab 4 — Session Tools
    @ViewBuilder
    private func sessionToolsTab(l: L10n) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let tools = store.selectedSummary?.tools, !tools.isEmpty {
                    let maxCalls = max(Int64(1), tools.map(\.calls).max() ?? 1)
                    GroupBox(l.t("ツール別呼び出し回数", "Tool Calls")) {
                        VStack(spacing: 8) {
                            ForEach(tools) { tool in
                                HStack(spacing: 10) {
                                    Text(tool.tool)
                                        .font(.system(.callout, design: .monospaced))
                                        .frame(width: 220, alignment: .leading)
                                        .lineLimit(1)
                                    GeometryReader { geo in
                                        let ratio = Double(tool.calls) / Double(maxCalls)
                                        RoundedRectangle(cornerRadius: 4)
                                            .fill(tool.errors > 0 ? CCRecTheme.bad.opacity(0.65) : CCRecTheme.info.opacity(0.7))
                                            .frame(width: max(4, geo.size.width * ratio), height: 10)
                                            .frame(maxHeight: .infinity, alignment: .center)
                                    }
                                    .frame(height: 16)
                                    Text("\(tool.calls)").frame(width: 52, alignment: .trailing)
                                    Text(tool.errors > 0 ? "\(tool.errors) err" : "0 err")
                                        .foregroundStyle(tool.errors > 0 ? CCRecTheme.bad : .secondary)
                                        .frame(width: 56, alignment: .trailing)
                                }
                                .font(.system(.caption, design: .monospaced))
                                .monospacedDigit()
                            }
                        }
                        .padding(8)
                    }
                } else {
                    ContentUnavailableView(l.t("ツール呼び出しはありません", "No tool calls"), systemImage: "wrench")
                }
            }
            .padding(14)
        }
        .background(CCRecTheme.canvas)
    }

    // MARK: Tab 5 — Session Details
    @ViewBuilder
    private func sessionDetailsTab(l: L10n) -> some View {
        ScrollView {
            if let s = store.selectedSummary {
                GroupBox(l.t("付帯情報", "Session Metadata")) {
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                        factRow(l.t("セッション ID", "Session ID"), s.sessionId ?? store.selectedSessionId ?? "–")
                        factRow(l.t("アカウント", "Account"), s.accountId ?? "–")
                        factRow(l.t("プロジェクト", "Project"), s.projectPath ?? "–")
                        factRow(l.t("ブランチ", "Branch"), s.gitBranch ?? "–")
                        factRow(l.t("起動元", "Entrypoint"), s.entrypoint ?? "–")
                        factRow("Claude Code", s.ccVersion ?? "–")
                        factRow(l.t("開始", "Started"), s.startedAt ?? "–")
                        factRow(l.t("最終更新", "Last Activity"), s.lastActivityAt ?? "–")
                        factRow(l.t("API 所要時間", "API Duration"), Formatters.duration(ms: s.apiDurationMs))
                        factRow(l.t("ツール所要時間", "Tool Duration"), Formatters.duration(ms: s.toolDurationMs))
                        factRow(l.t("最長ターン", "Longest Turn"), Formatters.duration(ms: s.longestTurnMs))
                        factRow(l.t("thinking 時間", "Thinking Time"), Formatters.duration(ms: s.thinkingDurationMs))
                        factRow(l.t("変更行数", "Lines Changed"), "+\(s.linesAdded ?? 0) / -\(s.linesRemoved ?? 0)")
                        factRow(l.t("圧縮回数", "Compactions"), "\(s.compactions ?? 0)")
                        factRow(l.t("中断回数", "Interruptions"), "\(s.interrupted ?? 0)")
                        factRow(l.t("フックエラー", "Hook Errors"), "\(s.hookErrors ?? 0)")
                        factRow(l.t("サブエージェント", "Sub-agents"), "\(s.subAgents ?? 0)")
                        if let prs = s.pullRequests, !prs.isEmpty {
                            GridRow {
                                Text("Pull Requests").font(.caption).foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(prs, id: \.self) { urlStr in
                                        if let url = URL(string: urlStr) {
                                            Link(urlStr, destination: url)
                                                .font(.system(.caption, design: .monospaced))
                                        } else {
                                            Text(urlStr).font(.system(.caption, design: .monospaced))
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
                .padding(14)
            }
        }
        .background(CCRecTheme.canvas)
    }

    private func factRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
        }
    }

    private func kpi(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.system(.callout, design: .monospaced)).fontWeight(.medium).monospacedDigit()
        }
    }
}

// MARK: - Conversation Record Card + Native Edit/Write Diff View

private struct RecordCardView: View {
    let record: MessageRecordItem
    @Bindable var store: AppStore
    @State private var isExpanded: Bool
    @State private var showRaw = false

    init(record: MessageRecordItem, store: AppStore) {
        self.record = record
        self.store = store
        let defaultOpen = record.kind == "user_prompt" || record.kind == "assistant_text"
        _isExpanded = State(initialValue: defaultOpen)
    }

    private var accentColor: Color {
        if record.subtype == "error" { return CCRecTheme.bad }
        switch record.kind {
        case "user_prompt": return CCRecTheme.accent
        case "assistant_text": return CCRecTheme.good
        case "tool_use", "tool_result": return CCRecTheme.info
        default: return CCRecTheme.muted
        }
    }

    private var displayedText: String {
        if let hash = record.contentHash, let full = store.fullContents[hash] {
            return full
        }
        return record.text
    }

    /// Parses `Edit` / `Write` JSON payloads into structured diff view data when available.
    private var parsedFileDiff: (path: String, oldText: String?, newText: String?)? {
        guard record.kind == "tool_use",
              record.toolName == "Edit" || record.toolName == "Write",
              let data = displayedText.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let filePath = json["file_path"] as? String
        else {
            return nil
        }
        if record.toolName == "Edit" {
            return (filePath, json["old_string"] as? String, json["new_string"] as? String)
        }
        return (filePath, nil, json["content"] as? String)
    }

    var body: some View {
        let l = store.l
        HStack(alignment: .top, spacing: 0) {
            Rectangle().fill(accentColor).frame(width: 3)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() }
                        if isExpanded, !record.whole, let hash = record.contentHash {
                            Task { await store.loadFullContent(hash: hash) }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(.caption2).foregroundStyle(.secondary)
                            Text(labelForKind(l))
                                .font(.caption).fontWeight(.semibold).foregroundStyle(accentColor)
                            if record.agentId != "main" {
                                Text("[\(record.agentId)]").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)

                    if let net = record.network, !net.hosts.isEmpty {
                        Button {
                            store.selectedNetworkHost = net.hosts.first
                            store.detailTab = .network
                        } label: {
                            Text("↗ \(net.hosts.joined(separator: ", "))")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(CCRecTheme.info.opacity(0.15), in: Capsule())
                                .foregroundStyle(CCRecTheme.info)
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    if let out = record.outputTokens, out > 0 {
                        Text("\(record.model ?? "") · \(Formatters.tokens(out)) out")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    if let date = record.timestampDate {
                        Text(Formatters.timestamp(date))
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    if isExpanded {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(displayedText, forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc").font(.caption2)
                        }
                        .buttonStyle(.borderless)
                        .help(l.t("コピー", "Copy"))

                        if record.kind == "user_prompt" || record.kind == "assistant_text" {
                            Button(showRaw ? l.t("整形", "Formatted") : l.t("原文", "Raw")) {
                                showRaw.toggle()
                            }
                            .font(.caption2)
                            .buttonStyle(.borderless)
                        }
                    }
                }

                if isExpanded {
                    if let diff = parsedFileDiff, !showRaw {
                        NativeDiffView(filePath: diff.path, oldText: diff.oldText, newText: diff.newText)
                    } else if showRaw || record.kind == "tool_use" || record.kind == "tool_result" || record.kind == "thinking" {
                        Text(displayedText)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(CCRecTheme.codeBg, in: RoundedRectangle(cornerRadius: 6))
                    } else {
                        MarkdownPreviewView(markdown: displayedText, compact: true)
                    }

                    if !record.whole, let hash = record.contentHash, store.fullContents[hash] == nil {
                        Button(l.t("すべて表示 (\(Formatters.bytes(record.contentBytes)))", "Show full (\(Formatters.bytes(record.contentBytes)))")) {
                            Task { await store.loadFullContent(hash: hash) }
                        }
                        .font(.caption)
                        .buttonStyle(.link)
                    }
                } else {
                    Text(record.text.replacingOccurrences(of: "\n", with: " "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(10)
        }
        .background(CCRecTheme.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private func labelForKind(_ l: L10n) -> String {
        switch record.kind {
        case "user_prompt": return l.t("プロンプト", "Prompt")
        case "assistant_text": return l.t("応答", "Response")
        case "tool_use": return record.toolName ?? l.t("ツール", "Tool")
        case "tool_result": return record.subtype == "error" ? l.t("ツール結果 (失敗)", "Tool Result (Failed)") : l.t("ツール結果", "Tool Result")
        case "thinking": return "thinking"
        case "context": return l.t("コンテキスト", "Context")
        default: return record.kind
        }
    }
}

private struct NativeDiffView: View {
    let filePath: String
    let oldText: String?
    let newText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(filePath, systemImage: "doc.text")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)

            if let oldText, !oldText.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(oldText.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                        Text("- \(line)")
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(CCRecTheme.bad.opacity(0.14))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5))
            }

            if let newText, !newText.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(newText.split(separator: "\n", omittingEmptySubsequences: false).prefix(120).enumerated()), id: \.offset) { _, line in
                        Text("+ \(line)")
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(CCRecTheme.good.opacity(0.14))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5))
            }
        }
        .textSelection(.enabled)
    }
}
