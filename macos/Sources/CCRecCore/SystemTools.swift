import Foundation

/// Helpers for CLI PATH symlink management, `~/.claude/projects` discovery, `.ccrec-ignore` files,
/// and masked `database.properties` inspection.
public enum SystemTools {
    public static let preferredCLISymlinkLocations: [URL] = [
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/ccrec"),
        URL(fileURLWithPath: "/usr/local/bin/ccrec"),
    ]

    public struct CLIInstallStatus: Equatable, Sendable {
        public let installedPath: URL?
        public let targetPath: URL?
        public let pointsToCurrentCLI: Bool

        public init(installedPath: URL?, targetPath: URL?, pointsToCurrentCLI: Bool) {
            self.installedPath = installedPath
            self.targetPath = targetPath
            self.pointsToCurrentCLI = pointsToCurrentCLI
        }

        public var isInstalled: Bool { installedPath != nil }
    }

    public static func cliStatus(currentCLI: URL) -> CLIInstallStatus {
        let fm = FileManager.default
        let resolvedCurrent = currentCLI.resolvingSymlinksInPath().path
        for candidate in preferredCLISymlinkLocations {
            if fm.fileExists(atPath: candidate.path) {
                let target = candidate.resolvingSymlinksInPath()
                return CLIInstallStatus(
                    installedPath: candidate,
                    targetPath: target,
                    pointsToCurrentCLI: target.path == resolvedCurrent
                )
            }
        }
        return CLIInstallStatus(installedPath: nil, targetPath: nil, pointsToCurrentCLI: false)
    }

    /// Creates or updates a symlink to `cliExecutable` in `~/.local/bin/ccrec` (no sudo required).
    @discardableResult
    public static func installCLISymlink(to cliExecutable: URL, at destination: URL? = nil) throws -> URL {
        let fm = FileManager.default
        let dest = destination ?? preferredCLISymlinkLocations[0]
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try fm.createSymbolicLink(at: dest, withDestinationURL: cliExecutable.resolvingSymlinksInPath())
        return dest
    }

    public static func uninstallCLISymlink(at destination: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: destination.path) else { return }
        try fm.removeItem(at: destination)
    }

    /// Counts discoverable Claude Code transcript files under `~/.claude/projects/`.
    public static func countClaudeTranscripts(paths: CCRecPaths) -> Int {
        let projectsDir = paths.claudeConfigDir.appendingPathComponent("projects", isDirectory: true)
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: projectsDir, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return 0
        }
        var count = 0
        for case let url as URL in enumerator {
            if url.pathExtension == "jsonl" && url.deletingLastPathComponent().lastPathComponent != "subagents" {
                count += 1
            }
        }
        return count
    }

    public static func claudeProjectsDirectory(paths: CCRecPaths) -> URL {
        paths.claudeConfigDir.appendingPathComponent("projects", isDirectory: true)
    }

    /// Returns masked database properties and SQLite file size (if SQLite).
    public struct DatabaseSummary: Equatable, Sendable {
        public let storage: String
        public let maskedContactPoints: String
        public let isSQLite: Bool
        public let sqliteFileURL: URL?
        public let sqliteSizeBytes: Int64?
    }

    public static func readDatabaseSummary(paths: CCRecPaths) -> DatabaseSummary? {
        guard let text = try? String(contentsOf: paths.databaseProperties, encoding: .utf8) else {
            return nil
        }
        var props: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if let eq = trimmed.firstIndex(of: "=") {
                let k = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
                let v = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                props[k] = v
            }
        }
        let storage = props["scalar.db.storage"] ?? "unknown"
        let rawCP = props["scalar.db.contact_points"] ?? ""
        let masked = rawCP
            .replacingOccurrences(of: #"(?i)(password=)[^&;]*"#, with: "$1…", options: .regularExpression)
            .replacingOccurrences(of: #"://[^/@]*@"#, with: "://…@", options: .regularExpression)
        let isSQLite = rawCP.hasPrefix("jdbc:sqlite:")
        var sqliteURL: URL?
        var sqliteSize: Int64?
        if isSQLite {
            var pathPart = String(rawCP.dropFirst("jdbc:sqlite:".count))
            if let q = pathPart.firstIndex(of: "?") {
                pathPart = String(pathPart[..<q])
            }
            let url = URL(fileURLWithPath: pathPart)
            sqliteURL = url
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? NSNumber
            {
                sqliteSize = size.int64Value
            }
        }
        return DatabaseSummary(
            storage: storage,
            maskedContactPoints: masked,
            isSQLite: isSQLite,
            sqliteFileURL: sqliteURL,
            sqliteSizeBytes: sqliteSize
        )
    }

    /// Creates or removes `.ccrec-ignore` in a project directory.
    public static func setProjectIgnored(_ directory: URL, ignored: Bool) throws {
        let marker = directory.appendingPathComponent(".ccrec-ignore", isDirectory: false)
        let fm = FileManager.default
        if ignored {
            if !fm.fileExists(atPath: marker.path) {
                try Data().write(to: marker, options: .atomic)
            }
        } else if fm.fileExists(atPath: marker.path) {
            try fm.removeItem(at: marker)
        }
    }

    public static func isProjectIgnored(_ directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(".ccrec-ignore").path)
    }
}
