import CCRecCore
import Charts
import SwiftUI

enum UsageMetric: String, CaseIterable, Identifiable {
    case outputTokens
    case inputTokens
    case estCostUsd
    case messages

    var id: String { rawValue }

    func label(_ l: L10n) -> String {
        switch self {
        case .outputTokens: return l.t("出力トークン", "Output Tokens")
        case .inputTokens: return l.t("入力トークン（キャッシュ含む）", "Input Tokens (incl. cache)")
        case .estCostUsd: return l.t("推定金額 (USD)", "Est. Cost (USD)")
        case .messages: return l.t("API 応答数", "API Messages")
        }
    }
}

struct UsageView: View {
    @Bindable var store: AppStore
    @State private var days: Int = 30
    @State private var metric: UsageMetric = .estCostUsd
    @State private var hoveredDay: Date?
    @State private var showNoSkillRow: Bool = false

    private struct DayModelPoint: Identifiable {
        let day: Date
        let model: String
        let value: Double
        var id: String { "\(day.timeIntervalSince1970)-\(model)" }
    }

    private struct ModelRow: Identifiable {
        let model: String
        let messages: Int64
        let inputTokens: Int64
        let outputTokens: Int64
        let thinkingTokens: Int64
        let cacheReadTokens: Int64
        let cacheCreationTokens: Int64
        let webCalls: Int64
        let estCostUsd: Double
        var id: String { model }
    }

    private struct ProjectRow: Identifiable {
        let project: String
        let sessions: Int
        let messages: Int64
        let outputTokens: Int64
        let costUsd: Double
        var id: String { project }
    }

    private var periodSessions: [SessionItem] {
        guard days > 0 else { return store.sessions }
        let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? .distantPast
        return store.sessions.filter { $0.startedDate >= cutoff }
    }

    private var visibleSkillRows: [SkillUsageRow] {
        guard let rows = store.skillUsage?.skills else { return [] }
        return showNoSkillRow ? rows : rows.filter { !$0.isNoSkill }
    }

    private var dailyPoints: [DayModelPoint] {
        let cal = Calendar.current
        var buckets: [Date: [String: Double]] = [:]
        for session in periodSessions {
            let day = cal.startOfDay(for: session.startedDate)
            for row in session.usageByModel ?? [] {
                let model = row.model ?? "unknown"
                let val: Double
                switch metric {
                case .outputTokens: val = Double(row.outputTokens)
                case .inputTokens: val = Double(row.totalInputTokens)
                case .estCostUsd: val = row.estCostUsd ?? 0
                case .messages: val = Double(row.messages)
                }
                guard val > 0 else { continue }
                buckets[day, default: [:]][model, default: 0] += val
            }
        }
        var points: [DayModelPoint] = []
        for (day, models) in buckets {
            for (model, val) in models {
                points.append(DayModelPoint(day: day, model: model, value: val))
            }
        }
        return points.sorted { a, b in
            if a.day != b.day { return a.day < b.day }
            return a.model < b.model
        }
    }

    private var modelRows: [ModelRow] {
        var map: [String: (Int64, Int64, Int64, Int64, Int64, Int64, Int64, Double)] = [:]
        for s in periodSessions {
            for u in s.usageByModel ?? [] {
                let model = u.model ?? "unknown"
                var cur = map[model] ?? (0, 0, 0, 0, 0, 0, 0, 0)
                cur.0 += u.messages
                cur.1 += u.inputTokens
                cur.2 += u.outputTokens
                cur.3 += u.thinkingTokens
                cur.4 += u.cacheReadTokens
                cur.5 += u.cacheCreationTokens
                cur.6 += u.webSearchRequests + u.webFetchRequests
                cur.7 += u.estCostUsd ?? 0
                map[model] = cur
            }
        }
        return map.map { k, v in
            ModelRow(
                model: k, messages: v.0, inputTokens: v.1, outputTokens: v.2,
                thinkingTokens: v.3, cacheReadTokens: v.4, cacheCreationTokens: v.5,
                webCalls: v.6, estCostUsd: v.7
            )
        }
        .sorted { $0.outputTokens > $1.outputTokens }
    }

    private var projectRows: [ProjectRow] {
        var map: [String: (Int, Int64, Int64, Double)] = [:]
        for s in periodSessions {
            let proj = s.projectName
            var cur = map[proj] ?? (0, 0, 0, 0)
            cur.0 += 1
            cur.1 += s.usage?.messages ?? 0
            cur.2 += s.usage?.outputTokens ?? 0
            cur.3 += s.costUsd ?? s.estCostUsd ?? 0
            map[proj] = cur
        }
        return map.map { k, v in
            ProjectRow(project: k, sessions: v.0, messages: v.1, outputTokens: v.2, costUsd: v.3)
        }
        .sorted { $0.outputTokens > $1.outputTokens }
    }

