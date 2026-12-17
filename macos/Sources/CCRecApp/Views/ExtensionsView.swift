import CCRecCore
import SwiftUI

/// The extensions of Claude Code on this Mac, and what the recordings show of their use.
struct ExtensionsView: View {
    @Bindable var store: AppStore
    /// Empty for the order of the query. Sorting is within each group.
    @State private var sortOrder: [KeyPathComparator<ExtensionLine>] = []
    @State private var selectedGroupId: String?
    @State private var showsNotes = false

    private var allRows: [ExtensionRow] {
        guard let list = store.extensionList else { return [] }
        return ExtensionRow.join(list: list, usage: store.extensionUsage)
    }

    private var notInstalledReason: NotInstalledReason? { store.extensionList?.notInstalledReason }

    /// Without this Mac's state nothing is a candidate, and everything is there because it was used.
    private var tab: ExtensionTab { notInstalledReason == nil ? store.extensionTab : .all }

    /// A heading can be selected too; a plugin's has details of its own.
    private var selection: Binding<String?> {
        Binding(
            get: { store.selectedExtensionId ?? selectedGroupId },
            set: { id in
                let isGroup = id?.hasPrefix("group:") == true
                selectedGroupId = isGroup ? id : nil
                store.selectExtension(isGroup ? nil : id)
            }
        )
    }

