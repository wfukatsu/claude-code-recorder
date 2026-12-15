import AppKit
import CCRecCore
import SwiftUI

struct MenuBarView: View {
    @Bindable var store: AppStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header: recording status + pause toggle
            HStack(spacing: 8) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 1) {
                    Text(statusHeadline)
                        .font(.headline)
                    Text(store.engineState.label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    store.togglePause()
                } label: {
                    Image(systemName: store.isPaused ? "play.fill" : "pause.fill")
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.bordered)
                .help(store.isPaused ? "記録を再開" : "記録を一時停止")
            }

            if store.hasAlert {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(CCRecTheme.bad)
                    Text(alertText)
                        .font(.caption)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(8)
                .background(CCRecTheme.bad.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            }

            Divider()

            // Today's summary (from lightweight summary-cache.json — zero JVM wake-up)
            HStack {
                Text("今日")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let today = store.summaryCache?.today {
                    HStack(spacing: 8) {
                        Text(Formatters.usd(today.costUsd ?? today.estCostUsd))
                            .fontWeight(.semibold)
                        Text("·")
                            .foregroundStyle(.secondary)
                        Text("\(Formatters.tokens(today.outputTokens)) out")
                        Text("·")
                            .foregroundStyle(.secondary)
                        Text("\(today.sessions)件")
                    }
                    .font(.system(.caption, design: .monospaced))
                    .monospacedDigit()
                } else {
                    Text("記録なし")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            // Recent sessions
            Text("最近のセッション")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let recent = store.summaryCache?.recentSessions, !recent.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(recent.prefix(5)) { item in
                        Button {
                            store.selectedSection = .sessions
                            store.selectSession(item.sessionId)
                            openMainWindow()
                        } label: {
                            HStack(alignment: .top, spacing: 6) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.displayTitle)
                                        .font(.callout)
                                        .lineLimit(1)
                                        .foregroundStyle(.primary)
                                    HStack(spacing: 4) {
                                        Text(item.projectName)
                                        if let branch = item.gitBranch, !branch.isEmpty {
                                            Text("(\(branch))")
                                        }
                                        if let model = item.model, !model.isEmpty {
                                            Text("· \(model)")
                                        }
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                }
                                Spacer()
                                Text(Formatters.relativeDate(item.lastActivityDate))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            .padding(.vertical, 4)
                            .padding(.horizontal, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                Text("まだセッションがありません")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            }

            Divider()

            // Quick actions
            HStack {
                Button {
                    Task { await store.ingestNow() }
                } label: {
                    Label(store.isIngesting ? "取り込み中…" : "今すぐ取り込む", systemImage: "arrow.clockwise")
                }
                .disabled(store.isIngesting)
                .buttonStyle(.plain)
                Spacer()
                Text("待機中: \(store.queueSummary.waiting)件")
                    .font(.caption2)
                    .foregroundStyle(store.queueSummary.waiting > 0 ? CCRecTheme.accent : .secondary)
                    .monospacedDigit()
            }

            Button {
                openMainWindow()
            } label: {
                HStack {
                    Label("メインウィンドウを開く", systemImage: "macwindow")
                    Spacer()
                    Text("⌘0").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            Button {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            } label: {
                HStack {
                    Label("設定…", systemImage: "gearshape")
                    Spacer()
                    Text("⌘,").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            Divider()

            Button {
                Task {
                    await store.supervisor.stop()
                    NSApp.terminate(nil)
                }
            } label: {
                HStack {
                    Text("CCRec を終了")
                    Spacer()
                    Text("⌘Q").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(width: 320)
        .onAppear {
            store.refreshLocalIndicators()
        }
    }

    private func openMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }

    private var statusDotColor: Color {
        if store.hasAlert { return CCRecTheme.bad }
        if store.isPaused { return CCRecTheme.muted }
        if store.isIngesting { return CCRecTheme.accent }
        return CCRecTheme.good
    }

    private var statusHeadline: String {
        if store.isPaused { return "一時停止中" }
        if !store.hooksInstalled { return "フック未設定" }
        if store.isIngesting { return "取り込み中…" }
        return "記録中 (フック有効)"
    }

    private var alertText: String {
        if !store.hooksInstalled { return "Claude Code のフックが未設定です。状態画面から導入できます。" }
        if store.queueSummary.unreadable > 0 { return "読めないキューが \(store.queueSummary.unreadable) 件あります。" }
        if case .failed(let msg) = store.engineState { return msg }
        return "未記録のセッションが 10 分以上滞留しています。"
    }
}
