import AppKit
import CCRecCore
import SwiftUI

// MARK: - Sheets and messages

extension View {
    /// The sheets that change extensions, and the confirmation that comes before every change.
    func extensionManaging(_ store: AppStore) -> some View {
        modifier(ExtensionManaging(store: store, manager: store.extensionManager))
    }
}

private struct ExtensionManaging: ViewModifier {
    let store: AppStore
    @Bindable var manager: ExtensionManager

    func body(content: Content) -> some View {
        content
            .sheet(item: $manager.sheet) { sheet in
                Group {
                    switch sheet {
                    case .plugins: PluginsSheet(store: store, manager: manager)
                    case .make: MakeSheet(store: store, manager: manager)
                    case .package: PackageSheet(store: store, manager: manager)
                    case .editor(let editing): EditorSheet(store: store, manager: manager, editing: editing)
                    case .options(let plugin, let options): OptionsSheet(l: store.l, manager: manager, plugin: plugin, options: options)
                    }
                }
                .sheet(item: $manager.pending) { ConfirmSheet(l: store.l, manager: manager, pending: $0) }
            }
            // One over another: the confirmation belongs to the sheet that is open.
            .sheet(item: Binding(get: { manager.sheet == nil ? manager.pending : nil }, set: { if $0 == nil, manager.sheet == nil { manager.pending = nil } })) {
                ConfirmSheet(l: store.l, manager: manager, pending: $0)
            }
    }
}

