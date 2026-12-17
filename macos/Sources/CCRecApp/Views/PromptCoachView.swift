import AppKit
import CCRecCore
import Charts
import SwiftUI

enum CoachPeriodChoice: String, CaseIterable, Identifiable {
    case sinceLast = "last"
    case days7 = "7d"
    case days30 = "30d"
    case whole = "whole"

    var id: String { rawValue }

    func label(_ l: L10n) -> String {
        switch self {
        case .sinceLast: return l.t("前回のレビュー以降", "Since last review")
        case .days7: return l.t("直近 7 日", "Last 7 days")
        case .days30: return l.t("直近 30 日", "Last 30 days")
        case .whole: return l.t("すべて", "All / Whole")
        }
    }

    var daysValue: Int? {
        switch self {
        case .days7: return 7
        case .days30: return 30
        case .sinceLast, .whole: return nil
        }
    }
}

/// Native runner and viewer for `prompt-coach` reviews under `~/.ccrec/prompt-coach/`.
struct PromptCoachView: View {
    @Bindable var store: AppStore
    @Environment(\.openSettings) private var openSettings

    @State private var targetKind: String = "all"      // "all" or "session"
    @State private var selectedSessionId: String = ""
    @State private var periodChoice: CoachPeriodChoice = .days7
    @State private var showCliHelper: Bool = false
    @State private var showRawMarkdown: Bool = false

    private struct TrendPoint: Identifiable {
        let date: Date
        let metric: String
        let rate: Double
        var id: String { "\(date.timeIntervalSince1970)-\(metric)" }
    }

    private var trendPoints: [TrendPoint] {
        var counts: [String: Int] = [:]
        for run in store.coachRuns {
            for k in run.rates.keys { counts[k, default: 0] += 1 }
        }
        let topMetrics = counts.sorted { $0.value > $1.value }.prefix(5).map(\.key)
        var points: [TrendPoint] = []
        for run in store.coachRuns {
            for m in topMetrics {
                if let val = run.rates[m] {
                    points.append(TrendPoint(date: run.timestamp, metric: m, rate: val))
                }
            }
        }
        return points
    }

    private var selectedReport: PromptCoachReport? {
        if let id = store.selectedCoachReportId, let found = store.coachReports.first(where: { $0.id == id }) {
            return found
        }
        return store.coachReports.first
    }

    private var lastReviewUntil: String? {
        PromptCoachRunner.lastRunUntil(
            paths: store.paths,
            targetKind: targetKind,
            sessionId: targetKind == "session" ? selectedSessionId : nil
        )
    }

    private var canRunReview: Bool {
        guard store.effectiveCoachBackend != .unavailable, !store.isRunningCoach else { return false }
        if targetKind == "session" { return !selectedSessionId.isEmpty }
        return true
    }

    private var backendBadgeText: String {
        switch store.effectiveCoachBackend {
        case .anthropicAPI:
            return "API · \(store.analysisModel)"
        case .claudeCLI:
            return store.claudeCLIPassModel ? "claude -p (\(store.analysisModel))" : "claude -p"
        case .unavailable:
            return store.l.t("未設定", "Not configured")
        }
    }

    private var cliCommand: String {
        let tgt = targetKind == "session" && !selectedSessionId.isEmpty ? selectedSessionId : "all"
        return "/ccrec:prompt-coach \(tgt) \(periodChoice.rawValue)"
    }

