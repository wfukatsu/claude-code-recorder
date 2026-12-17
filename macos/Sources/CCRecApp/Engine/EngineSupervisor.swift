import CCRecCore
import Foundation

public enum EngineMode: String, CaseIterable, Identifiable, Sendable {
    case lowMemory = "lowMemory"
    case alwaysResident = "alwaysResident"

    public var id: String { rawValue }

    public func title(_ l: L10n) -> String {
        switch self {
        case .lowMemory: return l.t("省メモリモード（既定）", "Low Memory (default)")
        case .alwaysResident: return l.t("常駐モード", "Always Resident")
        }
    }

    public func subtitle(_ l: L10n) -> String {
        switch self {
        case .lowMemory:
            return l.t(
                "メインウィンドウを閉じて一定時間後にエンジンを自動休止します",
                "Puts the engine to sleep some time after the main window is closed")
        case .alwaysResident:
            return l.t(
                "エンジンを常に待機させ、フック取り込みを最速化します",
                "Keeps the engine running, so that the hooks' requests are recorded soonest")
        }
    }
}

public enum EngineState: Equatable, Sendable {
    case sleeping
    case starting
    case running(DaemonEndpoint)
    case failed(EngineSupervisorError)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    public func label(_ l: L10n) -> String {
        switch self {
        case .sleeping: return l.t("休止中 (省メモリ)", "Sleeping (low memory)")
        case .starting: return l.t("起動中…", "Starting…")
        case .running(let ep): return l.t("稼働中 (port \(ep.port))", "Running (port \(ep.port))")
        case .failed(let error): return l.t("エラー: ", "Error: ") + error.text(l)
        }
    }
}

public enum EngineSupervisorError: Error, LocalizedError, Equatable, Sendable {
    case runtimeMissing
    case handshakeFailed(String)
    case terminatedEarly
    case other(String)

    public init(_ error: Error) {
        self = error as? EngineSupervisorError ?? .other(error.localizedDescription)
    }

    public var errorDescription: String? { text(L10n(language: .en)) }

    public func text(_ l: L10n) -> String {
        switch self {
        case .runtimeMissing:
            return l.t("Java 17 以降または ccrec-engine.jar が見つかりません。", "Java 17 or later, or ccrec-engine.jar, was not found.")
        case .handshakeFailed(let detail):
            return l.t("エンジンの起動ハンドシェイクに失敗しました: ", "The engine did not start: ") + detail
        case .terminatedEarly:
            return l.t("エンジンが起動直後に終了しました。", "The engine ended right after it started.")
        case .other(let detail):
            return detail
        }
    }
}

