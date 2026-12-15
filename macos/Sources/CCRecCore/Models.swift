import Foundation

// MARK: - Health & Ingest

public struct HealthResponse: Codable, Equatable, Sendable {
    public let status: String
    public let pid: Int64
    public let uptimeMs: Int64
    public let heapUsedBytes: Int64
    public let heapMaxBytes: Int64
    public let protocolVersion: Int
}

public struct IngestResponse: Codable, Equatable, Sendable {
    public let ingested: Int
    public let failed: Int
    public let waiting: Int
}

// MARK: - Accounts

public struct AccountRecord: Codable, Equatable, Identifiable, Sendable {
    public let accountId: String
    public let email: String?
    public let displayName: String?
    public let orgId: String?
    public let orgName: String?
    public let authMethod: String?

    public var id: String { accountId }

    public var label: String {
        if let displayName, !displayName.isEmpty {
            return displayName
        }
        if let email, !email.isEmpty {
            return email
        }
        return accountId
    }
}

public struct AccountsResponse: Codable, Equatable, Sendable {
    public let current: String?
    public let accounts: [AccountRecord]
}

// MARK: - Usage & Sessions

public struct UsageCounters: Codable, Equatable, Sendable {
    public let sessionId: String?
    public let accountId: String?
    public let model: String?
    public let messages: Int64
    public let inputTokens: Int64
    public let outputTokens: Int64
    public let cacheReadTokens: Int64
    public let cacheCreationTokens: Int64
    public let thinkingTokens: Int64
    public let cacheCreation5mTokens: Int64
    public let cacheCreation1hTokens: Int64
    public let webSearchRequests: Int64
    public let webFetchRequests: Int64
    public let estCostUsd: Double?

    public var totalInputTokens: Int64 {
        inputTokens + cacheReadTokens + cacheCreationTokens
    }
}

public struct SessionItem: Codable, Equatable, Identifiable, Sendable {
    public let accountId: String
    public let startedAt: Int64
    public let sessionId: String
    public let orgId: String?
    public let hostId: String?
    public let projectPath: String?
    public let gitBranch: String?
    public let ccVersion: String?
    public let model: String?
    public let title: String?
    public let endedAt: Int64?
    public let entrypoint: String?
    public let costUsd: Double?
    public let apiDurationMs: Int64?
    public let toolDurationMs: Int64?
    public let linesAdded: Int64?
    public let linesRemoved: Int64?
    public let usage: UsageCounters?
    public let usageByModel: [UsageCounters]?
    public let models: [String]?
    public let estCostUsd: Double?

    public var id: String { sessionId }

    public var lastActivityDate: Date {
        Date(timeIntervalSince1970: Double(endedAt ?? startedAt) / 1000.0)
    }

    public var startedDate: Date {
        Date(timeIntervalSince1970: Double(startedAt) / 1000.0)
    }

    public var projectName: String {
        guard let projectPath, !projectPath.isEmpty else { return "(no project)" }
        return URL(fileURLWithPath: projectPath).lastPathComponent
    }

    public var displayTitle: String {
        if let title, !title.isEmpty { return title }
        return "(untitled)"
    }
}

// MARK: - Session Detail Summary & Records

public struct ToolCount: Codable, Equatable, Identifiable, Sendable {
    public let tool: String
    public let calls: Int64
    public let errors: Int64

    public var id: String { tool }
}

public struct SessionDetailSummary: Codable, Equatable, Sendable {
    public let sessionId: String?
    public let accountId: String?
    public let title: String?
    public let projectPath: String?
    public let gitBranch: String?
    public let entrypoint: String?
    public let ccVersion: String?
    public let startedAt: String?
    public let lastActivityAt: String?
    public let costUsd: Double?
    public let apiDurationMs: Int64?
    public let toolDurationMs: Int64?
    public let linesAdded: Int64?
    public let linesRemoved: Int64?
    public let records: Int?
    public let prompts: Int?
    public let turns: Int?
    public let turnDurationMs: Int64?
    public let longestTurnMs: Int64?
    public let thinkingDurationMs: Int64?
    public let compactions: Int?
    public let interrupted: Int?
    public let hookErrors: Int?
    public let subAgents: Int?
    public let pullRequests: [String]?
    public let tools: [ToolCount]?
    public let usage: [UsageCounters]?
    public let agents: [String]?
    public let kinds: [String: Int]?
}

public struct NetworkUseInfo: Codable, Equatable, Sendable {
    public let category: String
    public let hosts: [String]
    public let detail: String?
}

public struct MessageRecordItem: Codable, Equatable, Identifiable, Sendable {
    public let agentId: String
    public let lineNo: Int
    public let blockNo: Int
    public let kind: String
    public let subtype: String?
    public let ts: Int64?
    public let model: String?
    public let toolName: String?
    public let toolUseId: String?
    public let contentHash: String?
    public let contentBytes: Int64
    public let text: String
    public let whole: Bool
    public let inputTokens: Int64?
    public let outputTokens: Int64?
    public let cacheReadTokens: Int64?
    public let cacheCreationTokens: Int64?
    public let network: NetworkUseInfo?

