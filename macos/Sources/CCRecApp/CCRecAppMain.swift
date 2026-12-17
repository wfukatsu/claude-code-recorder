import AppKit
import CCRecCore
import SwiftUI

@main
struct CCRecApp: App {
    @State private var store = AppStore()

    var body: some Scene {
        WindowGroup("CCRec", id: MainWindow.id) {
            MainWindowView(store: store)
                .preferredColorScheme(store.appearance.colorScheme)
                .frame(minWidth: 940, minHeight: 600)
                .onAppear { store.mainWindowAppeared() }
                .onDisappear { store.mainWindowDisappeared() }
        }
        .commands {
            MainWindowCommands(store: store)
            CommandGroup(after: .newItem) {
                Button(store.l.t("今すぐ取り込む", "Ingest Now")) {
                    Task { await store.ingestNow() }
                }
                .keyboardShortcut("r", modifiers: .command)

                Button(store.l.t("セッション検索", "Search Sessions")) {
                    store.selectedSection = .sessions
                    store.focusSearchTrigger += 1
                }
                .keyboardShortcut("k", modifiers: .command)

                Button(store.l.t("会話内を検索", "Find in Session")) {
                    store.selectedSection = .sessions
                    store.focusFindTrigger += 1
                }
                .keyboardShortcut("f", modifiers: .command)

                Button(store.l.t("Markdown で書き出す…", "Export Markdown…")) {
                    if let sid = store.selectedSessionId {
                        let title = store.selectedSummary?.title
                            ?? store.sessions.first(where: { $0.sessionId == sid })?.displayTitle
                            ?? sid
                        Task { await store.exportMarkdown(sessionId: sid, title: title) }
                    }
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(store.selectedSessionId == nil)

                Divider()

                ForEach(Array(SidebarSection.allCases.enumerated()), id: \.element.id) { idx, section in
                    Button(section.title(store.l)) {
                        store.selectedSection = section
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(idx + 1)")), modifiers: .command)
                }
            }
        }

        MenuBarExtra {
            MenuBarView(store: store)
                .preferredColorScheme(store.appearance.colorScheme)
        } label: {
            Image(systemName: menuBarSymbolName)
                .accessibilityLabel("CCRec")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(store: store)
                .preferredColorScheme(store.appearance.colorScheme)
        }
    }

    private var menuBarSymbolName: String {
        if store.hasAlert { return "exclamationmark.circle.fill" }
        if store.isPaused { return "record.circle" }
        return "record.circle.fill"
    }
}

enum MainWindow {
    static let id = "main"

    /// Brings the main window to the front, or opens one where there is none.
    @MainActor
    static func show(_ openWindow: OpenWindowAction) {
        NSApp.activate(ignoringOtherApps: true)
        let open = NSApp.windows.first { window in
            // SwiftUI names a scene's windows after the scene: "main-AppWindow-1".
            window.identifier?.rawValue.hasPrefix("\(id)-") == true && (window.isVisible || window.isMiniaturized)
        }
        if let open {
            open.deminiaturize(nil)
            open.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: id)
        }
    }
}

private struct MainWindowCommands: Commands {
    let store: AppStore
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(before: .windowList) {
            Button(store.l.t("メインウィンドウを開く", "Open Main Window")) {
                MainWindow.show(openWindow)
            }
            .keyboardShortcut("0", modifiers: .command)
        }
    }
}

