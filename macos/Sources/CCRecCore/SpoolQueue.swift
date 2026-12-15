import Foundation

/// Spool queue inspection and hook helpers matching `src/queue.js` and `src/hook.js`.
public struct QueueSummary: Equatable, Sendable {
    public let waiting: Int
    public let oldestWaiting: Date?
    public let unreadable: Int

    public init(waiting: Int, oldestWaiting: Date?, unreadable: Int) {
        self.waiting = waiting
        self.oldestWaiting = oldestWaiting
        self.unreadable = unreadable
    }

    public static let empty = QueueSummary(waiting: 0, oldestWaiting: nil, unreadable: 0)
}

public struct SpoolEntry: Codable, Equatable, Sendable {
    public let sessionId: String
    public let transcriptPath: String
    public let cwd: String
    public let hostId: String
    public let account: ResolvedIdentity.AccountPayload
    public let ended: Bool
    public let updatedAt: String
    public let lastEvent: String?
    public let ingestRequestedAt: String?

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case transcriptPath = "transcript_path"
        case cwd
        case hostId = "host_id"
        case account
        case ended
        case updatedAt = "updated_at"
        case lastEvent = "last_event"
        case ingestRequestedAt = "ingest_requested_at"
    }

    public init(
        sessionId: String,
        transcriptPath: String,
        cwd: String,
        hostId: String,
        account: ResolvedIdentity.AccountPayload,
        ended: Bool,
        updatedAt: String,
        lastEvent: String?,
        ingestRequestedAt: String?
    ) {
        self.sessionId = sessionId
        self.transcriptPath = transcriptPath
        self.cwd = cwd
        self.hostId = hostId
        self.account = account
        self.ended = ended
        self.updatedAt = updatedAt
        self.lastEvent = lastEvent
        self.ingestRequestedAt = ingestRequestedAt
    }
}

public enum SpoolQueue {
    public static let ingestEvents: Set<String> = ["Stop", "SubagentStop", "SessionEnd"]
    public static let clockSlackSeconds: TimeInterval = 0.1
    public static let stuckThresholdSeconds: TimeInterval = 10 * 60

    public static func parseISO8601(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: value) {
            return date
        }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }

    public static func formatISO8601(_ date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    public static func isValidSessionId(_ sessionId: String) -> Bool {
        !sessionId.isEmpty && sessionId.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil
    }

    /// Walks up from `cwd` to the filesystem root checking for `.ccrec-ignore`.
    public static func isOptedOut(cwd: String) -> Bool {
        guard !cwd.isEmpty else { return false }
        let fm = FileManager.default
        var path = (cwd as NSString).standardizingPath
        while true {
            let candidate = (path as NSString).appendingPathComponent(".ccrec-ignore")
            if fm.fileExists(atPath: candidate) {
                return true
            }
            let parent = (path as NSString).deletingLastPathComponent
            if parent.isEmpty || parent == path {
                return false
            }
            path = parent
        }
    }

    /// Returns when the last ingest recorded this session (`.done`), or `nil`.
    public static func recordedAt(doneFile: URL) -> Date? {
        guard FileManager.default.fileExists(atPath: doneFile.path) else { return nil }
        if let text = try? String(contentsOf: doneFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           let parsed = parseISO8601(text)
        {
            return parsed
        }
        return (try? FileManager.default.attributesOfItem(atPath: doneFile.path)[.modificationDate]) as? Date
    }

    /// Whether the session's main transcript or any subagent transcript has been modified since `recorded`.
    public static func writtenSince(transcriptPath: String, sessionId: String, recorded: Date) -> Bool {
        let fm = FileManager.default
        let mainURL = URL(fileURLWithPath: transcriptPath)
        var files: [URL] = [mainURL]
        let subagentsDir = mainURL
            .deletingLastPathComponent()
            .appendingPathComponent(sessionId, isDirectory: true)
            .appendingPathComponent("subagents", isDirectory: true)
        if let names = try? fm.contentsOfDirectory(atPath: subagentsDir.path) {
            for name in names where name.hasSuffix(".jsonl") {
                files.append(subagentsDir.appendingPathComponent(name))
            }
        }
        for file in files {
            guard let mtime = (try? fm.attributesOfItem(atPath: file.path)[.modificationDate]) as? Date else {
                continue
            }
            let modifiedMs = mtime.timeIntervalSince1970
            let recordedMs = recorded.timeIntervalSince1970
            let isWholeSecond = modifiedMs.truncatingRemainder(dividingBy: 1.0) == 0
            let since = isWholeSecond ? floor(recordedMs) : recordedMs - clockSlackSeconds
            if modifiedMs >= since {
                return true
            }
        }
        return false
    }

    /// Summarizes waiting and unreadable entries under `spool/`.
    public static func status(paths: CCRecPaths) -> QueueSummary {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: paths.spoolDir.path) else {
            return .empty
        }
        var waiting = 0
        var oldest: Date?
        var unreadable = names.filter { $0.hasSuffix(".json.bad") }.count

        for name in names where name.hasSuffix(".json") {
            let file = paths.spoolDir.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: file),
                  let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                unreadable += 1
                continue
            }
            guard let requested = parseISO8601(raw["ingest_requested_at"] as? String) else {
                continue
            }
            let doneName = String(name.dropLast(".json".count)) + ".done"
            let doneDate = recordedAt(doneFile: paths.spoolDir.appendingPathComponent(doneName)) ?? .distantPast
            if requested > doneDate {
                waiting += 1
                if let currentOldest = oldest {
                    oldest = min(currentOldest, requested)
                } else {
                    oldest = requested
                }
            }
        }
        return QueueSummary(waiting: waiting, oldestWaiting: oldest, unreadable: unreadable)
    }
}
