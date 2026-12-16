import Foundation

/// Processes a Claude Code hook event JSON string, matching `src/hook.js` semantics while adding:
/// - `~/.ccrec/paused` marker support for menu bar pause/resume
/// - Fast notification to an active `daemon` via `POST /api/ingest` before falling back to detached ingest
public enum HookProcessor {
    private struct IncomingEvent: Decodable {
        let session_id: String?
        let transcript_path: String?
        let cwd: String?
        let hook_event_name: String?
    }

    public enum IngestDispatch: Equatable, Sendable {
        case none
        case notifiedDaemon
        case spawnedDetached
    }

    @discardableResult
    public static func run(
        input: String,
        paths: CCRecPaths = CCRecPaths(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        runtimeProvider: () -> EngineRuntime? = { EngineLocator.resolve() },
        notifyDaemon: ((DaemonEndpoint, String) -> Bool)? = nil,
        notifyTimeout: TimeInterval = 0.25
    ) -> IngestDispatch {
        var ensuredHome = false
        do {
            if environment["CCREC_DISABLE"] == "1" { return .none }
            if paths.isPaused { return .none }

            guard let data = input.data(using: .utf8),
                  let event = try? JSONDecoder().decode(IncomingEvent.self, from: data),
                  let sessionId = event.session_id,
                  SpoolQueue.isValidSessionId(sessionId),
                  let transcriptPath = event.transcript_path,
                  !transcriptPath.isEmpty
            else {
                return .none
            }

            let fm = FileManager.default
            let spool = paths.spoolDir
            let entryFile = spool.appendingPathComponent("\(sessionId).json", isDirectory: false)
            let doneFile = spool.appendingPathComponent("\(sessionId).done", isDirectory: false)
            let ignoredFile = spool.appendingPathComponent("\(sessionId).ignored", isDirectory: false)

            if fm.fileExists(atPath: ignoredFile.path) {
                return .none
            }

            if let cwd = event.cwd, SpoolQueue.isOptedOut(cwd: cwd) {
                try paths.ensureHome()
                ensuredHome = true
                try CCRecPaths.writeOwnerOnlyAtomic(Data(), to: ignoredFile)
                try? fm.removeItem(at: entryFile)
                try? fm.removeItem(at: doneFile)
                return .none
            }

            try paths.ensureHome()
            ensuredHome = true

            let existing = (try? Data(contentsOf: entryFile))
                .flatMap { try? JSONDecoder().decode(SpoolEntry.self, from: $0) }

            let identity: ResolvedIdentity
            if let existing {
                identity = ResolvedIdentity(hostId: existing.hostId, account: existing.account)
            } else {
                identity = IdentityResolver.resolve(paths: paths, environment: environment)
            }

            let now = SpoolQueue.formatISO8601()
            let eventName = event.hook_event_name
            let recorded = SpoolQueue.recordedAt(doneFile: doneFile)
            let asks: Bool
            if let eventName, SpoolQueue.ingestEvents.contains(eventName) {
                if eventName == "SessionEnd" || recorded == nil {
                    asks = true
                } else if let recorded {
                    asks = SpoolQueue.writtenSince(transcriptPath: transcriptPath, sessionId: sessionId, recorded: recorded)
                } else {
                    asks = false
                }
            } else {
                asks = false
            }

            let entry = SpoolEntry(
                sessionId: sessionId,
                transcriptPath: transcriptPath,
                cwd: (event.cwd?.isEmpty == false ? event.cwd! : existing?.cwd) ?? "",
                hostId: identity.hostId,
                account: identity.account,
                ended: eventName == "SessionEnd",
                updatedAt: now,
                lastEvent: eventName,
                ingestRequestedAt: asks ? now : existing?.ingestRequestedAt
            )

            let encoded = try JSONEncoder().encode(entry)
            try CCRecPaths.writeOwnerOnlyAtomic(encoded, to: entryFile)

            if asks && environment["CCREC_NO_INGEST"] != "1" {
                if let endpoint = DaemonEndpoint.load(from: paths) {
                    let delivered = notifyDaemon?(endpoint, sessionId) ?? postIngestSync(endpoint: endpoint, sessionId: sessionId, timeout: notifyTimeout)
                    if delivered {
                        return .notifiedDaemon
                    }
                }
                if let runtime = runtimeProvider() {
                    EngineLocator.spawnDetachedIngest(
                        runtime: runtime,
                        paths: paths,
                        sessionId: sessionId,
                        eventName: eventName ?? "Stop"
                    )
                    return .spawnedDetached
                }
            }
            return .none
        } catch {
            if ensuredHome {
                let line = "\(SpoolQueue.formatISO8601()) \(error)\n"
                let log = paths.hookErrorLogFile
                if !FileManager.default.fileExists(atPath: log.path) {
                    FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
                }
                if let handle = try? FileHandle(forWritingTo: log) {
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: Data(line.utf8))
                    try? handle.close()
                }
            }
            return .none
        }
    }

    /// Best-effort synchronous notification to an already-running daemon with a tight timeout so hooks never stall.
    private static func postIngestSync(endpoint: DaemonEndpoint, sessionId: String, timeout: TimeInterval) -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(endpoint.port)/api/ingest") else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(endpoint.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["sessionId": sessionId])

        let semaphore = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var ok = false }
        let box = Box()

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config)
        let task = session.dataTask(with: request) { _, response, error in
            if error == nil, let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                box.ok = true
            }
            semaphore.signal()
        }
        task.resume()
        _ = semaphore.wait(timeout: .now() + timeout + 0.05)
        session.invalidateAndCancel()
        return box.ok
    }
}
