import AppKit
import CCRecCore
import SwiftUI

/// Runs the setup optimizer, shows its reports, and puts their drafts on the clipboard or in a file.
struct SetupOptimizerView: View {
    @Bindable var store: AppStore
    @Environment(\.openSettings) private var openSettings

    private enum TargetKind: String {
        case all, project, session
    }

    private struct PendingSave {
        let draft: OptimizeDraft
        let file: URL
    }

    @State private var targetKind = TargetKind.all
    @State private var projectPath = ""
    @State private var sessionId = ""
    @State private var category = OptimizeCategory.all
    @State private var period = CoachPeriodChoice.days30
    @State private var showRaw = false
    @State private var toDelete: PromptCoachReport?
    @State private var toSave: PendingSave?

    private var target: OptimizeTarget? {
        switch targetKind {
        case .all: return .all
        case .project: return projectPath.isEmpty ? nil : .project(projectPath)
        case .session: return sessionId.isEmpty ? nil : .session(sessionId)
        }
    }

    private var lastRun: String? {
        target.flatMap { SetupOptimizerStore.lastRunUntil(paths: store.paths, target: $0, category: category) }
    }

    private var projects: [String] {
        store.availableProjectPaths.filter { $0.hasPrefix("/") }
    }

    private var report: PromptCoachReport? {
        store.optimizerReports.first { $0.id == store.selectedOptimizerReportId }
    }

