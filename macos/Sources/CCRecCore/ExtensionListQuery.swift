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

    // What the columns sort by.
    public var name: String { item.name }
    public var kindOrder: Int { ExtensionKind.allCases.firstIndex(of: item.kind) ?? 0 }
    public var sourceOrder: String { "\(item.scope?.rawValue ?? "~") \(item.plugin?.id ?? item.project ?? "")" }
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
