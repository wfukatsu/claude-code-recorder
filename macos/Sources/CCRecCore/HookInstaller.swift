import Foundation

/// Installs, detects, and removes Claude Code recording hooks in `settings.json`, matching the
/// Node.js launcher's exact format, backup policy, and symlink preservation.
public enum HookInstaller {
    public static let hookEvents = ["SessionStart", "Stop", "SubagentStop", "SessionEnd"]

    /// Matches both Node (`"node" ".../ccrec.js" hook`) and native (`".../ccrec" hook`) entries.
    public static func isOurs(_ command: String) -> Bool {
        command.range(of: #"ccrec(\.js)?"? hook$"#, options: .regularExpression) != nil
    }

    public static func defaultHookCommand(cliExecutable: URL) -> String {
        "\"\(cliExecutable.path)\" hook"
    }

    /// Returns whether all four recording hook events are installed in `settingsFile`.
    public static func hooksInstalled(in settingsFile: URL) -> Bool {
        guard let root = try? loadJSON(settingsFile),
              let hooks = root["hooks"] as? [String: Any]
        else {
            return false
        }
        return hookEvents.allSatisfy { event in
            guard let groups = hooks[event] as? [[String: Any]] else { return false }
            return groups.contains { group in
                guard let list = group["hooks"] as? [[String: Any]] else { return false }
                return list.contains { hook in
                    guard let command = hook["command"] as? String else { return false }
                    return isOurs(command)
                }
            }
        }
    }

    /// Returns any currently registered `ccrec` hook command string, if present.
    public static func installedHookCommand(in settingsFile: URL) -> String? {
        guard let root = try? loadJSON(settingsFile),
              let hooks = root["hooks"] as? [String: Any]
        else {
            return nil
        }
        for event in hookEvents {
            guard let groups = hooks[event] as? [[String: Any]] else { continue }
            for group in groups {
                guard let list = group["hooks"] as? [[String: Any]] else { continue }
                for hook in list {
                    if let command = hook["command"] as? String, isOurs(command) {
                        return command
                    }
                }
            }
        }
        return nil
    }

    /// Adds the recorder's hooks idempotently, preserving all other settings and hooks.
    public static func install(in settingsFile: URL, command: String) throws {
        let fm = FileManager.default
        let before = fm.fileExists(atPath: settingsFile.path) ? try Data(contentsOf: settingsFile) : nil
        var settings = withoutOurs(try loadJSON(settingsFile))
        var hooks = (settings["hooks"] as? [String: Any]) ?? [:]
        for event in hookEvents {
            var groups = (hooks[event] as? [[String: Any]]) ?? []
            groups.append([
                "hooks": [
                    ["type": "command", "command": command, "timeout": 10] as [String: Any]
                ]
            ])
            hooks[event] = groups
        }
        settings["hooks"] = hooks
        try saveJSON(settings, to: settingsFile, before: before)
    }

    /// Removes only `ccrec` hooks from `settingsFile`.
    public static func uninstall(from settingsFile: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: settingsFile.path) else { return }
        let before = try Data(contentsOf: settingsFile)
        let cleaned = withoutOurs(try loadJSON(settingsFile))
        try saveJSON(cleaned, to: settingsFile, before: before)
    }

    private static func loadJSON(_ file: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: file.path) else {
            return [:]
        }
        let data = try Data(contentsOf: file)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "CCRec.HookInstaller", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "settings file is not a JSON object: \(file.path)"
            ])
        }
        return object
    }

    private static func withoutOurs(_ input: [String: Any]) -> [String: Any] {
        var settings = input
        guard var hooks = settings["hooks"] as? [String: Any] else {
            return settings
        }
        for event in Array(hooks.keys) {
            guard let groups = hooks[event] as? [[String: Any]] else { continue }
            var keptGroups: [[String: Any]] = []
            for var group in groups {
                if let list = group["hooks"] as? [[String: Any]] {
                    let filtered = list.filter { hook in
                        guard let command = hook["command"] as? String else { return true }
                        return !isOurs(command)
                    }
                    if !filtered.isEmpty {
                        group["hooks"] = filtered
                        keptGroups.append(group)
                    }
                }
            }
            if keptGroups.isEmpty {
                hooks.removeValue(forKey: event)
            } else {
                hooks[event] = keptGroups
            }
        }
        if hooks.isEmpty {
            settings.removeValue(forKey: "hooks")
        } else {
            settings["hooks"] = hooks
        }
        return settings
    }

    private static func saveJSON(_ settings: [String: Any], to file: URL, before: Data?) throws {
        let fm = FileManager.default
        let backup = URL(fileURLWithPath: file.path + ".ccrec-bak")
        if let before, !fm.fileExists(atPath: backup.path) {
            try before.write(to: backup, options: .atomic)
        }

        // Preserve symlinks (e.g., dotfiles checkouts) by writing to the resolved real target.
        let target: URL = before == nil ? file : file.resolvingSymlinksInPath()
        let parent = target.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)

        let existingMode: Int
        if before != nil,
           let attrs = try? fm.attributesOfItem(atPath: target.path),
           let posix = attrs[.posixPermissions] as? NSNumber
        {
            existingMode = posix.intValue & 0o777
        } else {
            existingMode = 0o644
        }

        var encoded = try JSONSerialization.data(
            withJSONObject: settings,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        encoded.append(0x0A) // trailing newline

        let tmp = parent.appendingPathComponent(".\(target.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).tmp")
        do {
            try encoded.write(to: tmp, options: [])
            try fm.setAttributes([.posixPermissions: existingMode], ofItemAtPath: tmp.path)
            if fm.fileExists(atPath: target.path) {
                _ = try fm.replaceItemAt(target, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: target)
            }
            try fm.setAttributes([.posixPermissions: existingMode], ofItemAtPath: target.path)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }
}
