import Foundation

public enum EngineClientError: Error, LocalizedError, Sendable {
    case invalidURL
    case httpError(statusCode: Int, message: String)
    case decodingError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid engine URL"
        case .httpError(let code, let message):
            return "Engine HTTP \(code): \(message)"
        case .decodingError(let message):
            return "Failed to decode engine response: \(message)"
        }
    }
}

/// Authenticated HTTP/JSON client speaking to the bundled Java engine daemon over loopback.
public actor EngineClient {
    private let endpoint: DaemonEndpoint
    private let session: URLSession
    /// For the one request that reads every recorded session.
    private let patientSession: URLSession
    private let decoder = JSONDecoder()

    public init(endpoint: DaemonEndpoint, timeout: TimeInterval = 15) {
        self.endpoint = endpoint
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = max(timeout, 30)
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
        config.timeoutIntervalForRequest = 300
        config.timeoutIntervalForResource = 300
        self.patientSession = URLSession(configuration: config)
    }

    public func health() async throws -> HealthResponse {
        try await get("/api/health")
    }

    public func accounts() async throws -> AccountsResponse {
        try await get("/api/accounts")
    }

    public func sessions(account: String? = nil, limit: Int = 200) async throws -> [SessionItem] {
        let items = [URLQueryItem(name: "limit", value: String(limit))] + accountItem(account)
        return try await get("/api/sessions", query: items)
    }

    public func sessionSummary(sessionId: String) async throws -> SessionDetailSummary {
        let encoded = sessionId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? sessionId
        return try await get("/api/sessions/\(encoded)")
    }

    public func records(
        sessionId: String,
        kinds: [String]? = nil,
        agent: String? = nil,
        order: String = "desc",
        offset: Int = 0,
        limit: Int = 200
    ) async throws -> RecordsPage {
        let encoded = sessionId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? sessionId
        var items = [
            URLQueryItem(name: "order", value: order),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if let kinds, !kinds.isEmpty {
            items.append(URLQueryItem(name: "kinds", value: kinds.joined(separator: ",")))
        }
        if let agent, !agent.isEmpty {
            items.append(URLQueryItem(name: "agent", value: agent))
        }
        return try await get("/api/sessions/\(encoded)/records", query: items)
    }

    public func content(hash: String) async throws -> String {
        let response: ContentResponse = try await get("/api/content/\(hash)")
        return response.text
    }

    public func status() async throws -> StatusResponse {
        try await get("/api/status")
    }

    public func ingest(sessionId: String? = nil) async throws -> IngestResponse {
        let payload: [String: String] = sessionId.map { ["sessionId": $0] } ?? [:]
        return try await post("/api/ingest", body: payload)
    }

    public func deleteSessions(_ sessionIds: [String]) async throws -> DeleteSessionsResponse {
        try await post("/api/sessions/delete", body: ["sessionIds": sessionIds])
    }

    public func exportMarkdown(sessionId: String, lang: String = "ja", tools: Bool = true, thinking: Bool = true) async throws -> String {
        let encoded = sessionId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? sessionId
        let items = [
            URLQueryItem(name: "lang", value: lang),
            URLQueryItem(name: "tools", value: tools ? "1" : "0"),
            URLQueryItem(name: "thinking", value: thinking ? "1" : "0"),
        ]
        let data = try await send(method: "GET", path: "/api/sessions/\(encoded)/export.md", query: items, body: nil)
        return String(data: data, encoding: .utf8) ?? ""
    }

    public func sessionNetwork(sessionId: String) async throws -> SessionNetworkResponse {
        let encoded = sessionId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? sessionId
        return try await get("/api/sessions/\(encoded)/network")
    }

    public func networkRecords(
        sessionId: String,
        host: String? = nil,
        categories: [String]? = nil,
        order: String = "desc",
        offset: Int = 0,
        limit: Int = 200
    ) async throws -> RecordsPage {
        let encoded = sessionId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? sessionId
        var items = [
            URLQueryItem(name: "network", value: "1"),
            URLQueryItem(name: "order", value: order),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if let host, !host.isEmpty {
            items.append(URLQueryItem(name: "host", value: host))
        }
        if let categories, !categories.isEmpty {
            items.append(URLQueryItem(name: "categories", value: categories.joined(separator: ",")))
        }
        return try await get("/api/sessions/\(encoded)/records", query: items)
    }

    public func crossSessionNetwork(account: String? = nil, days: Int = 30) async throws -> CrossSessionNetworkResponse {
        let items = [URLQueryItem(name: "days", value: String(days))] + accountItem(account)
        return try await get("/api/network/summary", query: items)
    }

    public func getConfig() async throws -> RecorderConfig {
        try await get("/api/config")
    }

    public func updateConfig(_ config: RecorderConfig) async throws -> RecorderConfig {
        let encoded = try JSONEncoder().encode(config)
        let data = try await send(method: "PUT", path: "/api/config", query: [], body: encoded)
        do {
            return try decoder.decode(RecorderConfig.self, from: data)
        } catch {
            throw EngineClientError.decodingError(error.localizedDescription)
        }
    }

    public func importPaths(_ paths: [String]) async throws -> ImportResponse {
        try await post("/api/import", body: ["paths": paths])
    }

    public func deleteByAge(
        olderThanDays: Int? = nil,
        before: String? = nil,
        accountId: String? = nil,
        dryRun: Bool = true
    ) async throws -> DeleteByAgeResponse {
        struct Payload: Encodable {
            let olderThanDays: Int?
            let before: String?
            let accountId: String?
            let dryRun: Bool
        }
        return try await post(
            "/api/sessions/delete-by-age",
            body: Payload(olderThanDays: olderThanDays, before: before, accountId: accountId, dryRun: dryRun)
        )
    }

    public func vacuum() async throws -> VacuumResponse {
        let data = try await send(method: "POST", path: "/api/maintenance/vacuum", query: [], body: Data())
        do {
            return try decoder.decode(VacuumResponse.self, from: data)
        } catch {
            throw EngineClientError.decodingError(error.localizedDescription)
        }
    }

    public func purgeDatabase(_ request: PurgeRequest) async throws -> PurgeResponse {
        try await post("/api/database/purge", body: request)
    }

    public func usageBySkill(account: String? = nil, days: Int = 30, includeInferred: Bool = true) async throws -> SkillUsageResponse {
        let items = [
            URLQueryItem(name: "days", value: String(days)),
            URLQueryItem(name: "inferred", value: includeInferred ? "1" : "0"),
        ] + accountItem(account)
        return try await get("/api/usage/by-skill", query: items)
    }

    public func extensions(account: String? = nil) async throws -> ExtensionListResponse {
        try await get("/api/extensions", query: accountItem(account))
    }

    public func extensionUsage(account: String? = nil, days: Int) async throws -> ExtensionUsageResponse {
        let items = [URLQueryItem(name: "days", value: String(days))] + accountItem(account)
        return try await get("/api/extensions/usage", query: items, over: patientSession)
    }

    public func extensionDetail(id: String, account: String? = nil) async throws -> ExtensionDetail {
        try await get(
            "/api/extensions/detail", query: [URLQueryItem(name: "id", value: id)] + accountItem(account))
    }

    private func accountItem(_ account: String?) -> [URLQueryItem] {
        guard let account, !account.isEmpty else { return [] }
        return [URLQueryItem(name: "account", value: account)]
    }

    public func coachAnalyzeRaw(_ request: CoachAnalyzeRequest) async throws -> Data {
        let encoded = try JSONEncoder().encode(request)
        return try await send(method: "POST", path: "/api/coach/analyze", query: [], body: encoded)
    }

    /// Compares what was recorded with how Claude Code is set up. It reads every session in scope.
    public func optimizeAnalyzeRaw(_ request: OptimizeAnalyzeRequest) async throws -> Data {
        let encoded = try JSONEncoder().encode(request)
        return try await send(method: "POST", path: "/api/optimize/analyze", query: [], body: encoded, over: patientSession)
    }

    /// Subscribes to Server-Sent Events (`/api/events`) for real-time UI updates.
    public nonisolated func eventsStream() -> AsyncThrowingStream<DaemonEvent, Error> {
        let endpoint = self.endpoint
        return AsyncThrowingStream { continuation in
            let task = Task {
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 60
                config.timeoutIntervalForResource = 0
                config.httpShouldSetCookies = false
                let sseSession = URLSession(configuration: config)
                defer { sseSession.invalidateAndCancel() }

                guard let url = URL(string: "http://127.0.0.1:\(endpoint.port)/api/events") else {
                    continuation.finish(throwing: EngineClientError.invalidURL)
                    return
                }
                var request = URLRequest(url: url)
                request.setValue("Bearer \(endpoint.token)", forHTTPHeaderField: "Authorization")
                request.setValue("text/event-stream", forHTTPHeaderField: "Accept")

                do {
                    let (bytes, response) = try await sseSession.bytes(for: request)
                    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                        continuation.finish(throwing: EngineClientError.httpError(statusCode: 0, message: "SSE handshake failed"))
                        return
                    }
                    var eventType = "message"
                    var dataLines: [String] = []
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        if line.hasPrefix(":") { continue }
                        if line.isEmpty {
                            if !dataLines.isEmpty {
                                continuation.yield(DaemonEvent(type: eventType, data: dataLines.joined(separator: "\n")))
                                eventType = "message"
                                dataLines = []
                            }
                            continue
                        }
                        if line.hasPrefix("event:") {
                            eventType = line.dropFirst("event:".count).trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:") {
                            dataLines.append(line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces))
                        }
                    }
                    continuation.finish()
                } catch {
                    if !Task.isCancelled {
                        continuation.finish(throwing: error)
                    } else {
                        continuation.finish()
                    }
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    // MARK: - Transport

    private func get<T: Decodable>(
        _ path: String, query: [URLQueryItem] = [], over session: URLSession? = nil
    ) async throws -> T {
        let data = try await send(method: "GET", path: path, query: query, body: nil, over: session)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw EngineClientError.decodingError(error.localizedDescription)
        }
    }

    private func post<B: Encodable, T: Decodable>(_ path: String, body: B) async throws -> T {
        let encoded = try JSONEncoder().encode(body)
        let data = try await send(method: "POST", path: path, query: [], body: encoded)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw EngineClientError.decodingError(error.localizedDescription)
        }
    }

    private func send(
        method: String, path: String, query: [URLQueryItem], body: Data?, over other: URLSession? = nil
    ) async throws -> Data {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = endpoint.port
        components.path = path
        if !query.isEmpty {
            components.queryItems = query
        }
        guard let url = components.url else {
            throw EngineClientError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(endpoint.token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await (other ?? session).data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw EngineClientError.httpError(statusCode: 0, message: "Non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? ""
            throw EngineClientError.httpError(statusCode: http.statusCode, message: msg)
        }
        return data
    }
}
