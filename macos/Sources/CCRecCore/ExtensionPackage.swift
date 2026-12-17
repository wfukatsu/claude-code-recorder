import Foundation

/// Puts extensions of one's own into a plugin, in a folder that is a marketplace and can be shared as it is.
public struct ExtensionPackage: Equatable, Sendable {
    public var name: String
    public var version: String
    public var description: String
    public var author: String

    public init(name: String, version: String = "1.0.0", description: String, author: String = "") {
        self.name = name
        self.version = version
        self.description = description
        self.author = author
    }

    /// Something in the files that should not be given away unseen.
    public struct Finding: Equatable, Identifiable, Sendable {
        public enum Kind: String, Sendable { case secret, homePath, email, link, leftOut }
        public let kind: Kind
        /// With the line, where there is one. The text itself is not repeated.
        public let place: String
        public var id: String { "\(kind.rawValue) \(place)" }
    }

    public struct Result: Equatable, Sendable {
        public let folder: URL
        public let archive: URL
        public let marketplace: String
    }

    public enum Failure: LocalizedError, Equatable {
        case badName, badVersion, nothing, notAMarketplace(String), zip(String)
        case sameName(String)

        public var errorDescription: String? { text(japanese: Locale.preferredLanguages.first?.hasPrefix("ja") == true) }

        public func text(japanese: Bool) -> String {
            switch self {
            case .badName: return japanese ? "パッケージ名には、英小文字、数字、ハイフンだけを使えます。" : "A package name has lowercase letters, digits and hyphens only."
            case .badVersion: return japanese ? "版は 1.0.0 の形で指定してください。" : "The version has to look like 1.0.0."
            case .nothing: return japanese ? "入れるものが選ばれていません。" : "Nothing is selected."
            case .notAMarketplace(let path): return japanese ? "空でないフォルダで、配布元（marketplace）でもありません: \(path)" : "The folder is neither empty nor a marketplace: \(path)"
            case .zip(let text): return japanese ? "ZIP を作れませんでした: \(text)" : "The archive could not be made: \(text)"
            case .sameName(let name): return japanese ? "同じ種類と名前のものが 2 つ選ばれています: \(name)" : "Two of the same kind and name are selected: \(name)"
            }
        }
    }

    public static let kinds: Set<ExtensionKind> = [.skill, .command, .agent]

    /// A plugin carries skills, commands and subagents. Rules and CLAUDE.md files it cannot.
    public static func canHold(_ item: ExtensionItem) -> Bool {
        kinds.contains(item.kind) && OwnExtensions.place(of: item) != nil
    }

    /// The version after the one in the folder, or the first one.
    public static func nextVersion(of name: String, in folder: URL) -> String {
        let file = folder.appendingPathComponent("plugins/\(name)/.claude-plugin/plugin.json")
        guard let now = (try? SettingsFile.read(file))?["version"] as? String else { return "1.0.0" }
        var parts = now.split(separator: ".").map { Int($0) ?? 0 }
        guard parts.count == 3 else { return "1.0.0" }
        parts[2] += 1
        return parts.map(String.init).joined(separator: ".")
    }

    // MARK: What goes in

    private struct Entry {
        let source: URL
        /// In the plugin's folder.
        let path: String
    }

    private static let skipped: Set<String> = [".git", ".DS_Store", "node_modules", "__pycache__", ".venv", ".svn"]

    private static func isPrivate(_ name: String) -> Bool {
        let name = name.lowercased()
        return name.hasPrefix(".env") && name != ".env.example" || [".pem", ".key", ".p12", ".pfx"].contains { name.hasSuffix($0) }
            || ["credentials.json", "id_rsa", "id_ed25519", ".netrc", ".npmrc"].contains(name)
    }

