import Foundation

/// Where a person's own extension lives: for every project, or in one.
public enum ExtensionPlace: Hashable, Sendable {
    case personal
    case project(String)

    public func root(_ paths: CCRecPaths) -> URL {
        switch self {
        case .personal: return paths.claudeConfigDir
        case .project(let path): return URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(".claude", isDirectory: true)
        }
    }
}

/// An extension that is not written to its place yet.
public struct ExtensionDraft: Equatable, Sendable {
    public var kind: ExtensionKind
    public var name: String
    public var content: String
    /// What goes beside a skill's `SKILL.md`, by its path in the skill's folder.
    public var files: [String: String]

    public init(kind: ExtensionKind, name: String, content: String, files: [String: String] = [:]) {
        self.kind = kind
        self.name = name
        self.content = content
        self.files = files
    }

    public static let kinds: [ExtensionKind] = [.skill, .command, .agent, .rule]

    public static func empty(_ kind: ExtensionKind, name: String = "") -> ExtensionDraft {
        let head: String
        switch kind {
        case .rule: return ExtensionDraft(kind: kind, name: name, content: "---\npaths:\n  - \"src/**\"\n---\n\n- \n")
        case .command: head = "---\ndescription: \n---\n\n"
        default: head = "---\nname: \(name)\ndescription: \n---\n\n"
        }
        return ExtensionDraft(kind: kind, name: name, content: head)
    }

    /// A draft of the optimizer or of a model, when its path is that of an extension.
    public init?(path: String, content: String) {
        let parts = path.split(separator: "/").map(String.init)
        guard let index = parts.lastIndex(where: { ["skills", "commands", "agents", "rules"].contains($0) }) else { return nil }
        let rest = Array(parts[(index + 1)...])
        switch (parts[index], rest.count) {
        case ("skills", 2) where rest[1] == "SKILL.md": self.init(kind: .skill, name: rest[0], content: content)
        case ("commands", 1) where rest[0].hasSuffix(".md"): self.init(kind: .command, name: String(rest[0].dropLast(3)), content: content)
        case ("agents", 1) where rest[0].hasSuffix(".md"): self.init(kind: .agent, name: String(rest[0].dropLast(3)), content: content)
        case ("rules", 1) where rest[0].hasSuffix(".md"): self.init(kind: .rule, name: String(rest[0].dropLast(3)), content: content)
        default: return nil
        }
    }
}

public enum ExtensionProblem: LocalizedError, Equatable {
    case badName
    case noFrontmatter
    case noDescription
    case otherName(String)
    case badFile(String)
    case exists(String)
    case changedMeanwhile(String)
    case notOwn(String)
    case managed(String)

    public var errorDescription: String? { text(japanese: Locale.preferredLanguages.first?.hasPrefix("ja") == true) }

    public func text(japanese: Bool) -> String {
        switch self {
        case .badName:
            return japanese ? "名前には、英小文字、数字、ハイフン、下線だけを使えます（64 文字まで）。" : "A name has lowercase letters, digits, hyphens and underscores only (64 at most)."
        case .noFrontmatter:
            return japanese ? "先頭に --- で囲んだ設定（frontmatter）が必要です。" : "It has to begin with frontmatter between --- lines."
        case .noDescription:
            return japanese ? "description が空です。いつ使うかを書いてください。" : "The description is empty. Say when it is to be used."
        case .otherName(let name):
            return japanese ? "frontmatter の name が「\(name)」です。名前と同じにしてください。" : "The name in the frontmatter is \(name). It has to be the same."
        case .badFile(let path):
            return japanese ? "付属ファイルのパスを使えません: \(path)" : "This path cannot be used for a file beside it: \(path)"
        case .exists(let path):
            return japanese ? "同じ名前のものが既にあります: \(path)" : "There is one of this name already: \(path)"
        case .changedMeanwhile(let path):
            return japanese ? "開いたあとにファイルが変更されています。開き直してください: \(path)" : "The file was changed since it was opened. Open it again: \(path)"
        case .managed(let name):
            return japanese ? "組織の管理設定で決められているため、変更できません: \(name)" : "The organization's settings decide this, so it cannot be changed here: \(name)"
        case .notOwn(let path):
            return japanese ? "ここからは変更できない場所にあります: \(path)" : "It is in a place that is not changed from here: \(path)"
        }
    }
}

/// The skills, commands, subagents and rules that are the person's own files.
public enum OwnExtensions {
    // MARK: Checks

