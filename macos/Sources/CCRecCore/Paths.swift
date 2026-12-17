import Foundation

/// Resolves and initializes the recorder's home directory (`~/.ccrec` by default) and Claude Code's
/// configuration paths, enforcing owner-only (`0700` / `0600`) permissions on all recorded state.
public struct CCRecPaths: Sendable {
    public let home: URL
    public let claudeConfigDir: URL
    public let claudeConfigFile: URL

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let userHome = FileManager.default.homeDirectoryForCurrentUser
        if let customHome = environment["CCREC_HOME"], !customHome.isEmpty {
            self.home = URL(fileURLWithPath: (customHome as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            self.home = userHome.appendingPathComponent(".ccrec", isDirectory: true)
        }

        if let customClaude = environment["CLAUDE_CONFIG_DIR"], !customClaude.isEmpty {
            let dir = URL(fileURLWithPath: (customClaude as NSString).expandingTildeInPath, isDirectory: true)
            self.claudeConfigDir = dir
            self.claudeConfigFile = dir.appendingPathComponent(".claude.json", isDirectory: false)
        } else {
            self.claudeConfigDir = userHome.appendingPathComponent(".claude", isDirectory: true)
            self.claudeConfigFile = userHome.appendingPathComponent(".claude.json", isDirectory: false)
        }
    }

    public init(home: URL, claudeConfigDir: URL, claudeConfigFile: URL? = nil) {
        self.home = home
        self.claudeConfigDir = claudeConfigDir
        self.claudeConfigFile = claudeConfigFile ?? claudeConfigDir.appendingPathComponent(".claude.json", isDirectory: false)
    }

    public var spoolDir: URL { home.appendingPathComponent("spool", isDirectory: true) }
    public var logsDir: URL { home.appendingPathComponent("logs", isDirectory: true) }
    public var driversDir: URL { home.appendingPathComponent("drivers", isDirectory: true) }
    public var runDir: URL { home.appendingPathComponent("run", isDirectory: true) }
    public var databaseProperties: URL { home.appendingPathComponent("database.properties", isDirectory: false) }
    public var configFile: URL { home.appendingPathComponent("config.json", isDirectory: false) }
    public var sqliteFile: URL { home.appendingPathComponent("ccrec.sqlite3", isDirectory: false) }
    public var pausedMarker: URL { home.appendingPathComponent("paused", isDirectory: false) }
    public var pausesLog: URL { home.appendingPathComponent("pauses.log", isDirectory: false) }
    public var daemonFile: URL { runDir.appendingPathComponent("daemon.json", isDirectory: false) }
    public var summaryCacheFile: URL { runDir.appendingPathComponent("summary-cache.json", isDirectory: false) }
    public var ingestLogFile: URL { logsDir.appendingPathComponent("ingest.log", isDirectory: false) }
    public var hookErrorLogFile: URL { logsDir.appendingPathComponent("hook.err", isDirectory: false) }
    public var userSettingsFile: URL { claudeConfigDir.appendingPathComponent("settings.json", isDirectory: false) }

    /// Creates `~/.ccrec` and its subdirectories with `0700` permissions, and writes default
    /// `database.properties` and `config.json` (`0600`) when missing.
    @discardableResult
    public func ensureHome() throws -> URL {
        let fm = FileManager.default
        let dirAttrs: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        for dir in [home, spoolDir, logsDir, driversDir, runDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: dirAttrs)
            try fm.setAttributes(dirAttrs, ofItemAtPath: dir.path)
        }

        if !fm.fileExists(atPath: databaseProperties.path) {
            let content = [
                "# ScalarDB configuration. Replace these lines to record into another database;",
                "# nothing else changes. JDBC drivers that are not bundled go into ./drivers/.",
                "scalar.db.storage=jdbc",
                "scalar.db.contact_points=jdbc:sqlite:\(sqliteFile.path)?busy_timeout=10000",
                "scalar.db.username=",
                "scalar.db.password=",
                "scalar.db.transaction_manager=consensus-commit",
                "",
            ].joined(separator: "\n")
            try Self.writeOwnerOnlyAtomic(Data(content.utf8), to: databaseProperties)
        }

        if !fm.fileExists(atPath: configFile.path) {
            let content = "{\n  \"recordThinking\": true,\n  \"redact\": true\n}\n"
            try Self.writeOwnerOnlyAtomic(Data(content.utf8), to: configFile)
        }

        return home
    }

    public var isPaused: Bool {
        FileManager.default.fileExists(atPath: pausedMarker.path)
    }

    /// Pauses recording or goes on with it. The npm command line writes the same two files, and the
    /// engine reads them (`Pauses.java`): `paused` is there while recording is paused and holds the
    /// time it began; `pauses.log` has a line for each pause that ended. Reading a transcript, the
    /// engine leaves out what was written during one.
    public func setPaused(_ paused: Bool, now: Date = Date()) throws {
        guard paused != isPaused else { return }
        if paused {
            try ensureHome()
            try Self.writeOwnerOnlyAtomic(Data("\(SpoolQueue.formatISO8601(now))\n".utf8), to: pausedMarker)
            return
        }
        let fm = FileManager.default
        let written = try String(contentsOf: pausedMarker, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Up to 1.7.0, the file was empty.
        let modified = try fm.attributesOfItem(atPath: pausedMarker.path)[.modificationDate] as? Date
        let began = SpoolQueue.parseISO8601(written) ?? modified ?? now
        if !fm.fileExists(atPath: pausesLog.path) {
            try Self.writeOwnerOnlyAtomic(Data(), to: pausesLog)
        }
        // The line before the file goes, so that the pause is in one of the two at any time.
        let log = try FileHandle(forWritingTo: pausesLog)
        defer { try? log.close() }
        try log.seekToEnd()
        let line = "\(SpoolQueue.formatISO8601(began)) \(SpoolQueue.formatISO8601(now))\n"
        try log.write(contentsOf: Data(line.utf8))
        try fm.removeItem(at: pausedMarker)
    }

    /// Writes `data` atomically with `0600` permissions using a sibling temporary file.
    public static func writeOwnerOnlyAtomic(_ data: Data, to target: URL) throws {
        let fm = FileManager.default
        let parent = target.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmp = parent.appendingPathComponent(".\(target.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString.prefix(8)).tmp")
        do {
            try data.write(to: tmp, options: [])
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
            if fm.fileExists(atPath: target.path) {
                _ = try fm.replaceItemAt(target, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: target)
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }
}