    var body: some View {
        let l = store.l
        HSplitView {
            VStack(alignment: .leading, spacing: 10) {
                Text(l.t("設定の最適化", "Setup Optimizer")).font(.headline)
                Text(l.t(
                    "記録と現在の設定を照らし合わせ、Skills・CLAUDE.md・Hooks・サブエージェント・権限の提案と下書きを作ります。設定は変更しません。",
                    "Compares the recordings with your setup and drafts Skills, CLAUDE.md, hooks, subagents and permissions. It does not change the setup."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                runner
                Divider()
                reportList
            }
            .padding(12)
            .frame(minWidth: 290, idealWidth: 330, maxWidth: 400, maxHeight: .infinity, alignment: .top)
            .background(CCRecTheme.surface)

            ScrollView {
                if let report {
                    reader(report)
                        .padding(18)
                        .background(CCRecTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                        .padding(18)
                } else {
                    ContentUnavailableView(
                        l.t("レポートを選択または実行してください", "Select or Run a Review"), systemImage: "slider.horizontal.3"
                    )
                    .frame(maxWidth: .infinity, minHeight: 260)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CCRecTheme.canvas)
        }
        .extensionManaging(store)
        .onAppear {
            store.refreshOptimizerReports()
            store.refreshAPIKeyStatus()
            store.refreshClaudeCLIStatus()
            pickDefaults()
        }
        .onChange(of: store.sessions.count) { _, _ in pickDefaults() }
        .onChange(of: lastRun) { _, found in
            if found == nil && period == .sinceLast { period = .days30 }
        }
        .confirmationDialog(
            l.t("レポートを削除しますか？", "Delete this report?"),
            isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }),
            titleVisibility: .visible, presenting: toDelete
        ) { report in
            Button(l.t("削除する", "Delete"), role: .destructive) { store.deleteOptimizerReport(report) }
            Button(l.t("キャンセル", "Cancel"), role: .cancel) {}
        } message: { report in
            Text(l.t("\(report.fileName) を削除します。元に戻せません。", "\(report.fileName) will be deleted. This cannot be undone."))
        }
        .confirmationDialog(
            l.t("下書きをファイルに保存しますか？", "Save this draft to a file?"),
            isPresented: Binding(get: { toSave != nil }, set: { if !$0 { toSave = nil } }),
            titleVisibility: .visible, presenting: toSave
        ) { pending in
            Button(l.t("保存する", "Save")) { store.saveOptimizerDraft(pending.draft, to: pending.file) }
            Button(l.t("キャンセル", "Cancel"), role: .cancel) {}
        } message: { pending in
            Text(saveMessage(pending))
        }
    }

    private func saveMessage(_ pending: PendingSave) -> String {
        let l = store.l
        if pending.file.lastPathComponent.contains(".proposed") {
            return l.t(
                "同じ名前のファイルがあるので、上書きせず次の場所に保存します。内容は手で取り込んでください。\n\(pending.file.path)",
                "The file exists and is not written over. The draft is saved beside it, for you to merge:\n\(pending.file.path)")
        }
        return l.t(
            "次の場所に新しいファイルを作ります。Claude Code は次のセッションから読みます。\n\(pending.file.path)",
            "A new file is created here. Claude Code reads it from the next session on.\n\(pending.file.path)")
    }

    // MARK: - Running

    private var runner: some View {
        let l = store.l
        return GroupBox(l.t("アプリ内で実行", "Run")) {
            VStack(alignment: .leading, spacing: 10) {
                Picker(l.t("対象", "Target"), selection: $targetKind) {
                    Text(l.t("全体", "All")).tag(TargetKind.all)
                    Text(l.t("プロジェクト", "Project")).tag(TargetKind.project)
                    Text(l.t("セッション", "Session")).tag(TargetKind.session)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if targetKind == .project {
                    Picker(l.t("プロジェクト", "Project"), selection: $projectPath) {
                        ForEach(projects, id: \.self) { path in
                            Text((path as NSString).abbreviatingWithTildeInPath).tag(path)
                        }
                    }
                    .labelsHidden()
                } else if targetKind == .session {
                    Picker(l.t("セッション", "Session"), selection: $sessionId) {
                        ForEach(store.sessions.prefix(50)) { session in
                            Text("\(session.displayTitle) (\(Formatters.relativeDate(session.lastActivityDate, store.l)))").tag(session.sessionId)
                        }
                    }
                    .labelsHidden()
                }

                Picker(l.t("期間", "Period"), selection: $period) {
                    if lastRun != nil {
                        Text(l.t("前回の実行以降", "Since the last run")).tag(CoachPeriodChoice.sinceLast)
                    }
                    ForEach([CoachPeriodChoice.days7, .days30, .whole]) { choice in
                        Text(choice.label(l)).tag(choice)
                    }
                }
                Picker(l.t("種類", "Category"), selection: $category) {
                    ForEach(OptimizeCategory.allCases) { Text(label($0)).tag($0) }
                }

                if store.isRunningOptimizer {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(store.optimizerProgressMessage).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        Spacer()
                        Button(l.t("中止", "Cancel")) { store.cancelOptimizer() }.controlSize(.small)
                    }
                } else {
                    Button {
                        if let target {
                            store.runOptimizer(target: target, category: category, days: period.daysValue, sinceLast: period == .sinceLast)
                        }
                    } label: {
                        Label(l.t("提案を作成", "Find Proposals"), systemImage: "wand.and.stars").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(target == nil || store.effectiveCoachBackend == .unavailable)
                }

                HStack(spacing: 6) {
                    Text(backendText).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button(l.t("設定…", "Settings…")) {
                        store.selectedSettingsTab = .apiKeys
                        NSApp.activate(ignoringOtherApps: true)
                        openSettings()
                    }
                    .font(.caption2)
                    .buttonStyle(.borderless)
                }
                Text(l.t(
                    "プロンプトの引用と設定の一覧を、認証情報を伏せてモデルに送ります。",
                    "Quotes from prompts and a list of your setup go to the model, with credentials masked."
                ))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(4)
        }
    }

    private var backendText: String {
        switch store.effectiveCoachBackend {
        case .anthropicAPI: return "API · \(store.analysisModel)"
        case .claudeCLI: return store.claudeCLIPassModel ? "claude -p (\(store.analysisModel))" : "claude -p"
        case .unavailable: return store.l.t("API キーか claude が必要です", "Needs an API key or claude")
        }
    }

    private func label(_ category: OptimizeCategory) -> String {
        let l = store.l
        switch category {
        case .all: return l.t("すべて", "All")
        case .skills: return "Skills"
        case .instructions: return l.t("CLAUDE.md・ルール", "CLAUDE.md & rules")
        case .hooks: return "Hooks"
        case .agents: return l.t("サブエージェント", "Subagents")
        case .permissions: return l.t("権限・MCP", "Permissions & MCP")
        }
    }

    private func pickDefaults() {
        if projectPath.isEmpty { projectPath = projects.first ?? "" }
        if sessionId.isEmpty { sessionId = store.sessions.first?.sessionId ?? "" }
    }

    // MARK: - Reports

    @ViewBuilder
    private var reportList: some View {
        let l = store.l
        Text(l.t("過去のレポート (\(store.optimizerReports.count))", "Reports (\(store.optimizerReports.count))"))
            .font(.caption)
            .foregroundStyle(.secondary)
        if store.optimizerReports.isEmpty {
            ContentUnavailableView(l.t("レポートがありません", "No Reports Yet"), systemImage: "doc.text")
        } else {
            List(store.optimizerReports, selection: $store.selectedOptimizerReportId) { report in
                VStack(alignment: .leading, spacing: 3) {
                    Text(report.title).font(.callout).fontWeight(.medium).lineLimit(1)
                    Text(Formatters.timestamp(report.modifiedAt))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 3)
                .tag(report.id)
                .contextMenu {
                    Button(l.t("削除…", "Delete…"), role: .destructive) { toDelete = report }
                }
            }
            .listStyle(.inset)
        }
    }

    private func reader(_ report: PromptCoachReport) -> some View {
        let l = store.l
        let drafts = OptimizeDraft.all(in: report.markdown)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(report.title).font(.title2).fontWeight(.semibold)
                    Text(report.url.path).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("", selection: $showRaw) {
                    Text(l.t("プレビュー", "Preview")).tag(false)
                    Text(l.t("原文", "Raw")).tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
                Button(l.t("コピー", "Copy")) { copy(report.markdown) }
                Button(l.t("削除…", "Delete…"), role: .destructive) { toDelete = report }
            }
            if !drafts.isEmpty {
                GroupBox(l.t("下書き (\(drafts.count))", "Drafts (\(drafts.count))")) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(drafts) { draft in
                            HStack {
                                Text((draft.path as NSString).abbreviatingWithTildeInPath)
                                    .font(.system(.caption, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(draft.path)
                                Spacer()
                                Button(l.t("コピー", "Copy")) { copy(draft.content) }
                                if let file = try? draft.destination() {
                                    if let own = ExtensionDraft(path: draft.path, content: draft.content) {
                                        Button(l.t("編集して保存…", "Edit and Save…")) { store.extensionManager.write(own, in: place(of: draft)) }
                                    } else {
                                        Button(l.t("保存…", "Save…")) { toSave = PendingSave(draft: draft, file: file) }
                                    }
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(4)
                }
            }
            Divider()
            if showRaw {
                Text(report.markdown)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(CCRecTheme.codeBg, in: RoundedRectangle(cornerRadius: 6))
            } else {
                MarkdownPreviewView(markdown: report.markdown).padding(.vertical, 4)
            }
        }
    }

    /// The project the draft's path is in, or the person's own folder.
    private func place(of draft: OptimizeDraft) -> ExtensionPlace {
        let path = (draft.path as NSString).expandingTildeInPath
        guard let claude = path.range(of: "/.claude/"), !path.hasPrefix(store.paths.claudeConfigDir.path + "/") else { return .personal }
        return .project(String(path[..<claude.lowerBound]))
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        store.noticeMessage = store.l.t("コピーしました。", "Copied.")
    }
}