private struct ConfirmSheet: View {
    let l: L10n
    let manager: ExtensionManager
    let pending: ExtensionManager.Pending

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(pending.title).font(.headline)
            if !pending.facts.isEmpty {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                    ForEach(pending.facts, id: \.name) { fact in
                        GridRow {
                            Text(fact.name).foregroundStyle(.secondary)
                            Text(fact.value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.callout)
            }
            if !pending.code.isEmpty {
                Text(l.t("実行する内容", "What will be done")).font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    Text(pending.code.joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: min(180, CGFloat(pending.code.joined(separator: "\n").components(separatedBy: "\n").count) * 15 + 34))
                .background(CCRecTheme.codeBg, in: RoundedRectangle(cornerRadius: 6))
            }
            ForEach(pending.warnings, id: \.self) { warning in
                Label(warning, systemImage: "info.circle").font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(l.t("キャンセル", "Cancel"), role: .cancel) { manager.pending = nil }
                    .keyboardShortcut(.cancelAction)
                if let other = pending.alternative { Button(other.button, role: .destructive) { manager.agree(to: other) } }
                if pending.isDestructive {
                    Button(pending.button, role: .destructive) { manager.agree(to: pending) }
                } else {
                    Button(pending.button) { manager.agree(to: pending) }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(18)
        .frame(width: 500)
    }
}

/// What is going on, and what came of it.
struct ManagerMessages: View {
    let l: L10n
    let manager: ExtensionManager

    var body: some View {
        if let working = manager.working {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(working).font(.caption).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        if let problem = manager.problem { message(problem, "exclamationmark.triangle", CCRecTheme.accent) { manager.problem = nil } }
        if let notice = manager.notice { message(notice, "checkmark.circle", CCRecTheme.good) { manager.notice = nil } }
    }

    private func message(_ text: String, _ image: String, _ color: Color, close: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Label(text, systemImage: image).font(.caption).textSelection(.enabled).lineLimit(8)
            Spacer()
            Button(l.t("閉じる", "Dismiss"), action: close).buttonStyle(.borderless).font(.caption)
        }
        .padding(8)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct SheetFrame<Content: View, Buttons: View>: View {
    let l: L10n
    let manager: ExtensionManager
    let title: String
    let subtitle: String
    @ViewBuilder let content: () -> Content
    @ViewBuilder let buttons: () -> Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3).fontWeight(.semibold)
            if !subtitle.isEmpty {
                Text(subtitle).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            ManagerMessages(l: l, manager: manager)
            Divider()
            HStack { buttons() }
        }
        .padding(16)
        .frame(width: 760, height: 560)
    }
}

// MARK: - Choosing a place

private struct PlacePicker: View {
    let l: L10n
    let projects: [String]
    @Binding var place: ExtensionPlace

    var body: some View {
        Picker(l.t("保存先", "Save to"), selection: $place) {
            Text(l.t("個人（すべてのプロジェクト）", "Personal (all projects)")).tag(ExtensionPlace.personal)
            ForEach(known, id: \.self) { path in
                Text(l.t("プロジェクト: ", "Project: ") + (path as NSString).abbreviatingWithTildeInPath).tag(ExtensionPlace.project(path))
            }
        }
        .frame(maxWidth: 340)
    }

    /// The one that is chosen is there even when nothing was recorded in it.
    private var known: [String] {
        if case .project(let path) = place, !projects.contains(path) { return [path] + projects }
        return projects
    }
}

@MainActor
func chooseFolder(_ prompt: String, creating: Bool = false) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = creating
    panel.prompt = prompt
    return panel.runModal() == .OK ? panel.url : nil
}

// MARK: - Plugins

private struct PluginsSheet: View {
    private enum Tab { case installed, add, marketplaces }

    let store: AppStore
    let manager: ExtensionManager
    @State private var tab = Tab.installed
    @State private var search = ""
    @State private var chosen: AvailablePlugin.ID?
    @State private var scope = PluginInstallScope.user
    @State private var project = ""
    @State private var source = ""

    private static let shown = 100

    var body: some View {
        let l = store.l
        SheetFrame(l: l, manager: manager, title: l.t("プラグインと配布元", "Plugins and Marketplaces"), subtitle: "") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("", selection: $tab) {
                    Text(l.t("インストール済み", "Installed")).tag(Tab.installed)
                    Text(l.t("追加", "Add")).tag(Tab.add)
                    Text(l.t("配布元", "Marketplaces")).tag(Tab.marketplaces)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                switch tab {
                case .installed: installed(l)
                case .add: add(l)
                case .marketplaces: marketplaces(l)
                }
            }
            .disabled(manager.isBusy)
        } buttons: {
            Button(l.t("すべて更新…", "Update All…")) { manager.askToUpdate(manager.plugins) }
                .disabled(manager.isBusy || !manager.plugins.contains(where: \.isManageable))
            if manager.isLoading { ProgressView().controlSize(.small) }
            Spacer()
            Button(l.t("閉じる", "Close")) { manager.sheet = nil }.keyboardShortcut(.cancelAction)
        }
        .task { await manager.loadPlugins() }
        .task(id: tab) { if tab == .add { await manager.loadAvailable() } }
    }

    private func manageableFirst(_ a: InstalledPlugin, _ b: InstalledPlugin) -> Bool {
        a.isManageable == b.isManageable ? a.pluginId < b.pluginId : a.isManageable
    }

    private func installed(_ l: L10n) -> some View {
        List(manager.plugins.sorted(by: manageableFirst)) { plugin in
            PluginInstallRow(l: l, manager: manager, plugin: plugin, showsName: true)
        }
        .overlay {
            if manager.plugins.isEmpty, !manager.isLoading {
                ContentUnavailableView(l.t("プラグインはありません", "No plugins"), systemImage: "shippingbox")
            }
        }
    }

    // MARK: Adding

    private var found: [AvailablePlugin] {
        let words = search.split(whereSeparator: \.isWhitespace)
        return (manager.available ?? []).filter { plugin in
            words.allSatisfy { word in
                [plugin.pluginId, plugin.description ?? ""].contains { $0.localizedCaseInsensitiveContains(word) }
            }
        }
        .sorted { a, b in
            // A name that has the word is closer than a description that does.
            let inName = [a, b].map { plugin in words.contains { plugin.name.localizedCaseInsensitiveContains($0) } }
            return inName[0] == inName[1] ? a.pluginId < b.pluginId : inName[0]
        }
    }

    @ViewBuilder
    private func add(_ l: L10n) -> some View {
        if manager.available == nil {
            ProgressView(l.t("配布元の一覧を読んでいます…", "Reading the marketplaces…")).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let found = found
            TextField(l.t("名前と説明を検索", "Search names and descriptions"), text: $search).textFieldStyle(.roundedBorder)
            Text(found.count > Self.shown
                ? l.t("\(found.count) 件中 \(Self.shown) 件を表示しています。言葉を足して絞り込んでください。", "Showing \(Self.shown) of \(found.count). Add a word to narrow it down.")
                : l.t("\(found.count) 件", "\(found.count) found"))
                .font(.caption).foregroundStyle(.secondary)
            List(found.prefix(Self.shown), selection: $chosen) { plugin in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(plugin.name).fontWeight(.medium) + Text(" @\(plugin.marketplaceName)").foregroundStyle(.secondary)
                        if let version = plugin.version { Text(version).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if !manager.installs(of: plugin.pluginId).isEmpty { Text(l.t("導入済み", "Installed")).font(.caption).foregroundStyle(.secondary) }
                    }
                    Text(plugin.description ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                .padding(.vertical, 2)
            }
            if let plugin = found.first(where: { $0.id == chosen }) { installer(plugin, l) }
        }
    }

    private func installer(_ plugin: AvailablePlugin, _ l: L10n) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(contents(of: plugin, l)).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            HStack {
                Picker(l.t("適用範囲", "Scope"), selection: $scope) {
                    Text(l.t("個人", "User")).tag(PluginInstallScope.user)
                    Text(l.t("プロジェクト（共有）", "Project (shared)")).tag(PluginInstallScope.project)
                    Text(l.t("プロジェクト（自分だけ）", "Project (only you)")).tag(PluginInstallScope.local)
                }
                .fixedSize()
                if scope != .user {
                    Picker(l.t("プロジェクト", "Project"), selection: $project) {
                        Text(l.t("選択してください", "Choose one")).tag("")
                        ForEach(manager.projects, id: \.self) { Text(($0 as NSString).abbreviatingWithTildeInPath).tag($0) }
                    }
                    .labelsHidden()
                }
                Spacer()
                Button(l.t("インストール…", "Install…")) { manager.askToInstall(plugin, scope: scope, project: project) }
                    .disabled(scope != .user && project.isEmpty)
            }
        }
    }