    /// The frontmatter's simple `key: value` lines.
    static func frontmatter(_ text: String) -> [String: String]? {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" })
        else { return nil }
        var found: [String: String] = [:]
        for (index, line) in lines[1..<end].enumerated() {
            guard let colon = line.firstIndex(of: ":"), line.first?.isWhitespace == false else { continue }
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if [">", "|", ">-", "|-", ">+", "|+", ""].contains(value) {
                // A value on the lines below it, set in.
                value = lines[(index + 2)..<max(index + 2, end)].prefix { $0.first?.isWhitespace == true }.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            }
            found[String(line[..<colon])] = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
        return found
    }

    public static func problem(with draft: ExtensionDraft) -> ExtensionProblem? {
        guard draft.name.range(of: #"^[a-z0-9][a-z0-9_-]{0,63}$"#, options: .regularExpression) != nil else { return .badName }
        for path in draft.files.keys where !isSafe(path) || path == "SKILL.md" || draft.kind != .skill { return .badFile(path) }
        return problem(kind: draft.kind, name: draft.name, content: draft.content)
    }

    public static func problem(kind: ExtensionKind, name: String, content: String) -> ExtensionProblem? {
        guard kind == .skill || kind == .agent || kind == .command else { return nil }
        guard let head = frontmatter(content) else { return kind == .command ? nil : .noFrontmatter }
        if kind != .command, head["description"]?.isEmpty != false { return .noDescription }
        if kind == .skill || kind == .agent, let other = head["name"], other != name { return .otherName(other) }
        if kind == .agent, head["name"] == nil { return .otherName("") }
        return nil
    }

    private static func isSafe(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.isEmpty && !parts.contains { $0.isEmpty || $0.hasPrefix(".") }
    }

    // MARK: Files

    /// The file, or for a skill the folder, that is the whole extension.
    public static func location(_ kind: ExtensionKind, _ name: String, in place: ExtensionPlace, paths: CCRecPaths) -> URL {
        let root = place.root(paths)
        switch kind {
        case .skill: return root.appendingPathComponent("skills/\(name)", isDirectory: true)
        case .command: return root.appendingPathComponent("commands/\(name).md")
        case .agent: return root.appendingPathComponent("agents/\(name).md")
        default: return root.appendingPathComponent("rules/\(name).md")
        }
    }

    @discardableResult
    public static func create(_ draft: ExtensionDraft, in place: ExtensionPlace, paths: CCRecPaths) throws -> URL {
        if let problem = problem(with: draft) { throw problem }
        let fm = FileManager.default
        let target = location(draft.kind, draft.name, in: place, paths: paths)
        guard !exists(target) else { throw ExtensionProblem.exists(target.path) }
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard draft.kind == .skill else {
            try Data(ended(draft.content).utf8).write(to: target, options: .withoutOverwriting)
            return target
        }
        // Put together beside its place, so that Claude Code never sees half of it.
        let making = target.deletingLastPathComponent().appendingPathComponent(".\(draft.name).\(UUID().uuidString.prefix(8)).tmp", isDirectory: true)
        do {
            try fm.createDirectory(at: making, withIntermediateDirectories: true)
            try Data(ended(draft.content).utf8).write(to: making.appendingPathComponent("SKILL.md"))
            for (path, text) in draft.files {
                let file = making.appendingPathComponent(path)
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(ended(text).utf8).write(to: file)
            }
            try fm.moveItem(at: making, to: target)
        } catch {
            try? fm.removeItem(at: making)
            throw error
        }
        return target.appendingPathComponent("SKILL.md")
    }

    private static func ended(_ text: String) -> String { text.hasSuffix("\n") ? text : text + "\n" }

    /// Also true for a link that leads nowhere.
    private static func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    /// The place of an item that can be managed here: the person's own, or a project's.
    public static func place(of item: ExtensionItem) -> ExtensionPlace? {
        guard item.installed == .installed, item.plugin == nil, item.path != nil, ExtensionDraft.kinds.contains(item.kind) else { return nil }
        switch item.scope {
        case .personal: return .personal
        case .project: return item.project.map { .project($0) }
        default: return nil
        }
    }

    /// What has to be moved to take the item away, checked to be under the folder its kind lives in.
    static func whole(_ item: ExtensionItem, paths: CCRecPaths) throws -> URL {
        guard let place = place(of: item), let path = item.path else { throw ExtensionProblem.notOwn(item.path ?? item.name) }
        let file = URL(fileURLWithPath: path).standardizedFileURL
        let whole = item.kind == .skill ? file.deletingLastPathComponent() : file
        let folder: String
        switch item.kind {
        case .skill: folder = "skills"
        case .command: folder = "commands"
        case .agent: folder = "agents"
        default: folder = "rules"
        }
        let parts = whole.pathComponents
        guard let index = parts.lastIndex(of: folder), index < parts.count - 1 else { throw ExtensionProblem.notOwn(path) }
        let root = place.root(paths).standardizedFileURL
        let top = URL(fileURLWithPath: NSString.path(withComponents: Array(parts[...index])))
        // A project's can also be in a folder below its top.
        let inside: Bool
        switch place {
        case .personal: inside = top.deletingLastPathComponent().resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path
        case .project(let project):
            inside = parts[..<index].last == ".claude"
                && (top.path + "/").hasPrefix(URL(fileURLWithPath: project).standardizedFileURL.path + "/")
        }
        guard inside else { throw ExtensionProblem.notOwn(path) }
        return whole
    }

    /// Where the files really are when the item is a link, as into a checkout of dotfiles.
    public static func linkTarget(of item: ExtensionItem, paths: CCRecPaths) -> String? {
        guard let whole = try? whole(item, paths: paths),
              (try? FileManager.default.destinationOfSymbolicLink(atPath: whole.path)) != nil else { return nil }
        return whole.resolvingSymlinksInPath().path
    }

    public static func text(of item: ExtensionItem) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: item.path ?? ""), encoding: .utf8)
    }

    /// Writes the item's text, unless the file is no longer what was opened.
    public static func save(_ text: String, opened: String, item: ExtensionItem, paths: CCRecPaths) throws {
        _ = try whole(item, paths: paths)
        let name = item.kind == .skill ? URL(fileURLWithPath: item.path!).deletingLastPathComponent().lastPathComponent : item.name
        // One that was already so may stay so.
        if let problem = problem(kind: item.kind, name: name, content: text), self.problem(kind: item.kind, name: name, content: opened) == nil { throw problem }
        let file = URL(fileURLWithPath: item.path!).resolvingSymlinksInPath()
        guard try String(contentsOf: file, encoding: .utf8) == opened else { throw ExtensionProblem.changedMeanwhile(file.path) }
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions]
        try Data(ended(text).utf8).write(to: file, options: .atomic)
        if let mode { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path) }
    }

    /// Moves it to the Trash. Of a link, the link alone.
    @discardableResult
    public static func trash(_ item: ExtensionItem, paths: CCRecPaths) throws -> URL? {
        var moved: NSURL?
        try FileManager.default.trashItem(at: try whole(item, paths: paths), resultingItemURL: &moved)
        return moved as URL?
    }

    /// Copies it to another place, with everything beside it.
    @discardableResult
    public static func copy(_ item: ExtensionItem, to place: ExtensionPlace, paths: CCRecPaths) throws -> URL {
        let source = try whole(item, paths: paths).resolvingSymlinksInPath()
        let name = item.kind == .skill ? try whole(item, paths: paths).lastPathComponent : source.deletingPathExtension().lastPathComponent
        let target = location(item.kind, name, in: place, paths: paths)
        guard !exists(target) else { throw ExtensionProblem.exists(target.path) }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }

    // MARK: On and off

    /// Only skills and subagents have a switch of their own.
    public static func canSwitch(_ item: ExtensionItem) -> Bool {
        place(of: item) != nil && (item.kind == .skill || item.kind == .agent)
    }

    /// What has to change in the settings for Claude Code to use the item, or not.
    public static func switching(
        _ item: ExtensionItem, on: Bool, paths: CCRecPaths, managed: URL = URL(fileURLWithPath: "/Library/Application Support/ClaudeCode")
    ) throws -> [SettingsChange] {
        guard canSwitch(item), let place = place(of: item) else { throw ExtensionProblem.notOwn(item.path ?? item.name) }
        let parts = managed.appendingPathComponent("managed-settings.d")
        let files = ((try? FileManager.default.contentsOfDirectory(at: parts, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
        for file in files + [managed.appendingPathComponent("managed-settings.json")] {
            let settings = try SettingsFile.read(file)
            let denied = SettingsFile.value(at: ["permissions", "deny"], in: settings) as? [String] ?? []
            if item.kind == .skill ? SettingsFile.value(at: ["skillOverrides", item.name], in: settings) != nil : denied.contains("Agent(\(item.name))") {
                throw ExtensionProblem.managed(item.name)
            }
        }
        return try switching(item, on: on, in: place, paths: paths)
    }

    private static func switching(_ item: ExtensionItem, on: Bool, in place: ExtensionPlace, paths: CCRecPaths) throws -> [SettingsChange] {
        // The first one wins for a value; lists add up.
        let files: [URL]
        let own: URL
        switch place {
        case .personal:
            own = paths.userSettingsFile
            files = [own]
        case .project:
            let root = place.root(paths)
            own = root.appendingPathComponent("settings.local.json")
            files = [own, root.appendingPathComponent("settings.json"), paths.userSettingsFile]
        }
        let objects = try files.map { try SettingsFile.read($0) }
        if item.kind == .skill {
            let path = ["skillOverrides", item.name]
            let values = objects.map { SettingsFile.value(at: path, in: $0) }
            let elsewhere = values.dropFirst().compactMap { $0 as? String }.first
            let after: String? = on ? (elsewhere == nil || elsewhere == "on" ? nil : "on") : "off"
            let change = SettingsChange(file: own, path: path, before: values[0], after: after)
            return change.before == change.after ? [] : [change]
        }
        let path = ["permissions", "deny"], entry = "Agent(\(item.name))"
        let lists = objects.map { SettingsFile.value(at: path, in: $0) as? [String] }
        if on {
            return zip(files, lists).compactMap { file, list in
                guard let list, list.contains(entry) else { return nil }
                return SettingsChange(file: file, path: path, before: list, after: list.filter { $0 != entry })
            }
        }
        if lists.contains(where: { $0?.contains(entry) == true }) { return [] }
        return [SettingsChange(file: own, path: path, before: lists[0], after: (lists[0] ?? []) + [entry])]
    }
}