    private static func entries(_ items: [ExtensionItem], paths: CCRecPaths) throws -> (entries: [Entry], findings: [Finding]) {
        var entries: [Entry] = []
        var findings: [Finding] = []
        for item in items where canHold(item) {
            let whole = try OwnExtensions.whole(item, paths: paths)
            if item.kind != .skill {
                entries.append(Entry(source: whole.resolvingSymlinksInPath(), path: "\(item.kind == .agent ? "agents" : "commands")/\(whole.lastPathComponent)"))
                continue
            }
            let base = whole.resolvingSymlinksInPath(), prefix = "skills/\(whole.lastPathComponent)"
            func add(_ folder: URL, _ path: String) throws {
                for one in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]).sorted(by: { $0.path < $1.path }) {
                    let name = one.lastPathComponent, inside = "\(path)/\(name)"
                    if skipped.contains(name) { continue }
                    let values = try one.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    if isPrivate(name) {
                        findings.append(Finding(kind: .leftOut, place: inside))
                    } else if values.isSymbolicLink == true {
                        // Where a link leads, there may be anything.
                        findings.append(Finding(kind: .link, place: inside))
                    } else if values.isDirectory == true {
                        try add(one, inside)
                    } else {
                        entries.append(Entry(source: one, path: inside))
                    }
                }
            }
            try add(base, prefix)
        }
        return (entries, findings)
    }

    /// What to look at before the files are given to anybody.
    public static func review(_ items: [ExtensionItem], paths: CCRecPaths, home: String = NSHomeDirectory()) throws -> [Finding] {
        let (entries, left) = try entries(items, paths: paths)
        var findings = left
        for entry in entries {
            guard let data = try? Data(contentsOf: entry.source), data.count < 2_000_000, let text = String(data: data, encoding: .utf8) else { continue }
            for (number, line) in text.components(separatedBy: "\n").enumerated() {
                let place = "\(entry.path):\(number + 1)"
                if secrets.contains(where: { line.range(of: $0, options: .regularExpression) != nil }) { findings.append(Finding(kind: .secret, place: place)) }
                if line.contains(home) { findings.append(Finding(kind: .homePath, place: place)) }
                if line.range(of: #"[\w.+-]+@[\w-]+\.[A-Za-z]{2,}"#, options: .regularExpression) != nil,
                   line.range(of: #"@(example|localhost|users\.noreply|anthropic)\b|git@"#, options: .regularExpression) == nil {
                    findings.append(Finding(kind: .email, place: place))
                }
            }
        }
        return findings
    }

    private static let secrets = [
        #"\bsk-[A-Za-z0-9_-]{16,}"#, #"\b(ghp|gho|ghs|ghu|github_pat|glpat|xox[abprs])[-_][A-Za-z0-9_-]{10,}"#, #"\bAKIA[0-9A-Z]{16}\b"#,
        #"\bAIza[0-9A-Za-z_-]{30,}"#, #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#, #"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\."#,
        #"(?i)\b(api[-_]?key|password|passwd|secret|access[-_]?token|client[-_]?secret)["']?\s*[:=]\s*["']?(?![\[$<{*])[^\s"'&,;)]{8,}"#,
    ]

    // MARK: Making it

    /// Makes the plugin in `folder`, which is new, empty or a marketplace already. A version of the plugin
    /// that is there goes to the Trash; the marketplace's other plugins stay as they are.
    public func write(_ items: [ExtensionItem], to folder: URL, paths: CCRecPaths) throws -> Result {
        guard name.range(of: #"^[a-z0-9]+(-[a-z0-9]+)*$"#, options: .regularExpression) != nil, name.count <= 64 else { throw Failure.badName }
        guard version.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil else { throw Failure.badVersion }
        let (entries, _) = try Self.entries(items, paths: paths)
        guard !entries.isEmpty else { throw Failure.nothing }
        if let twice = Dictionary(grouping: entries, by: \.path).first(where: { $0.value.count > 1 }) { throw Failure.sameName(twice.key) }

        let fm = FileManager.default
        let catalog = folder.appendingPathComponent(".claude-plugin/marketplace.json")
        var market = try SettingsFile.read(catalog)
        let present = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0 != ".DS_Store" && $0 != ".git" }
        guard present.isEmpty || market["plugins"] is [[String: Any]] else { throw Failure.notAMarketplace(folder.path) }

        let making = fm.temporaryDirectory.appendingPathComponent("ccrec-package-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: making) }
        let plugin = making.appendingPathComponent(name, isDirectory: true)
        for entry in entries {
            let target = plugin.appendingPathComponent(entry.path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: entry.source, to: target)
        }
        var manifest: [String: Any] = ["name": name, "version": version, "description": description]
        if !author.isEmpty { manifest["author"] = ["name": author] }
        try Self.write(manifest, to: plugin.appendingPathComponent(".claude-plugin/plugin.json"))

        let place = folder.appendingPathComponent("plugins/\(name)", isDirectory: true)
        try fm.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: place.path) { try fm.trashItem(at: place, resultingItemURL: nil) }
        try fm.copyItem(at: plugin, to: place)

        let marketplace = market["name"] as? String ?? "\(name)-marketplace"
        market["name"] = marketplace
        if market["owner"] == nil { market["owner"] = ["name": author.isEmpty ? name : author] }
        if market["description"] == nil, market["metadata"] == nil { market["description"] = description }
        var plugins = market["plugins"] as? [[String: Any]] ?? []
        let index = plugins.firstIndex { $0["name"] as? String == name }
        var entry = index.map { plugins[$0] } ?? ["name": name]
        entry["source"] = "./plugins/\(name)"
        entry["description"] = description
        // plugin.json has it; two that differ would be trouble.
        entry["version"] = nil
        if let index { plugins[index] = entry } else { plugins.append(entry) }
        market["plugins"] = plugins
        try Self.write(market, to: catalog)

        let readme = folder.appendingPathComponent("README.md")
        if !fm.fileExists(atPath: readme.path) { try Data(readmeText(marketplace, entries.map(\.path)).utf8).write(to: readme) }

        let archive = folder.appendingPathComponent("dist/\(name)-\(version).zip")
        try fm.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: archive.path) { try fm.trashItem(at: archive, resultingItemURL: nil) }
        try Self.zip(place, to: archive)
        return Result(folder: folder, archive: archive, marketplace: marketplace)
    }

    private static func write(_ object: [String: Any], to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        try data.write(to: file, options: .atomic)
    }

    private static func zip(_ folder: URL, to archive: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--norsrc", "--noextattr", "--keepParent", folder.path, archive.path]
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        let said = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure.zip(String(decoding: said, as: UTF8.self)) }
    }

    private func readmeText(_ marketplace: String, _ files: [String]) -> String {
        let names = files.compactMap { path -> String? in
            let parts = path.split(separator: "/").map(String.init)
            if parts[0] == "skills" { return parts.count == 3 && parts[2] == "SKILL.md" ? "- Skill: `\(name):\(parts[1])`" : nil }
            return "- \(parts[0] == "agents" ? "Subagent" : "Command"): `\(name):\(parts[1].replacingOccurrences(of: ".md", with: ""))`"
        }
        return """
        # \(marketplace)

        \(description)

        ## \(name)

        \(names.joined(separator: "\n"))

        ## Install

        Put this folder into a Git repository, then in Claude Code:

        ```
        /plugin marketplace add <owner>/<repository>
        /plugin install \(name)@\(marketplace)
        ```

        Without a repository, give the path of this folder to `/plugin marketplace add`.

        """
    }
}