    private func contents(of plugin: AvailablePlugin, _ l: L10n) -> String {
        guard let preview = PluginPreview(plugin, in: manager.marketplaces.first { $0.name == plugin.marketplaceName }) else {
            return l.t("入手元: \(plugin.source ?? "–")。中身は、インストールするまで確認できません。", "From: \(plugin.source ?? "–"). What is in it cannot be seen before it is installed.")
        }
        var parts: [String] = []
        if !preview.skills.isEmpty { parts.append("Skills: " + preview.skills.joined(separator: ", ")) }
        if !preview.commands.isEmpty { parts.append(l.t("コマンド: ", "Commands: ") + preview.commands.joined(separator: ", ")) }
        if !preview.agents.isEmpty { parts.append(l.t("サブエージェント: ", "Subagents: ") + preview.agents.joined(separator: ", ")) }
        if preview.hasHooks { parts.append(l.t("Hooks あり", "has hooks")) }
        if preview.hasServers { parts.append(l.t("サーバーあり", "has servers")) }
        return parts.isEmpty ? l.t("既知の部品は見つかりませんでした。", "No parts of a known kind were found.") : parts.joined(separator: " · ")
    }

    // MARK: Marketplaces

    @ViewBuilder
    private func marketplaces(_ l: L10n) -> some View {
        HStack {
            TextField(l.t("GitHub の owner/repo、URL、またはフォルダのパス", "owner/repo on GitHub, a URL, or the path of a folder"), text: $source)
                .textFieldStyle(.roundedBorder)
            Button(l.t("追加…", "Add…")) { manager.askToAddMarketplace(source) }
                .disabled(source.trimmingCharacters(in: .whitespaces).isEmpty || source.hasPrefix("-"))
        }
        if let stopped = manager.autoUpdateStoppedBy {
            Label(l.t("環境変数 \(stopped) により、自動更新はすべて止まっています。", "The variable \(stopped) stops all automatic updates."), systemImage: "info.circle")
                .font(.caption)
        }
        List(manager.marketplaces) { market in
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(market.name).fontWeight(.medium)
                    Text(market.source).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Text(autoUpdate(market, l)).font(.caption).foregroundStyle(.secondary)
                if market.autoUpdate != true { Button(l.t("有効にする…", "Turn On…")) { manager.askToAutoUpdate(market, true) } }
                if market.autoUpdate != false { Button(l.t("無効にする…", "Turn Off…")) { manager.askToAutoUpdate(market, false) } }
                Button(l.t("一覧を更新…", "Refresh…")) { manager.askToRefresh(market) }
                Button(l.t("削除…", "Remove…"), role: .destructive) { manager.askToRemove(market) }
            }
            .controlSize(.small)
        }
    }

    private func autoUpdate(_ market: PluginMarketplace, _ l: L10n) -> String {
        switch market.autoUpdate {
        case true: return l.t("自動更新: 有効", "Automatic updates: on")
        case false: return l.t("自動更新: 無効", "Automatic updates: off")
        default: return l.t("自動更新: 既定", "Automatic updates: default")
        }
    }
}

/// One installation of a plugin, and what can be done with it.
struct PluginInstallRow: View {
    let l: L10n
    let manager: ExtensionManager
    let plugin: InstalledPlugin
    var showsName = false

