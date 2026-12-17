import Foundation

/// Changes one value in a JSON text and leaves everything else as it was written, order and layout included.
enum JSONText {
    enum EditError: Error { case notAnObject }

    /// Puts `value` (JSON) at `path`, or takes it out when nil.
    static func setting(_ path: [String], to value: String?, in text: String) throws -> String {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}\n" : text
        guard let before = object(source), !path.isEmpty else { throw EditError.notAnObject }
        let expected = try changed(before, path[...], value.map { try parsed($0) })
        var bytes = Array(source.utf8)
        let start = skipSpace(bytes, bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0)
        try edit(&bytes, at: start, path: path[...], value: value, depth: 1)
        let result = String(decoding: bytes, as: UTF8.self)
        // Whatever this did wrong must not reach a file.
        guard let after = object(result), NSDictionary(dictionary: after).isEqual(to: expected) else { throw EditError.notAnObject }
        return result
    }

    static func object(_ text: String) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    }

    static func quoted(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes])) ?? Data("[\"\"]".utf8)
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }

    private static func parsed(_ value: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(value.utf8), options: [.fragmentsAllowed])
    }

    private static func changed(_ object: [String: Any], _ path: ArraySlice<String>, _ value: Any?) throws -> [String: Any] {
        var object = object
        guard let key = path.first else { return object }
        if path.count == 1 {
            object[key] = value
        } else if let inner = object[key] {
            guard let inner = inner as? [String: Any] else { throw EditError.notAnObject }
            object[key] = try changed(inner, path.dropFirst(), value)
        } else if value != nil {
            object[key] = try changed([:], path.dropFirst(), value)
        }
        return object
    }

    private struct Member {
        let key: String
        let start: Int
        let value: Range<Int>
    }

    private static func edit(_ bytes: inout [UInt8], at open: Int, path: ArraySlice<String>, value: String?, depth: Int) throws {
        guard let key = path.first, open < bytes.count, bytes[open] == UInt8(ascii: "{") else { throw EditError.notAnObject }
        let (members, close) = try members(bytes, open)
        if let index = members.lastIndex(where: { $0.key == key }) {
            let member = members[index]
            if path.count > 1 { return try edit(&bytes, at: member.value.lowerBound, path: path.dropFirst(), value: value, depth: depth + 1) }
            if let value {
                bytes.replaceSubrange(member.value, with: Array(value.utf8))
            } else if index + 1 < members.count {
                bytes.removeSubrange(member.start..<members[index + 1].start)
            } else if index > 0 {
                bytes.removeSubrange(members[index - 1].value.upperBound..<member.value.upperBound)
            } else {
                bytes.removeSubrange(open + 1..<close)
            }
            return
        }
        guard let value else { return }
        let margin = String(repeating: "  ", count: depth)
        var text = value
        for (step, name) in path.dropFirst().reversed().enumerated() {
            let inner = String(repeating: "  ", count: depth + path.count - 1 - step)
            text = "{\n\(inner)\(quoted(name)): \(text)\n\(inner.dropLast(2))}"
        }
        if let last = members.last {
            // As the one before it is set off, be that a new line or a space.
            let before = members.count > 1 ? members[members.count - 2].value.upperBound : open + 1
            let gap = String(decoding: bytes[before..<last.start], as: UTF8.self).replacingOccurrences(of: ",", with: "")
            bytes.insert(contentsOf: Array(",\(gap)\(quoted(key)): \(text)".utf8), at: last.value.upperBound)
        } else {
            bytes.replaceSubrange(open + 1..<close, with: Array("\n\(margin)\(quoted(key)): \(text)\n\(margin.dropLast(2))".utf8))
        }
    }

    private static func members(_ bytes: [UInt8], _ open: Int) throws -> ([Member], close: Int) {
        var members: [Member] = []
        var at = skipSpace(bytes, open + 1)
        while at < bytes.count, bytes[at] != UInt8(ascii: "}") {
            let start = at
            let end = try skipValue(bytes, at)
            guard let key = try parsed(String(decoding: bytes[start..<end], as: UTF8.self)) as? String else { throw EditError.notAnObject }
            at = skipSpace(bytes, end)
            guard at < bytes.count, bytes[at] == UInt8(ascii: ":") else { throw EditError.notAnObject }
            let from = skipSpace(bytes, at + 1)
            let to = try skipValue(bytes, from)
            members.append(Member(key: key, start: start, value: from..<to))
            at = skipSpace(bytes, to)
            if at < bytes.count, bytes[at] == UInt8(ascii: ",") { at = skipSpace(bytes, at + 1) }
        }
        guard at < bytes.count else { throw EditError.notAnObject }
        return (members, at)
    }

    private static func skipSpace(_ bytes: [UInt8], _ from: Int) -> Int {
        var at = from
        while at < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[at]) { at += 1 }
        return at
    }

    private static func skipValue(_ bytes: [UInt8], _ from: Int) throws -> Int {
        var at = from
        var depth = 0
        while at < bytes.count {
            switch bytes[at] {
            case UInt8(ascii: "\""):
                at += 1
                while at < bytes.count, bytes[at] != UInt8(ascii: "\"") { at += bytes[at] == UInt8(ascii: "\\") ? 2 : 1 }
                at += 1
                if depth == 0 { return at }
                continue
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                if depth == 0 { return at }
                depth -= 1
                if depth == 0 { return at + 1 }
            case UInt8(ascii: ","), 0x20, 0x09, 0x0A, 0x0D:
                if depth == 0 { return at }
            default: break
            }
            at += 1
        }
        throw EditError.notAnObject
    }
}