    public var id: String { "\(agentId)-\(lineNo)-\(blockNo)" }

    public var timestampDate: Date? {
        guard let ts else { return nil }
        return Date(timeIntervalSince1970: Double(ts) / 1000.0)
    }
}

public struct RecordsPage: Codable, Equatable, Sendable {
    public let records: [MessageRecordItem]
    public let offset: Int
    public let total: Int
}

public struct ContentResponse: Codable, Equatable, Sendable {
    public let text: String
}

// MARK: - Status & Delete

public struct StatusResponse: Codable, Equatable, Sendable {
    public struct DatabaseInfo: Codable, Equatable, Sendable {
        public let config: String?
        public let storage: String?
        public let contactPoints: String?
    }

    public struct QueueEntry: Codable, Equatable, Identifiable, Sendable {
        public let sessionId: String
        public let lastEvent: String?
        public let updatedAt: String?
        public let ingestRequestedAt: String?
        public let recordedAt: String?
        public let ended: Bool
        public let waiting: Bool

        public var id: String { sessionId }
    }

    public struct QueueInfo: Codable, Equatable, Sendable {
        public let waiting: Int
        public let oldestWaiting: String?
        public let unreadable: Int
        public let entries: [QueueEntry]
    }

    public let java: String?
    public let accounts: Int?
    public let home: String?
    public let database: DatabaseInfo?
    public let queue: QueueInfo?
    public let ingestLog: [String]?
}

public struct DeleteSessionsResponse: Codable, Equatable, Sendable {
    public struct DeletedItem: Codable, Equatable, Sendable {
        public let sessionId: String
        public let found: Bool
        public let records: Int
        public let contents: Int
    }
    public let deleted: [DeletedItem]
}

// MARK: - Lightweight Menu Bar Cache (Low-Memory Mode)

public struct SummaryCacheSnapshot: Codable, Equatable, Sendable {
    public struct TodayTotals: Codable, Equatable, Sendable {
        public let sessions: Int
        public let messages: Int64
        public let inputTokens: Int64
        public let outputTokens: Int64
        public let estCostUsd: Double?
        public let costUsd: Double?
    }

    public struct RecentSession: Codable, Equatable, Identifiable, Sendable {
        public let sessionId: String
        public let title: String?
        public let projectPath: String?
        public let gitBranch: String?
        public let model: String?
        public let startedAt: Int64
        public let endedAt: Int64?
        public let outputTokens: Int64
        public let estCostUsd: Double?
        public let costUsd: Double?

        public var id: String { sessionId }

        public var displayTitle: String {
            if let title, !title.isEmpty { return title }
            return "(untitled)"
        }

        public var projectName: String {
            guard let projectPath, !projectPath.isEmpty else { return "(no project)" }
            return URL(fileURLWithPath: projectPath).lastPathComponent
        }

        public var lastActivityDate: Date {
            Date(timeIntervalSince1970: Double(endedAt ?? startedAt) / 1000.0)
        }
    }

    public let updatedAt: String
    public let accountId: String
    public let today: TodayTotals
    public let recentSessions: [RecentSession]

    public static func load(from paths: CCRecPaths) -> SummaryCacheSnapshot? {
        guard let data = try? Data(contentsOf: paths.summaryCacheFile) else { return nil }
        return try? JSONDecoder().decode(SummaryCacheSnapshot.self, from: data)
    }
}

// MARK: - Network Audit (Session & Cross-Session)

public struct NetworkHostRow: Codable, Equatable, Identifiable, Sendable {
    public let host: String
    public let category: String
    public let calls: Int64
    public let sentBytes: Int64
    public let receivedBytes: Int64
    public let errors: Int64
    public let lastAt: Int64?

    public var id: String { host }

    public var lastDate: Date? {
        guard let lastAt, lastAt > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(lastAt) / 1000.0)
    }
}

public struct SessionNetworkResponse: Codable, Equatable, Sendable {
    public let calls: Int
    public let categories: [String: Int]
    public let hosts: [NetworkHostRow]
}

public struct CrossSessionHostRow: Codable, Equatable, Identifiable, Sendable {
    public let host: String
    public let category: String
    public let calls: Int64
    public let sentBytes: Int64
    public let receivedBytes: Int64
    public let errors: Int64
    public let lastAt: Int64?
    public let sessionCount: Int
    public let sessionIds: [String]

    public var id: String { host }

    public var lastDate: Date? {
        guard let lastAt, lastAt > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(lastAt) / 1000.0)
    }
}

public struct CrossSessionNetworkResponse: Codable, Equatable, Sendable {
    public let calls: Int
    public let sessionsScanned: Int
    public let categories: [String: Int]
    public let hosts: [CrossSessionHostRow]
}

// MARK: - Config, Import, Bulk Delete, Maintenance, SSE

public struct RecorderConfig: Codable, Equatable, Sendable {
    public var recordThinking: Bool
    public var redact: Bool
    public var exclude: [String]
    public var localMcpServers: [String]

    public init(
        recordThinking: Bool = true,
        redact: Bool = true,
        exclude: [String] = [],
        localMcpServers: [String] = []
    ) {
        self.recordThinking = recordThinking
        self.redact = redact
        self.exclude = exclude
        self.localMcpServers = localMcpServers
    }
}

