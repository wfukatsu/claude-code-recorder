import Foundation

/// One line of the list of extensions: the item, and its use once that is known.
public struct ExtensionRow: Equatable, Identifiable, Sendable {
    public let item: ExtensionItem
    public let use: ExtensionUse?

    public init(item: ExtensionItem, use: ExtensionUse?) {
        self.item = item
        self.use = use
    }

    public var id: String { item.id }

    /// Installed and enabled, and not used in the period as far as the recordings can tell.
    public var isCandidate: Bool { item.enabled == .enabled && use?.usage == ExtensionUsageState.none }

    /// Called or read into the context in the period.
    public var isUsed: Bool { [.used, .usedUncounted, .loaded].contains(use?.usage) }

    // What the columns sort by.
    public var name: String { item.name }
    public var kindOrder: Int { ExtensionKind.allCases.firstIndex(of: item.kind) ?? 0 }
    public var installedOrder: String { item.installed?.rawValue ?? "~" }
    public var enabledOrder: String { item.enabled?.rawValue ?? "~" }
    public var usageOrder: String { use?.usage.rawValue ?? "~" }
    public var count: Int { use?.count ?? 0 }
    public var lastAt: Int64 { use?.lastAt ?? 0 }

    public static func join(list: ExtensionListResponse, usage: ExtensionUsageResponse?) -> [ExtensionRow] {
        var known = Set<String>()
        return (list.items + (usage?.items ?? []))
            .filter { known.insert($0.id).inserted }
            .map { ExtensionRow(item: $0, use: usage?.usage[$0.id]) }
    }
}

/// What to show of the list, and in which order.
public struct ExtensionListQuery: Equatable, Sendable {
    public enum ScopeFilter: Hashable, Sendable {
        case scope(ExtensionScope)
        case project(String)
    }

    /// Where an item came from: a plugin, or files of the person or the project.
    public enum SourceFilter: Hashable, Sendable {
        case own
        case plugin(String)
    }

    public var search = ""
    public var kind: ExtensionKind?
    public var scope: ScopeFilter?
    public var source: SourceFilter?
    public var installed: ExtensionInstalled?
    public var enabled: ExtensionEnabled?
    public var usage: ExtensionUsageState?

    public init() {}

    public var isFiltering: Bool { self != ExtensionListQuery() }

    public mutating func clear() {
        self = ExtensionListQuery()
    }

    /// Drops the conditions on the states that are the same in every candidate.
    public mutating func clearStates() {
        installed = nil
        enabled = nil
        usage = nil
    }

    /// The rows that meet every condition, what may be tidied away first, then by kind and name.
    public func apply(to rows: [ExtensionRow]) -> [ExtensionRow] {
        rows.filter(matches).sorted { a, b in
            if a.isCandidate != b.isCandidate { return a.isCandidate }
            if a.kindOrder != b.kindOrder { return a.kindOrder < b.kindOrder }
            let names = a.name.localizedCaseInsensitiveCompare(b.name)
            return names == .orderedSame ? a.id < b.id : names == .orderedAscending
        }
    }

    private func matches(_ row: ExtensionRow) -> Bool {
        let item = row.item
        if let kind, item.kind != kind { return false }
        if let installed, item.installed != installed { return false }
        if let enabled, item.enabled != enabled { return false }
        if let usage, row.use?.usage != usage { return false }
        switch scope {
        case .scope(let scope): if item.scope != scope { return false }
        case .project(let project): if item.project != project { return false }
        case nil: break
        }
        switch source {
        case .own: if item.plugin != nil || item.scope == nil { return false }
        case .plugin(let id): if item.plugin?.id != id { return false }
        case nil: break
        }
        let wanted = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return wanted.isEmpty
            || [item.name, item.otherName, item.description].contains { $0?.localizedCaseInsensitiveContains(wanted) == true }
    }

    public static func projects(in rows: [ExtensionRow]) -> [String] {
        Set(rows.compactMap(\.item.project)).sorted()
    }

    public static func plugins(in rows: [ExtensionRow]) -> [String] {
        Set(rows.compactMap(\.item.plugin?.id)).sorted()
    }
}

/// Which part of the list is shown.
public enum ExtensionTab: String, CaseIterable, Sendable {
    /// Enabled, with no use recorded.
    case candidates
    case used
    case all

    public func contains(_ row: ExtensionRow) -> Bool {
        switch self {
        case .candidates: return row.isCandidate
        case .used: return row.isUsed
        case .all: return true
        }
    }
}

/// The rows that came from one place, which is also what a person decides about: a plugin is
/// enabled or disabled as a whole.
public struct ExtensionGroup: Equatable, Identifiable, Sendable {
    public enum Source: Hashable, Sendable {
        case plugin(String)
        case personal
        case project
        /// Known from the recordings only.
        case other
    }

    public let source: Source
    public let rows: [ExtensionRow]
    /// An enabled plugin of which nothing at all was used, as far as the recordings can tell.
    public let isUnusedPlugin: Bool

    public var id: String {
        switch source {
        case .plugin(let id): return "group:plugin:\(id)"
        case .personal: return "group:personal"
        case .project: return "group:project"
        case .other: return "group:other"
        }
    }

    /// Groups what is shown. Whether a plugin is unused is told from all of its items, shown or not.
    /// Unused plugins come first, then the largest groups.
    public static func of(_ shown: [ExtensionRow], in all: [ExtensionRow]) -> [ExtensionGroup] {
        let everything = Dictionary(grouping: all, by: source)
        return Dictionary(grouping: shown, by: source)
            .map { source, rows in
                ExtensionGroup(source: source, rows: rows, isUnusedPlugin: isUnused(source, everything[source] ?? rows))
            }
            .sorted { a, b in
                if a.isUnusedPlugin != b.isUnusedPlugin { return a.isUnusedPlugin }
                return a.rows.count == b.rows.count ? a.id < b.id : a.rows.count > b.rows.count
            }
    }

    private static func source(of row: ExtensionRow) -> Source {
        if let plugin = row.item.plugin { return .plugin(plugin.id) }
        switch row.item.scope {
        case .personal: return .personal
        case .project: return .project
        default: return .other
        }
    }

    private static func isUnused(_ source: Source, _ rows: [ExtensionRow]) -> Bool {
        guard case .plugin = source else { return false }
        return rows.contains { $0.item.enabled == .enabled } && rows.allSatisfy { $0.use?.usage == ExtensionUsageState.none }
    }
}

/// One line of the table: the heading of a group, or an item.
public struct ExtensionLine: Identifiable, Sendable {
    public let group: ExtensionGroup?
    public let row: ExtensionRow?

    public init(_ group: ExtensionGroup) {
        self.group = group
        row = nil
    }

    public init(_ row: ExtensionRow) {
        self.row = row
        group = nil
    }

    public var id: String { group?.id ?? row?.id ?? "" }

    // What the columns sort by, within a group.
    public var name: String { row?.name ?? "" }
    public var summary: String { row?.item.description ?? "" }
    public var kindOrder: Int { row?.kindOrder ?? 0 }
    public var installedOrder: String { row?.installedOrder ?? "" }
    public var enabledOrder: String { row?.enabledOrder ?? "" }
    public var usageOrder: String { row?.usageOrder ?? "" }
    public var count: Int { row?.count ?? 0 }
    public var lastAt: Int64 { row?.lastAt ?? 0 }
}