    var body: some View {
        let l = store.l
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(l.t("使用量", "Usage"))
                        .font(.title2)
                        .fontWeight(.semibold)
                    Spacer()
                    Picker(l.t("期間", "Period"), selection: $days) {
                        Text(l.t("直近 7 日", "7d")).tag(7)
                        Text(l.t("直近 30 日", "30d")).tag(30)
                        Text(l.t("直近 90 日", "90d")).tag(90)
                        Text(l.t("すべて", "All")).tag(0)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 280)

                    Picker(l.t("指標", "Metric"), selection: $metric) {
                        ForEach(UsageMetric.allCases) { m in
                            Text(m.label(l)).tag(m)
                        }
                    }
                    .frame(width: 210)
                }

                // Daily Stacked Bar Chart (Swift Charts)
                GroupBox(l.t("日ごと（モデル別）", "Daily by Model")) {
                    if dailyPoints.isEmpty {
                        ContentUnavailableView(
                            l.t("この期間の使用量はありません", "No usage in this period"),
                            systemImage: "chart.bar"
                        )
                        .frame(height: 220)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Chart(dailyPoints) { point in
                                BarMark(
                                    x: .value(l.t("日付", "Date"), point.day, unit: .day),
                                    y: .value(metric.label(l), point.value)
                                )
                                .foregroundStyle(by: .value(l.t("モデル", "Model"), point.model))
                            }
                            .chartXSelection(value: $hoveredDay)
                            .chartLegend(position: .bottom, alignment: .leading)
                            .frame(height: 230)

                            if let hoveredDay {
                                let dayStart = Calendar.current.startOfDay(for: hoveredDay)
                                let dayPoints = dailyPoints.filter { $0.day == dayStart }
                                if !dayPoints.isEmpty {
                                    HStack(spacing: 12) {
                                        Text(dayStart, format: .dateTime.year().month().day())
                                            .fontWeight(.semibold)
                                        ForEach(dayPoints) { p in
                                            Text("\(p.model): \(formatMetric(p.value))")
                                        }
                                    }
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                }
                            }

                            Text(l.t(
                                "セッションの使用量は、そのセッションを開始した日にまとめて計上しています。",
                                "Each session's usage is attributed to the day it started."
                            ))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        .padding(8)
                    }
                }

