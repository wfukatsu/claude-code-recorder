import AppKit
import CCRecCore
import SwiftUI

/// Dedicated database purge screen with flexible range selection (older-than days, custom date range,
/// or full purge), account & project scoping, mandatory dry-run preview, and optional SQLite VACUUM.
struct DatabasePurgeView: View {
    @Bindable var store: AppStore

    @State private var scope: PurgeScope = .olderThan
    @State private var olderThanDays: Int = 90
    @State private var useFromDate: Bool = true
    @State private var fromDate: Date = Calendar.current.date(byAdding: .day, value: -90, to: Date()) ?? Date()
    @State private var useToDate: Bool = true
    @State private var toDate: Date = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
    @State private var selectedAccount: String = ""   // "" = current account, "*" = all accounts
    @State private var selectedProjectPath: String = ""
    @State private var runVacuumAfterPurge: Bool = true

    @State private var isWorking: Bool = false
    @State private var preview: PurgeResponse?
    @State private var lastResult: PurgeResponse?
    @State private var confirmPurge: Bool = false

    private static let dayPresets = [7, 30, 90, 180, 365]

    private var isRangeValid: Bool {
        switch scope {
        case .olderThan:
            return olderThanDays >= 1
        case .dateRange:
            if !useFromDate && !useToDate { return false }
            if useFromDate && useToDate {
                return Calendar.current.startOfDay(for: fromDate) <= Calendar.current.startOfDay(for: toDate)
            }
            return true
        case .all:
            return true
        }
    }

    private var effectiveAccountId: String {
        if !selectedAccount.isEmpty { return selectedAccount }
        return store.selectedAccountId ?? "*"
    }

