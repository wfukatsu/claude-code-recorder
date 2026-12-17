import AppKit
import CCRecCore
import Foundation
import Observation
import ServiceManagement
import SwiftUI

enum SidebarSection: String, CaseIterable, Identifiable {
    case sessions
    case usage
    case network
    case coach
    case purge
    case status
    // Last, so that the shortcuts of the others, which follow this order, stay as they are.
    case extensions
    case optimizer

    var id: String { rawValue }

    func title(_ l: L10n) -> String {
        switch self {
        case .sessions: return l.t("セッション", "Sessions")
        case .usage: return l.t("使用量", "Usage")
        case .network: return l.t("外部通信", "Network")
        case .coach: return l.t("振り返り", "Prompt Coach")
        case .purge: return l.t("DB パージ", "Database Purge")
        case .status: return l.t("状態・診断", "Status")
        case .extensions: return l.t("拡張機能", "Extensions")
        case .optimizer: return l.t("設定の最適化", "Setup Optimizer")
        }
    }

    var systemImage: String {
        switch self {
        case .sessions: return "bubble.left.and.text.bubble.right"
        case .usage: return "chart.bar.xaxis"
        case .network: return "network"
        case .coach: return "sparkles"
        case .purge: return "cylinder.split.1x2"
        case .status: return "stethoscope"
        case .extensions: return "puzzlepiece.extension"
        case .optimizer: return "slider.horizontal.3"
        }
    }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    func title(_ l: L10n) -> String {
        switch self {
        case .system: return l.t("システム", "System")
        case .light: return l.t("ライト", "Light")
        case .dark: return l.t("ダーク", "Dark")
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum PeriodFilter: Int, CaseIterable, Identifiable {
    case days7 = 7
    case days30 = 30
    case days90 = 90
    case all = 0

    var id: Int { rawValue }

    func label(_ l: L10n) -> String {
        switch self {
        case .days7: return l.t("直近 7 日", "Last 7 days")
        case .days30: return l.t("直近 30 日", "Last 30 days")
        case .days90: return l.t("直近 90 日", "Last 90 days")
        case .all: return l.t("すべて", "All time")
        }
    }
}

enum SessionDetailTab: String, CaseIterable, Identifiable {
    case conversation
    case network
    case usage
    case tools
    case details

    var id: String { rawValue }

    func title(_ l: L10n) -> String {
        switch self {
        case .conversation: return l.t("やりとり", "Conversation")
        case .network: return l.t("外部通信", "Network")
        case .usage: return l.t("使用量", "Usage")
        case .tools: return l.t("ツール", "Tools")
        case .details: return l.t("付帯情報", "Details")
        }
    }
}

enum RecordGroup: String, CaseIterable, Identifiable {
    case prompts
    case responses
    case tools
    case thinking
    case context
    case system

    var id: String { rawValue }

    func label(_ l: L10n) -> String {
        switch self {
        case .prompts: return l.t("プロンプト", "Prompts")
        case .responses: return l.t("応答", "Responses")
        case .tools: return l.t("ツール", "Tools")
        case .thinking: return "thinking"
        case .context: return l.t("コンテキスト", "Context")
        case .system: return l.t("system など", "System")
        }
    }

    var kinds: [String] {
        switch self {
        case .prompts: return ["user_prompt", "user_meta"]
        case .responses: return ["assistant_text"]
        case .tools: return ["tool_use", "tool_result", "mcp_meta"]
        case .thinking: return ["thinking"]
        case .context: return ["context", "system_prompt", "tool_definitions"]
        case .system: return ["system", "cost", "pr_link", "unknown"]
        }
    }
}

enum SettingsTab: String, Hashable, CaseIterable, Identifiable {
    case general
    case apiKeys
    case recording
    case hooks
    case database
    case data

    var id: String { rawValue }
}

@MainActor
@Observable
final class AppStore {
    let paths = CCRecPaths()
    let supervisor: EngineSupervisor
    private let secretStore: any SecretStore = KeychainSecretStore()

    // MARK: - Persisted Settings
    var engineMode: EngineMode {
        didSet {
            UserDefaults.standard.set(engineMode.rawValue, forKey: "engineMode")
            Task { await supervisor.configure(mode: engineMode, idleMinutes: idleSleepMinutes) }
            if engineMode == .alwaysResident {
                Task { _ = try? await supervisor.ensureClient() }
            }
        }
    }

    var idleSleepMinutes: Int {
        didSet {
            UserDefaults.standard.set(idleSleepMinutes, forKey: "idleSleepMinutes")
            Task { await supervisor.configure(mode: engineMode, idleMinutes: idleSleepMinutes) }
        }
    }

    var language: AppLanguage {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: "appLanguage") }
    }

    var appearance: AppAppearance {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: "appAppearance") }
    }

    var biometricLockEnabled: Bool {
        didSet {
            UserDefaults.standard.set(biometricLockEnabled, forKey: "biometricLockEnabled")
            if !biometricLockEnabled { isLocked = false }
        }
    }

    var hasCompletedOnboarding: Bool {
        didSet { UserDefaults.standard.set(hasCompletedOnboarding, forKey: "hasCompletedOnboarding") }
    }

    var analysisModel: String {
        didSet { UserDefaults.standard.set(analysisModel, forKey: "analysisModel") }
    }

    var coachExecutionMode: CoachExecutionMode {
        didSet { UserDefaults.standard.set(coachExecutionMode.rawValue, forKey: "coachExecutionMode") }
    }

    var claudeCLIPath: String {
        didSet {
            UserDefaults.standard.set(claudeCLIPath, forKey: "claudeCLIPath")
            refreshClaudeCLIStatus()
        }
    }

    var claudeCLIPassModel: Bool {
        didSet { UserDefaults.standard.set(claudeCLIPassModel, forKey: "claudeCLIPassModel") }
    }

    var selectedSettingsTab: SettingsTab = .general
    var anthropicAPIKeyMasked: String?
    var hasAnthropicAPIKey: Bool { anthropicAPIKeyMasked != nil }
    var resolvedClaudeCLIURL: URL?

    enum ResolvedCoachBackend: Equatable {
        case anthropicAPI
        case claudeCLI(URL)
        case unavailable
    }

    var effectiveCoachBackend: ResolvedCoachBackend {
        switch coachExecutionMode {
        case .auto:
            if hasAnthropicAPIKey { return .anthropicAPI }
            if let cli = resolvedClaudeCLIURL { return .claudeCLI(cli) }
            return .unavailable
        case .anthropicAPI:
            return hasAnthropicAPIKey ? .anthropicAPI : .unavailable
        case .claudeCLI:
            if let cli = resolvedClaudeCLIURL { return .claudeCLI(cli) }
            return .unavailable
        }
    }

    var l: L10n { L10n(language: language) }

    // MARK: - Menu Bar / Local State (zero JVM wake-up)
    var engineState: EngineState = .sleeping
    var summaryCache: SummaryCacheSnapshot?
    var queueSummary: QueueSummary = .empty
    var isPaused: Bool = false
    var hooksInstalled: Bool = false
    var hookPathMismatch: Bool = false
    var isIngesting: Bool = false
    var errorMessage: String?
    var noticeMessage: String?
    var isLocked: Bool = false
    var showOnboarding: Bool = false
    var focusSearchTrigger: Int = 0
    var focusFindTrigger: Int = 0

    // MARK: - Main Navigation & Accounts
    var selectedSection: SidebarSection = .sessions
    var accounts: [AccountRecord] = []
    var selectedAccountId: String?

    // MARK: - Sessions List & Multi-Select
    var sessions: [SessionItem] = []
    var selectedSessionId: String?
    var multiSelectedSessionIds: Set<String> = []
    var isMultiSelectMode: Bool = false
    var isLoadingSessions: Bool = false
    var searchText: String = ""
    var periodFilter: PeriodFilter = .days30
    var selectedProject: String = ""

    // MARK: - Session Detail (5 Tabs)
    var detailTab: SessionDetailTab = .conversation
    var selectedSummary: SessionDetailSummary?
    var records: [MessageRecordItem] = []
    var recordsTotal: Int = 0
    var isLoadingDetail: Bool = false
    var recordOrder: String = "desc"
    var activeGroups: Set<RecordGroup> = [.prompts, .responses, .tools]
    var selectedAgent: String = ""
    var inSessionSearchText: String = ""
    var fullContents: [String: String] = [:]

    // Session Network Tab
    var sessionNetwork: SessionNetworkResponse?
    var sessionNetworkRecords: [MessageRecordItem] = []
    var selectedNetworkHost: String?
    var activeNetworkCategories: Set<String> = ["web", "shell", "mcp"]

    // Cross-Session Network Audit View
    var crossNetworkDays: Int = 30
    var crossSessionNetwork: CrossSessionNetworkResponse?
    var isLoadingCrossNetwork: Bool = false

    // Skill Usage Breakdown
    var skillUsage: SkillUsageResponse?
    var isLoadingSkillUsage: Bool = false
    var includeInferredSkills: Bool = true

    // Extensions of Claude Code
    var extensionDays: Int = 0
    var extensionQuery = ExtensionListQuery()
    var extensionTab = ExtensionTab.candidates
    /// The groups opened by hand. While the list is filtered every group is open, but for those closed since.
    var openExtensionGroups: Set<String> = []
    var closedExtensionGroups: Set<String> = []
    var extensionList: ExtensionListResponse?
    var extensionListError: String?
    /// nil while the recordings are being read, and when that failed.
    var extensionUsage: ExtensionUsageResponse?
    var extensionUsageError: String?
    var selectedExtensionId: String?
    var extensionDetail: ExtensionDetail?
    var extensionDetailError: String?
    @ObservationIgnored private(set) lazy var extensionManager = ExtensionManager(store: self)
    /// Account and period of the answers above; an answer to an earlier question is dropped.
    private var extensionsAskedFor: ExtensionQuestion?

    private struct ExtensionQuestion: Equatable {
        let account: String?
        let days: Int
        let number: Int
    }

    // Prompt Coach View
    var coachReports: [PromptCoachReport] = []
    var coachRuns: [PromptCoachRun] = []
    var selectedCoachReportId: String?
    var coachPresetSessionId: String?
    var isRunningCoach: Bool = false
    var coachProgressMessage: String = ""
    var lastCoachRunResult: PromptCoachRunResult?
    private var coachTask: Task<Void, Never>?

    // Setup Optimizer View
    var optimizerReports: [PromptCoachReport] = []
    var selectedOptimizerReportId: String?
    var isRunningOptimizer = false
    var optimizerProgressMessage = ""
    private var optimizerTask: Task<Void, Never>?

    // Status & Config & Maintenance
    var statusResponse: StatusResponse?
    var recorderConfig: RecorderConfig = RecorderConfig()
    var cliInstallStatus: SystemTools.CLIInstallStatus = .init(installedPath: nil, targetPath: nil, pointsToCurrentCLI: false)
    var databaseSummary: SystemTools.DatabaseSummary?
    var discoveredTranscriptCount: Int = 0

    private var menuBarPollTask: Task<Void, Never>?
    private var sseTask: Task<Void, Never>?

    init() {
        let ud = UserDefaults.standard
        let savedMode = ud.string(forKey: "engineMode").flatMap(EngineMode.init(rawValue:)) ?? .lowMemory
        let savedIdle = ud.integer(forKey: "idleSleepMinutes")
        let savedLang = ud.string(forKey: "appLanguage").flatMap(AppLanguage.init(rawValue:)) ?? .system
        let savedAppearance = ud.string(forKey: "appAppearance").flatMap(AppAppearance.init(rawValue:)) ?? .system
        let savedLock = ud.bool(forKey: "biometricLockEnabled")
        let savedOnboard = ud.bool(forKey: "hasCompletedOnboarding")
        let savedModel = ud.string(forKey: "analysisModel")
        let savedCoachMode = ud.string(forKey: "coachExecutionMode").flatMap(CoachExecutionMode.init(rawValue:)) ?? .auto
        let savedClaudePath = ud.string(forKey: "claudeCLIPath") ?? ""
        let savedPassModel = ud.bool(forKey: "claudeCLIPassModel")

        self.engineMode = savedMode
        self.idleSleepMinutes = savedIdle > 0 ? savedIdle : 10
        self.language = savedLang
        self.appearance = savedAppearance
        self.biometricLockEnabled = savedLock
        self.isLocked = savedLock
        self.hasCompletedOnboarding = savedOnboard
        self.analysisModel = (savedModel?.isEmpty == false ? savedModel! : AnthropicAPIKey.defaultModels[0])
        self.coachExecutionMode = savedCoachMode
        self.claudeCLIPath = savedClaudePath
        self.claudeCLIPassModel = savedPassModel
        self.supervisor = EngineSupervisor(paths: paths)

        refreshAPIKeyStatus()
        refreshClaudeCLIStatus()

        refreshLocalIndicators()
        if !savedOnboard && !hooksInstalled {
            self.showOnboarding = true
        }

        let supervisor = self.supervisor
        let initialIdle = self.idleSleepMinutes
        Task { [weak self] in
            await supervisor.configure(mode: savedMode, idleMinutes: initialIdle)
            await supervisor.setStateObserver { [weak self] newState in
                Task { @MainActor in
                    self?.handleEngineStateChange(newState)
                }
            }
            if savedMode == .alwaysResident {
                _ = try? await supervisor.ensureClient()
            }
        }
        startMenuBarPolling()
    }

    var hasAlert: Bool {
        if !hooksInstalled { return true }
        if queueSummary.unreadable > 0 { return true }
        if queueSummary.waiting > 0, let oldest = queueSummary.oldestWaiting {
            return Date().timeIntervalSince(oldest) > SpoolQueue.stuckThresholdSeconds
        }
        if case .failed = engineState { return true }
        return false
    }

    var availableProjects: [String] {
        Set(sessions.map(\.projectName)).sorted()
    }

    /// Full project paths recorded across loaded sessions (for exact database purge filtering).
    var availableProjectPaths: [String] {
        var paths = Set<String>()
        for s in sessions {
            if let p = s.projectPath, !p.isEmpty {
                paths.insert(p)
            } else {
                paths.insert("(no project)")
            }
        }
        return paths.sorted()
    }

    var filteredSessions: [SessionItem] {
        let cutoff: Date? = periodFilter == .all
            ? nil
            : Calendar.current.date(byAdding: .day, value: -periodFilter.rawValue, to: Date())
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return sessions.filter { session in
            if let cutoff, session.lastActivityDate < cutoff { return false }
            if !selectedProject.isEmpty && session.projectName != selectedProject { return false }
            if !query.isEmpty {
                let haystack = "\(session.displayTitle) \(session.projectName) \(session.gitBranch ?? "") \(session.model ?? "")".lowercased()
                if !haystack.contains(query) { return false }
            }
            return true
        }
    }

    var filteredRecords: [MessageRecordItem] {
        let q = inSessionSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return records }
        return records.filter { rec in
            let body = (rec.contentHash.flatMap { fullContents[$0] } ?? rec.text).lowercased()
            let tool = (rec.toolName ?? "").lowercased()
            return body.contains(q) || tool.contains(q) || rec.kind.lowercased().contains(q)
        }
    }

    /// What to tell the user of an error, in the language of the app where the error knows it.
    func message(for error: Error) -> String {
        switch error {
        case let error as EngineSupervisorError: return error.text(l)
        case let error as PromptCoachError: return error.text(l)
        default: return error.localizedDescription
        }
    }

    // MARK: - Local Refresh (Zero JVM Wake)

    func refreshLocalIndicators() {
        isPaused = paths.isPaused
        hooksInstalled = HookInstaller.hooksInstalled(in: paths.userSettingsFile)
        if let installedCmd = HookInstaller.installedHookCommand(in: paths.userSettingsFile) {
            let expectedCmd = HookInstaller.defaultHookCommand(cliExecutable: resolveCLIExecutableURL())
            hookPathMismatch = hooksInstalled && installedCmd != expectedCmd && installedCmd.contains(".app/Contents/")
        } else {
            hookPathMismatch = false
        }
        queueSummary = SpoolQueue.status(paths: paths)
        summaryCache = SummaryCacheSnapshot.load(from: paths)
        cliInstallStatus = SystemTools.cliStatus(currentCLI: resolveCLIExecutableURL())
        databaseSummary = SystemTools.readDatabaseSummary(paths: paths)
        discoveredTranscriptCount = SystemTools.countClaudeTranscripts(paths: paths)

        // Alert notification if stuck > 10m
        if queueSummary.waiting > 0, let oldest = queueSummary.oldestWaiting,
           Date().timeIntervalSince(oldest) > SpoolQueue.stuckThresholdSeconds
        {
            NotificationManager.shared.notifyAlertIfNeeded(
                key: "stuck-queue",
                title: l.t("CCRec: 未記録のセッションがあります", "CCRec: Unrecorded sessions waiting"),
                body: l.t("\(queueSummary.waiting) 件のセッションが 10 分以上記録されていません。", "\(queueSummary.waiting) session(s) waiting for over 10 minutes.")
            )
        }
    }

    func refreshPromptCoach() {
        coachReports = PromptCoachStore.loadReports(paths: paths)
        coachRuns = PromptCoachStore.loadRuns(paths: paths)
        if selectedCoachReportId == nil {
            selectedCoachReportId = coachReports.first?.id
        }
    }

    func openCoachForSession(_ sessionId: String) {
        coachPresetSessionId = sessionId
        selectedSection = .coach
    }

    func cancelPromptCoach() {
        coachTask?.cancel()
        coachTask = nil
        isRunningCoach = false
        coachProgressMessage = ""
    }

    func refreshClaudeCLIStatus() {
        resolvedClaudeCLIURL = ClaudeCLILocator.findExecutable(customPath: claudeCLIPath.isEmpty ? nil : claudeCLIPath)
    }

    /// The way to a model that the settings give, with the API key when it needs one. Without any, it
    /// says what is missing and returns nil.
    private func readyCoachBackend() -> (backend: ResolvedCoachBackend, apiKey: String?)? {
        refreshAPIKeyStatus()
        refreshClaudeCLIStatus()

        let backend = effectiveCoachBackend
        let apiKey = loadAnthropicAPIKey()
        switch backend {
        case .anthropicAPI:
            if apiKey == nil || apiKey?.isEmpty == true {
                errorMessage = l.t(
                    "Anthropic API キーが未設定です。設定画面の「API キー」タブで登録してください。",
                    "Anthropic API key is not configured. Open Settings → API Keys to add one."
                )
                return nil
            }
        case .claudeCLI:
            break
        case .unavailable:
            if coachExecutionMode == .claudeCLI {
                errorMessage = l.t(
                    "claude コマンドが見つかりません。設定画面の「API キー」タブで claude のパスを指定してください。",
                    "claude CLI not found. Set its path in Settings → API Keys."
                )
            } else if coachExecutionMode == .anthropicAPI {
                errorMessage = l.t(
                    "Anthropic API キーが未設定です。設定画面の「API キー」タブで登録してください。",
                    "Anthropic API key is not configured. Open Settings → API Keys to add one."
                )
            } else {
                errorMessage = l.t(
                    "Anthropic API キーも claude コマンドも見つかりません。設定画面の「API キー」タブでいずれかを設定してください。",
                    "Neither an Anthropic API key nor claude CLI is available. Configure one in Settings → API Keys."
                )
            }
            return nil
        }
        return (backend, apiKey)
    }

    func runPromptCoach(targetKind: String, sessionId: String?, days: Int?, sinceLastReview: Bool) {
        guard !isRunningCoach, let (backend, apiKey) = readyCoachBackend() else { return }

        let effectiveSessionId = targetKind == "session" ? sessionId : nil
        let sinceISO: String? = sinceLastReview
            ? PromptCoachRunner.lastRunUntil(paths: paths, targetKind: targetKind, sessionId: effectiveSessionId)
            : nil
        let effectiveDays: Int? = sinceISO != nil ? nil : days
        let model = analysisModel
        let passModelToCLI = claudeCLIPassModel
        let langCode = language.effectiveCode
        let accountId = selectedAccountId

        isRunningCoach = true
        errorMessage = nil
        lastCoachRunResult = nil
        coachProgressMessage = l.t("1/3 セッションを分析中…", "1/3 Analyzing recorded sessions…")

        coachTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isRunningCoach = false
                self.coachProgressMessage = ""
                self.coachTask = nil
            }
            do {
                let client = try await self.supervisor.ensureClient()
                let req = CoachAnalyzeRequest(
                    targetKind: targetKind,
                    sessionId: effectiveSessionId,
                    accountId: accountId,
                    days: effectiveDays,
                    since: sinceISO,
                    limit: 50
                )
                let analysisData = try await client.coachAnalyzeRaw(req)
                if Task.isCancelled { return }

                let result: PromptCoachRunResult
                switch backend {
                case .anthropicAPI:
                    self.coachProgressMessage = self.l.t(
                        "2/3 \(model) (API) でレポートを生成中…",
                        "2/3 Generating review via API (\(model))…"
                    )
                    result = try await PromptCoachRunner.generateAndSave(
                        analysisData: analysisData,
                        paths: self.paths,
                        apiKey: apiKey ?? "",
                        model: model,
                        languageCode: langCode
                    )
                case .claudeCLI(let cliURL):
                    let cliModel = passModelToCLI ? model : nil
                    self.coachProgressMessage = self.l.t(
                        "2/3 claude -p でレポートを生成中…",
                        "2/3 Generating review via claude -p…"
                    )
                    result = try await PromptCoachRunner.generateAndSaveViaClaudeCLI(
                        analysisData: analysisData,
                        paths: self.paths,
                        claudeExecutable: cliURL,
                        model: cliModel,
                        languageCode: langCode
                    )
                case .unavailable:
                    throw PromptCoachError.missingAPIKey
                }
                if Task.isCancelled { return }

                self.coachProgressMessage = self.l.t("3/3 レポートと履歴を保存しました", "3/3 Saved report & history")
                self.lastCoachRunResult = result
                self.refreshPromptCoach()
                self.selectedCoachReportId = result.report.id
                let tokenInfo = (result.inputTokens + result.outputTokens) > 0
                    ? " / \(Formatters.tokens(Int64(result.inputTokens + result.outputTokens))) tokens"
                    : ""
                self.noticeMessage = self.l.t(
                    "振り返りレポートを作成しました（\(result.backend) · 指摘 \(result.findingsCount) 件\(tokenInfo)）。",
                    "Prompt review created (\(result.backend) · \(result.findingsCount) findings\(tokenInfo))."
                )
            } catch is CancellationError {
                self.noticeMessage = self.l.t("振り返りをキャンセルしました。", "Prompt review cancelled.")
            } catch {
                self.errorMessage = message(for: error)
            }
        }
    }

    // MARK: - Setup Optimizer

    func refreshOptimizerReports() {
        optimizerReports = SetupOptimizerStore.loadReports(paths: paths)
        if !optimizerReports.contains(where: { $0.id == selectedOptimizerReportId }) {
            selectedOptimizerReportId = optimizerReports.first?.id
        }
    }

    func deleteOptimizerReport(_ report: PromptCoachReport) {
        do {
            try SetupOptimizerStore.deleteReport(report, paths: paths)
        } catch {
            errorMessage = message(for: error)
        }
        refreshOptimizerReports()
    }

    func saveOptimizerDraft(_ draft: OptimizeDraft, to file: URL) {
        do {
            try draft.save(to: file)
            noticeMessage = l.t("\(file.path) に保存しました。", "Saved to \(file.path).")
        } catch {
            errorMessage = message(for: error)
        }
    }

    func cancelOptimizer() {
        optimizerTask?.cancel()
    }

    /// What a draft is written with, or nil with the reason in `errorMessage`.
    func optimizerBackend() -> SetupOptimizerRunner.Backend? {
        guard let (resolved, apiKey) = readyCoachBackend() else { return nil }
        switch resolved {
        case .anthropicAPI: return .anthropicAPI(key: apiKey ?? "", model: analysisModel)
        case .claudeCLI(let url): return .claudeCLI(url, model: claudeCLIPassModel ? analysisModel : nil)
        case .unavailable: return nil
        }
    }

    func analyzeSetup(_ request: OptimizeAnalyzeRequest) async throws -> Data {
        try await supervisor.ensureClient().optimizeAnalyzeRaw(request)
    }

    func runOptimizer(target: OptimizeTarget, category: OptimizeCategory, days: Int?, sinceLast: Bool) {
        guard !isRunningOptimizer, let backend = optimizerBackend() else { return }
        let request = OptimizeAnalyzeRequest(
            target: target, accountId: selectedAccountId, days: days, since: sinceLast ? "last" : nil, category: category)
        isRunningOptimizer = true
        errorMessage = nil
        optimizerProgressMessage = l.t("1/2 記録と設定を照合中…", "1/2 Comparing recordings with the setup…")
        optimizerTask = Task {
            defer {
                isRunningOptimizer = false
                optimizerProgressMessage = ""
                optimizerTask = nil
            }
            do {
                let analysis = try await supervisor.ensureClient().optimizeAnalyzeRaw(request)
                try Task.checkCancellation()
                optimizerProgressMessage = l.t("2/2 提案と下書きを作成中…", "2/2 Writing proposals and drafts…")
                let result = try await SetupOptimizerRunner.run(
                    analysisData: analysis, target: target, paths: paths, backend: backend, languageCode: language.effectiveCode)
                refreshOptimizerReports()
                selectedOptimizerReportId = result.report.id
                let drafts = OptimizeDraft.all(in: result.report.markdown).count
                noticeMessage = l.t(
                    "レポートを作成しました（\(result.backend) · 下書き \(drafts) 件）。",
                    "Report created (\(result.backend) · drafts: \(drafts)).")
            } catch {
                if Task.isCancelled {
                    noticeMessage = l.t("中止しました。", "Cancelled.")
                } else {
                    errorMessage = message(for: error)
                }
            }
        }
    }

    // MARK: - Window Lifecycle & Biometrics

    func mainWindowAppeared() {
        NotificationManager.shared.requestAuthorizationIfAvailable()
        if biometricLockEnabled && isLocked {
            Task { await unlockWithBiometrics() }
        }
        Task {
            await supervisor.setMainWindowVisible(true)
            await loadInitialData()
        }
    }

    func mainWindowDisappeared() {
        if biometricLockEnabled {
            isLocked = true
        }
        Task {
            await supervisor.setMainWindowVisible(false)
        }
    }

    func unlockWithBiometrics() async {
        let ok = await BiometricLock.authenticate(
            reason: l.t("CCRec の記録を閲覧するために認証してください", "Authenticate to view CCRec recordings")
        )
        if ok {
            isLocked = false
        }
    }

    // MARK: - Engine State & SSE Live Subscription

    private func handleEngineStateChange(_ newState: EngineState) {
        engineState = newState
        switch newState {
        case .running:
            startSSESubscription()
        case .sleeping, .starting:
            sseTask?.cancel()
            sseTask = nil
        case .failed(let error):
            sseTask?.cancel()
            sseTask = nil
            NotificationManager.shared.notifyAlertIfNeeded(
                key: "engine-error",
                title: l.t("CCRec: エンジンエラー", "CCRec: Engine Error"),
                body: error.text(l)
            )
        }
    }

    private func startSSESubscription() {
        sseTask?.cancel()
        sseTask = Task { [weak self] in
            guard let self else { return }
            guard let client = try? await supervisor.ensureClient() else { return }
            do {
                for try await event in client.eventsStream() {
                    if Task.isCancelled { break }
                    await handleDaemonEvent(event)
                }
            } catch {
                // Stream ends cleanly when engine sleeps or restarts.
            }
        }
    }

    private func handleDaemonEvent(_ event: DaemonEvent) async {
        refreshLocalIndicators()
        switch event.type {
        case "ingest_started":
            isIngesting = true
        case "ingest_finished":
            isIngesting = false
        case "session_updated", "session_deleted":
            await loadSessions()
            if selectedSection == .network {
                await loadCrossSessionNetwork()
            } else if selectedSection == .status {
                await loadStatus()
            }
        case "config_updated":
            await loadConfig()
        default:
            break
        }
    }

    // MARK: - Anthropic API Key (Keychain)

    func refreshAPIKeyStatus() {
        do {
            if let key = try secretStore.load(account: AnthropicAPIKey.keychainAccount), !key.isEmpty {
                anthropicAPIKeyMasked = AnthropicAPIKey.masked(key)
            } else {
                anthropicAPIKeyMasked = nil
            }
        } catch {
            anthropicAPIKeyMasked = nil
        }
    }

    func loadAnthropicAPIKey() -> String? {
        try? secretStore.load(account: AnthropicAPIKey.keychainAccount)
    }

    @discardableResult
    func saveAnthropicAPIKey(_ rawKey: String) -> Bool {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = l.t("API キーを入力してください。", "Please enter an API key.")
            return false
        }
        do {
            try secretStore.save(trimmed, account: AnthropicAPIKey.keychainAccount)
            anthropicAPIKeyMasked = AnthropicAPIKey.masked(trimmed)
            noticeMessage = l.t("Anthropic API キーをキーチェーンに保存しました。", "Saved Anthropic API key to Keychain.")
            errorMessage = nil
            return true
        } catch {
            errorMessage = message(for: error)
            return false
        }
    }

    func deleteAnthropicAPIKey() {
        do {
            try secretStore.delete(account: AnthropicAPIKey.keychainAccount)
            anthropicAPIKeyMasked = nil
            noticeMessage = l.t("Anthropic API キーを削除しました。", "Removed Anthropic API key from Keychain.")
            errorMessage = nil
        } catch {
            errorMessage = message(for: error)
        }
    }

    func verifyAnthropicAPIKey(_ candidate: String? = nil) async -> AnthropicAPIKey.VerifyResult {
        let keyToTest: String?
        if let candidate {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            keyToTest = trimmed.isEmpty ? loadAnthropicAPIKey() : trimmed
        } else {
            keyToTest = loadAnthropicAPIKey()
        }
        guard let keyToTest, !keyToTest.isEmpty else {
            return .unauthorized
        }
        return await AnthropicAPIKey.verify(apiKey: keyToTest)
    }

    // MARK: - Actions: Recording, Hooks, CLI, Launch at Login

    func togglePause() {
        do {
            try paths.setPaused(!isPaused)
            refreshLocalIndicators()
        } catch {
            errorMessage = message(for: error)
        }
    }

    func installHooks() {
        do {
            try paths.ensureHome()
            let cliURL = resolveCLIExecutableURL()
            try HookInstaller.install(in: paths.userSettingsFile, command: HookInstaller.defaultHookCommand(cliExecutable: cliURL))
            refreshLocalIndicators()
            noticeMessage = l.t("Claude Code フックを設定しました。", "Claude Code hooks installed.")
            errorMessage = nil
        } catch {
            errorMessage = message(for: error)
        }
    }

    func uninstallHooks() {
        do {
            try HookInstaller.uninstall(from: paths.userSettingsFile)
            refreshLocalIndicators()
            noticeMessage = l.t("Claude Code フックを解除しました。", "Claude Code hooks removed.")
            errorMessage = nil
        } catch {
            errorMessage = message(for: error)
        }
    }

    func installCLISymlink() {
        do {
            let dest = try SystemTools.installCLISymlink(to: resolveCLIExecutableURL())
            refreshLocalIndicators()
            noticeMessage = l.t("CLI を \(dest.path) に設置しました。", "Installed CLI symlink at \(dest.path).")
            errorMessage = nil
        } catch {
            errorMessage = message(for: error)
        }
    }

    func uninstallCLISymlink() {
        guard let installed = cliInstallStatus.installedPath else { return }
        do {
            try SystemTools.uninstallCLISymlink(at: installed)
            refreshLocalIndicators()
            noticeMessage = l.t("CLI のシンボリックリンクを削除しました。", "Removed CLI symlink.")
        } catch {
            errorMessage = message(for: error)
        }
    }

    var launchAtLoginEnabled: Bool {
        Bundle.main.bundleIdentifier != nil && SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard Bundle.main.bundleIdentifier != nil else {
            errorMessage = l.t("ログイン時起動は .app バンドルとして実行時に設定できます。", "Launch at login requires running from CCRec.app bundle.")
            return
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            errorMessage = message(for: error)
        }
    }

    // MARK: - Actions: Data Loading & Mutations

    func ingestNow() async {
        isIngesting = true
        defer {
            isIngesting = false
            refreshLocalIndicators()
        }
        do {
            let client = try await supervisor.ensureClient()
            let res = try await client.ingest(sessionId: nil)
            errorMessage = nil
            if res.ingested > 0 {
                noticeMessage = l.t("\(res.ingested) 件のセッションを取り込みました。", "Ingested \(res.ingested) session(s).")
            }
            await loadSessions()
            if selectedSection == .status { await loadStatus() }
        } catch {
            errorMessage = message(for: error)
        }
    }

    func loadInitialData() async {
        refreshLocalIndicators()
        refreshPromptCoach()
        do {
            let client = try await supervisor.ensureClient()
            let response = try await client.accounts()
            accounts = response.accounts
            if selectedAccountId == nil {
                selectedAccountId = response.current ?? response.accounts.first?.accountId
            }
            errorMessage = nil
            await loadSessions()
            await loadConfig()
            if selectedSection == .status { await loadStatus() }
            if selectedSection == .network { await loadCrossSessionNetwork() }
        } catch {
            errorMessage = message(for: error)
        }
    }

    func loadSessions() async {
        isLoadingSessions = true
        defer {
            isLoadingSessions = false
            refreshLocalIndicators()
        }
        do {
            let client = try await supervisor.ensureClient()
            sessions = try await client.sessions(account: selectedAccountId, limit: 500)
            // Drop stale selections not present in filtered list
            let visibleIds = Set(filteredSessions.map(\.sessionId))
            multiSelectedSessionIds = multiSelectedSessionIds.intersection(visibleIds)
            if selectedSessionId == nil {
                selectedSessionId = filteredSessions.first?.sessionId
            }
            if let currentId = selectedSessionId {
                await loadSessionDetail(sessionId: currentId)
            }
            errorMessage = nil
        } catch {
            errorMessage = message(for: error)
        }
    }

    func selectSession(_ sessionId: String) {
        selectedSessionId = sessionId
        selectedAgent = ""
        inSessionSearchText = ""
        selectedNetworkHost = nil
        fullContents = [:]
        Task { await loadSessionDetail(sessionId: sessionId) }
    }

    func loadSessionDetail(sessionId: String) async {
        isLoadingDetail = true
        defer { isLoadingDetail = false }
        do {
            let client = try await supervisor.ensureClient()
            async let summaryTask = client.sessionSummary(sessionId: sessionId)
            let kinds = activeGroups.flatMap(\.kinds)
            async let recordsTask = client.records(
                sessionId: sessionId,
                kinds: kinds.isEmpty ? nil : kinds,
                agent: selectedAgent.isEmpty ? nil : selectedAgent,
                order: recordOrder,
                offset: 0,
                limit: 200
            )
            async let networkTask = client.sessionNetwork(sessionId: sessionId)
            selectedSummary = try await summaryTask
            let page = try await recordsTask
            records = page.records
            recordsTotal = page.total
            sessionNetwork = try await networkTask
            if detailTab == .network {
                await loadSessionNetworkRecords(sessionId: sessionId)
            }
            errorMessage = nil
        } catch {
            errorMessage = message(for: error)
        }
    }

    func loadSessionNetworkRecords(sessionId: String) async {
        do {
            let client = try await supervisor.ensureClient()
            let cats = activeNetworkCategories.isEmpty ? nil : Array(activeNetworkCategories)
            let page = try await client.networkRecords(
                sessionId: sessionId,
                host: selectedNetworkHost,
                categories: cats,
                order: "desc",
                offset: 0,
                limit: 200
            )
            sessionNetworkRecords = page.records
        } catch {
            errorMessage = message(for: error)
        }
    }

    func loadMoreRecords() async {
        guard let sessionId = selectedSessionId, records.count < recordsTotal else { return }
        do {
            let client = try await supervisor.ensureClient()
            let kinds = activeGroups.flatMap(\.kinds)
            let page = try await client.records(
                sessionId: sessionId,
                kinds: kinds.isEmpty ? nil : kinds,
                agent: selectedAgent.isEmpty ? nil : selectedAgent,
                order: recordOrder,
                offset: records.count,
                limit: 200
            )
            records.append(contentsOf: page.records)
            recordsTotal = page.total
        } catch {
            errorMessage = message(for: error)
        }
    }

    func loadFullContent(hash: String) async {
        guard fullContents[hash] == nil else { return }
        do {
            let client = try await supervisor.ensureClient()
            fullContents[hash] = try await client.content(hash: hash)
        } catch {
            errorMessage = message(for: error)
        }
    }

    func loadCrossSessionNetwork() async {
        isLoadingCrossNetwork = true
        defer { isLoadingCrossNetwork = false }
        do {
            let client = try await supervisor.ensureClient()
            crossSessionNetwork = try await client.crossSessionNetwork(account: selectedAccountId, days: crossNetworkDays)
            errorMessage = nil
        } catch {
            errorMessage = message(for: error)
        }
    }

    func loadSkillUsage(days: Int) async {
        isLoadingSkillUsage = true
        defer { isLoadingSkillUsage = false }
        do {
            let client = try await supervisor.ensureClient()
            skillUsage = try await client.usageBySkill(
                account: selectedAccountId,
                days: days,
                includeInferred: includeInferredSkills
            )
            errorMessage = nil
        } catch {
            errorMessage = message(for: error)
        }
    }

    /// Reads the list and the usage, unless the answers for this account and period are there or
    /// on their way. The list comes first; the usage takes longer.
    func loadExtensions(reload: Bool = false) async {
        let before = extensionsAskedFor
        let sameAccount = before != nil && before?.account == selectedAccountId
        if !reload, sameAccount, before?.days == extensionDays { return }
        let question = ExtensionQuestion(
            account: selectedAccountId, days: extensionDays, number: (before?.number ?? 0) + 1)
        extensionsAskedFor = question
        extensionUsage = nil
        extensionUsageError = nil
        if !sameAccount {
            extensionList = nil
            extensionQuery.clear()
            selectExtension(nil)
        }
        if reload || extensionList == nil {
            extensionListError = nil
            do {
                let list = try await supervisor.ensureClient().extensions(account: question.account)
                guard extensionsAskedFor == question else { return }
                extensionList = list
            } catch {
                guard extensionsAskedFor == question else { return }
                extensionList = nil
                extensionListError = message(for: error)
                return
            }
        }
        await loadExtensionUsage(question)
        if reload, extensionsAskedFor == question { selectExtension(selectedExtensionId) }
    }

    func retryExtensionUsage() async {
        guard let question = extensionsAskedFor else { return }
        extensionUsageError = nil
        await loadExtensionUsage(question)
    }

    private func loadExtensionUsage(_ question: ExtensionQuestion) async {
        do {
            let usage = try await supervisor.ensureClient()
                .extensionUsage(account: question.account, days: question.days)
            guard extensionsAskedFor == question, let list = extensionList else { return }
            extensionUsage = usage
            // An item that only the recordings of another period had is gone.
            if let id = selectedExtensionId,
               !ExtensionRow.join(list: list, usage: usage).contains(where: { $0.id == id }) {
                selectExtension(nil)
            }
        } catch {
            guard extensionsAskedFor == question else { return }
            extensionUsageError = message(for: error)
        }
    }

    func selectExtension(_ id: String?) {
        if id != selectedExtensionId || id == nil { extensionDetail = nil }
        extensionDetailError = nil
        selectedExtensionId = id
        let items = (extensionList?.items ?? []) + (extensionUsage?.items ?? [])
        guard let id, items.first(where: { $0.id == id })?.installed == .installed else { return }
        let account = extensionsAskedFor?.account
        Task {
            do {
                let detail = try await supervisor.ensureClient().extensionDetail(id: id, account: account)
                if selectedExtensionId == id { extensionDetail = detail }
            } catch {
                if selectedExtensionId == id { extensionDetailError = message(for: error) }
            }
        }
    }

    /// An engine started since the usage was read does not know the items that came with the usage.
    func retryExtensionDetail() async {
        guard let id = selectedExtensionId else { return }
        if extensionList?.items.contains(where: { $0.id == id }) == true {
            selectExtension(id)
        } else {
            await loadExtensions(reload: true)
        }
    }

    func loadStatus() async {
        refreshLocalIndicators()
        do {
            let client = try await supervisor.ensureClient()
            statusResponse = try await client.status()
            errorMessage = nil
        } catch {
            errorMessage = message(for: error)
        }
    }

    func loadConfig() async {
        do {
            let client = try await supervisor.ensureClient()
            recorderConfig = try await client.getConfig()
        } catch {
            // Non-fatal if engine is sleeping.
        }
    }

    func saveConfig(_ updated: RecorderConfig) async {
        do {
            let client = try await supervisor.ensureClient()
            recorderConfig = try await client.updateConfig(updated)
            noticeMessage = l.t("記録設定を保存しました。", "Recording settings saved.")
            errorMessage = nil
        } catch {
            errorMessage = message(for: error)
        }
    }

    func deleteSessions(_ ids: [String]) async {
        guard !ids.isEmpty else { return }
        do {
            let client = try await supervisor.ensureClient()
            _ = try await client.deleteSessions(Array(ids.prefix(50)))
            if let sel = selectedSessionId, ids.contains(sel) {
                selectedSessionId = nil
                selectedSummary = nil
                records = []
                recordsTotal = 0
            }
            multiSelectedSessionIds.subtract(ids)
            noticeMessage = l.t("\(ids.count) 件のセッションを削除しました。", "Deleted \(ids.count) session(s).")
            await loadSessions()
        } catch {
            errorMessage = message(for: error)
        }
    }

    func deleteSession(_ sessionId: String) async {
        await deleteSessions([sessionId])
    }

    func importPaths(_ rawPaths: [String]) async -> ImportResponse? {
        do {
            let client = try await supervisor.ensureClient()
            let res = try await client.importPaths(rawPaths)
            noticeMessage = l.t(
                "インポート完了: \(res.imported) 件取り込み、\(res.skipped) 件スキップ",
                "Import finished: \(res.imported) imported, \(res.skipped) skipped"
            )
            await loadSessions()
            return res
        } catch {
            errorMessage = message(for: error)
            return nil
        }
    }

    func runVacuum() async -> VacuumResponse? {
        do {
            let client = try await supervisor.ensureClient()
            let res = try await client.vacuum()
            refreshLocalIndicators()
            noticeMessage = l.t(
                "VACUUM 完了（\(Formatters.bytes(res.reclaimedBytes)) 削減）",
                "VACUUM finished (reclaimed \(Formatters.bytes(res.reclaimedBytes)))"
            )
            return res
        } catch {
            errorMessage = message(for: error)
            return nil
        }
    }

    func purgeDatabase(_ request: PurgeRequest) async -> PurgeResponse? {
        do {
            let client = try await supervisor.ensureClient()
            let res = try await client.purgeDatabase(request)
            if !request.dryRun {
                refreshLocalIndicators()
                if let sel = selectedSessionId, res.sessions.contains(where: { $0.sessionId == sel }) {
                    selectedSessionId = nil
                    selectedSummary = nil
                    records = []
                    recordsTotal = 0
                }
                let vacNote = res.vacuumed
                    ? l.t("・VACUUM で \(Formatters.bytes(res.reclaimedBytes)) 解放", " · VACUUM reclaimed \(Formatters.bytes(res.reclaimedBytes))")
                    : ""
                noticeMessage = l.t(
                    "\(res.deletedSessions) 件のセッションをパージしました（レコード \(res.deletedRecords) 件\(vacNote)）。",
                    "Purged \(res.deletedSessions) session(s) (\(res.deletedRecords) records\(vacNote))."
                )
                await loadSessions()
            }
            errorMessage = nil
            return res
        } catch {
            errorMessage = message(for: error)
            return nil
        }
    }

    func exportMarkdown(sessionId: String, title: String, includeTools: Bool = true, includeThinking: Bool = true) async {
        do {
            let client = try await supervisor.ensureClient()
            let markdown = try await client.exportMarkdown(
                sessionId: sessionId,
                lang: language.effectiveCode,
                tools: includeTools,
                thinking: includeThinking
            )
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.plainText]
            let safeName = title.replacingOccurrences(of: "/", with: "-")
            panel.nameFieldStringValue = "\(safeName.prefix(40))_\(sessionId.prefix(8)).md"
            if panel.runModal() == .OK, let url = panel.url {
                try markdown.write(to: url, atomically: true, encoding: .utf8)
                noticeMessage = l.t("Markdown を書き出しました。", "Exported Markdown.")
            }
        } catch {
            errorMessage = message(for: error)
        }
    }

    func resolveCLIExecutableURL() -> URL {
        if let res = Bundle.main.resourceURL {
            let bundled = res.appendingPathComponent("bin/ccrec", isDirectory: false)
            if FileManager.default.isExecutableFile(atPath: bundled.path) {
                return bundled
            }
        }
        if let appExec = Bundle.main.executableURL {
            let sibling = appExec.deletingLastPathComponent().appendingPathComponent("ccrec")
            if FileManager.default.isExecutableFile(atPath: sibling.path) {
                return sibling
            }
        }
        return URL(fileURLWithPath: "/Applications/CCRec.app/Contents/Resources/bin/ccrec")
    }

    private func startMenuBarPolling() {
        menuBarPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                await MainActor.run {
                    self?.refreshLocalIndicators()
                }
            }
        }
    }
}