public struct ImportResponse: Codable, Equatable, Sendable {
    public let imported: Int
    public let skipped: Int
    public let failed: Int
    public let errors: [String]
}

public struct DeleteByAgePreviewSession: Codable, Equatable, Identifiable, Sendable {
    public let sessionId: String
    public let title: String?
    public let projectPath: String?
    public let lastActivityAt: Int64

    public var id: String { sessionId }

    public var lastDate: Date {
        Date(timeIntervalSince1970: Double(lastActivityAt) / 1000.0)
    }
}

public struct DeleteByAgeResponse: Codable, Equatable, Sendable {
    public let dryRun: Bool
    public let cutoff: String
    public let count: Int
    public let sessions: [DeleteByAgePreviewSession]
    public let deletedSessions: Int
    public let deletedRecords: Int64
    public let deletedContents: Int64
}

public struct VacuumResponse: Codable, Equatable, Sendable {
    public let beforeBytes: Int64
    public let afterBytes: Int64
    public let reclaimedBytes: Int64
}

public struct DaemonEvent: Equatable, Sendable {
    public let type: String
    public let data: String

    public init(type: String, data: String) {
        self.type = type
        self.data = data
    }
}

// MARK: - Database Purge (Range & Scope)

public enum PurgeScope: String, Codable, CaseIterable, Identifiable, Sendable {
    case olderThan = "older_than"
    case dateRange = "date_range"
    case all = "all"

    public var id: String { rawValue }
}

public struct PurgeRequest: Encodable, Equatable, Sendable {
    public let scope: PurgeScope
    public let olderThanDays: Int?
    public let from: String?
    public let to: String?
    public let accountId: String?
    public let projectPath: String?
    public let vacuum: Bool
    public let dryRun: Bool

    public init(
        scope: PurgeScope,
        olderThanDays: Int? = nil,
        from: String? = nil,
        to: String? = nil,
        accountId: String? = nil,
        projectPath: String? = nil,
        vacuum: Bool = true,
        dryRun: Bool = true
    ) {
        self.scope = scope
        self.olderThanDays = olderThanDays
        self.from = from
        self.to = to
        self.accountId = accountId
        self.projectPath = projectPath
        self.vacuum = vacuum
        self.dryRun = dryRun
    }
}

public struct PurgePreviewSession: Codable, Equatable, Identifiable, Sendable {
    public let sessionId: String
    public let accountId: String
    public let title: String?
    public let projectPath: String?
    public let startedAt: Int64
    public let lastActivityAt: Int64

    public var id: String { sessionId }

    public var displayTitle: String {
        if let title, !title.isEmpty { return title }
        return "(untitled)"
    }

    public var projectName: String {
        guard let projectPath, !projectPath.isEmpty else { return "(no project)" }
        return URL(fileURLWithPath: projectPath).lastPathComponent
    }

    public var lastDate: Date {
        Date(timeIntervalSince1970: Double(lastActivityAt) / 1000.0)
    }
}

public struct PurgeResponse: Codable, Equatable, Sendable {
    public let dryRun: Bool
    public let scope: String
    public let matchedSessions: Int
    public let sessions: [PurgePreviewSession]
    public let deletedSessions: Int
    public let deletedRecords: Int64
    public let deletedContents: Int64
    public let vacuumed: Bool
    public let beforeBytes: Int64
    public let afterBytes: Int64
    public let reclaimedBytes: Int64
}

// MARK: - Usage by Skill

public struct SkillUsageRow: Codable, Equatable, Identifiable, Sendable {
    public let skill: String
    public let sessions: Int
    public let messages: Int64
    public let attributedMessages: Int64
    public let inferredMessages: Int64
    public let inputTokens: Int64
    public let outputTokens: Int64
    public let thinkingTokens: Int64
    public let cacheReadTokens: Int64
    public let cacheCreationTokens: Int64
    public let webCalls: Int64
    public let estCostUsd: Double?
    public let hasUnpricedModel: Bool
    public let lastAt: Int64

    public var id: String { skill }
    public var isNoSkill: Bool { skill == "(none)" }
    public var totalInputTokens: Int64 { inputTokens + cacheReadTokens + cacheCreationTokens }
}

public struct SkillUsageResponse: Codable, Equatable, Sendable {
    public let days: Int
    public let includeInferred: Bool
    public let sessionsScanned: Int
    public let skills: [SkillUsageRow]
}

// MARK: - Prompt Coach Analysis

public struct CoachAnalyzeRequest: Encodable, Equatable, Sendable {
    public let targetKind: String   // "all" or "session"
    public let sessionId: String?
    public let accountId: String?
    public let days: Int?
    public let since: String?
    public let limit: Int

    public init(
        targetKind: String,
        sessionId: String? = nil,
        accountId: String? = nil,
        days: Int? = nil,
        since: String? = nil,
        limit: Int = 50
    ) {
        self.targetKind = targetKind
        self.sessionId = sessionId
        self.accountId = accountId
        self.days = days
        self.since = since
        self.limit = limit
    }
}
