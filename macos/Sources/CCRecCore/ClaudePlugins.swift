import Foundation

/// A call of `claude plugin`, as it is shown to the person before it runs.
public struct PluginCommand: Equatable, Sendable {
    public let arguments: [String]
    /// Where it runs. What is installed for a project is looked up in that project's folder.
    public let folder: String?
    /// Given on standard input and never shown: it may be a secret.
    let input: Data?

    public init(_ arguments: [String], folder: String? = nil, input: Data? = nil) {
        self.arguments = arguments
        self.folder = folder
        self.input = input
    }

    public var display: String {
        (["claude", "plugin"] + arguments)
            .map { $0.range(of: #"^[\w@%+=:,./-]+$"#, options: .regularExpression) != nil ? $0 : "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
            .joined(separator: " ")
    }
}

public enum PluginInstallScope: String, CaseIterable, Sendable {
    case user, project, local
}

public struct InstalledPlugin: Decodable, Equatable, Identifiable, Sendable {
    public let pluginId: String
    public let version: String?
    public let scope: String
    public var enabled: Bool
    public let projectPath: String?
    public let lastUpdated: String?
    /// The plugin has options of its own to set.
    public let hasUserConfig: Bool?

    private enum CodingKeys: String, CodingKey {
        case pluginId = "id", version, scope, enabled, projectPath, lastUpdated, hasUserConfig
    }

    public init(pluginId: String, version: String?, scope: String, enabled: Bool, projectPath: String? = nil, lastUpdated: String? = nil) {
        self.pluginId = pluginId
        self.version = version
        self.scope = scope
        self.enabled = enabled
        self.projectPath = projectPath
        self.lastUpdated = lastUpdated
        hasUserConfig = nil
    }

    public var id: String { "\(pluginId)\n\(scope)\n\(projectPath ?? "")" }
    public var name: String { pluginId.split(separator: "@").first.map(String.init) ?? pluginId }
    public var marketplace: String { pluginId.split(separator: "@", maxSplits: 1).dropFirst().first.map(String.init) ?? "" }

    /// Those that come with Claude Code, from claude.ai, from an organization or for one session only
    /// are not the person's to change here.
    public var isManageable: Bool {
        PluginInstallScope(rawValue: scope) != nil && !["builtin", "inline", "synced", "skills-dir"].contains(marketplace)
    }

    private func command(_ verb: String, _ more: [String] = []) -> PluginCommand {
        PluginCommand([verb, pluginId, "--scope", scope] + more + ["--json"], folder: projectPath)
    }

    public func setEnabled(_ on: Bool) -> PluginCommand { command(on ? "enable" : "disable") }
    public var update: PluginCommand { command("update") }
    public func uninstall(keepData: Bool) -> PluginCommand { command("uninstall", keepData ? ["--keep-data"] : []) }
}

public struct AvailablePlugin: Decodable, Equatable, Identifiable, Sendable {
    public let pluginId: String
    public let name: String
    public let marketplaceName: String
    public let description: String?
    public let version: String?
    /// Where its files come from, as far as the marketplace tells.
    public let source: String?

    private enum CodingKeys: String, CodingKey { case pluginId, name, marketplaceName, description, version, source }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        pluginId = try values.decode(String.self, forKey: .pluginId)
        name = try values.decode(String.self, forKey: .name)
        marketplaceName = try values.decodeIfPresent(String.self, forKey: .marketplaceName) ?? ""
        description = try values.decodeIfPresent(String.self, forKey: .description)
        version = try? values.decodeIfPresent(String.self, forKey: .version)
        if let text = try? values.decode(String.self, forKey: .source) {
            source = text
        } else if let parts = try? values.decode([String: LooseText].self, forKey: .source) {
            source = ["source", "repo", "url", "package", "path", "ref"].compactMap { parts[$0]?.text }.joined(separator: " ")
        } else {
            source = nil
        }
    }

    public var id: String { pluginId }

    public func install(scope: PluginInstallScope, project: String?) -> PluginCommand {
        PluginCommand(["install", pluginId, "--scope", scope.rawValue, "--json"], folder: scope == .user ? nil : project)
    }
}

/// A value of any kind, of which only a text matters.
private struct LooseText: Decodable {
    let text: String?
    init(from decoder: Decoder) throws { text = try? decoder.singleValueContainer().decode(String.self) }
}

public struct PluginMarketplace: Equatable, Identifiable, Sendable {
    public let name: String
    public let source: String
    /// nil when neither file says so: Claude Code then goes by the marketplace.
    public let autoUpdate: Bool?
    /// Claude Code's copy of it on this Mac.
    public let folder: String?

    public var id: String { name }
    public var refresh: PluginCommand { PluginCommand(["marketplace", "update", name, "--json"]) }
    public var remove: PluginCommand { PluginCommand(["marketplace", "remove", name, "--json"]) }
    public static func add(_ source: String) -> PluginCommand { PluginCommand(["marketplace", "add", source, "--json"]) }
}

/// What a plugin brings, told from its files in the marketplace's folder, before it is installed.
public struct PluginPreview: Equatable, Sendable {
    public let skills: [String]
    public let commands: [String]
    public let agents: [String]
    /// These run programs by themselves.
    public let hasHooks: Bool
    public let hasServers: Bool

