import CCRecCore
import SwiftUI

struct StatusView: View {
    @Bindable var store: AppStore

    var body: some View {
        let l = store.l
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(l.t("状態と診断", "Status and Checks"))
                        .font(.title2)
                        .fontWeight(.semibold)
                    Spacer()
                    Button {
                        Task { await store.ingestNow() }
                    } label: {
                        Label(store.isIngesting ? l.t("取り込み中…", "Ingesting…") : l.t("今すぐ取り込む", "Ingest Now"), systemImage: "arrow.down.circle")
                    }
                    .disabled(store.isIngesting)

                    Button {
                        Task { await store.loadStatus() }
                    } label: {
                        Label(l.t("更新", "Refresh"), systemImage: "arrow.clockwise")
                    }
                }

                // Checks section
                GroupBox(l.t("確認 (Doctor)", "Checks (Doctor)")) {
                    VStack(alignment: .leading, spacing: 10) {
                        checkRow(
                            title: l.t("Claude Code フック", "Claude Code hooks"),
                            ok: store.hooksInstalled,
                            detail: store.hooksInstalled ? store.paths.userSettingsFile.path : l.t("未導入", "Not installed")
                        ) {
                            if !store.hooksInstalled {
                                Button(l.t("フックを導入", "Install Hooks")) { store.installHooks() }
                                    .buttonStyle(.borderedProminent)
                            }
                        }

                        let stuck = store.queueSummary.waiting > 0
                            && (store.queueSummary.oldestWaiting.map { Date().timeIntervalSince($0) > SpoolQueue.stuckThresholdSeconds } ?? false)
                        checkRow(
                            title: l.t("キューのセッションが記録されている", "Queued sessions are recorded"),
                            ok: !stuck,
                            detail: waitingDetail
                        ) {
                            if store.queueSummary.waiting > 0 {
                                Button(l.t("今すぐ取り込む", "Ingest Now")) {
                                    Task { await store.ingestNow() }
                                }
                            }
                        }

                        checkRow(
                            title: l.t("キューが読める", "Queue entries are readable"),
                            ok: store.queueSummary.unreadable == 0,
                            detail: l.t("読めないキュー \(store.queueSummary.unreadable) 件", "\(store.queueSummary.unreadable) unreadable")
                        ) { EmptyView() }

                        checkRow(
                            title: l.t("エンジン状態", "Engine"),
                            ok: !isEngineError,
                            detail: engineDetail
                        ) { EmptyView() }
                    }
                    .padding(6)
                }

                // Environment section
                if let status = store.statusResponse {
                    GroupBox(l.t("環境", "Environment")) {
                        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                            envRow("Java", status.java ?? "–")
                            envRow(l.t("データの場所", "Data folder"), status.home ?? store.paths.home.path)
                            envRow(l.t("保存先", "Storage"), status.database?.storage ?? "–")
                            envRow(l.t("接続先", "Connection"), status.database?.contactPoints ?? "–")
                            envRow(l.t("記録アカウント数", "Recorded accounts"), "\(status.accounts ?? 0)")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                    }

                    // Active hook queue
                    GroupBox(l.t("フックが保持しているセッション", "Sessions the Hooks Hold")) {
                        if let entries = status.queue?.entries, !entries.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(entries) { entry in
                                    HStack {
                                        Text(entry.sessionId)
                                            .font(.system(.caption, design: .monospaced))
                                        Spacer()
                                        Text(entry.lastEvent ?? "–")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text(entry.waiting ? l.t("未記録", "Waiting") : l.t("記録済み", "Recorded"))
                                            .font(.caption)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background((entry.waiting ? CCRecTheme.accent : CCRecTheme.good).opacity(0.16), in: Capsule())
                                            .foregroundStyle(entry.waiting ? CCRecTheme.accent : CCRecTheme.good)
                                    }
                                }
                            }
                            .padding(6)
                        } else {
                            Text(l.t("フックが保持しているセッションはありません。", "The hooks hold no session."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(6)
                        }
                    }

                    // Ingest log tail
                    GroupBox(l.t("取り込みログ（末尾）", "Ingest Log (end)")) {
                        if let lines = status.ingestLog, !lines.isEmpty {
                            ScrollView {
                                Text(lines.joined(separator: "\n"))
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 220)
                            .padding(6)
                        } else {
                            Text(l.t("まだ取り込みログがありません。", "There is no ingest log yet."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(6)
                        }
                    }
                }
            }
            .padding(18)
        }
        .background(CCRecTheme.canvas)
        .task {
            await store.loadStatus()
        }
    }

    // Kept out of the view: long expressions in one take the compiler too long.
    private var waitingDetail: String {
        let waiting = store.queueSummary.waiting
        if waiting == 0 { return store.l.t("未記録なし", "None waiting") }
        return store.l.t("\(waiting) 件が待機中", "\(waiting) waiting")
    }

    private var engineDetail: String {
        let l = store.l
        let mode = store.engineMode.title(l)
        return store.engineState.label(l) + l.t(" · モード: \(mode)", " · Mode: \(mode)")
    }

    private var isEngineError: Bool {
        if case .failed = store.engineState { return true }
        return false
    }

    private func checkRow<Action: View>(
        title: String,
        ok: Bool,
        detail: String,
        @ViewBuilder action: () -> Action
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .foregroundStyle(ok ? CCRecTheme.good : CCRecTheme.bad)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            action()
        }
    }

    private func envRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
        }
    }
}