private struct MainWindowView: View {
    @Bindable var store: AppStore
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let l = store.l
        ZStack {
            NavigationSplitView {
                VStack(spacing: 0) {
                    List(SidebarSection.allCases, selection: $store.selectedSection) { section in
                        Label(section.title(l), systemImage: section.systemImage)
                            .tag(section)
                    }
                    .listStyle(.sidebar)

                    Divider()

                    // Account switcher pinned at bottom of sidebar
                    VStack(alignment: .leading, spacing: 4) {
                        Text(l.t("アカウント", "Account"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if store.accounts.isEmpty {
                            Text(l.t("記録なし", "No accounts"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Picker(l.t("アカウント", "Account"), selection: Binding(
                                get: { store.selectedAccountId ?? "" },
                                set: { newId in
                                    store.selectedAccountId = newId
                                    store.selectedSessionId = nil
                                    Task {
                                        await store.loadSessions()
                                        if store.selectedSection == .network {
                                            await store.loadCrossSessionNetwork()
                                        }
                                    }
                                }
                            )) {
                                ForEach(store.accounts) { account in
                                    Text(account.label).tag(account.accountId)
                                }
                            }
                            .labelsHidden()
                        }
                    }
                    .padding(10)
                }
                .navigationSplitViewColumnWidth(min: 185, ideal: 210, max: 250)
            } detail: {
                VStack(spacing: 0) {
                    if store.hookPathMismatch {
                        HStack {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(CCRecTheme.accent)
                            Text(l.t("アプリの移動により Claude Code のフックパスが古くなっています。", "Claude Code hook path points to a moved app location."))
                                .font(.caption)
                            Spacer()
                            Button(l.t("ワンクリック修復", "Repair Now")) { store.installHooks() }
                                .font(.caption)
                                .buttonStyle(.borderedProminent)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(CCRecTheme.accent.opacity(0.14))
                    }

                    if let error = store.errorMessage {
                        HStack {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(CCRecTheme.bad)
                            Text(error).font(.caption).lineLimit(2)
                            Spacer()
                            Button(l.t("閉じる", "Dismiss")) { store.errorMessage = nil }
                                .font(.caption)
                                .buttonStyle(.borderless)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(CCRecTheme.bad.opacity(0.12))
                    }

                    if let notice = store.noticeMessage {
                        HStack {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(CCRecTheme.good)
                            Text(notice).font(.caption).lineLimit(2)
                            Spacer()
                            Button(l.t("閉じる", "Dismiss")) { store.noticeMessage = nil }
                                .font(.caption)
                                .buttonStyle(.borderless)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(CCRecTheme.good.opacity(0.12))
                    }

                    switch store.selectedSection {
                    case .sessions:
                        SessionsWorkspaceView(store: store)
                    case .usage:
                        UsageView(store: store)
                    case .network:
                        NetworkAuditView(store: store)
                    case .coach:
                        PromptCoachView(store: store)
                    case .purge:
                        DatabasePurgeView(store: store)
                    case .status:
                        StatusView(store: store)
                    case .extensions:
                        ExtensionsView(store: store)
                    case .optimizer:
                        SetupOptimizerView(store: store)
                    }
                }
            }
            .blur(radius: store.isLocked ? 14 : 0)
            .disabled(store.isLocked)

            if store.isLocked {
                VStack(spacing: 14) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(CCRecTheme.accent)
                    Text(l.t("CCRec はロックされています", "CCRec is Locked"))
                        .font(.title3)
                        .fontWeight(.semibold)
                    Button(l.t("Touch ID / パスワードでロック解除", "Unlock with Touch ID / Password")) {
                        Task { await store.unlockWithBiometrics() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(32)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .sheet(isPresented: $store.showOnboarding) {
            OnboardingView(store: store)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    store.showOnboarding = true
                } label: {
                    Label(l.t("セットアップ", "Setup"), systemImage: "wand.and.stars")
                }
                .help(l.t("初期セットアップを開く", "Open Setup Wizard"))

                Button {
                    Task { await store.ingestNow() }
                } label: {
                    Label(l.t("今すぐ取り込む", "Ingest Now"), systemImage: "arrow.down.circle")
                }
                .disabled(store.isIngesting)

                Button {
                    Task { await store.loadInitialData() }
                } label: {
                    Label(l.t("更新", "Refresh"), systemImage: "arrow.clockwise")
                }

                Button {
                    NSApp.activate(ignoringOtherApps: true)
                    openSettings()
                } label: {
                    Label(l.t("設定", "Settings"), systemImage: "gearshape")
                }
                .help(l.t("設定を開く (⌘,)", "Open Settings (⌘,)"))
            }
        }
    }
}
