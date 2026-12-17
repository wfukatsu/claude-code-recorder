import AppKit
import CCRecCore
import Observation

/// Changes to the extensions of Claude Code. Each is put before the person, with what it does to what,
/// and is made only when they agree.
@MainActor
@Observable
final class ExtensionManager {
    enum Sheet: Identifiable {
        case plugins, make, package
        case editor(Editing)
        case options(String, [PluginOption])

        var id: String {
            switch self {
            case .plugins: return "plugins"
            case .make: return "make"
            case .package: return "package"
            case .editor(let editing): return "editor:\(editing.id)"
            case .options(let plugin, _): return "options:\(plugin)"
            }
        }
    }

    /// A text that is being written: of an item that is there, or of one to be made.
    struct Editing: Identifiable {
        let id = UUID()
        var item: ExtensionItem?
        var draft: ExtensionDraft
        var place: ExtensionPlace = .personal
        var notes = ""
    }

    /// A change that waits for the person to agree.
    struct Pending: Identifiable {
        let id = UUID()
        let title: String
        var facts: [(name: String, value: String)] = []
        /// The commands that run, or what is written.
        var code: [String] = []
        var warnings: [String] = []
        let button: String
        var isDestructive = false
        /// Another way to do it, offered beside the first.
        var alternative: Alternative?
        /// What to say when it is done.
        let perform: @MainActor () async throws -> String
    }

    struct Alternative {
        let button: String
        let perform: @MainActor () async throws -> String
    }

    private unowned let store: AppStore
    private(set) var plugins: [InstalledPlugin] = []
    private(set) var marketplaces: [PluginMarketplace] = []
    private(set) var available: [AvailablePlugin]?
    private(set) var isLoading = false
    /// What runs, for the person to read.
    private(set) var working: String?
    private(set) var proposals: [ExtensionProposal]?
    var sheet: Sheet? { didSet { problem = nil; notice = nil } }
    var pending: Pending?
    /// Said in the open sheet, which covers the messages of the window.
    var problem: String?
    var notice: String?
    private var task: Task<Void, Never>?

    init(store: AppStore) {
        self.store = store
    }

    private var l: L10n { store.l }
    private var paths: CCRecPaths { store.paths }
    private var backups: URL { paths.home.appendingPathComponent("backups", isDirectory: true) }
    var isBusy: Bool { working != nil }

    private var claude: ClaudePlugins? {
        store.refreshClaudeCLIStatus()
        return store.resolvedClaudeCLIURL.map { ClaudePlugins(executable: $0) }
    }

    private func needClaude() throws -> ClaudePlugins {
        guard let claude else {
            throw PluginError.failed(l.t(
                "claude コマンドが見つかりません。設定の「API キー」タブで claude のパスを指定してください。",
                "The claude command was not found. Set its path in Settings → API Keys."))
        }
        return claude
    }

    // MARK: - What is there

