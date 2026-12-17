import AppKit
import CCRecCore
import SwiftUI

struct MenuBarView: View {
    @Bindable var store: AppStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    private var l: L10n { store.l }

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
                    Text(store.engineState.label(l))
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
                .help(store.isPaused ? l.t("記録を再開", "Resume recording") : l.t("記録を一時停止", "Pause recording"))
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
                Text(l.t("今日", "Today"))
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
                        Text(sessionCount(today.sessions))
                    }
                    .font(.system(.caption, design: .monospaced))
                    .monospacedDigit()
                } else {
                    Text(l.t("記録なし", "Nothing recorded"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            // Recent sessions
            Text(l.t("最近のセッション", "Recent Sessions"))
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
                                Text(Formatters.relativeDate(item.lastActivityDate, store.l))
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
                Text(l.t("まだセッションがありません", "No sessions yet"))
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
                    Label(store.isIngesting ? l.t("取り込み中…", "Ingesting…") : l.t("今すぐ取り込む", "Ingest Now"), systemImage: "arrow.clockwise")
                }
                .disabled(store.isIngesting)
                .buttonStyle(.plain)
                Spacer()
                Text(l.t("待機中: \(store.queueSummary.waiting)件", "Waiting: \(store.queueSummary.waiting)"))
                    .font(.caption2)
                    .foregroundStyle(store.queueSummary.waiting > 0 ? CCRecTheme.accent : .secondary)
                    .monospacedDigit()
            }

            Button {
                openMainWindow()
            } label: {
                HStack {
                    Label(l.t("メインウィンドウを開く", "Open Main Window"), systemImage: "macwindow")
                    Spacer()
                    Text("⌘0").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .keyboardShortcut("0", modifiers: .command)

            Button {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            } label: {
                HStack {
                    Label(l.t("設定…", "Settings…"), systemImage: "gearshape")
                    Spacer()
                    Text("⌘,").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .keyboardShortcut(",", modifiers: .command)

            Divider()

            Button {
                Task {
                    await store.supervisor.stop()
                    NSApp.terminate(nil)
                }
            } label: {
                HStack {
                    Text(l.t("CCRec を終了", "Quit CCRec"))
                    Spacer()
                    Text("⌘Q").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q", modifiers: .command)
        }
        .padding(12)
        .frame(width: 320)
        .onAppear {
            store.refreshLocalIndicators()
        }
    }

    private func sessionCount(_ count: Int) -> String {
        l.t("\(count)件", count == 1 ? "1 session" : "\(count) sessions")
    }

    private func openMainWindow() {
        MainWindow.show(openWindow)
    }

    private var statusDotColor: Color {
        if store.hasAlert { return CCRecTheme.bad }
        if store.isPaused { return CCRecTheme.muted }
        if store.isIngesting { return CCRecTheme.accent }
        return CCRecTheme.good
    }

    private var statusHeadline: String {
        if store.isPaused { return l.t("一時停止中", "Paused") }
        if !store.hooksInstalled { return l.t("フック未設定", "Hooks Not Installed") }
        if store.isIngesting { return l.t("取り込み中…", "Ingesting…") }
        return l.t("記録中 (フック有効)", "Recording (hooks on)")
    }

    private var alertText: String {
        if !store.hooksInstalled {
            return l.t(
                "Claude Code のフックが未設定です。状態画面から導入できます。",
                "The Claude Code hooks are not installed. You can install them on the Status screen.")
        }
        let unreadable = store.queueSummary.unreadable
        if unreadable > 0 {
            return l.t("読めないキューが \(unreadable) 件あります。", "Queue entries that cannot be read: \(unreadable)")
        }
        if case .failed(let error) = store.engineState { return error.text(l) }
        return l.t("未記録のセッションが 10 分以上滞留しています。", "Sessions have been waiting to be recorded for over 10 minutes.")
    }
}