                // By Skill (Hybrid: attributionSkill + inferred Skill tool / slash command)
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label(l.t("スキル別（トークン使用量・推定使用料）", "By Skill (Tokens & Estimated Cost)"), systemImage: "wand.and.stars")
                                .font(.headline)
                            Spacer()
                            Toggle(l.t("推定補完を含める", "Include inferred"), isOn: $store.includeInferredSkills)
                                .toggleStyle(.checkbox)
                                .font(.caption)
                                .help(l.t(
                                    "attributionSkill が無い応答も Skill ツール呼び出しやスラッシュコマンドからターン単位で推定補完します",
                                    "Also attribute responses without attributionSkill using Skill tool calls and slash commands"
                                ))
                            Toggle(l.t("未使用 (none) を表示", "Show (none)"), isOn: $showNoSkillRow)
                                .toggleStyle(.checkbox)
                                .font(.caption)
                        }

                        if let usage = store.skillUsage, usage.capped {
                            Text(l.t(
                                "期間内のセッションが多いため、最後の活動が新しい \(usage.sessionsScanned) 件だけを集計しました。",
                                "The period has too many sessions; only the \(usage.sessionsScanned) last active were counted."
                            ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }

                        if store.isLoadingSkillUsage && store.skillUsage == nil {
                            ProgressView(l.t("スキル別使用量を集計中…", "Calculating usage by skill…"))
                                .frame(maxWidth: .infinity, minHeight: 100)
                        } else if visibleSkillRows.isEmpty {
                            Text(l.t(
                                "この期間にスキルに紐づく使用量はありません（未使用分を含めるには「未使用 (none) を表示」をオンにしてください）。",
                                "No skill-attributed usage in this period (enable \"Show (none)\" to include non-skill exchanges)."
                            ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 12)
                        } else {
                            // Top 10 Skills horizontal bar chart
                            let chartRows = Array(visibleSkillRows.prefix(10))
                            Chart(chartRows) { row in
                                BarMark(
                                    x: .value(metric.label(l), skillMetricValue(row)),
                                    y: .value("Skill", row.skill)
                                )
                                .foregroundStyle(row.isNoSkill ? CCRecTheme.muted : CCRecTheme.accent)
                                .annotation(position: .trailing) {
                                    Text(formatSkillMetric(row))
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(height: CGFloat(max(90, chartRows.count * 28 + 20)))

                            Divider()

                            // Detailed skill table
                            VStack(spacing: 0) {
                                skillTableHeader(l)
                                Divider()
                                ForEach(visibleSkillRows) { row in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(row.isNoSkill ? l.t("(スキルなし)", "(no skill)") : row.skill)
                                                .fontWeight(row.isNoSkill ? .regular : .medium)
                                                .foregroundStyle(row.isNoSkill ? .secondary : .primary)
                                            if !row.isNoSkill {
                                                Text(attributionDetail(row, l: l))
                                                    .font(.system(size: 10, design: .monospaced))
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        Text("\(row.sessions)").frame(width: 54, alignment: .trailing)
                                        Text("\(row.messages)").frame(width: 60, alignment: .trailing)
                                        Text(Formatters.tokens(row.inputTokens)).frame(width: 72, alignment: .trailing)
                                        Text(Formatters.tokens(row.outputTokens)).frame(width: 72, alignment: .trailing)
                                        Text(Formatters.tokens(row.cacheReadTokens)).frame(width: 82, alignment: .trailing)
                                        Text(Formatters.tokens(row.cacheCreationTokens)).frame(width: 82, alignment: .trailing)
                                        Text(formatSkillCost(row))
                                            .fontWeight(.semibold)
                                            .foregroundStyle(row.isNoSkill ? .secondary : CCRecTheme.accent)
                                            .frame(width: 82, alignment: .trailing)
                                    }
                                    .font(.system(.caption, design: .monospaced))
                                    .monospacedDigit()
                                    .padding(.vertical, 5)
                                    .padding(.horizontal, 6)
                                    Divider()
                                }
                            }

                            Text(l.t(
                                "期間内の応答だけを集計します。厳密 = Claude Code の attributionSkill に基づく集計 / 補完 = Skill ツール呼び出し・スラッシュコマンドからターン単位で推定。推定使用料は Anthropic 公開価格による目安です。",
                                "Only responses within the period count. Strict = Claude Code attributionSkill; Inferred = turn-level fallback from Skill tool calls & slash commands. Estimated cost uses Anthropic list prices."
                            ))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(6)
                }

                // By Model Table
                GroupBox(l.t("モデル別", "By Model")) {
                    if modelRows.isEmpty {
                        Text(l.t("データなし", "No data"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(8)
                    } else {
                        VStack(spacing: 0) {
                            modelTableHeader(l)
                            Divider()
                            ForEach(modelRows) { row in
                                HStack {
                                    Text(row.model).frame(maxWidth: .infinity, alignment: .leading)
                                    Text("\(row.messages)").frame(width: 72, alignment: .trailing)
                                    Text(Formatters.tokens(row.inputTokens)).frame(width: 78, alignment: .trailing)
                                    Text(Formatters.tokens(row.outputTokens)).frame(width: 78, alignment: .trailing)
                                    Text(Formatters.tokens(row.thinkingTokens)).frame(width: 78, alignment: .trailing)
                                    Text(Formatters.tokens(row.cacheReadTokens)).frame(width: 86, alignment: .trailing)
                                    Text(Formatters.tokens(row.cacheCreationTokens)).frame(width: 86, alignment: .trailing)
                                    Text(Formatters.usd(row.estCostUsd > 0 ? row.estCostUsd : nil)).frame(width: 76, alignment: .trailing)
                                }
                                .font(.system(.caption, design: .monospaced))
                                .monospacedDigit()
                                .padding(.vertical, 5)
                                .padding(.horizontal, 6)
                                Divider()
                            }
                        }
                    }
                }

                // By Project Table
                GroupBox(l.t("プロジェクト別", "By Project")) {
                    if projectRows.isEmpty {
                        Text(l.t("データなし", "No data"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(8)
                    } else {
                        let maxOut = max(Int64(1), projectRows.map(\.outputTokens).max() ?? 1)
                        VStack(spacing: 6) {
                            ForEach(projectRows) { row in
                                HStack(spacing: 10) {
                                    Text(row.project)
                                        .fontWeight(.medium)
                                        .frame(width: 170, alignment: .leading)
                                        .lineLimit(1)
                                    GeometryReader { geo in
                                        let ratio = Double(row.outputTokens) / Double(maxOut)
                                        RoundedRectangle(cornerRadius: 4)
                                            .fill(CCRecTheme.accent.opacity(0.7))
                                            .frame(width: max(4, geo.size.width * ratio), height: 10)
                                            .frame(maxHeight: .infinity, alignment: .center)
                                    }
                                    .frame(height: 16)
                                    Text("\(row.sessions) \(l.t("件", "sess"))")
                                        .frame(width: 56, alignment: .trailing)
                                    Text("\(Formatters.tokens(row.outputTokens)) out")
                                        .frame(width: 90, alignment: .trailing)
                                    Text(Formatters.usd(row.costUsd > 0 ? row.costUsd : nil))
                                        .frame(width: 72, alignment: .trailing)
                                }
                                .font(.system(.caption, design: .monospaced))
                                .monospacedDigit()
                            }
                        }
                        .padding(8)
                    }
                }
            }
            .padding(18)
        }
        .background(CCRecTheme.canvas)
        .task {
            await store.loadSkillUsage(days: days)
        }
        .onChange(of: days) { _, newDays in
            Task { await store.loadSkillUsage(days: newDays) }
        }
        .onChange(of: store.includeInferredSkills) { _, _ in
            Task { await store.loadSkillUsage(days: days) }
        }
        .onChange(of: store.selectedAccountId) { _, _ in
            Task { await store.loadSkillUsage(days: days) }
        }
    }

    private func skillTableHeader(_ l: L10n) -> some View {
        HStack {
            Text(l.t("スキル", "Skill")).frame(maxWidth: .infinity, alignment: .leading)
            Text(l.t("件数", "Sess")).frame(width: 54, alignment: .trailing)
            Text(l.t("応答", "Msgs")).frame(width: 60, alignment: .trailing)
            Text(l.t("入力", "Input")).frame(width: 72, alignment: .trailing)
            Text(l.t("出力", "Output")).frame(width: 72, alignment: .trailing)
            Text(l.t("キャッシュ読", "Cache R")).frame(width: 82, alignment: .trailing)
            Text(l.t("キャッシュ書", "Cache W")).frame(width: 82, alignment: .trailing)
            Text(l.t("推定使用料", "Est. USD")).frame(width: 82, alignment: .trailing)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
    }

    private func modelTableHeader(_ l: L10n) -> some View {
        HStack {
            Text(l.t("モデル", "Model")).frame(maxWidth: .infinity, alignment: .leading)
            Text(l.t("応答", "Msgs")).frame(width: 72, alignment: .trailing)
            Text(l.t("入力", "Input")).frame(width: 78, alignment: .trailing)
            Text(l.t("出力", "Output")).frame(width: 78, alignment: .trailing)
            Text("thinking").frame(width: 78, alignment: .trailing)
            Text(l.t("キャッシュ読", "Cache R")).frame(width: 86, alignment: .trailing)
            Text(l.t("キャッシュ書", "Cache W")).frame(width: 86, alignment: .trailing)
            Text(l.t("推定金額", "Est. USD")).frame(width: 76, alignment: .trailing)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
    }

    private func skillMetricValue(_ row: SkillUsageRow) -> Double {
        switch metric {
        case .estCostUsd: return row.estCostUsd ?? 0
        case .outputTokens: return Double(row.outputTokens)
        case .inputTokens: return Double(row.totalInputTokens)
        case .messages: return Double(row.messages)
        }
    }

    private func formatSkillMetric(_ row: SkillUsageRow) -> String {
        switch metric {
        case .estCostUsd: return formatSkillCost(row)
        default: return Formatters.tokens(Int64(skillMetricValue(row)))
        }
    }

    private func formatSkillCost(_ row: SkillUsageRow) -> String {
        guard let usd = row.estCostUsd else { return "–" }
        let base = String(format: "$%.2f", usd)
        return row.hasUnpricedModel ? "\(base)+" : base
    }

    private func attributionDetail(_ row: SkillUsageRow, l: L10n) -> String {
        if row.attributedMessages > 0 && row.inferredMessages > 0 {
            return l.t("厳密 \(row.attributedMessages) / 補完 \(row.inferredMessages)", "\(row.attributedMessages) strict / \(row.inferredMessages) inferred")
        } else if row.inferredMessages > 0 {
            return l.t("補完 \(row.inferredMessages)", "\(row.inferredMessages) inferred")
        }
        return l.t("厳密 \(row.attributedMessages)", "\(row.attributedMessages) strict")
    }

    private func formatMetric(_ value: Double) -> String {
        switch metric {
        case .estCostUsd: return String(format: "$%.2f", value)
        default: return Formatters.tokens(Int64(value))
        }
    }
}