    var body: some View {
        let l = store.l
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Title & header
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(l.t("データベース パージ", "Database Purge"))
                            .font(.title2)
                            .fontWeight(.semibold)
                        Text(l.t(
                            "期間・アカウント・プロジェクトで範囲を指定し、プレビュー確認後に記録をデータベースから削除します。Claude Code のトランスクリプト (~/.claude/projects) は消えません。",
                            "Select a range by period, account, and project, preview matching sessions, and purge them from the database. Claude Code transcripts (~/.claude/projects) are never deleted."
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                // Current DB overview
                GroupBox(l.t("現在のデータベース", "Current Database")) {
                    HStack(spacing: 20) {
                        if let db = store.databaseSummary {
                            statCell(l.t("ストレージ", "Storage"), db.storage)
                            if let size = db.sqliteSizeBytes {
                                statCell(l.t("ファイルサイズ", "File Size"), Formatters.bytes(size))
                            }
                            statCell(l.t("接続先", "Contact Points"), db.maskedContactPoints)
                        } else {
                            statCell(l.t("データの場所", "Home"), store.paths.home.path)
                        }
                        Spacer()
                        if store.databaseSummary?.isSQLite == true {
                            Button(l.t("VACUUM のみ実行", "Run VACUUM")) {
                                isWorking = true
                                Task {
                                    _ = await store.runVacuum()
                                    isWorking = false
                                }
                            }
                            .disabled(isWorking)
                        }
                    }
                    .padding(6)
                }

                // Purge Range Configuration
                GroupBox(l.t("パージ範囲の指定", "Purge Scope")) {
                    VStack(alignment: .leading, spacing: 14) {
                        // Period scope selector
                        VStack(alignment: .leading, spacing: 8) {
                            Text(l.t("期間の範囲", "Time Range"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Picker("", selection: $scope) {
                                Text(l.t("N 日より前", "Older than N days")).tag(PurgeScope.olderThan)
                                Text(l.t("日付範囲を指定", "Date Range")).tag(PurgeScope.dateRange)
                                Text(l.t("すべての期間", "All Time")).tag(PurgeScope.all)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }

                        // Scope-specific controls
                        switch scope {
                        case .olderThan:
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    ForEach(Self.dayPresets, id: \.self) { days in
                                        Button(l.t("\(days)日", "\(days)d")) {
                                            olderThanDays = days
                                        }
                                        .buttonStyle(.bordered)
                                        .tint(olderThanDays == days ? CCRecTheme.accent : nil)
                                    }
                                    Spacer()
                                    Stepper(
                                        l.t("\(olderThanDays) 日以上前", "Older than \(olderThanDays) days"),
                                        value: $olderThanDays,
                                        in: 1...3650
                                    )
                                    .frame(width: 210)
                                }
                                let cutoffDate = Calendar.current.date(byAdding: .day, value: -olderThanDays, to: Date()) ?? Date()
                                Text(l.t(
                                    "基準日時: \(Formatters.timestamp(cutoffDate)) より前に最終更新されたセッションが対象です。",
                                    "Targets sessions last active before \(Formatters.timestamp(cutoffDate))."
                                ))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }

                        case .dateRange:
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 16) {
                                    Toggle(l.t("開始日以降", "From date"), isOn: $useFromDate)
                                        .frame(width: 115, alignment: .leading)
                                    DatePicker("", selection: $fromDate, displayedComponents: .date)
                                        .labelsHidden()
                                        .disabled(!useFromDate)

                                    Text("〜").foregroundStyle(.secondary)

                                    Toggle(l.t("終了日まで", "To date (inclusive)"), isOn: $useToDate)
                                        .frame(width: 135, alignment: .leading)
                                    DatePicker("", selection: $toDate, displayedComponents: .date)
                                        .labelsHidden()
                                        .disabled(!useToDate)
                                    Spacer()
                                }
                                if !isRangeValid {
                                    Label(
                                        l.t("開始日または終了日を指定し、開始日 ≦ 終了日となるように設定してください。",
                                            "Enable at least one bound and ensure From date ≤ To date."),
                                        systemImage: "exclamationmark.triangle.fill"
                                    )
                                    .font(.caption)
                                    .foregroundStyle(CCRecTheme.bad)
                                } else {
                                    Text(l.t(
                                        "終了日はその日の 23:59 まで含みます。",
                                        "End date is inclusive (through 23:59 local time)."
                                    ))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                            }

                        case .all:
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(CCRecTheme.bad)
                                Text(l.t(
                                    "指定したアカウント・プロジェクト内のすべてのセッションをデータベースから削除します。",
                                    "All sessions matching the selected account and project filters will be purged from the database."
                                ))
                                .font(.caption)
                                .foregroundStyle(CCRecTheme.bad)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(CCRecTheme.bad.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                        }

                        Divider()

                        // Account & Project filters
                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(l.t("対象アカウント", "Target Account"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Picker("", selection: $selectedAccount) {
                                    Text(l.t("すべてのアカウント", "All Accounts")).tag("*")
                                    ForEach(store.accounts) { acc in
                                        Text(acc.label).tag(acc.accountId)
                                    }
                                }
                                .labelsHidden()
                                .frame(minWidth: 200)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text(l.t("対象プロジェクト", "Target Project"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Picker("", selection: $selectedProjectPath) {
                                    Text(l.t("すべてのプロジェクト", "All Projects")).tag("")
                                    ForEach(store.availableProjectPaths, id: \.self) { path in
                                        Text(path == "(no project)" ? l.t("(プロジェクトなし)", "(no project)") : path)
                                            .tag(path)
                                    }
                                }
                                .labelsHidden()
                                .frame(minWidth: 260)
                            }
                            Spacer()
                        }

                        if store.databaseSummary?.isSQLite == true {
                            Toggle(
                                l.t("パージ後に SQLite VACUUM を実行してファイルサイズを縮小する", "Run SQLite VACUUM after purge to reclaim disk space"),
                                isOn: $runVacuumAfterPurge
                            )
                            .font(.callout)
                        }

                        Divider()

                        // Action buttons
                        HStack(spacing: 12) {
                            Button {
                                runPreview()
                            } label: {
                                Label(
                                    isWorking ? l.t("確認中…", "Checking…") : l.t("対象をプレビュー (Dry-Run)", "Preview Matching Sessions"),
                                    systemImage: "magnifyingglass"
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isWorking || !isRangeValid)

                            if let p = preview, p.matchedSessions > 0 {
                                Button(role: .destructive) {
                                    confirmPurge = true
                                } label: {
                                    Label(
                                        l.t("\(p.matchedSessions) 件をパージ実行…", "Purge \(p.matchedSessions) Session(s)…"),
                                        systemImage: "trash.fill"
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(CCRecTheme.bad)
                                .disabled(isWorking)
                            }

                            Spacer()
                        }
                    }
                    .padding(8)
                }

                // Last execution result banner
                if let res = lastResult, !res.dryRun {
                    GroupBox(l.t("パージ完了", "Purge Completed")) {
                        HStack(spacing: 18) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title2)
                                .foregroundStyle(CCRecTheme.good)
                            statCell(l.t("削除セッション", "Sessions Deleted"), "\(res.deletedSessions)")
                            statCell(l.t("削除レコード", "Records Deleted"), "\(res.deletedRecords)")
                            statCell(l.t("削除本文", "Contents Deleted"), "\(res.deletedContents)")
                            if res.vacuumed {
                                statCell(
                                    "VACUUM",
                                    "\(Formatters.bytes(res.beforeBytes)) → \(Formatters.bytes(res.afterBytes)) (-\(Formatters.bytes(res.reclaimedBytes)))"
                                )
                            }
                            Spacer()
                        }
                        .padding(6)
                    }
                }

                // Preview table
                if let p = preview {
                    GroupBox(l.t("プレビュー結果: \(p.matchedSessions) 件が対象", "Preview: \(p.matchedSessions) Session(s) Matched")) {
                        if p.sessions.isEmpty {
                            Text(l.t("指定した範囲に一致するセッションはありません。", "No sessions match the selected range."))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                        } else {
                            VStack(spacing: 0) {
                                HStack {
                                    Text(l.t("最終更新", "Last Active")).frame(width: 125, alignment: .leading)
                                    Text(l.t("タイトル", "Title")).frame(maxWidth: .infinity, alignment: .leading)
                                    Text(l.t("プロジェクト", "Project")).frame(width: 160, alignment: .leading)
                                    Text(l.t("アカウント", "Account")).frame(width: 130, alignment: .leading)
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 5)
                                .padding(.horizontal, 6)
                                Divider()
                                ScrollView {
                                    LazyVStack(spacing: 0) {
                                        ForEach(p.sessions) { item in
                                            HStack {
                                                Text(Formatters.timestamp(item.lastDate))
                                                    .font(.system(.caption, design: .monospaced))
                                                    .frame(width: 125, alignment: .leading)
                                                Text(item.displayTitle)
                                                    .lineLimit(1)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                                Text(item.projectName)
                                                    .foregroundStyle(CCRecTheme.accent)
                                                    .lineLimit(1)
                                                    .frame(width: 160, alignment: .leading)
                                                Text(item.accountId)
                                                    .font(.system(.caption2, design: .monospaced))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                                    .frame(width: 130, alignment: .leading)
                                            }
                                            .font(.caption)
                                            .padding(.vertical, 5)
                                            .padding(.horizontal, 6)
                                            Divider()
                                        }
                                    }
                                }
                                .frame(maxHeight: 280)
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
        .background(CCRecTheme.canvas)
        .onAppear {
            if selectedAccount.isEmpty {
                selectedAccount = store.selectedAccountId ?? "*"
            }
            store.refreshLocalIndicators()
        }
        // Always invalidate stale preview whenever range parameters change.
        .onChange(of: scope) { _, _ in preview = nil }
        .onChange(of: olderThanDays) { _, _ in preview = nil }
        .onChange(of: useFromDate) { _, _ in preview = nil }
        .onChange(of: fromDate) { _, _ in preview = nil }
        .onChange(of: useToDate) { _, _ in preview = nil }
        .onChange(of: toDate) { _, _ in preview = nil }
        .onChange(of: selectedAccount) { _, _ in preview = nil }
        .onChange(of: selectedProjectPath) { _, _ in preview = nil }
        .confirmationDialog(
            l.t("本当に \(preview?.matchedSessions ?? 0) 件のセッションをパージしますか？",
                "Permanently purge \(preview?.matchedSessions ?? 0) session(s)?"),
            isPresented: $confirmPurge,
            titleVisibility: .visible
        ) {
            Button(l.t("パージを実行する", "Purge Permanently"), role: .destructive) {
                executePurge()
            }
            Button(l.t("キャンセル", "Cancel"), role: .cancel) {}
        } message: {
            Text(l.t(
                "データベースから該当セッションの記録・使用量・未共有の本文を完全に削除します。この操作は元に戻せません。",
                "Permanently removes matching sessions, usage records, and unshared content from the database. This action cannot be undone."
            ))
        }
    }

    private func buildRequest(dryRun: Bool) -> PurgeRequest {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = .current
        return PurgeRequest(
            scope: scope,
            olderThanDays: scope == .olderThan ? olderThanDays : nil,
            from: (scope == .dateRange && useFromDate) ? formatter.string(from: fromDate) : nil,
            to: (scope == .dateRange && useToDate) ? formatter.string(from: toDate) : nil,
            accountId: effectiveAccountId,
            projectPath: selectedProjectPath.isEmpty ? nil : selectedProjectPath,
            vacuum: runVacuumAfterPurge,
            dryRun: dryRun
        )
    }

    private func runPreview() {
        isWorking = true
        lastResult = nil
        let req = buildRequest(dryRun: true)
        Task {
            preview = await store.purgeDatabase(req)
            isWorking = false
        }
    }

    private func executePurge() {
        isWorking = true
        let req = buildRequest(dryRun: false)
        Task {
            if let res = await store.purgeDatabase(req) {
                lastResult = res
                preview = nil
            }
            isWorking = false
        }
    }

    private func statCell(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.system(.callout, design: .monospaced)).fontWeight(.medium).lineLimit(1)
        }
    }
}