    func loadPlugins() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let claude = try needClaude()
            async let installed = claude.installed()
            async let known = claude.marketplaces(settings: paths.userSettingsFile, configDir: paths.claudeConfigDir)
            (plugins, marketplaces) = try await (installed, known)
        } catch {
            tell(error)
        }
    }

    func loadAvailable() async {
        guard available == nil else { return }
        do { available = try await needClaude().available() } catch { tell(error) }
    }

    func installs(of id: String) -> [InstalledPlugin] { plugins.filter { $0.pluginId == id } }

    var autoUpdateStoppedBy: String? { AutoUpdate.stoppedBy(settings: paths.userSettingsFile) }

    var projects: [String] { store.availableProjectPaths.filter { $0.hasPrefix("/") && FileManager.default.fileExists(atPath: $0) } }

    private func tell(_ error: Error) {
        let text: String
        switch error {
        case let error as ExtensionProblem: text = error.text(japanese: l.isJa)
        case let error as ExtensionPackage.Failure: text = error.text(japanese: l.isJa)
        case SettingsError.unreadable(let path):
            text = l.t("設定ファイルを JSON として読めないため、何も書き込みませんでした: \(path)", error.localizedDescription)
        case SettingsError.changedMeanwhile(let path):
            text = l.t("確認の間に設定ファイルが変更されたため、書き込みませんでした。もう一度操作してください: \(path)", error.localizedDescription)
        case PluginError.folderMissing(let path):
            text = l.t("プロジェクトのフォルダがありません: \(path)", error.localizedDescription)
        case PluginError.timedOut: text = l.t("claude から時間内に応答がありませんでした。", error.localizedDescription)
        case ExtensionMaker.Failure.noDraft(let said):
            text = l.t("回答に拡張機能の下書きがありませんでした: \(said)", error.localizedDescription)
        default: text = error.localizedDescription
        }
        if sheet == nil { store.errorMessage = text } else { problem = text }
    }

    private func tell(_ text: String) {
        if sheet == nil { store.noticeMessage = text } else { notice = text }
    }

    // MARK: - Making changes

    func agree(to pending: Pending) { agree(pending.perform) }
    func agree(to alternative: Alternative) { agree(alternative.perform) }

    private func agree(_ perform: @escaping @MainActor () async throws -> String) {
        pending = nil
        work(l.t("変更中…", "Changing…")) { [weak self] in
            let done = try await perform()
            guard let self else { return }
            self.tell(done)
        }
    }

    private func work(_ text: String, _ body: @escaping @MainActor () async throws -> Void) {
        guard working == nil else { return }
        working = text
        problem = nil
        notice = nil
        task = Task {
            do { try await body() } catch {
                if Task.isCancelled { tell(l.t("中止しました。", "Cancelled.")) } else { tell(error) }
            }
            working = nil
            task = nil
        }
    }

    func cancel() { task?.cancel() }

    /// Sessions that run read their extensions when they start.
    private var afterwards: String {
        l.t("実行中のセッションには /reload-plugins か再起動のあとに反映されます。", "Running sessions see it after /reload-plugins or a restart.")
    }

    private func refresh() async {
        await loadPlugins()
        await store.loadExtensions(reload: true)
    }

    private func scopeName(_ scope: String) -> String {
        switch scope {
        case "user": return l.t("個人（すべてのプロジェクト）", "User (all projects)")
        case "project": return l.t("プロジェクト（リポジトリで共有）", "Project (shared in the repository)")
        case "local": return l.t("このプロジェクトの自分だけ", "Local (this project, only you)")
        default: return scope
        }
    }

    private func facts(_ plugin: InstalledPlugin) -> [(name: String, value: String)] {
        [(l.t("プラグイン", "Plugin"), plugin.pluginId), (l.t("適用範囲", "Scope"), scopeName(plugin.scope))]
            + (plugin.projectPath.map { [(l.t("プロジェクト", "Project"), $0)] } ?? [])
    }

    private func sharedWarning(_ plugin: InstalledPlugin) -> [String] {
        plugin.scope == "project"
            ? [l.t("プロジェクトの設定ファイルが変わります。コミットすると、ほかの人にも影響します。", "This changes the project's settings file. Once committed, it affects others.")]
            : []
    }

    private func run(_ command: PluginCommand) async throws -> PluginOutcome {
        let outcome = try await needClaude().perform(command)
        guard outcome.succeeded else {
            let said = outcome.message ?? outcome.outcome
            throw PluginError.failed(outcome.needsTerminal
                ? l.t("この操作は、配布元が指定したコマンドの確認が必要なため、ターミナルで実行してください。\n\(command.display)\n\(said)",
                      "This needs you to agree to a command of the marketplace. Run it in a terminal.\n\(command.display)\n\(said)")
                : said)
        }
        return outcome
    }

    // MARK: Plugins

    func askToEnable(_ plugin: InstalledPlugin, _ on: Bool) {
        let command = plugin.setEnabled(on)
        pending = Pending(
            title: on ? l.t("プラグインを有効にしますか？", "Enable this plugin?") : l.t("プラグインを無効にしますか？", "Disable this plugin?"),
            facts: facts(plugin), code: [command.display], warnings: sharedWarning(plugin),
            button: on ? l.t("有効にする", "Enable") : l.t("無効にする", "Disable")
        ) { [self] in
            _ = try await run(command)
            await refresh()
            let done: String = on
                ? l.t("\(plugin.name) を有効にしました。", "\(plugin.name) is enabled. ")
                : l.t("\(plugin.name) を無効にしました。", "\(plugin.name) is disabled. ")
            return done + afterwards
        }
    }

    func askToUpdate(_ plugins: [InstalledPlugin]) {
        let plugins = plugins.filter(\.isManageable)
        guard !plugins.isEmpty else { return }
        let sources = marketplaces.filter { market in plugins.contains { $0.marketplace == market.name } }
        let commands = sources.map(\.refresh.display) + plugins.map(\.update.display)
        pending = Pending(
            title: plugins.count == 1 ? l.t("プラグインを更新しますか？", "Update this plugin?") : l.t("\(plugins.count) 件のプラグインを更新しますか？", "Update \(plugins.count) plugins?"),
            facts: plugins.count == 1 ? facts(plugins[0]) + [(l.t("今の版", "Version now"), plugins[0].version ?? "–")] : [],
            code: commands,
            warnings: [l.t("プラグインは、あなたの権限でプログラムを実行できます。更新で内容が変わることがあります。", "A plugin can run programs with your rights, and an update can change what it does.")],
            button: l.t("更新する", "Update")
        ) { [self] in
            var updated: [String] = [], failed: [String] = []
            for market in sources {
                working = l.t("配布元を確認中: \(market.name)", "Checking \(market.name)")
                do { _ = try await run(market.refresh) } catch { failed.append("\(market.name): \(error.localizedDescription)") }
            }
            for (index, plugin) in plugins.enumerated() {
                working = l.t("更新中 \(index + 1)/\(plugins.count): \(plugin.name)", "Updating \(index + 1)/\(plugins.count): \(plugin.name)")
                do {
                    let outcome = try await run(plugin.update)
                    if outcome.updateOutcome == "updated" { updated.append("\(plugin.name) \(outcome.oldVersion ?? "?") → \(outcome.newVersion ?? "?")") }
                } catch { failed.append("\(plugin.name): \(error.localizedDescription)") }
            }
            await refresh()
            var done = l.t("新しい版はありませんでした。", "Nothing newer was found. ")
            if !updated.isEmpty {
                let names = updated.joined(separator: ", ")
                done = l.t("更新しました: \(names)。", "Updated: \(names). ") + afterwards
            }
            guard failed.isEmpty else {
                throw PluginError.failed(done + "\n" + l.t("失敗: ", "Failed: ") + failed.joined(separator: "\n"))
            }
            return done
        }
    }

    func askToUninstall(_ plugin: InstalledPlugin) {
        let whole = plugin.uninstall(keepData: false), keeping = plugin.uninstall(keepData: true)
        func uninstall(_ command: PluginCommand) async throws -> String {
            _ = try await run(command)
            await refresh()
            return l.t("\(plugin.name) をアンインストールしました。", "\(plugin.name) is uninstalled. ") + afterwards
        }
        pending = Pending(
            title: l.t("プラグインをアンインストールしますか？", "Uninstall this plugin?"), facts: facts(plugin),
            code: [whole.display, l.t("データを残す場合: ", "Keeping its data: ") + keeping.display],
            warnings: sharedWarning(plugin) + [l.t(
                "「アンインストール」では、プラグインが保存したデータも消えることがあります。", "“Uninstall” may delete what the plugin stored too.")],
            button: l.t("アンインストール", "Uninstall"), isDestructive: true,
            alternative: Alternative(button: l.t("データを残してアンインストール", "Uninstall, Keeping Data")) { try await uninstall(keeping) }
        ) { try await uninstall(whole) }
    }

    func askToInstall(_ plugin: AvailablePlugin, scope: PluginInstallScope, project: String?) {
        let command = plugin.install(scope: scope, project: project)
        let preview = PluginPreview(plugin, in: marketplaces.first { $0.name == plugin.marketplaceName })
        var warnings = [l.t("プラグインは、あなたの権限でプログラムを実行できます。信頼できる配布元のものだけを入れてください。",
                            "A plugin can run programs with your rights. Install only what you trust.")]
        var parts: [String] = []
        if preview?.hasHooks == true { parts.append("Hooks") }
        if preview?.hasServers == true { parts.append(l.t("サーバー", "servers")) }
        if !parts.isEmpty {
            let names = parts.joined(separator: ", ")
            warnings.append(l.t("自動で動くもの（\(names)）を含みます。", "It has parts that start by themselves (\(names))."))
        }
        var facts: [(name: String, value: String)] = [
            (l.t("プラグイン", "Plugin"), plugin.pluginId), (l.t("入手元", "From"), plugin.source ?? "–"), (l.t("適用範囲", "Scope"), scopeName(scope.rawValue)),
        ]
        if scope != .user { facts.append((l.t("プロジェクト", "Project"), project ?? "–")) }
        pending = Pending(
            title: l.t("プラグインをインストールしますか？", "Install this plugin?"),
            facts: facts,
            code: [command.display], warnings: warnings, button: l.t("インストール", "Install")
        ) { [self] in
            let outcome = try await run(command)
            available = nil
            await refresh()
            Task { await loadAvailable() }
            var done = l.t("\(plugin.name) をインストールしました。", "\(plugin.name) is installed. ")
            if outcome.unsetOptionCount ?? 0 > 0 {
                done += l.t("「インストール済み」の「設定…」で、必要な値を入力してください。", "Set its options with “Options…” under “Installed”. ")
            }
            return done + afterwards
        }
    }

    func openOptions(of pluginId: String) {
        work(l.t("設定を読んでいます…", "Reading the options…")) { [self] in
            sheet = .options(pluginId, try await needClaude().options(of: pluginId))
        }
    }

    func set(_ values: [String: String], of pluginId: String) {
        work(l.t("設定を保存しています…", "Saving the options…")) { [self] in
            try await needClaude().set(values, of: pluginId)
            sheet = .plugins
            tell(l.t("設定を保存しました。", "The options are saved. ") + afterwards)
        }
    }

    func askToRefresh(_ marketplace: PluginMarketplace) {
        pending = Pending(
            title: l.t("配布元の一覧を更新しますか？", "Refresh this marketplace?"),
            facts: [(l.t("配布元", "Marketplace"), marketplace.name), (l.t("場所", "Source"), marketplace.source)], code: [marketplace.refresh.display],
            button: l.t("更新する", "Refresh")
        ) { [self] in
            _ = try await run(marketplace.refresh)
            available = nil
            await loadPlugins()
            return l.t("配布元の一覧を更新しました。プラグインの版はそのままです。", "The marketplace is refreshed. The plugins keep their versions.")
        }
    }

    func askToAddMarketplace(_ source: String) {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, !source.hasPrefix("-") else { return }
        let command = PluginMarketplace.add(source)
        pending = Pending(
            title: l.t("配布元を追加しますか？", "Add this marketplace?"), facts: [(l.t("配布元", "Marketplace"), source)], code: [command.display],
            warnings: [l.t("追加だけではプラグインは入りません。信頼できる配布元だけを追加してください。", "Adding it installs no plugin. Add only marketplaces you trust.")],
            button: l.t("追加する", "Add")
        ) { [self] in
            _ = try await run(command)
            available = nil
            await loadPlugins()
            Task { await loadAvailable() }
            return l.t("配布元を追加しました。", "The marketplace is added.")
        }
    }

    func askToRemove(_ marketplace: PluginMarketplace) {
        let gone = plugins.filter { $0.marketplace == marketplace.name }.map(\.name)
        pending = Pending(
            title: l.t("配布元を削除しますか？", "Remove this marketplace?"),
            facts: [(l.t("配布元", "Marketplace"), marketplace.name), (l.t("場所", "Source"), marketplace.source)], code: [marketplace.remove.display],
            warnings: gone.isEmpty ? [] : [l.t("ここから入れた \(gone.count) 件のプラグインも使えなくなります: ", "The \(gone.count) plugins from it go too: ") + gone.joined(separator: ", ")],
            button: l.t("削除する", "Remove"), isDestructive: true
        ) { [self] in
            _ = try await run(marketplace.remove)
            available = nil
            await refresh()
            return l.t("配布元を削除しました。", "The marketplace is removed.")
        }
    }

    func askToAutoUpdate(_ marketplace: PluginMarketplace, _ on: Bool) {
        do {
            let changes = try AutoUpdate.change(marketplace.name, to: on, settings: paths.userSettingsFile, configDir: paths.claudeConfigDir)
            ask(
                on ? l.t("自動更新を有効にしますか？", "Turn automatic updates on?") : l.t("自動更新を無効にしますか？", "Turn automatic updates off?"),
                facts: [(l.t("配布元", "Marketplace"), marketplace.name)], changes,
                warnings: on ? [l.t("この配布元のプラグインが、確認なしで新しい版に変わります。", "Plugins of this marketplace change to new versions without asking.")] : [],
                button: on ? l.t("有効にする", "Turn On") : l.t("無効にする", "Turn Off"),
                done: l.t("自動更新の設定を変更しました。次に Claude Code を起動したときから反映されます。", "Changed. Claude Code goes by it from its next start."))
        } catch { tell(error) }
    }

    private func ask(_ title: String, facts: [(name: String, value: String)], _ changes: [SettingsChange], warnings: [String], button: String, done: String) {
        let none = l.t("（なし）", "(none)")
        let code = changes.map { change -> String in
            let values = "\(change.before ?? none) → \(change.after ?? none)"
            let difference: String = change.listChanges?.joined(separator: ", ") ?? values
            return "\(change.file.path)\n  \(change.key): \(difference)"
        }
        pending = Pending(
            title: title, facts: facts, code: code,
            warnings: warnings + [l.t("変更前のファイルは \(backups.path) に控えを残します。", "The file as it was is kept in \(backups.path).")], button: button
        ) { [self] in
            try SettingsFile.apply(changes, backups: backups)
            await refresh()
            return done
        }
    }

    // MARK: Own extensions

    private func facts(_ item: ExtensionItem) -> [(name: String, value: String)] {
        [(l.t("名前", "Name"), item.name), (l.t("場所", "Location"), item.path ?? "–")]
            + (OwnExtensions.linkTarget(of: item, paths: paths).map { [(l.t("リンク先", "Link to"), $0)] } ?? [])
    }

    func askToSwitch(_ item: ExtensionItem, on: Bool) {
        do {
            let changes = try OwnExtensions.switching(item, on: on, paths: paths)
            guard !changes.isEmpty else { return tell(l.t("設定は既にそうなっています。", "The settings say so already.")) }
            ask(
                on ? l.t("有効にしますか？", "Enable this?") : l.t("無効にしますか？", "Disable this?"), facts: facts(item), changes,
                warnings: item.kind == .agent && item.scope == .personal && on == false
                    ? [l.t("同じ名前のプロジェクトのサブエージェントも使えなくなります。", "A project's subagent of the same name is denied too.")] : [],
                button: on ? l.t("有効にする", "Enable") : l.t("無効にする", "Disable"),
                done: l.t("\(item.name) の設定を変更しました。実行中のセッションは再起動してください。", "Changed the setting of \(item.name). Restart running sessions."))
        } catch { tell(error) }
    }

    func askToDelete(_ item: ExtensionItem) {
        var warnings: [String] = []
        if OwnExtensions.linkTarget(of: item, paths: paths) != nil {
            warnings.append(l.t("リンクだけを移します。リンク先のファイルは残ります。", "Only the link goes. The files it leads to stay."))
        } else if item.kind == .skill {
            warnings.append(l.t("付属ファイルも含め、フォルダごと移します。", "The whole folder goes, with the files beside it."))
        }
        pending = Pending(
            title: l.t("ゴミ箱に移しますか？", "Move this to the Trash?"), facts: facts(item),
            warnings: warnings,
            button: l.t("ゴミ箱に移す", "Move to Trash"), isDestructive: true
        ) { [self] in
            try OwnExtensions.trash(item, paths: paths)
            store.selectExtension(nil)
            await store.loadExtensions(reload: true)
            return l.t("\(item.name) をゴミ箱に移しました。", "Moved \(item.name) to the Trash.")
        }
    }

    func askToCopy(_ item: ExtensionItem, to place: ExtensionPlace, moving: Bool) {
        let file = URL(fileURLWithPath: item.path ?? item.name)
        let name: String = item.kind == .skill
            ? file.deletingLastPathComponent().lastPathComponent : file.deletingPathExtension().lastPathComponent
        pending = Pending(
            title: moving ? l.t("移動しますか？", "Move this?") : l.t("コピーしますか？", "Copy this?"),
            facts: facts(item) + [(l.t("行き先", "To"), OwnExtensions.location(item.kind, name, in: place, paths: paths).path)],
            warnings: (moving ? [l.t("元のファイルはゴミ箱に移します。", "The original goes to the Trash.")] : []) + unlisted(place),
            button: moving ? l.t("移動する", "Move") : l.t("コピーする", "Copy")
        ) { [self] in
            let made = try OwnExtensions.copy(item, to: place, paths: paths)
            if moving { try OwnExtensions.trash(item, paths: paths) }
            await show(made)
            return (moving ? l.t("移動しました: ", "Moved to ") : l.t("コピーしました: ", "Copied to ")) + made.path
        }
    }

    /// The list knows the projects that were recorded.
    private func unlisted(_ place: ExtensionPlace) -> [String] {
        guard case .project(let path) = place, !projects.contains(path) else { return [] }
        return [l.t("このプロジェクトのセッションはまだ記録されていないため、コピーはこの一覧に出ません。", "No session of this project is recorded yet, so this list will not show the copy.")]
    }

    func edit(_ item: ExtensionItem) {
        do {
            let text = try OwnExtensions.text(of: item)
            sheet = .editor(Editing(item: item, draft: ExtensionDraft(kind: item.kind, name: item.name, content: text)))
        } catch { tell(error) }
    }

    func write(_ draft: ExtensionDraft, in place: ExtensionPlace = .personal, notes: String = "") {
        sheet = .editor(Editing(item: nil, draft: draft, place: place, notes: notes))
    }

    /// Saves what the editor has; the sheet stays open with the reason when that fails.
    func save(_ editing: Editing, draft: ExtensionDraft, place: ExtensionPlace) {
        do {
            let made: URL
            if let item = editing.item {
                try OwnExtensions.save(draft.content, opened: editing.draft.content, item: item, paths: paths)
                made = URL(fileURLWithPath: item.path ?? "")
            } else {
                made = try OwnExtensions.create(draft, in: place, paths: paths)
            }
            sheet = nil
            tell(l.t("保存しました: \(made.path)", "Saved: \(made.path)"))
            Task { await show(made) }
        } catch { tell(error) }
    }

    private func show(_ made: URL) async {
        await store.loadExtensions(reload: true)
        let path = made.resolvingSymlinksInPath().path
        let places = [path, "\(path)/SKILL.md"]
        guard let item = store.extensionList?.items.first(where: { item in
            guard let file = item.path else { return false }
            return places.contains(URL(fileURLWithPath: file).resolvingSymlinksInPath().path)
        }) else { return }
        store.extensionQuery.clear()
        store.extensionTab = .all
        store.openExtensionGroups.insert(item.project == nil ? "group:personal" : "group:project")
        store.selectExtension(item.id)
    }

    // MARK: Making from what was recorded

    static let days = 90

    func loadProposals() async {
        guard proposals == nil else { return }
        do {
            let data = try await store.analyzeSetup(OptimizeAnalyzeRequest(
                target: .all, accountId: store.selectedAccountId, days: Self.days, limit: 100))
            proposals = ExtensionProposal.all(in: data)
        } catch {
            proposals = []
            tell(error)
        }
    }

    func make(_ request: String, kind: ExtensionKind?, place: ExtensionPlace) {
        guard let backend = store.optimizerBackend() else {
            problem = store.errorMessage
            store.errorMessage = nil
            return
        }
        work(l.t("1/2 記録から関係するやりとりを探しています…", "1/2 Looking for what was recorded about it…")) { [self] in
            let target: OptimizeTarget
            if case .project(let path) = place { target = .project(path) } else { target = .all }
            let data = try await store.analyzeSetup(OptimizeAnalyzeRequest(
                target: target, accountId: store.selectedAccountId, days: Self.days, limit: 10, about: request))
            try Task.checkCancellation()
            working = l.t("2/2 下書きを作っています…", "2/2 Writing the draft…")
            let made = try await ExtensionMaker.make(
                request: request, kind: kind, place: place, analysisData: data, backend: backend, languageCode: store.language.effectiveCode)
            write(made.draft, in: place, notes: made.notes)
        }
    }

    // MARK: Packaging

    struct Packaged {
        let result: ExtensionPackage.Result
        /// What `claude plugin validate` says, when it could be asked.
        let check: (passes: Bool, text: String)?
    }

    private(set) var packaged: Packaged?

    func review(_ items: [ExtensionItem]) async -> [ExtensionPackage.Finding] {
        let paths = paths
        do { return try await Task.detached { try ExtensionPackage.review(items, paths: paths) }.value } catch {
            tell(error)
            return []
        }
    }

    func openPackaging() {
        packaged = nil
        sheet = .package
    }

    func package(_ items: [ExtensionItem], as package: ExtensionPackage, to folder: URL) {
        packaged = nil
        work(l.t("パッケージを作っています…", "Making the package…")) { [self] in
            let paths = paths
            let result = try await Task.detached { try package.write(items, to: folder, paths: paths) }.value
            var check: (passes: Bool, text: String)?
            if let claude {
                let plugin = try? await claude.validate(result.folder.appendingPathComponent("plugins/\(package.name)"))
                let market = try? await claude.validate(result.folder)
                if let plugin, let market { check = (plugin.passes && market.passes, [plugin.text, market.text].joined(separator: "\n")) }
            }
            packaged = Packaged(result: result, check: check)
        }
    }
}