    var body: some View {
        let l = store.l
        let all = allRows
        let queried = store.extensionQuery.apply(to: all)
        let groups = ExtensionGroup.of(queried.filter(tab.contains), in: all)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                header(l)
                if notInstalledReason == nil { tabs(queried, groups, l) }
                filters(all, l)
                notes(l)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            // Before the list takes the height, so that the notes are not cut.
            .layoutPriority(1)
            Divider()
            HSplitView {
                list(groups, isEmpty: all.isEmpty, l)
                    .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                if let selected = all.first(where: { $0.id == store.selectedExtensionId }) {
                    ExtensionDetailView(store: store, row: selected)
                        .id(selected.id)
                        .frame(minWidth: 300, idealWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                } else if let group = groups.first(where: { $0.id == selectedGroupId }), case .plugin(let id) = group.source {
                    PluginGroupDetail(store: store, pluginId: id, count: group.rows.count) { selectedGroupId = nil }
                        .id(id)
                        .frame(minWidth: 300, idealWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        // The notes are tall when measured at their narrowest; without a minimum of its own the
        // screen would ask for that height and grow out of the window.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .background(CCRecTheme.canvas)
        .extensionManaging(store)
        .onAppear { Task { await store.loadExtensions() } }
        .onChange(of: store.extensionQuery.isFiltering) { store.closedExtensionGroups = [] }
        .onChange(of: store.extensionDays) { Task { await store.loadExtensions() } }
        .onChange(of: store.selectedAccountId) { Task { await store.loadExtensions() } }
    }

    // MARK: - Above the list

    private func header(_ l: L10n) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(l.t("拡張機能", "Extensions"))
                    .font(.title2)
                    .fontWeight(.semibold)
                if let usage = store.extensionUsage {
                    Text(l.t(
                        "期間内に活動のあった \(usage.sessionsScanned) セッションを集計",
                        "Sessions active in the period: \(usage.sessionsScanned)"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Picker(l.t("期間", "Period"), selection: $store.extensionDays) {
                Text(l.t("直近 7 日", "7d")).tag(7)
                Text(l.t("直近 30 日", "30d")).tag(30)
                Text(l.t("直近 90 日", "90d")).tag(90)
                Text(l.t("すべて", "All")).tag(0)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 280)
            if notInstalledReason == nil { manageButtons(l) }
            Button {
                Task { await store.loadExtensions(reload: true) }
            } label: {
                Label(l.t("再読み込み", "Reload"), systemImage: "arrow.clockwise")
            }
            .labelStyle(.iconOnly)
            .help(l.t("一覧と使用実績を読み直す", "Read the list and the usage again"))
        }
    }

    @ViewBuilder
    private func manageButtons(_ l: L10n) -> some View {
        let manager = store.extensionManager
        Group {
            Button(l.t("作る…", "Make…")) { manager.sheet = .make }
                .help(l.t("過去のやりとりから、または空の状態から、拡張機能を作る", "Make an extension, from past exchanges or from nothing"))
            Button(l.t("プラグイン…", "Plugins…")) { manager.sheet = .plugins }
                .help(l.t("プラグインの追加・更新・削除と、配布元の管理", "Add, update and remove plugins, and manage marketplaces"))
            Button(l.t("パッケージ…", "Package…")) { manager.openPackaging() }
                .help(l.t("自分の拡張機能を、配布できるプラグインにまとめる", "Put your own extensions into a plugin to share"))
        }
        .fixedSize()
        .disabled(manager.isBusy)
    }

    private func tabs(_ queried: [ExtensionRow], _ groups: [ExtensionGroup], _ l: L10n) -> some View {
        HStack(spacing: 10) {
            Picker(l.t("表示", "Show"), selection: $store.extensionTab) {
                ForEach(ExtensionTab.allCases, id: \.self) { tab in
                    Text(tabLabel(tab, queried, l)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .onChange(of: store.extensionTab) { _, tab in
                if tab == .candidates { store.extensionQuery.clearStates() }
                sortOrder = []
            }
            if tab == .candidates {
                Text(l.t(
                    "有効なのに、期間内の使用の記録がないものです。不要とは限りません。",
                    "Enabled, with no use recorded in the period. That does not mean unneeded."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            }
            Spacer(minLength: 0)
            if groups.count > 1 {
                let anyOpen = groups.contains { isOpen($0.id) }
                Button(anyOpen ? l.t("すべて閉じる", "Close All") : l.t("すべて開く", "Open All")) {
                    for group in groups { setOpen(group.id, !anyOpen) }
                }
                .controlSize(.small)
            }
        }
    }

    private func tabLabel(_ tab: ExtensionTab, _ queried: [ExtensionRow], _ l: L10n) -> String {
        let name: String
        switch tab {
        case .candidates: name = l.t("見直し候補", "To Review")
        case .used: name = l.t("使用あり", "Used")
        case .all: name = l.t("すべて", "All")
        }
        // Until the use is known only the whole list can be counted.
        guard tab == .all || store.extensionUsage != nil else { return name }
        return "\(name) \(queried.count(where: tab.contains))"
    }

    private func isOpen(_ id: String) -> Bool {
        store.extensionQuery.isFiltering
            ? !store.closedExtensionGroups.contains(id) : store.openExtensionGroups.contains(id)
    }

    private func setOpen(_ id: String, _ open: Bool) {
        if store.extensionQuery.isFiltering {
            if open { store.closedExtensionGroups.remove(id) } else { store.closedExtensionGroups.insert(id) }
        } else {
            if open { store.openExtensionGroups.insert(id) } else { store.openExtensionGroups.remove(id) }
        }
    }

    private func filters(_ all: [ExtensionRow], _ l: L10n) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                TextField(l.t("名前と説明を検索", "Search names and descriptions"), text: $store.extensionQuery.search)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 190)
                filter(l.t("種類", "Kind"), $store.extensionQuery.kind, ExtensionKind.allCases.filter { $0 != .unknown }, l) {
                    $0.label(l)
                }
                if notInstalledReason == nil {
                    filter(l.t("適用範囲", "Scope"), $store.extensionQuery.scope, scopes(all), l) { scope in
                        switch scope {
                        case .scope(let scope): return scope.label(l)
                        case .project(let path): return l.t("プロジェクト: ", "Project: ") + shortPath(path)
                        }
                    }
                    filter(l.t("入手元", "Source"), $store.extensionQuery.source, sources(all), l) { source in
                        switch source {
                        case .own: return l.t("プラグイン以外", "Not from a plugin")
                        case .plugin(let id): return id
                        }
                    }
                }
                if notInstalledReason == nil, tab != .candidates {
                    filter(l.t("設置", "Installed"), $store.extensionQuery.installed, [.installed, .recorded], l) {
                        $0.label(l)
                    }
                    filter(
                        l.t("有効", "Enabled"), $store.extensionQuery.enabled, [.enabled, .disabled, .hidden, .unknown], l
                    ) {
                        $0.label(l)
                    }
                }
                if tab != .candidates {
                    filter(
                        l.t("使用", "Use"), $store.extensionQuery.usage,
                        [.used, .usedUncounted, .loaded, ExtensionUsageState.none, .undecidable], l
                    ) {
                        $0.label(l)
                    }
                }
                if store.extensionQuery.isFiltering {
                    Button(l.t("条件を解除", "Clear")) { store.extensionQuery.clear() }
                }
                if !sortOrder.isEmpty {
                    Button(l.t("既定の並び順に戻す", "Default order")) { sortOrder = [] }
                }
            }
            .controlSize(.small)
        }
    }

    private func filter<Value: Hashable>(
        _ title: String, _ value: Binding<Value?>, _ choices: [Value], _ l: L10n, label: @escaping (Value) -> String
    ) -> some View {
        Menu {
            Picker(title, selection: value) {
                Text(l.t("すべて", "All")).tag(Value?.none)
                ForEach(choices, id: \.self) { Text(label($0)).tag(Value?.some($0)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(value.wrappedValue.map { "\(title): \(label($0))" } ?? title)
        }
        .fixedSize()
    }

    private func scopes(_ all: [ExtensionRow]) -> [ExtensionListQuery.ScopeFilter] {
        [.scope(.personal), .scope(.project), .scope(.plugin)]
            + ExtensionListQuery.projects(in: all).map { .project($0) }
    }

    private func sources(_ all: [ExtensionRow]) -> [ExtensionListQuery.SourceFilter] {
        [.own] + ExtensionListQuery.plugins(in: all).map { .plugin($0) }
    }

    /// What the list cannot show: whose recordings these are, and what is missing from them.
    @ViewBuilder
    private func notes(_ l: L10n) -> some View {
        let missing = missingNotes(l)
        if notInstalledReason != nil || !missing.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if let reason = notInstalledReason {
                    Label(reason.label(l), systemImage: "person.crop.circle.badge.questionmark")
                }
                if !missing.isEmpty {
                    DisclosureGroup(isExpanded: $showsNotes) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(missing, id: \.self) { note in
                                Text(note)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                    } label: {
                        Text(l.t(
                            "一覧や集計に含まれていないものがあります（\(missing.count) 件のお知らせ）",
                            "Some things are missing from the list or the usage (notes: \(missing.count))"
                        ))
                    }
                }
            }
            .font(.caption)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CCRecTheme.info.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func missingNotes(_ l: L10n) -> [String] {
        var notes: [String] = []
        if let usage = store.extensionUsage {
            if usage.waiting > 0 {
                notes.append(l.t(
                    "まだ取り込まれていないセッションが \(usage.waiting) 件あります。その中の使用は数えていません。",
                    "Sessions not ingested yet: \(usage.waiting). Their use is not counted."
                ))
            }
            if usage.deleted > 0 {
                notes.append(l.t(
                    "削除されたセッションが \(usage.deleted) 件あり、この期間のものだった可能性があります。その中の使用は数えていません。",
                    "Deleted sessions that may have been in this period: \(usage.deleted). Their use is not counted."
                ))
            }
            if usage.capped {
                notes.append(l.t(
                    "期間内のセッションが多いため、最後の活動が新しい \(usage.sessionsScanned) 件だけを集計しました。",
                    "The period has too many sessions; only the \(usage.sessionsScanned) last active were counted."
                ))
            }
        }
        if let unreadable = store.extensionList?.unreadable, unreadable > 0 {
            notes.append(l.t(
                "読み取れなかったファイルまたはフォルダが \(unreadable) 件あります。iCloud にだけあり、この Mac に実体がないものを含みます。",
                "Files or folders that could not be read, such as those only in iCloud: \(unreadable)."
            ))
        }
        return notes
    }

    // MARK: - The list

    @ViewBuilder
    private func list(_ groups: [ExtensionGroup], isEmpty: Bool, _ l: L10n) -> some View {
        let waitsForUsage = store.extensionUsage == nil && store.extensionUsageError == nil
        let needsUsage = isEmpty || tab != .all || store.extensionQuery.usage != nil
        if let error = store.extensionListError {
            failure(l.t("一覧を取得できませんでした", "The list could not be read"), error, l) {
                Task { await store.loadExtensions(reload: true) }
            }
        } else if store.extensionList == nil {
            ProgressView(l.t("拡張機能を調べています…", "Looking for extensions…"))
        } else if !groups.isEmpty {
            table(groups, l)
        } else if waitsForUsage, needsUsage {
            ProgressView(l.t("使用の記録を集計しています…", "Reading the recorded use…"))
        } else if let error = store.extensionUsageError, needsUsage {
            failure(l.t("使用の記録を集計できませんでした", "The recorded use could not be read"), error, l) {
                Task { await store.retryExtensionUsage() }
            }
        } else if isEmpty {
            ContentUnavailableView(
                l.t("拡張機能はありません", "No extensions"),
                systemImage: "puzzlepiece.extension",
                description: Text(l.t(
                    "設置されているものも、期間内の使用の記録も見つかりませんでした。",
                    "Nothing is installed, and no use was recorded in the period."
                ))
            )
        } else if !store.extensionQuery.isFiltering {
            ContentUnavailableView(
                tab == .candidates
                    ? l.t("見直し候補はありません", "Nothing to review")
                    : l.t("使用の記録はありません", "No use recorded"),
                systemImage: tab == .candidates ? "checkmark.circle" : "puzzlepiece.extension"
            )
        } else {
            ContentUnavailableView {
                Label(l.t("条件に合う拡張機能はありません", "No extension meets the conditions"), systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text(l.t("検索と絞り込みの条件を見直してください。", "Change the search or the filters."))
            } actions: {
                Button(l.t("条件を解除", "Clear")) { store.extensionQuery.clear() }
            }
        }
    }

    private func failure(_ title: String, _ error: String, _ l: L10n, retry: @escaping () -> Void) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } description: {
            Text(error)
        } actions: {
            Button(l.t("再試行", "Try Again"), action: retry)
        }
    }

    @ViewBuilder
    private func table(_ groups: [ExtensionGroup], _ l: L10n) -> some View {
        ScrollViewReader { proxy in
            Group {
                if tab == .candidates {
                    candidateTable(groups, l)
                } else {
                    stateTable(groups, l)
                }
            }
            // The usage changes the order under the person's eyes; keep what they look at in view.
            .onChange(of: store.extensionUsage) { showSelected(proxy) }
            .onAppear { showSelected(proxy) }
        }
    }

    /// The states are the same in every candidate, so their room goes to what the item is for.
    private func candidateTable(_ groups: [ExtensionGroup], _ l: L10n) -> some View {
        Table(of: ExtensionLine.self, selection: selection, sortOrder: $sortOrder) {
            TableColumn(l.t("名前", "Name"), value: \.name) { nameCell($0, l) }
                .width(min: 170, ideal: 250)
            TableColumn(l.t("種類", "Kind"), value: \.kindOrder) { kindCell($0, l) }
                .width(min: 60, ideal: 90, max: 120)
            TableColumn(l.t("説明", "Description"), value: \.summary) { line in
                if let group = line.group {
                    groupNote(group, l)
                } else {
                    Text(line.summary).foregroundStyle(.secondary).lineLimit(1).help(line.summary)
                }
            }
            .width(min: 120, ideal: 420)
        } rows: {
            lines(groups)
        }
    }

    private func stateTable(_ groups: [ExtensionGroup], _ l: L10n) -> some View {
        Table(of: ExtensionLine.self, selection: selection, sortOrder: $sortOrder, columnCustomization: .constant(columns)) {
            TableColumn(l.t("名前", "Name"), value: \.name) { nameCell($0, l) }
                .width(min: 150, ideal: 230)
            TableColumn(l.t("種類", "Kind"), value: \.kindOrder) { kindCell($0, l) }
                .width(min: 60, ideal: 90, max: 120)
            TableColumn(l.t("設置", "Installed"), value: \.installedOrder) { Text($0.row?.item.installed?.label(l) ?? "") }
                .width(min: 52, ideal: 56)
                .customizationID("installed")
            TableColumn(l.t("有効", "Enabled"), value: \.enabledOrder) { line in
                Text(line.row?.item.enabled?.label(l) ?? "")
                    .foregroundStyle(line.row?.item.enabled == .enabled ? .primary : .secondary)
                    .help(line.row?.item.enabled?.label(l) ?? "")
            }
            .width(min: 44, ideal: 56)
            .customizationID("enabled")
            TableColumn(l.t("使用", "Use"), value: \.usageOrder) { line in
                if let group = line.group {
                    groupNote(group, l)
                } else if let row = line.row {
                    usageCell(row, l)
                }
            }
            .width(min: 80, ideal: 136)
            TableColumn(l.t("使用回数", "Times Used"), value: \.count) { line in
                Text(line.row.flatMap { countLabel($0.count, $0.item.kind, l) } ?? "").monospacedDigit()
            }
            .width(min: 70, ideal: 84)
            TableColumn(l.t("最終使用日時", "Last Used"), value: \.lastAt) { line in
                Text(line.row?.use?.lastAt.map(timestamp) ?? "").monospacedDigit()
            }
            .width(min: 80, ideal: 116)
        } rows: {
            lines(groups)
        }
    }

    @TableRowBuilder<ExtensionLine>
    private func lines(_ groups: [ExtensionGroup]) -> some TableRowContent<ExtensionLine> {
        if notInstalledReason != nil {
            ForEach(sorted(groups.flatMap(\.rows))) { TableRow($0) }
        } else {
            ForEach(groups) { group in
                DisclosureTableRow(
                    ExtensionLine(group),
                    isExpanded: Binding(get: { isOpen(group.id) }, set: { setOpen(group.id, $0) })
                ) {
                    ForEach(sorted(group.rows)) { TableRow($0) }
                }
            }
        }
    }

    private func sorted(_ rows: [ExtensionRow]) -> [ExtensionLine] {
        let lines = rows.map { ExtensionLine($0) }
        return sortOrder.isEmpty ? lines : lines.sorted(using: sortOrder)
    }

    @ViewBuilder
    private func nameCell(_ line: ExtensionLine, _ l: L10n) -> some View {
        if let group = line.group {
            groupName(group, l).lineLimit(1).help(group.source.help)
        } else if let row = line.row {
            (Text(row.name).fontWeight(.medium)
                + Text(row.item.project.map { "  " + shortPath($0) } ?? "").foregroundStyle(.secondary))
                .lineLimit(1)
                .help([row.name, row.item.project].compactMap { $0 }.joined(separator: "\n"))
        }
    }

    private func groupName(_ group: ExtensionGroup, _ l: L10n) -> Text {
        switch group.source {
        case .plugin(let id):
            let parts = id.split(separator: "@", maxSplits: 1)
            return Text(parts.first.map(String.init) ?? id).fontWeight(.semibold)
                + Text(parts.count > 1 ? " @\(parts[1])" : "").foregroundStyle(.secondary)
        case .personal: return Text(l.t("個人の設定", "Personal")).fontWeight(.semibold)
        case .project: return Text(l.t("プロジェクト", "Projects")).fontWeight(.semibold)
        case .other: return Text(l.t("記録にだけあるもの", "Recorded only")).fontWeight(.semibold)
        }
    }

    @ViewBuilder
    private func kindCell(_ line: ExtensionLine, _ l: L10n) -> some View {
        if let group = line.group {
            Text(l.t("\(group.rows.count) 件", "\(group.rows.count)")).monospacedDigit().foregroundStyle(.secondary)
        } else if let row = line.row {
            Text(row.item.kind.label(l))
        }
    }

    @ViewBuilder
    private func groupNote(_ group: ExtensionGroup, _ l: L10n) -> some View {
        if group.isUnusedPlugin {
            let text = l.t("プラグイン全体で使用の記録なし", "No use recorded of the whole plugin")
            Text(text).foregroundStyle(.orange).lineLimit(1).help(text)
        }
    }

    private func showSelected(_ proxy: ScrollViewProxy) {
        guard let id = store.selectedExtensionId else { return }
        DispatchQueue.main.async { proxy.scrollTo(id, anchor: UnitPoint(x: 0, y: 0.5)) }
    }

    /// Without this Mac's state there is nothing to say in these columns.
    private var columns: TableColumnCustomization<ExtensionLine> {
        var columns = TableColumnCustomization<ExtensionLine>()
        if notInstalledReason != nil {
            for id in ["installed", "enabled"] { columns[visibility: id] = .hidden }
        }
        return columns
    }

    @ViewBuilder
    private func usageCell(_ row: ExtensionRow, _ l: L10n) -> some View {
        if let use = row.use {
            Text(use.usage.label(l)).help(use.usage.label(l))
        } else if store.extensionUsageError != nil {
            Button(l.t("集計失敗・再試行", "Failed – Try Again")) { Task { await store.retryExtensionUsage() } }
                .buttonStyle(.link)
                .help(store.extensionUsageError ?? "")
        } else if store.extensionUsage == nil {
            Text(l.t("集計中", "Counting…")).foregroundStyle(.secondary)
        }
    }
}

// MARK: - One extension

private struct ExtensionDetailView: View {
    let store: AppStore
    let row: ExtensionRow
    @State private var showsAllSessions = false

    private static let firstSessions = 8

    var body: some View {
        let l = store.l
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                title(l)
                OwnExtensionActions(store: store, item: row.item)
                if row.item.installed != nil || row.item.path != nil { state(l) }
                usage(l)
                sessions(l)
                content(l)
            }
            .textSelection(.enabled)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(CCRecTheme.surface)
    }

    private func title(_ l: L10n) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(row.name).font(.title3).fontWeight(.semibold)
                Spacer()
                Button {
                    store.selectExtension(nil)
                } label: {
                    Label(l.t("閉じる", "Close"), systemImage: "xmark")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(l.t("詳細を閉じる", "Close the details"))
            }
            Text(row.item.kind.label(l)).font(.caption).foregroundStyle(.secondary)
            if let description = row.item.description, !description.isEmpty {
                Text(description).font(.callout)
            }
        }
    }

    private func state(_ l: L10n) -> some View {
        section(l.t("状態", "State")) {
            if row.item.scope != nil {
                field(l.t("入手元と適用範囲", "Source and scope"), source(of: row.item, l))
            }
            if let version = row.item.plugin?.version {
                field(l.t("プラグインの版", "Plugin version"), version)
            }
            if let path = row.item.path {
                field(l.t("保存場所", "Location"), path)
            }
            if let installed = row.item.installed {
                field(l.t("設置", "Installed"), installed.label(l))
            }
            if let enabled = row.item.enabled {
                field(l.t("有効", "Enabled"), enabled.label(l))
                if let reason = row.item.reason {
                    note(reason.label(l))
                }
            }
            if let setting = row.item.setting {
                field(l.t("設定の値", "Setting"), setting)
            }
            if let hiddenBy = row.item.hiddenBy, !hiddenBy.isEmpty {
                field(l.t("優先される項目", "Used instead"), hiddenBy.map(place).joined(separator: "\n"))
            }
            if let differsIn = row.item.differsIn, !differsIn.isEmpty {
                field(l.t("状態が違うプロジェクト", "Projects where this differs"), differsIn.joined(separator: "\n"))
            }
            if let detail = store.extensionDetail {
                if !detail.appliesTo.isEmpty {
                    field(l.t("適用条件", "Applies to"), detail.appliesTo.joined(separator: "\n"))
                }
                if let importedBy = detail.importedBy {
                    field(l.t("取り込み元", "Imported by"), importedBy)
                }
            }
        }
    }

    /// The engine names items by id; a person knows them by where they are.
    private func place(_ id: String) -> String {
        store.extensionList?.items.first { $0.id == id }?.path ?? id
    }

    @ViewBuilder
    private func usage(_ l: L10n) -> some View {
        section(l.t("使用実績", "Recorded use") + " (\(period(l)))") {
            if let use = row.use {
                field(l.t("使用", "Use"), use.usage.label(l))
                if use.usage == .undecidable {
                    note(l.t(
                        "判定に必要な記録がないか、同名の項目のどれが使われたかを決められません。",
                        "The records that would tell are missing, or a use could be of another item of this name."
                    ))
                }
                if let count = countLabel(use.count, row.item.kind, l) {
                    field(l.t("使用回数", "Times used"), count)
                }
                if let lastAt = use.lastAt {
                    field(l.t("最終使用日時", "Last used"), timestamp(lastAt))
                }
                if let spent = use.spent {
                    field(l.t("推定費用", "Est. cost"), cost(spent))
                    field(l.t("根拠にした応答", "Responses counted"), l.t(
                        "厳密 \(spent.attributedMessages) / 補完 \(spent.inferredMessages)",
                        "\(spent.attributedMessages) strict / \(spent.inferredMessages) inferred"
                    ))
                }
                if use.spentShared == true {
                    note(l.t(
                        "同名の Skill と区別できないため、推定費用は示していません。",
                        "The cost is not shown: it cannot be told from that of other skills of this name."
                    ))
                }
                if let ambiguous = use.ambiguous {
                    Divider()
                    field(
                        l.t("特定できない使用", "Use not told apart"),
                        [countLabel(ambiguous.count, row.item.kind, l), ambiguous.lastAt.map(timestamp)]
                            .compactMap { $0 }.joined(separator: " · ")
                    )
                    note(l.t(
                        "同名の項目のどれが使われたかを記録から決められないため、上の回数には含めていません。",
                        "The recordings do not tell which item of this name was used, so these are not in the count above."
                    ))
                }
            } else if let error = store.extensionUsageError {
                Text(l.t("集計できませんでした: ", "Could not be read: ") + error).font(.callout)
                Button(l.t("再試行", "Try Again")) { Task { await store.retryExtensionUsage() } }
            } else {
                ProgressView(l.t("集計中", "Counting…")).controlSize(.small)
            }
        }
    }

    private func period(_ l: L10n) -> String {
        store.extensionDays == 0
            ? l.t("すべての期間", "all time")
            : l.t("直近 \(store.extensionDays) 日", "last \(store.extensionDays) days")
    }

    private func cost(_ spent: ExtensionSpent) -> String {
        guard let usd = spent.estCostUsd else { return "–" }
        return Formatters.usd(usd) + (spent.hasUnpricedModel ? "+" : "")
    }

    @ViewBuilder
    private func sessions(_ l: L10n) -> some View {
        if let use = row.use {
            let exact = latestFirst(use.sessions)
            let ambiguous = latestFirst(use.ambiguous?.sessions ?? [])
            if !exact.isEmpty {
                section(l.t("使われたセッション", "Sessions that used it") + " (\(exact.count))") {
                    sessionList(exact, l)
                }
            }
            if !ambiguous.isEmpty {
                section(l.t("同名の項目が使われたセッション", "Sessions that used an item of this name") + " (\(ambiguous.count))") {
                    sessionList(ambiguous, l)
                }
            }
        }
    }

    private func latestFirst(_ uses: [ExtensionSessionUse]) -> [ExtensionSessionUse] {
        let known = store.extensionUsage?.sessions ?? [:]
        return uses.sorted { (known[$0.id]?.lastAt ?? 0) > (known[$1.id]?.lastAt ?? 0) }
    }

    @ViewBuilder
    private func sessionList(_ uses: [ExtensionSessionUse], _ l: L10n) -> some View {
        ForEach(showsAllSessions ? uses : Array(uses.prefix(Self.firstSessions)), id: \.id) { use in
            let session = store.extensionUsage?.sessions[use.id]
            Button {
                store.selectedSection = .sessions
                store.detailTab = .conversation
                store.selectSession(use.id)
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(session?.title ?? String(use.id.prefix(8))).lineLimit(1)
                        Text([session.map { timestamp($0.lastAt) }, session?.projectPath.map(shortPath)]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if let count = countLabel(use.count, row.item.kind, l) {
                        Text(count).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l.t("このセッションを開く", "Open this session"))
        }
        if !showsAllSessions, uses.count > Self.firstSessions {
            Button(l.t("すべて表示", "Show all")) { showsAllSessions = true }
                .buttonStyle(.link)
        }
    }

    @ViewBuilder
    private func content(_ l: L10n) -> some View {
        if row.item.installed != .installed {
            section(l.t("本文", "Text")) {
                note(row.item.installed == .recorded
                    ? l.t("記録にだけある項目で、対応するファイルがこの Mac に見つからないため、本文はありません。",
                          "Only the recordings have this item. Its file was not found on this Mac, so there is no text.")
                    : l.t("この Mac のファイルとは結び付けていないため、本文はありません。",
                          "It is not matched with the files of this Mac, so there is no text."))
            }
        } else if let detail = store.extensionDetail {
            if let files = detail.files, !files.isEmpty {
                section(l.t("付属ファイル", "Files beside it")) {
                    ForEach(files) { file in
                        HStack {
                            Text(file.path).lineLimit(1).truncationMode(.middle).help(file.path)
                            Spacer()
                            Text(Formatters.bytes(file.bytes)).foregroundStyle(.secondary)
                        }
                        .font(.system(.caption, design: .monospaced))
                    }
                    if detail.moreFiles == true {
                        note(l.t("ほかにもファイルがあります。", "There are more files."))
                    }
                }
            }
            section(l.t("本文", "Text")) {
                Text(detail.body)
                    .font(.system(.caption, design: .monospaced))
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(CCRecTheme.codeBg, in: RoundedRectangle(cornerRadius: 6))
                if detail.cut {
                    note(l.t("長いため、途中までを表示しています。", "The text is long; only its beginning is shown."))
                }
            }
        } else if let error = store.extensionDetailError {
            section(l.t("本文", "Text")) {
                note(l.t("本文を読み取れませんでした: ", "The text could not be read: ") + error)
                Button(l.t("再試行", "Try Again")) { Task { await store.retryExtensionDetail() } }
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func field(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
            Text(value).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Words

private func timestamp(_ milliseconds: Int64) -> String {
    Formatters.timestamp(Date(timeIntervalSince1970: Double(milliseconds) / 1000))
}

private func shortPath(_ path: String) -> String {
    URL(fileURLWithPath: path).lastPathComponent
}

private func source(of item: ExtensionItem, _ l: L10n) -> String {
    guard let scope = item.scope else { return "" }
    let detail = item.plugin?.id ?? item.project
    return detail.map { "\(scope.label(l)): \($0)" } ?? scope.label(l)
}

/// Being called and being read into the context are different things, so the count says which.
private func countLabel(_ count: Int, _ kind: ExtensionKind, _ l: L10n) -> String? {
    guard count > 0 else { return nil }
    switch kind {
    case .rule, .instructions: return l.t("\(count) 回読み込み", count == 1 ? "loaded once" : "loaded \(count) times")
    default: return l.t("\(count) 回呼び出し", count == 1 ? "called once" : "called \(count) times")
    }
}

private extension ExtensionGroup.Source {
    var help: String {
        if case .plugin(let id) = self { return id }
        return ""
    }
}

extension ExtensionKind {
    func label(_ l: L10n) -> String {
        switch self {
        case .skill: return "Skill"
        case .command: return l.t("コマンド", "Command")
        case .rule: return l.t("ルール", "Rule")
        case .instructions: return l.t("CLAUDE.md 系", "CLAUDE.md etc.")
        case .agent: return l.t("サブエージェント", "Subagent")
        case .unknown: return l.t("不明", "Unknown")
        }
    }
}

private extension ExtensionScope {
    func label(_ l: L10n) -> String {
        switch self {
        case .personal: return l.t("個人", "Personal")
        case .project: return l.t("プロジェクト", "Project")
        case .plugin: return l.t("プラグイン", "Plugin")
        case .unknown: return l.t("不明", "Unknown")
        }
    }
}

private extension ExtensionInstalled {
    func label(_ l: L10n) -> String {
        switch self {
        case .installed: return l.t("設置済み", "Installed")
        case .recorded: return l.t("記録のみ", "Recorded only")
        case .unknown: return l.t("不明", "Unknown")
        }
    }
}

private extension ExtensionEnabled {
    func label(_ l: L10n) -> String {
        switch self {
        case .enabled: return l.t("有効", "Enabled")
        case .disabled: return l.t("無効", "Disabled")
        case .hidden: return l.t("同名の項目が優先", "Another of its name is used")
        case .unknown: return l.t("不明", "Unknown")
        }
    }
}

private extension ExtensionUsageState {
    func label(_ l: L10n) -> String {
        switch self {
        case .used: return l.t("使用あり", "Used")
        case .usedUncounted: return l.t("使用あり・回数不明", "Used, count unknown")
        case .loaded: return l.t("読み込みあり", "Loaded")
        case .none: return l.t("記録の範囲では使用なし", "No use recorded")
        case .undecidable: return l.t("判定不可", "Cannot tell")
        case .unknown: return l.t("不明", "Unknown")
        }
    }
}

private extension ExtensionReason {
    func label(_ l: L10n) -> String {
        switch self {
        case .skillOverride: return l.t("設定の skillOverrides で指定されています。", "Set by skillOverrides in the settings.")
        case .pluginDisabled: return l.t("プラグインが無効になっています。", "Its plugin is disabled.")
        case .pluginNotListed:
            return l.t("プラグインは導入済みですが、設定に有効・無効の記載がありません。",
                       "Its plugin is installed, but the settings do not say whether it is enabled.")
        case .agentDenied: return l.t("設定の permissions.deny で禁止されています。", "Denied by permissions.deny in the settings.")
        case .excluded: return l.t("設定の claudeMdExcludes で除外されています。", "Excluded by claudeMdExcludes in the settings.")
        case .sameNameSkill: return l.t("同名の Skill が優先されます。", "A skill of the same name is used instead.")
        case .sameName: return l.t("同名の項目があります。", "There is another item of the same name.")
        case .claudeMdFirst:
            return l.t("同じ場所に CLAUDE.md があり、この AGENTS.md は取り込まれていません。",
                       "There is a CLAUDE.md beside this AGENTS.md, and it does not import it.")
        case .settingsUnreadable: return l.t("設定ファイルを読み取れませんでした。", "A settings file could not be read.")
        case .unknown: return l.t("理由は不明です。", "The reason is unknown.")
        }
    }
}

private extension NotInstalledReason {
    func label(_ l: L10n) -> String {
        switch self {
        case .otherAccount:
            return l.t(
                "選択中のアカウントは、この Mac の現在の利用者のものではありません。使用の記録だけを表示し、設置と有効の状態は示しません。",
                "The selected account is not the one in use on this Mac. Only recorded use is shown, not what is installed or enabled."
            )
        case .unknownAccount, .unknown:
            return l.t(
                "この Mac の現在のアカウントを判定できません。使用の記録だけを表示し、設置と有効の状態は示しません。",
                "The account in use on this Mac is not known. Only recorded use is shown, not what is installed or enabled."
            )
        }
    }
}