    /// nil when the files are elsewhere, as in a repository of the plugin's own.
    public init?(_ plugin: AvailablePlugin, in marketplace: PluginMarketplace?) {
        guard let root = marketplace?.folder, let source = plugin.source, source.hasPrefix("./") || source == "." else { return nil }
        let top = URL(fileURLWithPath: root, isDirectory: true).standardizedFileURL
        let folder = top.appendingPathComponent(source, isDirectory: true).standardizedFileURL
        guard (folder.path + "/").hasPrefix(top.path + "/"), FileManager.default.fileExists(atPath: folder.path) else { return nil }
        func names(_ name: String) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent(name).path)) ?? [])
                .filter { !$0.hasPrefix(".") }.sorted()
        }
        func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) }
        skills = names("skills").filter { has("skills/\($0)/SKILL.md") }
        commands = names("commands").filter { $0.hasSuffix(".md") }.map { String($0.dropLast(3)) }
        agents = names("agents").filter { $0.hasSuffix(".md") }.map { String($0.dropLast(3)) }
        let manifest = (try? SettingsFile.read(folder.appendingPathComponent(".claude-plugin/plugin.json"))) ?? [:]
        hasHooks = has("hooks/hooks.json") || manifest["hooks"] != nil
        hasServers = has(".mcp.json") || has(".lsp.json") || manifest["mcpServers"] != nil || manifest["lspServers"] != nil
    }
}

/// An option that a plugin asks for, such as an address or a token.
public struct PluginOption: Equatable, Identifiable, Sendable {
    public let name: String
    public let title: String
    public let description: String
    public let isSecret: Bool
    public let isRequired: Bool
    public let isSet: Bool
    /// What is set now. Empty for a secret, which Claude Code does not give out.
    public let value: String

    public var id: String { name }

    static func all(in data: Data) throws -> [PluginOption] {
        guard let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any], let schema = answer["schema"] as? [String: [String: Any]] else { return [] }
        let inputs = answer["inputs"] as? [String: Any] ?? [:], known = answer["configured"] as? [String] ?? []
        return schema.map { name, about in
            PluginOption(
                name: name, title: about["title"] as? String ?? name, description: about["description"] as? String ?? "",
                isSecret: about["sensitive"] as? Bool ?? false, isRequired: about["required"] as? Bool ?? false,
                isSet: known.contains(name), value: inputs[name] as? String ?? "")
        }
        .sorted { ($0.isRequired ? 0 : 1, $0.name) < ($1.isRequired ? 0 : 1, $1.name) }
    }
}

public struct PluginOutcome: Decodable, Equatable, Sendable {
    public let outcome: String
    public let message: String?
    public let updateOutcome: String?
    public let oldVersion: String?
    public let newVersion: String?
    public let alreadyInGoalState: Bool?
    /// How many options of a plugin just installed are not set.
    public let unsetOptionCount: Int?
    /// The marketplace wants a command of its own to be run. Only the person can agree to that, in a terminal.
    public let needsTerminal: Bool

    private enum CodingKeys: String, CodingKey {
        case outcome, message, updateOutcome, oldVersion, newVersion, alreadyInGoalState, unsetOptionCount, shownCommand
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        outcome = try values.decode(String.self, forKey: .outcome)
        message = try values.decodeIfPresent(String.self, forKey: .message)
        updateOutcome = try values.decodeIfPresent(String.self, forKey: .updateOutcome)
        oldVersion = try values.decodeIfPresent(String.self, forKey: .oldVersion)
        newVersion = try values.decodeIfPresent(String.self, forKey: .newVersion)
        alreadyInGoalState = try values.decodeIfPresent(Bool.self, forKey: .alreadyInGoalState)
        unsetOptionCount = try values.decodeIfPresent(Int.self, forKey: .unsetOptionCount)
        needsTerminal = values.contains(.shownCommand) && outcome != "ok"
    }

    public var succeeded: Bool { outcome == "ok" || alreadyInGoalState == true }
}

public enum PluginError: LocalizedError, Equatable {
    case failed(String)
    case folderMissing(String)
    case timedOut

    public var errorDescription: String? {
        switch self {
        case .failed(let text): return text
        case .folderMissing(let path): return "\(path): no such folder"
        case .timedOut: return "claude did not answer in time"
        }
    }
}

/// Plugins through Claude Code's own commands, so that its files are written by itself alone.
public struct ClaudePlugins: Sendable {
    public let executable: URL
    private let environment: [String: String]
    private let timeout: TimeInterval

    public init(executable: URL, environment: [String: String] = ProcessInfo.processInfo.environment, timeout: TimeInterval = 300) {
        self.executable = executable
        self.timeout = timeout
        var environment = environment
        environment["CCREC_DISABLE"] = "1"
        environment["NO_COLOR"] = "1"
        environment["PATH"] = ClaudeCLILocator.enrichedPATH(base: environment["PATH"], claudeExecutable: executable)
        self.environment = environment
    }