/// Supervises the bundled Java engine `daemon` process: on-demand startup, stdin-EOF lifecycle,
/// low-memory idle sleep (default), or always-resident operation.
public actor EngineSupervisor {
    private let paths: CCRecPaths
    private var process: Process?
    private var stdinPipe: Pipe?
    private var client: EngineClient?
    private var starting: Task<EngineClient, Error>?
    private var state: EngineState = .sleeping
    private var mode: EngineMode = .lowMemory
    private var idleSleepSeconds: TimeInterval = 600
    private var mainWindowVisible: Bool = false
    private var idleTask: Task<Void, Never>?
    private var onStateChange: (@Sendable (EngineState) -> Void)?

    public init(paths: CCRecPaths = CCRecPaths()) {
        self.paths = paths
    }

    public func setStateObserver(_ observer: @escaping @Sendable (EngineState) -> Void) {
        self.onStateChange = observer
        observer(state)
    }

    public func currentState() -> EngineState {
        state
    }

    public func configure(mode: EngineMode, idleMinutes: Int) {
        self.mode = mode
        self.idleSleepSeconds = TimeInterval(max(1, idleMinutes) * 60)
        if mode == .alwaysResident {
            idleTask?.cancel()
            idleTask = nil
        } else if !mainWindowVisible && state.isRunning {
            scheduleIdleSleep()
        }
    }

    public func setMainWindowVisible(_ visible: Bool) {
        mainWindowVisible = visible
        if visible {
            idleTask?.cancel()
            idleTask = nil
        } else if mode == .lowMemory && state.isRunning {
            scheduleIdleSleep()
        }
    }

    /// Returns a live `EngineClient`, starting the daemon process on demand if currently sleeping.
    public func ensureClient() async throws -> EngineClient {
        if let client, let process, process.isRunning {
            return client
        }
        return try await start()
    }

    public func start() async throws -> EngineClient {
        idleTask?.cancel()
        idleTask = nil
        if let client, let process, process.isRunning {
            return client
        }
        // The engine takes a while to answer, and others may ask for it meanwhile: they wait for the same one.
        if let starting {
            return try await starting.value
        }
        let task = Task { try await launch() }
        starting = task
        defer { starting = nil }
        return try await task.value
    }

    private func launch() async throws -> EngineClient {
        updateState(.starting)
        try paths.ensureHome()

        guard let runtime = EngineLocator.resolve() else {
            updateState(.failed(.runtimeMissing))
            throw EngineSupervisorError.runtimeMissing
        }

        let identity = IdentityResolver.resolve(paths: paths)
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.7.0"
        let info: [String: Any] = [
            "version": appVersion,
            "hooksInstalled": HookInstaller.hooksInstalled(in: paths.userSettingsFile),
            "settingsPath": paths.userSettingsFile.path,
        ]
        let infoData = try JSONSerialization.data(withJSONObject: info)
        let infoJSON = String(data: infoData, encoding: .utf8) ?? "{}"

        let proc = Process()
        proc.executableURL = runtime.javaExecutable
        proc.arguments = runtime.javaArguments(home: paths.home, engineArgs: ["daemon"], daemonSizing: true)
        var env = ProcessInfo.processInfo.environment
        env["CCREC_IDENTITY_JSON"] = identity.jsonString()
        env["CCREC_UI_INFO"] = infoJSON
        proc.environment = env

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            // The engine reads files in the projects, and those in iCloud Drive may not be on this
            // Mac. Reading one would download it and wait, for minutes or without end; with this
            // policy, which a new process takes over from its parent, the read fails at once.
            let policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS)
            setiopolicy_np(
                IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
            defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, policy) }
            try proc.run()
        } catch {
            updateState(.failed(EngineSupervisorError(error)))
            throw error
        }

        // Read the single JSON handshake line emitted on stdout once the server is bound.
        let endpoint: DaemonEndpoint
        do {
            endpoint = try await readHandshake(from: outPipe.fileHandleForReading, stderr: errPipe.fileHandleForReading)
        } catch {
            try? inPipe.fileHandleForWriting.close()
            if proc.isRunning { proc.terminate() }
            updateState(.failed(EngineSupervisorError(error)))
            throw error
        }

        self.process = proc
        self.stdinPipe = inPipe
        let newClient = EngineClient(endpoint: endpoint)
        self.client = newClient
        updateState(.running(endpoint))

        // Drain stdout/stderr asynchronously so buffers never block the daemon.
        outPipe.fileHandleForReading.readabilityHandler = { handle in _ = handle.availableData }
        errPipe.fileHandleForReading.readabilityHandler = { handle in _ = handle.availableData }

        proc.terminationHandler = { [weak self] _ in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            Task { await self?.handleProcessExit(terminatedProcess: proc) }
        }

        if mode == .lowMemory && !mainWindowVisible {
            scheduleIdleSleep()
        }
        return newClient
    }

    public func stop() {
        idleTask?.cancel()
        idleTask = nil
        if let pipe = stdinPipe {
            try? pipe.fileHandleForWriting.close()
        }
        stdinPipe = nil
        if let proc = process, proc.isRunning {
            proc.terminate()
        }
        process = nil
        client = nil
        updateState(.sleeping)
    }

    private func handleProcessExit(terminatedProcess: Process) {
        guard process === terminatedProcess else { return }
        process = nil
        stdinPipe = nil
        client = nil
        if case .running = state {
            updateState(.sleeping)
        }
    }

    private func scheduleIdleSleep() {
        idleTask?.cancel()
        let delay = idleSleepSeconds
        idleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.sleepIfIdle()
        }
    }

    private func sleepIfIdle() {
        guard mode == .lowMemory, !mainWindowVisible else { return }
        stop()
    }

    private func updateState(_ newState: EngineState) {
        state = newState
        onStateChange?(newState)
    }

    private func readHandshake(from stdout: FileHandle, stderr: FileHandle) async throws -> DaemonEndpoint {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var buffer = Data()
                let newline: UInt8 = 0x0A
                while true {
                    let chunk = stdout.availableData
                    if chunk.isEmpty {
                        let errText = String(data: stderr.readDataToEndOfFile(), encoding: .utf8) ?? ""
                        continuation.resume(throwing: EngineSupervisorError.handshakeFailed(errText.isEmpty ? "EOF before handshake" : errText))
                        return
                    }
                    buffer.append(chunk)
                    if let idx = buffer.firstIndex(of: newline) {
                        let lineData = buffer.prefix(upTo: idx)
                        do {
                            let endpoint = try JSONDecoder().decode(DaemonEndpoint.self, from: lineData)
                            continuation.resume(returning: endpoint)
                        } catch {
                            let raw = String(data: lineData, encoding: .utf8) ?? ""
                            continuation.resume(throwing: EngineSupervisorError.handshakeFailed("\(error.localizedDescription) (\(raw))"))
                        }
                        return
                    }
                }
            }
        }
    }
}