    var body: some View {
        // Beside the list there is no room for both in one line.
        let layout = showsName ? AnyLayout(HStackLayout(alignment: .firstTextBaseline)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                if showsName { Text(plugin.name).fontWeight(.medium) + Text(" @\(plugin.marketplace)").foregroundStyle(.secondary) }
                Text([state, scope, plugin.version == "unknown" ? nil : plugin.version].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                if let project = plugin.projectPath {
                    Text((project as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            if showsName { Spacer() }
            if plugin.isManageable {
                HStack {
                Button(plugin.enabled ? l.t("無効にする…", "Disable…") : l.t("有効にする…", "Enable…")) { manager.askToEnable(plugin, !plugin.enabled) }
                if plugin.hasUserConfig == true { Button(l.t("設定…", "Options…")) { manager.openOptions(of: plugin.pluginId) } }
                Button(l.t("更新…", "Update…")) { manager.askToUpdate([plugin]) }
                Button(l.t("アンインストール…", "Uninstall…"), role: .destructive) { manager.askToUninstall(plugin) }
                }
                .fixedSize()
            } else {
                Text(l.t("Claude Code・claude.ai・組織が管理", "Managed by Claude Code, claude.ai or an organization"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .controlSize(.small)
        .disabled(manager.isBusy)
    }

    private var state: String { plugin.enabled ? l.t("有効", "Enabled") : l.t("無効", "Disabled") }

    private var scope: String {
        switch plugin.scope {
        case "user": return l.t("個人", "User")
        case "project": return l.t("プロジェクト（共有）", "Project (shared)")
        case "local": return l.t("プロジェクト（自分だけ）", "Project (only you)")
        default: return plugin.scope
        }
    }
}

/// The values a plugin asks for. A secret goes to `claude` on its standard input and nowhere else.
private struct OptionsSheet: View {
    let l: L10n
    let manager: ExtensionManager
    let plugin: String
    let options: [PluginOption]
    @State private var values: [String: String] = [:]

    var body: some View {
        SheetFrame(
            l: l, manager: manager, title: l.t("プラグインの設定", "Plugin Options"),
            subtitle: l.t("\(plugin)。入力した値だけを claude plugin configure に標準入力で渡します。このアプリは値を保存しません。",
                          "\(plugin). Only what you type goes to claude plugin configure, on its standard input. This app does not keep it.")
        ) {
            Form {
                ForEach(options) { option in
                    let text = Binding(get: { values[option.name] ?? option.value }, set: { values[option.name] = $0 })
                    Section {
                        if option.isSecret {
                            SecureField(title(option), text: text, prompt: Text(option.isSet ? l.t("設定済み（変えるときだけ入力）", "Set (type to change it)") : ""))
                        } else {
                            TextField(title(option), text: text)
                        }
                        if !option.description.isEmpty { Text(option.description).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(manager.isBusy)
        } buttons: {
            Spacer()
            Button(l.t("戻る", "Back")) { manager.sheet = .plugins }.keyboardShortcut(.cancelAction)
            Button(l.t("保存", "Save")) { manager.set(changed, of: plugin) }
                .keyboardShortcut(.defaultAction)
                .disabled(manager.isBusy || changed.isEmpty)
        }
    }

    /// A field that was only clicked into may say "", which would clear a secret that is set.
    private var changed: [String: String] {
        values.filter { name, value in options.first { $0.name == name }?.value != value }
    }

    private func title(_ option: PluginOption) -> String { option.title + (option.isRequired ? l.t("（必須）", " (required)") : "") }
}

/// Beside the list when the heading of a plugin is selected.
struct PluginGroupDetail: View {
    let store: AppStore
    let pluginId: String
    let count: Int
    let close: () -> Void

    var body: some View {
        let l = store.l, manager = store.extensionManager
        let installs = manager.installs(of: pluginId)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text(pluginId).font(.title3).fontWeight(.semibold).textSelection(.enabled)
                    Spacer()
                    Button(action: close) { Label(l.t("閉じる", "Close"), systemImage: "xmark") }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
                Text(l.t("プラグイン · 表示中の項目 \(count) 件", "Plugin · items shown: \(count)")).font(.caption).foregroundStyle(.secondary)
                ManagerMessages(l: l, manager: manager)
                if installs.isEmpty, manager.isLoading {
                    ProgressView().controlSize(.small)
                } else if installs.isEmpty {
                    Text(l.t("claude コマンドの一覧にないため、ここからは操作できません。", "The claude command does not list it, so it cannot be changed from here."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(installs) { PluginInstallRow(l: l, manager: manager, plugin: $0) }
                Divider()
                Text(l.t(
                    "有効・無効、更新、アンインストールはプラグイン全体に対する操作です。中の Skill やサブエージェントを 1 つだけ止めることはできません。",
                    "A plugin is enabled, updated and uninstalled as a whole. One skill or subagent of it cannot be turned off alone."
                ))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(l.t("配布元と自動更新…", "Marketplaces and Automatic Updates…")) { manager.sheet = .plugins }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(CCRecTheme.surface)
        .task { if manager.plugins.isEmpty { await manager.loadPlugins() } }
    }
}

/// What can be done with an item of one's own.
struct OwnExtensionActions: View {
    let store: AppStore
    let item: ExtensionItem

    var body: some View {
        let l = store.l, manager = store.extensionManager
        VStack(alignment: .leading, spacing: 6) {
            ManagerMessages(l: l, manager: manager)
            if OwnExtensions.place(of: item) != nil {
                HStack {
                    Button(l.t("編集…", "Edit…")) { manager.edit(item) }
                    if OwnExtensions.canSwitch(item) {
                        let isOff = item.enabled == .disabled
                        Button(isOff ? l.t("有効にする…", "Enable…") : l.t("無効にする…", "Disable…")) { manager.askToSwitch(item, on: isOff) }
                    }
                    Button(l.t("削除…", "Delete…"), role: .destructive) { manager.askToDelete(item) }
                    Menu(l.t("その他", "More")) {
                        Menu(l.t("コピー", "Copy To")) { places(moving: false, l) }
                        Menu(l.t("移動", "Move To")) { places(moving: true, l) }
                        Button(l.t("Finder で表示", "Show in Finder")) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path ?? "")])
                        }
                    }
                    .fixedSize()
                }
                .controlSize(.small)
                .disabled(manager.isBusy)
                if !OwnExtensions.canSwitch(item) {
                    note(l.t("Claude Code には、コマンドとルールを 1 つずつ有効・無効にする設定がありません。", "Claude Code has no setting that turns one command or rule on or off."))
                }
            } else if let plugin = item.plugin {
                note(l.t("プラグイン \(plugin.id) の一部です。操作は、一覧でプラグインの見出しを選んで行います。", "It is part of the plugin \(plugin.id). Select the plugin's heading in the list to change it."))
            }
        }
    }

    @ViewBuilder
    private func places(moving: Bool, _ l: L10n) -> some View {
        let manager = store.extensionManager
        if item.scope != .personal { Button(l.t("個人（すべてのプロジェクト）…", "Personal (All Projects)…")) { manager.askToCopy(item, to: .personal, moving: moving) } }
        ForEach(manager.projects.filter { $0 != item.project }, id: \.self) { path in
            Button((path as NSString).abbreviatingWithTildeInPath + "…") { manager.askToCopy(item, to: .project(path), moving: moving) }
        }
        Divider()
        Button(l.t("ほかのプロジェクトのフォルダ…", "Another Project's Folder…")) {
            if let folder = chooseFolder(l.t("選択", "Choose")) { manager.askToCopy(item, to: .project(folder.path), moving: moving) }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Making

private struct MakeSheet: View {
    let store: AppStore
    let manager: ExtensionManager
    @State private var request = ""
    @State private var kind: ExtensionKind?
    @State private var place = ExtensionPlace.personal

    var body: some View {
        let l = store.l
        SheetFrame(
            l: l, manager: manager, title: l.t("拡張機能を作る", "Make an Extension"),
            subtitle: l.t("直近 \(ExtensionManager.days) 日の記録をもとに、拡張機能の下書きを作ります。保存するまで、何も追加されません。",
                          "Drafts an extension from the recordings of the last \(ExtensionManager.days) days. Nothing is added until you save it.")
        ) {
            HSplitView {
                proposals(l).frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                form(l).padding(.leading, 10).frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .disabled(manager.isBusy)
        } buttons: {
            Button(l.t("空の状態から書く…", "Write from Nothing…")) { manager.write(.empty(kind ?? .skill), in: place) }
                .disabled(manager.isBusy)
            Spacer()
            Button(manager.isBusy ? l.t("中止", "Stop") : l.t("閉じる", "Close")) {
                if manager.isBusy { manager.cancel() } else { manager.sheet = nil }
            }
            .keyboardShortcut(.cancelAction)
            Button(l.t("下書きを作る", "Write the Draft")) { manager.make(request, kind: kind, place: place) }
                .keyboardShortcut(.defaultAction)
                .disabled(manager.isBusy || request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .task { await manager.loadProposals() }
    }

    @ViewBuilder
    private func proposals(_ l: L10n) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(l.t("記録から見つかった候補", "Found in the Recordings")).font(.headline)
            if let proposals = manager.proposals {
                if proposals.isEmpty {
                    ContentUnavailableView(
                        l.t("候補はありません", "Nothing found"), systemImage: "sparkle.magnifyingglass",
                        description: Text(l.t("繰り返しの作業や指示は見つかりませんでした。右の欄に作りたいものを書いてください。", "No repeated work was found. Write what you want on the right.")))
                } else {
                    List(proposals) { proposal($0, l) }
                }
            } else {
                ProgressView(l.t("繰り返しの作業や指示を探しています…", "Looking for repeated work…")).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func proposal(_ one: ExtensionProposal, _ l: L10n) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(reason(one, l)).font(.callout).fontWeight(.medium)
            if let quote = one.quotes.first {
                Text(l.t("「\(quote)」", "“\(quote)”")).font(.caption).lineLimit(3).help(one.quotes.joined(separator: "\n\n"))
            }
            Text([
                one.draft.kind.label(l), l.t("\(one.occurrences) 回 · \(one.sessions) セッション", "\(one.occurrences)× in \(one.sessions) sessions"),
                one.project.map { URL(fileURLWithPath: $0).lastPathComponent } ?? l.t("個人", "Personal"),
            ].joined(separator: " · "))
            .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(l.t("これを依頼する", "Ask for This")) {
                    let examples: [String] = one.quotes.isEmpty ? [one.title] : one.quotes.prefix(3).map { "- \($0)" }
                    let wish = reason(one, l) + l.t("。これを拡張機能にしてください。例:", ". Make an extension for it. For example:")
                    request = wish + "\n" + examples.joined(separator: "\n")
                    kind = one.draft.kind
                    place = one.project.map { .project($0) } ?? .personal
                }
                Button(l.t("簡易な下書きを開く", "Open a Simple Draft")) {
                    manager.write(one.draft, in: one.project.map { .project($0) } ?? .personal, notes: l.t(
                        "記録から機械的に作った下書きです。モデルは使っていません。手順と説明を確かめてください。",
                        "Put together from the recordings without a model. Check the steps and the description."))
                }
                .help(l.t("モデルを使わず、記録から機械的に作った下書きを開きます", "Opens a draft put together from the recordings, without a model"))
            }
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }

    private func reason(_ one: ExtensionProposal, _ l: L10n) -> String {
        let project = one.project.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
        switch one.reason {
        case .repeatedPrompt: return l.t("繰り返し頼んでいる作業", "Work asked for again and again")
        case .repeatedSequence: return l.t("繰り返している一連の手順", "The same steps, again and again")
        case .repeatedInstruction: return l.t("繰り返し伝えている指示", "An instruction said again and again")
        case .correctionsInFolder: return l.t("同じ場所の修正依頼が多い", "Many corrections in one folder")
        case .repeatedResearch: return l.t("繰り返し頼んでいる調査", "Research asked for again and again")
        case .contextBloat: return l.t("\(project) の調べ物でコンテキストが埋まるため、別のエージェントに任せる", "Exploring \(project) fills the context; leave it to a subagent")
        case .heavyModel: return l.t("簡単な調べ物を、軽いモデルのエージェントに任せる", "Leave simple lookups to a lighter model")
        case .other: return one.title
        }
    }

    private func form(_ l: L10n) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(l.t("作りたいもの", "What You Want")).font(.headline)
            TextEditor(text: $request)
                .font(.body)
                .frame(minHeight: 120)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(.quaternary))
            Text(l.t("例: マージ済みの PR からリリースノートを書く手順を Skill にして", "For example: a skill that writes release notes from the merged pull requests"))
                .font(.caption).foregroundStyle(.secondary)
            Picker(l.t("種類", "Kind"), selection: $kind) {
                Text(l.t("合うものを選んでもらう", "Whichever fits")).tag(ExtensionKind?.none)
                ForEach(ExtensionDraft.kinds, id: \.self) { Text($0.label(l)).tag(ExtensionKind?.some($0)) }
            }
            .fixedSize()
            PlacePicker(l: l, projects: manager.projects, place: $place)
            Text(l.t(
                "依頼の内容と、関係する過去のプロンプトの引用、設定の一覧を、認証情報を伏せてモデルに送ります。",
                "Your request, quotes of the prompts about it and a list of your setup go to the model, with credentials masked."
            ))
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Writing

private struct EditorSheet: View {
    let store: AppStore
    let manager: ExtensionManager
    let editing: ExtensionManager.Editing
    @State private var draft: ExtensionDraft
    @State private var place: ExtensionPlace
    @State private var file = ""

    init(store: AppStore, manager: ExtensionManager, editing: ExtensionManager.Editing) {
        self.store = store
        self.manager = manager
        self.editing = editing
        _draft = State(initialValue: editing.draft)
        _place = State(initialValue: editing.place)
    }

    private var isNew: Bool { editing.item == nil }
    private var isChanged: Bool { draft != editing.draft }

    var body: some View {
        let l = store.l
        SheetFrame(
            l: l, manager: manager,
            title: isNew ? l.t("拡張機能を作る", "New Extension") : l.t("\(draft.name) を編集", "Edit \(draft.name)"),
            subtitle: editing.item?.path ?? ""
        ) {
            VStack(alignment: .leading, spacing: 8) {
                if isNew {
                    HStack {
                        Picker(l.t("種類", "Kind"), selection: $draft.kind) {
                            ForEach(ExtensionDraft.kinds, id: \.self) { Text($0.label(l)).tag($0) }
                        }
                        .fixedSize()
                        .disabled(!draft.files.isEmpty)
                        .onChange(of: draft.kind) { old, new in
                            // Only an untouched form is exchanged for the other kind's.
                            if draft.content == ExtensionDraft.empty(old).content { draft.content = ExtensionDraft.empty(new).content }
                        }
                        TextField(l.t("名前（例: release-notes）", "Name (release-notes)"), text: $draft.name).textFieldStyle(.roundedBorder).frame(width: 220)
                        PlacePicker(l: l, projects: manager.projects, place: $place)
                    }
                }
                if !editing.notes.isEmpty {
                    ScrollView { Text(editing.notes).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8) }
                        .frame(maxHeight: 90)
                        .background(CCRecTheme.info.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                }
                if !draft.files.isEmpty {
                    Picker(l.t("ファイル", "File"), selection: $file) {
                        Text("SKILL.md").tag("")
                        ForEach(draft.files.keys.sorted(), id: \.self) { Text($0).tag($0) }
                    }
                    .fixedSize()
                }
                PlainTextEditor(text: Binding(
                    get: { file.isEmpty ? draft.content : draft.files[file] ?? "" },
                    set: { if file.isEmpty { draft.content = $0 } else { draft.files[file] = $0 } }
                ))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                if isNew, !draft.name.isEmpty, let problem = OwnExtensions.problem(with: named) {
                    Text(problem.text(japanese: l.isJa)).font(.caption).foregroundStyle(.orange)
                }
            }
        } buttons: {
            if isNew {
                Text(OwnExtensions.location(draft.kind, draft.name.isEmpty ? "…" : draft.name, in: place, paths: store.paths).path)
                    .font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            Spacer()
            Button(l.t("キャンセル", "Cancel")) { manager.sheet = nil }.keyboardShortcut(.cancelAction)
            Button(l.t("保存", "Save")) { manager.save(editing, draft: isNew ? named : draft, place: place) }
                .keyboardShortcut("s")
                .disabled(isNew ? OwnExtensions.problem(with: named) != nil : !isChanged)
        }
        .interactiveDismissDisabled(isChanged)
    }

    /// An empty `name:` in the form is filled from the name above it, which has to be the same.
    private var named: ExtensionDraft {
        var draft = draft
        if let line = draft.content.range(of: #"(?m)^name:[ \t]*$"#, options: .regularExpression) {
            draft.content.replaceSubrange(line, with: "name: \(draft.name)")
        }
        return draft
    }
}

/// `TextEditor` follows the system in making `--` a dash and `"` a curly quote, which breaks these files.
private struct PlainTextEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isRichText = false
        view.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize + 1, weight: .regular)
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.allowsUndo = true
        view.textContainerInset = NSSize(width: 4, height: 6)
        view.delegate = context.coordinator
        view.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        if let view = scroll.documentView as? NSTextView, view.string != text { view.string = text }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PlainTextEditor
        init(_ parent: PlainTextEditor) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            if let view = notification.object as? NSTextView { parent.text = view.string }
        }
    }
}

// MARK: - Packaging

private struct PackageSheet: View {
    let store: AppStore
    let manager: ExtensionManager
    @State private var chosen: Set<String> = []
    @State private var search = ""
    @State private var name = ""
    @State private var version = "1.0.0"
    @State private var description = ""
    @State private var author = ""
    @State private var folder: URL?
    @State private var findings: [ExtensionPackage.Finding] = []
    @State private var accepted = false

    private var own: [ExtensionItem] {
        (store.extensionList?.items ?? []).filter { OwnExtensions.place(of: $0) != nil }
            .sorted { ($0.project ?? "", $0.name) < ($1.project ?? "", $1.name) }
    }

    private var items: [ExtensionItem] { own.filter { chosen.contains($0.id) } }
    private var toLookAt: [ExtensionPackage.Finding] { findings.filter { [.secret, .homePath, .email].contains($0.kind) } }

    var body: some View {
        let l = store.l
        SheetFrame(
            l: l, manager: manager, title: l.t("パッケージを作る", "Make a Package"),
            subtitle: l.t("選んだ Skill・コマンド・サブエージェントをプラグインにまとめ、配布元としてそのまま共有できるフォルダと ZIP を作ります。元のファイルは変わりません。",
                          "Puts the chosen skills, commands and subagents into a plugin, in a folder that can be shared as a marketplace, with a ZIP. The originals stay as they are.")
        ) {
            if let packaged = manager.packaged {
                done(packaged, l)
            } else {
                HSplitView {
                    chooser(l).frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                    form(l).padding(.leading, 10).frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .disabled(manager.isBusy)
            }
        } buttons: {
            Spacer()
            Button(l.t("閉じる", "Close")) { manager.sheet = nil }.keyboardShortcut(.cancelAction)
            if manager.packaged == nil {
                Button(l.t("作成", "Make")) {
                    guard let folder else { return }
                    manager.package(items, as: ExtensionPackage(name: name, version: version, description: description, author: author), to: folder)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(manager.isBusy || items.isEmpty || name.isEmpty || description.isEmpty || folder == nil || (!toLookAt.isEmpty && !accepted))
            }
        }
        .task(id: chosen) {
            accepted = false
            findings = await manager.review(items)
        }
    }

    private func chooser(_ l: L10n) -> some View {
        let left = own.filter { !ExtensionPackage.canHold($0) }.count
        return VStack(alignment: .leading, spacing: 6) {
            Text(l.t("入れるもの (\(chosen.count))", "What Goes In (\(chosen.count))")).font(.headline)
            TextField(l.t("名前を検索", "Search names"), text: $search).textFieldStyle(.roundedBorder)
            List(own.filter { ExtensionPackage.canHold($0) && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) }) { item in
                Toggle(isOn: Binding(get: { chosen.contains(item.id) }, set: { if $0 { chosen.insert(item.id) } else { chosen.remove(item.id) } })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.name)
                        Text([item.kind.label(l), item.project.map { URL(fileURLWithPath: $0).lastPathComponent } ?? l.t("個人", "Personal")].joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if left > 0 {
                Text(l.t("ルールと CLAUDE.md はプラグインに入れられないため、\(left) 件を除いています。", "A plugin cannot carry rules or CLAUDE.md files: \(left) left out."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func form(_ l: L10n) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Form {
                    TextField(l.t("名前", "Name"), text: $name, prompt: Text("team-tools"))
                    TextField(l.t("説明", "Description"), text: $description)
                    TextField(l.t("作者（任意）", "Author (optional)"), text: $author)
                    TextField(l.t("版", "Version"), text: $version)
                }
                .onChange(of: name) { suggestVersion() }
                HStack {
                    Button(l.t("保存先のフォルダ…", "Folder…")) {
                        if let chosen = chooseFolder(l.t("選択", "Choose"), creating: true) { folder = chosen; suggestVersion() }
                    }
                    Text(folder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? l.t("空のフォルダか、前に作った配布元", "Empty, or a marketplace made before"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                if !findings.isEmpty {
                    GroupBox(l.t("配布の前に確認してください", "Look at These First")) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(findings.prefix(30)) { finding in
                                Text("\(label(finding.kind, l)): \(finding.place)").font(.caption).textSelection(.enabled)
                            }
                            if findings.count > 30 { Text(l.t("ほか \(findings.count - 30) 件", "and \(findings.count - 30) more")).font(.caption) }
                            if !toLookAt.isEmpty {
                                Toggle(l.t("確認しました。このまま含めます", "I looked at them; include them as they are"), isOn: $accepted).font(.caption)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(4)
                    }
                }
            }
        }
    }

    private func suggestVersion() {
        if let folder { version = ExtensionPackage.nextVersion(of: name, in: folder) }
    }

    private func label(_ kind: ExtensionPackage.Finding.Kind, _ l: L10n) -> String {
        switch kind {
        case .secret: return l.t("認証情報の可能性", "Maybe a secret")
        case .homePath: return l.t("この Mac のパス", "A path of this Mac")
        case .email: return l.t("メールアドレス", "An email address")
        case .link: return l.t("リンクのため除外", "Left out, a link")
        case .leftOut: return l.t("秘密のファイルとして除外", "Left out as private")
        }
    }

    private func done(_ packaged: ExtensionManager.Packaged, _ l: L10n) -> some View {
        let result = packaged.result
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Label(l.t("パッケージを作りました", "The package is ready"), systemImage: "checkmark.circle").font(.headline)
                Text(result.folder.path).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                Text("ZIP: " + result.archive.path).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                if let check = packaged.check {
                    Label(check.passes ? l.t("claude plugin validate の検査に合格しました。", "It passes claude plugin validate.")
                        : l.t("claude plugin validate が問題を見つけました。", "claude plugin validate found problems."),
                        systemImage: check.passes ? "checkmark.seal" : "exclamationmark.triangle")
                    if !check.passes { Text(check.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
                } else {
                    Text(l.t("claude コマンドで検査できませんでした。", "It could not be checked with the claude command.")).foregroundStyle(.secondary)
                }
                Divider()
                Text(l.t("配布の方法", "How to Share It")).font(.headline)
                Text(l.t(
                    "フォルダを Git リポジトリに置いてください。受け取る人は Claude Code で次を実行します。",
                    "Put the folder into a Git repository. Those who want it run this in Claude Code:"
                ))
                Text("/plugin marketplace add <owner>/<repository>\n/plugin install \(name)@\(result.marketplace)")
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(CCRecTheme.codeBg, in: RoundedRectangle(cornerRadius: 6))
                HStack {
                    Button(l.t("Finder で表示", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([result.archive, result.folder]) }
                    Button(l.t("この Mac で試すため配布元に追加…", "Add It on This Mac to Try…")) { manager.askToAddMarketplace(result.folder.path) }
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