/// One change of one settings file, shown before it is made.
public struct SettingsChange: Equatable, Sendable {
    public let file: URL
    /// Where in the file, as `skillOverrides.name`.
    public let key: String
    /// JSON, or nil when it is not there.
    public let before: String?
    public let after: String?
    let path: [String]

    init(file: URL, path: [String], before: Any?, after: Any?) {
        self.file = file
        self.path = path
        key = path.joined(separator: ".")
        self.before = before.map(Self.json)
        self.after = after.map(Self.json)
    }

    /// For a list of texts, only what is put in (`+`) or taken out (`-`); else nil.
    public var listChanges: [String]? {
        func list(_ text: String?) -> [String]? {
            text.map { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String] } ?? []
        }
        guard after?.hasPrefix("[") == true || before?.hasPrefix("[") == true, let old = list(before), let new = list(after) else { return nil }
        return new.filter { !old.contains($0) }.map { "+ \($0)" } + old.filter { !new.contains($0) }.map { "- \($0)" }
    }

    private static func json(_ value: Any) -> String {
        if let list = value as? [String] {
            return list.isEmpty ? "[]" : "[\n" + list.map { "      " + JSONText.quoted($0) }.joined(separator: ",\n") + "\n    ]"
        }
        let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: data ?? Data("null".utf8), as: UTF8.self)
    }
}

public enum SettingsError: LocalizedError, Equatable {
    case unreadable(String)
    case changedMeanwhile(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let path): return "\(path) is not valid JSON, so nothing was written"
        case .changedMeanwhile(let path): return "\(path) was changed by something else, so nothing was written"
        }
    }
}

public enum SettingsFile {
    static func read(_ file: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        let text = try String(contentsOf: file, encoding: .utf8)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [:] }
        guard let object = JSONText.object(text) else { throw SettingsError.unreadable(file.path) }
        return object
    }

    /// Makes the changes the person agreed to. Each file is copied to `backups` first, and one whose value
    /// is no longer what was shown is left alone.
    public static func apply(_ changes: [SettingsChange], backups: URL, now: Date = Date()) throws {
        let fm = FileManager.default
        for change in changes {
            let target = change.file.resolvingSymlinksInPath()
            let original = fm.fileExists(atPath: target.path) ? try Data(contentsOf: target) : nil
            let shown = SettingsChange(file: change.file, path: change.path, before: value(at: change.path, in: try read(target)), after: nil)
            guard shown.before == change.before else { throw SettingsError.changedMeanwhile(change.file.path) }
            let text: String
            do {
                text = try JSONText.setting(change.path, to: change.after, in: original.map { String(decoding: $0, as: UTF8.self) } ?? "")
            } catch {
                throw SettingsError.unreadable(change.file.path)
            }
            var mode = 0o600
            if let original {
                mode = (try fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int ?? 0o600) & 0o777
                let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "")
                let name = "\(stamp)-\(UUID().uuidString.prefix(4))-\(target.lastPathComponent)"
                try CCRecPaths.writeOwnerOnlyAtomic(original, to: backups.appendingPathComponent(name))
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let temporary = target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString.prefix(8)).tmp")
            do {
                try Data(text.utf8).write(to: temporary)
                try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: temporary.path)
                // Claude Code writes these files too.
                guard (fm.fileExists(atPath: target.path) ? try Data(contentsOf: target) : nil) == original else {
                    throw SettingsError.changedMeanwhile(change.file.path)
                }
                guard rename(temporary.path, target.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            } catch {
                try? fm.removeItem(at: temporary)
                throw error
            }
        }
    }

    static func value(at path: [String], in object: [String: Any]) -> Any? {
        path.dropLast().reduce(object as [String: Any]?) { $0?[$1] as? [String: Any] }?[path.last ?? ""]
    }
}

/// Whether Claude Code updates the plugins of a marketplace by itself.
public enum AutoUpdate {
    private static func known(_ configDir: URL) -> URL { configDir.appendingPathComponent("plugins/known_marketplaces.json") }

    /// The settings come first, then what was chosen in `/plugin`.
    static func state(of name: String, settings: URL, configDir: URL) -> Bool? {
        let declared = (try? SettingsFile.read(settings)).flatMap { SettingsFile.value(at: ["extraKnownMarketplaces", name, "autoUpdate"], in: $0) as? Bool }
        return declared ?? (try? SettingsFile.read(known(configDir))).flatMap { SettingsFile.value(at: [name, "autoUpdate"], in: $0) as? Bool }
    }

    public static func change(_ name: String, to on: Bool, settings: URL, configDir: URL) throws -> [SettingsChange] {
        let object = try SettingsFile.read(settings)
        if SettingsFile.value(at: ["extraKnownMarketplaces", name], in: object) is [String: Any] {
            let path = ["extraKnownMarketplaces", name, "autoUpdate"]
            return [SettingsChange(file: settings, path: path, before: SettingsFile.value(at: path, in: object), after: on)]
        }
        let file = known(configDir)
        let listed = try SettingsFile.read(file)
        guard listed[name] is [String: Any] else { throw SettingsError.unreadable(file.path) }
        return [SettingsChange(file: file, path: [name, "autoUpdate"], before: SettingsFile.value(at: [name, "autoUpdate"], in: listed), after: on)]
    }

    /// The variable that keeps Claude Code from updating anything, if one is set.
    public static func stoppedBy(settings: URL, environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let own = ((try? SettingsFile.read(settings))?["env"] as? [String: Any] ?? [:]).compactMapValues { "\($0)" }
        func isSet(_ name: String) -> Bool { !["", "0", "false"].contains((own[name] ?? environment[name] ?? "").lowercased()) }
        if isSet("FORCE_AUTOUPDATE_PLUGINS") { return nil }
        return ["DISABLE_UPDATES", "DISABLE_AUTOUPDATER", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"].first(where: isSet)
    }
}