    var body: some View {
        let l = store.l
        HSplitView {
            // Left: In-app Review Runner + Report List
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(l.t("プロンプト振り返り", "Prompt Coach"))
                        .font(.headline)
                    Spacer()
                    Button {
                        store.refreshPromptCoach()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help(l.t("一覧を更新", "Refresh reports"))
                }

                // Native In-App Runner Card
                GroupBox(l.t("アプリ内で振り返りを実行", "Run Prompt Review")) {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker(l.t("対象", "Target"), selection: $targetKind) {
                            Text(l.t("全セッション", "All Sessions")).tag("all")
                            Text(l.t("特定セッション", "One Session")).tag("session")
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        if targetKind == "session" {
                            if store.sessions.isEmpty {
                                Text(l.t("セッションがありません", "No sessions available"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Picker(l.t("セッション", "Session"), selection: $selectedSessionId) {
                                    ForEach(store.sessions.prefix(50)) { s in
                                        Text("\(s.displayTitle) (\(Formatters.relativeDate(s.lastActivityDate, store.l)))")
                                            .tag(s.sessionId)
                                    }
                                }
                                .labelsHidden()
                            }
                        }

                        Picker(l.t("期間", "Period"), selection: $periodChoice) {
                            if lastReviewUntil != nil {
                                Text(CoachPeriodChoice.sinceLast.label(l)).tag(CoachPeriodChoice.sinceLast)
                            }
                            Text(CoachPeriodChoice.days7.label(l)).tag(CoachPeriodChoice.days7)
                            Text(CoachPeriodChoice.days30.label(l)).tag(CoachPeriodChoice.days30)
                            Text(CoachPeriodChoice.whole.label(l)).tag(CoachPeriodChoice.whole)
                        }
                        .labelsHidden()

                        if store.isRunningCoach {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(store.coachProgressMessage)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                Spacer()
                                Button(l.t("中止", "Cancel")) {
                                    store.cancelPromptCoach()
                                }
                                .controlSize(.small)
                            }
                            .padding(.vertical, 2)
                        } else if store.effectiveCoachBackend != .unavailable {
                            Button {
                                store.runPromptCoach(
                                    targetKind: targetKind,
                                    sessionId: targetKind == "session" ? selectedSessionId : nil,
                                    days: periodChoice.daysValue,
                                    sinceLastReview: periodChoice == .sinceLast
                                )
                            } label: {
                                let labelText: String = {
                                    if case .claudeCLI = store.effectiveCoachBackend {
                                        return l.t("振り返りを実行 (claude -p)", "Run Review (claude -p)")
                                    }
                                    return l.t("振り返りを実行", "Run Review Now")
                                }()
                                Label(labelText, systemImage: "sparkles")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!canRunReview)
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(l.t(
                                    "Anthropic API キーを設定するか、claude コマンドのパスを指定してください。",
                                    "Configure an Anthropic API key or set the claude CLI path in Settings."
                                ))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                Button {
                                    store.selectedSettingsTab = .apiKeys
                                    NSApp.activate(ignoringOtherApps: true)
                                    openSettings()
                                } label: {
                                    Label(l.t("API キー / claude -p を設定…", "Configure API Key / claude -p…"), systemImage: "key.fill")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }

                        // Active backend status strip
                        HStack(spacing: 6) {
                            let iconName: String = {
                                switch store.effectiveCoachBackend {
                                case .anthropicAPI: return "key.fill"
                                case .claudeCLI: return "terminal.fill"
                                case .unavailable: return "exclamationmark.triangle"
                                }
                            }()
                            Image(systemName: iconName)
                                .font(.caption2)
                                .foregroundStyle(store.effectiveCoachBackend == .unavailable ? .secondary : CCRecTheme.good)
                            Text(backendBadgeText)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Button(l.t("設定…", "Settings…")) {
                                store.selectedSettingsTab = .apiKeys
                                NSApp.activate(ignoringOtherApps: true)
                                openSettings()
                            }
                            .font(.caption2)
                            .buttonStyle(.borderless)
                        }

                        DisclosureGroup(l.t("Claude Code CLI で実行する場合", "Or run in Claude Code CLI"), isExpanded: $showCliHelper) {
                            HStack(spacing: 6) {
                                Text(cliCommand)
                                    .font(.system(.caption2, design: .monospaced))
                                    .lineLimit(1)
                                Spacer()
                                Button(l.t("コピー", "Copy")) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(cliCommand, forType: .string)
                                    store.noticeMessage = l.t("コマンドをコピーしました。", "Command copied.")
                                }
                                .controlSize(.mini)
                            }
                            .padding(.top, 4)
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    .padding(4)
                }

                Divider()

                Text(l.t("過去のレポート (\(store.coachReports.count))", "Reports (\(store.coachReports.count))"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if store.coachReports.isEmpty {
                    ContentUnavailableView(
                        l.t("レポートがありません", "No Reports Yet"),
                        systemImage: "sparkles",
                        description: Text(l.t(
                            "上の「振り返りを実行」から最初のレポートを作成できます。",
                            "Click \"Run Review Now\" above to generate your first report."
                        ))
                    )
                } else {
                    List(store.coachReports, selection: $store.selectedCoachReportId) { report in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(report.title)
                                .font(.callout)
                                .fontWeight(.medium)
                                .lineLimit(1)
                            Text(Formatters.timestamp(report.modifiedAt))
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                        .tag(report.id)
                    }
                    .listStyle(.inset)
                }
            }
            .padding(12)
            .frame(minWidth: 290, idealWidth: 330, maxWidth: 400, maxHeight: .infinity, alignment: .top)
            .background(CCRecTheme.surface)

            // Right: Trend chart + Markdown report reader
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !trendPoints.isEmpty {
                        GroupBox(l.t("指摘頻度の推移 (runs)", "Finding Rate Trends")) {
                            Chart(trendPoints) { pt in
                                LineMark(
                                    x: .value("Date", pt.date),
                                    y: .value("Rate", pt.rate)
                                )
                                .foregroundStyle(by: .value("Metric", pt.metric))
                                PointMark(
                                    x: .value("Date", pt.date),
                                    y: .value("Rate", pt.rate)
                                )
                                .foregroundStyle(by: .value("Metric", pt.metric))
                            }
                            .frame(height: 180)
                            .padding(8)
                        }
                    }

                    if let report = selectedReport {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(report.title).font(.title2).fontWeight(.semibold)
                                    Text(report.url.path)
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Picker("", selection: $showRawMarkdown) {
                                    Text(l.t("プレビュー", "Preview")).tag(false)
                                    Text(l.t("原文", "Raw")).tag(true)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(width: 150)

                                Button(l.t("コピー", "Copy")) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(report.markdown, forType: .string)
                                    store.noticeMessage = l.t("レポートをコピーしました。", "Report copied.")
                                }
                                Button(l.t("Finder で開く", "Reveal in Finder")) {
                                    NSWorkspace.shared.activateFileViewerSelecting([report.url])
                                }
                            }
                            Divider()
                            if showRawMarkdown {
                                Text(report.markdown)
                                    .font(.system(.callout, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .background(CCRecTheme.codeBg, in: RoundedRectangle(cornerRadius: 6))
                            } else {
                                MarkdownPreviewView(markdown: report.markdown)
                                    .padding(.vertical, 4)
                            }
                        }
                        .padding(18)
                        .background(CCRecTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                    } else {
                        ContentUnavailableView(
                            l.t("レポートを選択または実行してください", "Select or Run a Review"),
                            systemImage: "doc.text"
                        )
                        .frame(maxWidth: .infinity, minHeight: 260)
                    }
                }
                .padding(18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CCRecTheme.canvas)
        }
        .onAppear {
            store.refreshPromptCoach()
            store.refreshAPIKeyStatus()
            store.refreshClaudeCLIStatus()
            applyPresetIfNeeded()
        }
        .onChange(of: store.coachPresetSessionId) { _, _ in
            applyPresetIfNeeded()
        }
        .onChange(of: targetKind) { _, _ in
            syncDefaultPeriod()
        }
        .onChange(of: selectedSessionId) { _, _ in
            syncDefaultPeriod()
        }
    }

    private func applyPresetIfNeeded() {
        if let preset = store.coachPresetSessionId, !preset.isEmpty {
            targetKind = "session"
            selectedSessionId = preset
            store.coachPresetSessionId = nil
        } else if selectedSessionId.isEmpty, let first = store.sessions.first?.sessionId {
            selectedSessionId = first
        }
        syncDefaultPeriod()
    }

    private func syncDefaultPeriod() {
        if lastReviewUntil != nil {
            periodChoice = .sinceLast
        } else if periodChoice == .sinceLast {
            periodChoice = targetKind == "session" ? .whole : .days7
        }
    }
}
