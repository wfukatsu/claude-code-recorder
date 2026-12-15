import CCRecCore
import SwiftUI

struct StatusView: View {
    @Bindable var store: AppStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("状態と診断")
                        .font(.title2)
                        .fontWeight(.semibold)
                    Spacer()
                    Button {
                        Task { await store.ingestNow() }
                    } label: {
                        Label(store.isIngesting ? "取り込み中…" : "今すぐ取り込む", systemImage: "arrow.down.circle")
                    }
                    .disabled(store.isIngesting)

                    Button {
                        Task { await store.loadStatus() }
                    } label: {
                        Label("更新", systemImage: "arrow.clockwise")
                    }
                }

                // Checks section
                GroupBox("確認 (Doctor)") {
                    VStack(alignment: .leading, spacing: 10) {
                        checkRow(
                            title: "Claude Code フック",
                            ok: store.hooksInstalled,
                            detail: store.hooksInstalled ? store.paths.userSettingsFile.path : "未導入"
                        ) {
                            if !store.hooksInstalled {
                                Button("フックを導入") { store.installHooks() }
                                    .buttonStyle(.borderedProminent)
                            }
                        }

                        let stuck = store.queueSummary.waiting > 0
                            && (store.queueSummary.oldestWaiting.map { Date().timeIntervalSince($0) > SpoolQueue.stuckThresholdSeconds } ?? false)
                        checkRow(
                            title: "キューのセッションが記録されている",
                            ok: !stuck,
                            detail: store.queueSummary.waiting == 0 ? "未記録なし" : "\(store.queueSummary.waiting) 件が待機中"
                        ) {
                            if store.queueSummary.waiting > 0 {
                                Button("今すぐ取り込む") {
                                    Task { await store.ingestNow() }
                                }
                            }
                        }

                        checkRow(
                            title: "キューが読める",
                            ok: store.queueSummary.unreadable == 0,
                            detail: "読めないキュー \(store.queueSummary.unreadable) 件"
                        ) { EmptyView() }

                        checkRow(
                            title: "エンジン状態",
                            ok: !isEngineError,
                            detail: "\(store.engineState.label) · モード: \(store.engineMode.title)"
                        ) { EmptyView() }
                    }
                    .padding(6)
                }

                // Environment section
                if let status = store.statusResponse {
                    GroupBox("環境") {
                        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                            envRow("Java", status.java ?? "–")
                            envRow("データの場所", status.home ?? store.paths.home.path)
                            envRow("保存先", status.database?.storage ?? "–")
                            envRow("接続先", status.database?.contactPoints ?? "–")
                            envRow("記録アカウント数", "\(status.accounts ?? 0)")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                    }

                    // Active hook queue
                    GroupBox("フックが保持しているセッション") {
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
                                        Text(entry.waiting ? "未記録" : "記録済み")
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
                            Text("フックが保持しているセッションはありません。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(6)
                        }
                    }

                    // Ingest log tail
                    GroupBox("取り込みログ（末尾）") {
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
                            Text("まだ取り込みログがありません。")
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