    /// What is installed. Whether a project's plugin is enabled is only told in that project.
    public func installed() async throws -> [InstalledPlugin] {
        var plugins = try await list(in: nil)
        for project in Set(plugins.compactMap(\.projectPath)).sorted() where Self.isFolder(project) {
            let there = try await list(in: project)
            for (index, plugin) in plugins.enumerated() where plugin.projectPath == project {
                if let same = there.first(where: { $0.id == plugin.id }) { plugins[index].enabled = same.enabled }
            }
        }
        return plugins
    }

    private func list(in folder: String?) async throws -> [InstalledPlugin] {
        try JSONDecoder().decode([InstalledPlugin].self, from: try await output(PluginCommand(["list", "--json"], folder: folder)))
    }

    public func available() async throws -> [AvailablePlugin] {
        struct Answer: Decodable { let available: [AvailablePlugin] }
        return try JSONDecoder().decode(Answer.self, from: try await output(PluginCommand(["list", "--json", "--available"]))).available
    }

    public func marketplaces(settings: URL, configDir: URL) async throws -> [PluginMarketplace] {
        let data = try await output(PluginCommand(["marketplace", "list", "--json"]))
        let listed = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        return listed.compactMap { one in
            guard let name = one["name"] as? String else { return nil }
            let place = ["repo", "url", "path"].compactMap { one[$0] as? String }.first ?? one["source"] as? String ?? ""
            return PluginMarketplace(name: name, source: place, autoUpdate: AutoUpdate.state(of: name, settings: settings, configDir: configDir),
                folder: one["installLocation"] as? String)
        }
    }

    public func options(of pluginId: String) async throws -> [PluginOption] {
        try PluginOption.all(in: try await output(PluginCommand(["configure", pluginId, "--json"])))
    }

    /// Those that are left out keep their values.
    public func set(_ values: [String: String], of pluginId: String) async throws {
        let input = try JSONEncoder().encode(values)
        // It is put into the pipe at once, which holds no more than this.
        guard input.count < 16_000 else { throw PluginError.failed("the values are too long") }
        _ = try await output(PluginCommand(["configure", pluginId, "--values-stdin", "--json"], input: input))
    }

    /// What `claude plugin validate` says of a folder, and whether it passes.
    public func validate(_ folder: URL) async throws -> (passes: Bool, text: String) {
        let done = try await run(PluginCommand(["validate", folder.path]))
        return (done.status == 0, (done.output + done.errors).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Runs a command that changes something, and says what came of it.
    public func perform(_ command: PluginCommand) async throws -> PluginOutcome {
        let done = try await run(command)
        // The answer is the last line that is an object; what it says to people may stand around it.
        let line = done.output.split(whereSeparator: \.isNewline).last { $0.hasPrefix("{") }
        if let line, let outcome = try? JSONDecoder().decode(PluginOutcome.self, from: Data(line.utf8)) { return outcome }
        let said = [done.errors, done.output].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        throw PluginError.failed(String((said ?? "exit \(done.status)").prefix(500)))
    }

    private func output(_ command: PluginCommand) async throws -> Data {
        let done = try await run(command)
        guard done.status == 0 else {
            throw PluginError.failed(String((done.errors.isEmpty ? done.output : done.errors).prefix(500)))
        }
        return Data(done.output.utf8)
    }

    private struct Done: Sendable {
        let status: Int32
        let output: String
        let errors: String
    }

    private static func isFolder(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
    }

    private func run(_ command: PluginCommand) async throws -> Done {
        if let folder = command.folder, !Self.isFolder(folder) { throw PluginError.folderMissing(folder) }
        let executable = executable, environment = environment, timeout = timeout
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executable
                process.arguments = ["plugin"] + command.arguments
                process.environment = environment
                process.currentDirectoryURL = command.folder.map { URL(fileURLWithPath: $0, isDirectory: true) }
                    ?? FileManager.default.homeDirectoryForCurrentUser
                let out = Pipe(), err = Pipe()
                let input = Pipe()
                if let data = command.input { input.fileHandleForWriting.write(data) }
                try? input.fileHandleForWriting.close()
                process.standardInput = input
                process.standardOutput = out
                process.standardError = err
                do { try process.run() } catch { return continuation.resume(throwing: error) }
                let late = Flag()
                let timer = DispatchWorkItem { late.raise(); process.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                // Both are read at once: one that fills up would hold the other.
                let errors = Collected()
                let group = DispatchGroup()
                DispatchQueue.global().async(group: group) { errors.data = err.fileHandleForReading.readDataToEndOfFile() }
                let output = out.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                process.waitUntilExit()
                timer.cancel()
                if late.isRaised { return continuation.resume(throwing: PluginError.timedOut) }
                continuation.resume(returning: Done(
                    status: process.terminationStatus, output: String(decoding: output, as: UTF8.self),
                    errors: String(decoding: errors.data, as: UTF8.self)))
            }
        }
    }

    private final class Collected: @unchecked Sendable { var data = Data() }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var raised = false
        func raise() { lock.withLock { raised = true } }
        var isRaised: Bool { lock.withLock { raised } }
    }
}
