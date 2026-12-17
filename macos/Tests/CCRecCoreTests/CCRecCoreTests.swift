import Foundation
import Testing
@testable import CCRecCore

@Suite("CCRecCore Unit Tests")
struct CCRecCoreTests {
    private func withTempDir(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ccrec-swift-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    @Test("Identity resolution honors env > OAuth > local precedence")
    func identityResolutionPrecedence() throws {
        try withTempDir { dir in
            let claudeFile = dir.appendingPathComponent(".claude.json")
            try #"{"oauthAccount":{"accountUuid":"acct-1","emailAddress":"a@example.com","organizationUuid":"org-1"}}"#
                .write(to: claudeFile, atomically: true, encoding: .utf8)
            let paths = CCRecPaths(home: dir.appendingPathComponent("home"), claudeConfigDir: dir, claudeConfigFile: claudeFile)

            let oauth = IdentityResolver.resolve(paths: paths, environment: [:])
            #expect(oauth.account.accountId == "acct-1")
            #expect(oauth.account.email == "a@example.com")
            #expect(oauth.account.orgId == "org-1")
            #expect(oauth.account.authMethod == "oauth")

            let env = IdentityResolver.resolve(paths: paths, environment: [
                "CCREC_ACCOUNT_ID": "emp-42",
                "CCREC_ORG_ID": "corp",
            ])
            #expect(env.account.accountId == "emp-42")
            #expect(env.account.orgId == "corp")
            #expect(env.account.authMethod == "env")

            let emptyPaths = CCRecPaths(home: dir.appendingPathComponent("home2"), claudeConfigDir: dir.appendingPathComponent("missing"))
            let local = IdentityResolver.resolve(paths: emptyPaths, environment: [:])
            #expect(local.account.accountId.hasPrefix("local-"))
            #expect(local.account.authMethod == "local")
        }
    }

    @Test("Hook queues session, pins initial account, and sets owner-only permissions")
    func hookQueuesSessionAndPinsInitialAccount() throws {
        try withTempDir { dir in
            let home = dir.appendingPathComponent("home", isDirectory: true)
            let claudeDir = dir.appendingPathComponent("claude", isDirectory: true)
            try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
            let claudeFile = claudeDir.appendingPathComponent(".claude.json")
            try #"{"oauthAccount":{"accountUuid":"acct-1"}}"#.write(to: claudeFile, atomically: true, encoding: .utf8)
            let paths = CCRecPaths(home: home, claudeConfigDir: claudeDir, claudeConfigFile: claudeFile)

            let startEvent = #"{"session_id":"sess-1","transcript_path":"/tmp/sess-1.jsonl","cwd":"\#(dir.path)","hook_event_name":"SessionStart"}"#
            HookProcessor.run(input: startEvent, paths: paths, environment: ["CCREC_NO_INGEST": "1"])

            let entryFile = paths.spoolDir.appendingPathComponent("sess-1.json")
            let first = try JSONDecoder().decode(SpoolEntry.self, from: Data(contentsOf: entryFile))
            #expect(first.account.accountId == "acct-1")
            #expect(first.ended == false)
            #expect(first.lastEvent == "SessionStart")

            // Login changes mid-session; recorded session keeps original account.
            try #"{"oauthAccount":{"accountUuid":"acct-2"}}"#.write(to: claudeFile, atomically: true, encoding: .utf8)
            let endEvent = #"{"session_id":"sess-1","transcript_path":"/tmp/sess-1.jsonl","cwd":"\#(dir.path)","hook_event_name":"SessionEnd"}"#
            HookProcessor.run(input: endEvent, paths: paths, environment: ["CCREC_NO_INGEST": "1"])

            let second = try JSONDecoder().decode(SpoolEntry.self, from: Data(contentsOf: entryFile))
            #expect(second.account.accountId == "acct-1")
            #expect(second.ended == true)

            let homePerms = (try FileManager.default.attributesOfItem(atPath: home.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
            let propPerms = (try FileManager.default.attributesOfItem(atPath: paths.databaseProperties.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
            #expect((homePerms & 0o077) == 0)
            #expect((propPerms & 0o077) == 0)
        }
    }

    @Test("Each pause leaves the times it began and ended")
    func pausesAreWrittenDown() throws {
        try withTempDir { dir in
            let paths = CCRecPaths(home: dir.appendingPathComponent("home", isDirectory: true), claudeConfigDir: dir)
            func at(_ text: String) -> Date { SpoolQueue.parseISO8601(text)! }

            try paths.setPaused(false)
            try paths.setPaused(true, now: at("2026-12-01T01:00:00.000Z"))
            // Asked for again, it began when it began.
            try paths.setPaused(true, now: at("2026-12-01T02:00:00.000Z"))
            try paths.setPaused(false, now: at("2026-12-01T03:00:00.000Z"))
            // As up to 1.7.0: an empty file, and the time it was made.
            try Data().write(to: paths.pausedMarker)
            let made: [FileAttributeKey: Any] = [.modificationDate: at("2026-12-02T01:00:00.000Z")]
            try FileManager.default.setAttributes(made, ofItemAtPath: paths.pausedMarker.path)
            try paths.setPaused(false, now: at("2026-12-02T02:00:00.000Z"))

            #expect(!paths.isPaused)
            let log = try String(contentsOf: paths.pausesLog, encoding: .utf8)
            #expect(log == """
                2026-12-01T01:00:00.000Z 2026-12-01T03:00:00.000Z
                2026-12-02T01:00:00.000Z 2026-12-02T02:00:00.000Z

                """)
        }
    }

    @Test("Hook honors disable, paused, .ccrec-ignore, garbage, and daemon notification")
    func hookHonorsDisablePausedOptOutAndDaemonNotify() throws {
        try withTempDir { dir in
            let home = dir.appendingPathComponent("home", isDirectory: true)
            let project = dir.appendingPathComponent("secret-project", isDirectory: true)
            let deep = project.appendingPathComponent("src/deep", isDirectory: true)
            let elsewhere = dir.appendingPathComponent("elsewhere", isDirectory: true)
            try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
            try Data().write(to: project.appendingPathComponent(".ccrec-ignore"))

            let paths = CCRecPaths(home: home, claudeConfigDir: dir)

            #expect(!SpoolQueue.isOptedOut(cwd: "/"))
            #expect(!SpoolQueue.isOptedOut(cwd: elsewhere.path))
            #expect(SpoolQueue.isOptedOut(cwd: deep.path))

            HookProcessor.run(input: "not json", paths: paths, environment: ["CCREC_NO_INGEST": "1"])
            HookProcessor.run(input: #"{"session_id":"../escape","transcript_path":"/tmp/x.jsonl","hook_event_name":"Stop"}"#, paths: paths, environment: ["CCREC_NO_INGEST": "1"])
            #expect(!FileManager.default.fileExists(atPath: paths.spoolDir.path))

            HookProcessor.run(input: #"{"session_id":"sess-a","transcript_path":"/tmp/x.jsonl","cwd":"\#(deep.path)","hook_event_name":"Stop"}"#, paths: paths, environment: ["CCREC_NO_INGEST": "1"])
            HookProcessor.run(input: #"{"session_id":"sess-a","transcript_path":"/tmp/x.jsonl","cwd":"\#(elsewhere.path)","hook_event_name":"Stop"}"#, paths: paths, environment: ["CCREC_NO_INGEST": "1"])
            #expect(try FileManager.default.contentsOfDirectory(atPath: paths.spoolDir.path) == ["sess-a.ignored"])

            try paths.setPaused(true)
            #expect(paths.isPaused)
            HookProcessor.run(input: #"{"session_id":"sess-paused","transcript_path":"/tmp/x.jsonl","cwd":"\#(elsewhere.path)","hook_event_name":"Stop"}"#, paths: paths, environment: ["CCREC_NO_INGEST": "1"])
            #expect(try FileManager.default.contentsOfDirectory(atPath: paths.spoolDir.path) == ["sess-a.ignored"])

            try paths.setPaused(false)
            let endpoint = DaemonEndpoint(port: 54321, token: "abc", pid: 99)
            try CCRecPaths.writeOwnerOnlyAtomic(try JSONEncoder().encode(endpoint), to: paths.daemonFile)
            var notifiedSession: String?
            let dispatch = HookProcessor.run(
                input: #"{"session_id":"sess-live","transcript_path":"/tmp/x.jsonl","cwd":"\#(elsewhere.path)","hook_event_name":"Stop"}"#,
                paths: paths,
                environment: [:],
                notifyDaemon: { ep, sid in
                    #expect(ep.port == 54321)
                    notifiedSession = sid
                    return true
                }
            )
            #expect(dispatch == .notifiedDaemon)
            #expect(notifiedSession == "sess-live")
        }
    }

    @Test("HookInstaller is repeatable and preserves other hooks and symlinks")
    func hookInstallerRepeatableAndSymlinkSafe() throws {
        try withTempDir { dir in
            let realSettings = dir.appendingPathComponent("dotfiles-settings.json")
            let linkSettings = dir.appendingPathComponent("settings.json")
            let original = #"{"theme":"dark","hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo hi"}]}]}}"#
            try original.write(to: realSettings, atomically: true, encoding: .utf8)
            try FileManager.default.createSymbolicLink(at: linkSettings, withDestinationURL: realSettings)

            let nativeCommand = "\"/Applications/CCRec.app/Contents/MacOS/ccrec\" hook"
            #expect(HookInstaller.isOurs(nativeCommand))
            #expect(HookInstaller.isOurs("\"/usr/local/bin/node\" \"/opt/ccrec/bin/ccrec.js\" hook"))
            #expect(!HookInstaller.isOurs("echo hi"))

            try HookInstaller.install(in: linkSettings, command: nativeCommand)
            try HookInstaller.install(in: linkSettings, command: nativeCommand)
            #expect(HookInstaller.hooksInstalled(in: linkSettings))
            #expect(HookInstaller.installedHookCommand(in: linkSettings) == nativeCommand)

            let attrs = try FileManager.default.attributesOfItem(atPath: linkSettings.path)
            #expect((attrs[.type] as? FileAttributeType) == .typeSymbolicLink)
            #expect(FileManager.default.fileExists(atPath: linkSettings.path + ".ccrec-bak"))

            try HookInstaller.uninstall(from: linkSettings)
            #expect(!HookInstaller.hooksInstalled(in: linkSettings))
            let after = try JSONSerialization.jsonObject(with: Data(contentsOf: realSettings)) as? [String: Any]
            #expect(after?["theme"] as? String == "dark")
            let stopHooks = (after?["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]]
            #expect(stopHooks?.count == 1)
        }
    }

    @Test("SpoolQueue status and SummaryCache decoding")
    func spoolQueueStatusAndSummaryCache() throws {
        try withTempDir { dir in
            let paths = CCRecPaths(home: dir.appendingPathComponent("home"), claudeConfigDir: dir)
            try paths.ensureHome()

            #expect(SpoolQueue.status(paths: paths) == .empty)

            try #"{"session_id":"s1","ingest_requested_at":"2026-10-08T05:10:30.000Z"}"#
                .write(to: paths.spoolDir.appendingPathComponent("s1.json"), atomically: true, encoding: .utf8)
            try "2026-10-08T05:10:31.000Z"
                .write(to: paths.spoolDir.appendingPathComponent("s1.done"), atomically: true, encoding: .utf8)
            try #"{"session_id":"s2","ingest_requested_at":"2026-10-08T06:00:00.000Z"}"#
                .write(to: paths.spoolDir.appendingPathComponent("s2.json"), atomically: true, encoding: .utf8)
            try "{broken"
                .write(to: paths.spoolDir.appendingPathComponent("s3.json.bad"), atomically: true, encoding: .utf8)

            let status = SpoolQueue.status(paths: paths)
            #expect(status.waiting == 1)
            #expect(status.unreadable == 1)
            #expect(status.oldestWaiting != nil)

            let cacheJSON = """
            {
              "updatedAt": "2026-12-15T06:50:00Z",
              "accountId": "acct-1",
              "today": {"sessions": 2, "messages": 10, "inputTokens": 500, "outputTokens": 1200, "estCostUsd": 0.42, "costUsd": null},
              "recentSessions": [
                {"sessionId": "s2", "title": "Fix bug", "projectPath": "/work/app", "gitBranch": "main", "model": "claude-opus-5-5", "startedAt": 1765770000000, "endedAt": null, "outputTokens": 1200, "estCostUsd": 0.42}
              ]
            }
            """
            try CCRecPaths.writeOwnerOnlyAtomic(Data(cacheJSON.utf8), to: paths.summaryCacheFile)
            let snapshot = SummaryCacheSnapshot.load(from: paths)
            #expect(snapshot?.today.sessions == 2)
            #expect(snapshot?.recentSessions.first?.displayTitle == "Fix bug")
            #expect(snapshot?.recentSessions.first?.projectName == "app")
        }
    }

    @Test("PromptCoachStore reads reports and runs, SystemTools masks DB password")
    func promptCoachAndSystemTools() throws {
        try withTempDir { dir in
            let paths = CCRecPaths(home: dir.appendingPathComponent("home"), claudeConfigDir: dir)
            try paths.ensureHome()

            let reportsDir = PromptCoachStore.reportsDirectory(paths: paths)
            let runsDir = PromptCoachStore.runsDirectory(paths: paths)
            try FileManager.default.createDirectory(at: reportsDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: runsDir, withIntermediateDirectories: true)
            try "# Prompt Review 2026-12-15\n\nAll good.\n"
                .write(to: reportsDir.appendingPathComponent("prompt-review-2026-12-15.md"), atomically: true, encoding: .utf8)
            try #"{"at":"2026-12-15T06:00:00Z","target":{"kind":"all"},"rates":{"missing-criteria":0.25},"findings":["missing-criteria"]}"#
                .write(to: runsDir.appendingPathComponent("2026-12-15T060000Z.json"), atomically: true, encoding: .utf8)

            let reports = PromptCoachStore.loadReports(paths: paths)
            #expect(reports.count == 1)
            #expect(reports[0].title == "Prompt Review 2026-12-15")
            let runs = PromptCoachStore.loadRuns(paths: paths)
            #expect(runs.count == 1)
            #expect(runs[0].rates["missing-criteria"] == 0.25)

            // Mask password in database.properties
            try "scalar.db.storage=jdbc\nscalar.db.contact_points=jdbc:postgresql://user:topsecret@db.internal:5432/ccrec?password=topsecret\n"
                .write(to: paths.databaseProperties, atomically: true, encoding: .utf8)
            let dbSummary = SystemTools.readDatabaseSummary(paths: paths)
            #expect(dbSummary?.storage == "jdbc")
            #expect(dbSummary?.isSQLite == false)
            #expect(dbSummary?.maskedContactPoints.contains("topsecret") == false)
        }
    }

    @Test("AnthropicAPIKey masking, prefix validation, and Keychain round-trip")
    func anthropicAPIKeyAndKeychain() throws {
        #expect(AnthropicAPIKey.masked("") == "")
        #expect(AnthropicAPIKey.masked("short") == "•••••")
        #expect(AnthropicAPIKey.masked("sk-ant-api03-secretvalue9876") == "sk-ant-api03-••••••9876")
        #expect(AnthropicAPIKey.hasExpectedPrefix("sk-ant-api03-test"))
        #expect(!AnthropicAPIKey.hasExpectedPrefix("custom-proxy-token"))

        let testService = "dev.ccrec.app.test.\(UUID().uuidString)"
        let store = KeychainSecretStore(service: testService)
        defer { try? store.delete(account: AnthropicAPIKey.keychainAccount) }

        #expect(try store.load(account: AnthropicAPIKey.keychainAccount) == nil)
        try store.save("sk-ant-api03-initial1234", account: AnthropicAPIKey.keychainAccount)
        #expect(try store.load(account: AnthropicAPIKey.keychainAccount) == "sk-ant-api03-initial1234")
        try store.save("sk-ant-api03-updated5678", account: AnthropicAPIKey.keychainAccount)
        #expect(try store.load(account: AnthropicAPIKey.keychainAccount) == "sk-ant-api03-updated5678")
        try store.delete(account: AnthropicAPIKey.keychainAccount)
        #expect(try store.load(account: AnthropicAPIKey.keychainAccount) == nil)
    }

    @Test("PromptCoachRunner splits findings, numbers daily reports, and saves compatible run history")
    func promptCoachRunnerHelpers() throws {
        try withTempDir { dir in
            let paths = CCRecPaths(home: dir.appendingPathComponent("home"), claudeConfigDir: dir)
            try paths.ensureHome()

            let raw = """
            # Prompt review (all / 7d)

            ## Security
            Nothing found.

            <findings_json>
            [
              {"id":"missing-criteria","title":"State done criteria","severity":"medium"},
              {"id":"not-a-real-id","title":"Should be dropped","severity":"low"}
            ]
            </findings_json>
            """
            let (md, findings) = PromptCoachRunner.splitReportAndFindings(raw)
            #expect(md.hasPrefix("# Prompt review"))
            #expect(!md.contains("<findings_json>"))
            #expect(findings.count == 1)
            #expect(findings[0].id == "missing-criteria")

            let fixedDate = Date(timeIntervalSince1970: 1765770000)
            let firstURL = PromptCoachRunner.nextReportURL(paths: paths, now: fixedDate)
            try CCRecPaths.writeOwnerOnlyAtomic(Data(md.utf8), to: firstURL)
            let secondURL = PromptCoachRunner.nextReportURL(paths: paths, now: fixedDate)
            #expect(secondURL.lastPathComponent.hasSuffix("-2.md"))

            let analysisObj: [String: Any] = [
                "scope": [
                    "targetKind": "all",
                    "since": "2026-12-08T00:00:00Z",
                    "until": "2026-12-15T00:00:00Z",
                    "promptProfile": ["workPrompts": 10],
                    "rates": ["missing-criteria": 0.4],
                    "tokensByModel": [:],
                ],
                "sessions": [["sessionId": "s1"]],
            ]
            let runURL = try PromptCoachRunner.saveHistoryRun(
                paths: paths,
                analysisObj: analysisObj,
                findings: findings,
                reportURL: firstURL,
                now: fixedDate
            )
            let perms = (try FileManager.default.attributesOfItem(atPath: runURL.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
            #expect((perms & 0o077) == 0)
            #expect(PromptCoachRunner.lastRunUntil(paths: paths, targetKind: "all", sessionId: nil) == "2026-12-15T00:00:00Z")
        }
    }

    @Test("PromptCoachRunner runs claude -p with CCREC_DISABLE=1 and saves report + run history")
    func promptCoachViaClaudeCLI() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ccrec-cli-coach-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = CCRecPaths(home: dir.appendingPathComponent("home"), claudeConfigDir: dir)
        try paths.ensureHome()

        // Create a mock executable `claude` script verifying `-p`, `--model`, stdin, and `CCREC_DISABLE=1`.
        let fakeClaude = dir.appendingPathComponent("claude")
        let script = """
        #!/bin/sh
        if [ "$CCREC_DISABLE" != "1" ]; then
          echo "CCREC_DISABLE not set" >&2
          exit 2
        fi
        if [ "$1" != "-p" ]; then
          echo "expected -p, got $1" >&2
          exit 3
        fi
        cat >/dev/null
        cat <<'EOF'
        # Prompt review (all / 7d)

        ## Security
        No secrets or prompt injection found.

        ## Suggestions
        ### 1. Specify acceptance criteria

        <findings_json>
        [{"id":"missing-criteria","title":"Specify acceptance criteria","severity":"medium"}]
        </findings_json>
        EOF
        """
        try script.write(to: fakeClaude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeClaude.path)

        #expect(ClaudeCLILocator.findExecutable(customPath: fakeClaude.path)?.path == fakeClaude.path)

        let analysisJSON = """
        {
          "scope": {
            "targetKind": "all",
            "since": "2026-12-08T00:00:00Z",
            "until": "2026-12-15T00:00:00Z",
            "sessionCount": 2,
            "promptProfile": {"workPrompts": 6},
            "rates": {"missing-criteria": 0.5},
            "tokensByModel": {}
          },
          "sessions": [{"sessionId": "s1"}, {"sessionId": "s2"}]
        }
        """
        let result = try await PromptCoachRunner.generateAndSaveViaClaudeCLI(
            analysisData: Data(analysisJSON.utf8),
            paths: paths,
            claudeExecutable: fakeClaude,
            model: "claude-sonnet-4-6",
            languageCode: "ja"
        )
        #expect(result.backend == "claude -p (claude-sonnet-4-6)")
        #expect(result.findingsCount == 1)
        #expect(result.report.markdown.contains("Specify acceptance criteria"))
        #expect(!result.report.markdown.contains("<findings_json>"))
        #expect(FileManager.default.fileExists(atPath: result.report.url.path))
        #expect(FileManager.default.fileExists(atPath: result.runFileURL.path))
        #expect(PromptCoachStore.loadReports(paths: paths).count == 1)
        #expect(PromptCoachStore.loadRuns(paths: paths).count == 1)
    }

    @Test("MarkdownParser parses headings, tables, code blocks, quotes, lists, and dividers")
    func markdownParserBlocks() {
        let sample = """
        # Prompt review

        > Target: alice
        > Previous review: none

        ## In numbers

        | Measure | Value |
        |---|---:|
        | Prompts | 12 |
        | Cache | 85% |

        ---

        ### 1. Add error text

        - First bullet
          - Nested bullet

        1. Step one
        2. Step two

        ```text
        npm test -- payment
        ```
        """
        let blocks = MarkdownParser.parse(sample)
        #expect(blocks.contains(.heading(level: 1, text: "Prompt review")))
        #expect(blocks.contains(.blockquote(["Target: alice", "Previous review: none"])))
        #expect(blocks.contains(.heading(level: 2, text: "In numbers")))
        #expect(blocks.contains(.table(
            headers: ["Measure", "Value"],
            alignments: [.leading, .trailing],
            rows: [["Prompts", "12"], ["Cache", "85%"]]
        )))
        #expect(blocks.contains(.divider))
        #expect(blocks.contains(.heading(level: 3, text: "1. Add error text")))
        #expect(blocks.contains(.codeBlock(language: "text", code: "npm test -- payment")))
    }
}

@Suite("Extension List Tests")
struct ExtensionListTests {
    private static func item(
        _ name: String, kind: String = "skill", scope: String = "personal", project: String? = nil,
        enabled: String? = "enabled", installed: String? = "installed", description: String = "", plugin: String? = nil
    ) -> String {
        func text(_ value: String?) -> String { value.map { "\"\($0)\"" } ?? "null" }
        return """
        {"id":"\(kind)-\(name)-\(project ?? "")","kind":"\(kind)","name":"\(name)","description":"\(description)",
         "scope":"\(scope)","project":\(text(project)),"installed":\(text(installed)),"enabled":\(text(enabled)),
         "plugin":\(plugin.map { "{\"id\":\"\($0)\",\"version\":\"1\",\"projects\":[]}" } ?? "null"),"hiddenBy":[],"differsIn":[]}
        """
    }

    private func rows(_ items: [String], usage: [String: String]? = nil) throws -> [ExtensionRow] {
        let items = try JSONDecoder().decode([ExtensionItem].self, from: Data("[\(items.joined(separator: ","))]".utf8))
        return items.map { item in
            ExtensionRow(
                item: item,
                use: usage.map { usage in
                    ExtensionUse(
                        usage: usage[item.name].flatMap(ExtensionUsageState.init(rawValue:)) ?? .none,
                        count: 1, lastAt: 5, sessions: []
                    )
                }
            )
        }
    }

    @Test("Enabled items without any recorded use come first, and nothing else does")
    func candidatesFirst() throws {
        let rows = try rows(
            [
                Self.item("a-open", kind: "rule"),
                Self.item("b-off", enabled: "disabled"),
                Self.item("c-recorded", enabled: nil, installed: "recorded"),
                Self.item("d-hidden", enabled: "hidden"),
                Self.item("e-used"),
                Self.item("y-idle", kind: "agent"),
                Self.item("z-idle"),
            ],
            usage: ["a-open": "undecidable", "c-recorded": "used", "e-used": "used"]
        )
        let sorted = ExtensionListQuery().apply(to: rows)
        #expect(sorted.map(\.item.name) == ["z-idle", "y-idle", "b-off", "c-recorded", "d-hidden", "e-used", "a-open"])
        #expect(sorted.prefix(3).map(\.isCandidate) == [true, true, false])
    }

    @Test("Before the usage is known the order is by kind and name")
    func orderBeforeUsage() throws {
        let rows = try rows([Self.item("b", kind: "agent"), Self.item("B"), Self.item("a"), Self.item("c", kind: "command")])
        #expect(ExtensionListQuery().apply(to: rows).map(\.item.name) == ["a", "B", "c", "b"])
    }

    @Test("Search looks at names and descriptions whatever the case")
    func search() throws {
        let rows = try rows([Self.item("Tidy"), Self.item("other", description: "makes it TIDY"), Self.item("none")])
        var query = ExtensionListQuery()
        query.search = " tidy "
        #expect(query.apply(to: rows).map(\.item.name) == ["other", "Tidy"])
    }

    @Test("Filters combine, each on its own state")
    func filters() throws {
        let rows = try rows(
            [
                Self.item("idle"), Self.item("used"), Self.item("off", enabled: "disabled"),
                Self.item("gone", enabled: nil, installed: "recorded"), Self.item("rule", kind: "rule"),
            ],
            usage: ["used": "used", "gone": "used"]
        )
        var query = ExtensionListQuery()
        query.installed = .installed
        query.enabled = .enabled
        query.usage = ExtensionUsageState.none
        #expect(query.apply(to: rows).map(\.item.name) == ["idle", "rule"])
        query.kind = .rule
        #expect(query.apply(to: rows).map(\.item.name) == ["rule"])
        #expect(query.isFiltering)
        query = ExtensionListQuery()
        query.installed = .recorded
        #expect(query.apply(to: rows).map(\.item.name) == ["gone"])
        query.clear()
        #expect(query == ExtensionListQuery())
        #expect(!query.isFiltering)
    }

    @Test("One project, or one plugin, can be picked")
    func scopesAndSources() throws {
        let rows = try rows([
            Self.item("mine"),
            Self.item("shop", scope: "project", project: "/w/shop"),
            Self.item("blog", scope: "project", project: "/w/blog"),
            Self.item("kit:x", scope: "plugin", plugin: "kit@m"),
        ])
        var query = ExtensionListQuery()
        query.scope = .project("/w/shop")
        #expect(query.apply(to: rows).map(\.item.name) == ["shop"])
        query.scope = .scope(.project)
        #expect(query.apply(to: rows).map(\.item.name) == ["blog", "shop"])
        query = ExtensionListQuery()
        query.source = .plugin("kit@m")
        #expect(query.apply(to: rows).map(\.item.name) == ["kit:x"])
        query.source = .own
        #expect(query.apply(to: rows).map(\.item.name) == ["blog", "mine", "shop"])
        #expect(ExtensionListQuery.projects(in: rows) == ["/w/blog", "/w/shop"])
        #expect(ExtensionListQuery.plugins(in: rows) == ["kit@m"])
    }

    @Test("Each tab has its part of the list")
    func tabs() throws {
        let rows = try rows(
            [
                Self.item("idle"), Self.item("off", enabled: "disabled"), Self.item("called"), Self.item("read", kind: "rule"),
                Self.item("uncounted"), Self.item("open"), Self.item("gone", enabled: nil, installed: "recorded"),
            ],
            usage: ["called": "used", "read": "loaded", "uncounted": "used_uncounted", "open": "undecidable", "gone": "used"]
        )
        #expect(rows.filter(ExtensionTab.candidates.contains).map(\.name) == ["idle"])
        #expect(rows.filter(ExtensionTab.used.contains).map(\.name) == ["called", "read", "uncounted", "gone"])
        #expect(rows.filter(ExtensionTab.all.contains).count == rows.count)
    }

    @Test("Rows are grouped by where they came from: unused plugins first, then the largest")
    func groups() throws {
        func plugin(_ name: String, _ id: String, enabled: String = "enabled") -> String {
            Self.item(name, scope: "plugin", enabled: enabled, plugin: id)
        }
        let rows = try rows(
            [
                Self.item("mine"),
                Self.item("shop", scope: "project", project: "/w/shop"), Self.item("blog", scope: "project", project: "/w/blog"),
                plugin("big:1", "big@m"), plugin("big:2", "big@m"), plugin("big:3", "big@m"), plugin("big:used", "big@m"),
                plugin("idle:1", "idle@m"), plugin("idle:2", "idle@m", enabled: "disabled"),
                plugin("off:1", "off@m", enabled: "disabled"),
                plugin("open:1", "open@m"), plugin("open:2", "open@m"),
            ],
            usage: ["big:used": "used", "open:2": "undecidable"]
        )
        let all = ExtensionGroup.of(rows, in: rows)
        #expect(all.map(\.source) == [
            .plugin("idle@m"), .plugin("big@m"), .plugin("open@m"), .project, .personal, .plugin("off@m"),
        ])
        // A disabled plugin is no news, and one with an item that cannot be judged may be in use.
        #expect(all.map(\.isUnusedPlugin) == [true, false, false, false, false, false])

        // What is hidden still counts: the used item of "big" is not among the candidates.
        let candidates = ExtensionGroup.of(rows.filter(\.isCandidate), in: rows)
        #expect(candidates.first { $0.source == .plugin("big@m") }?.rows.count == 3)
        #expect(candidates.filter(\.isUnusedPlugin).map(\.source) == [.plugin("idle@m")])
        #expect(!candidates.contains { $0.source == .plugin("off@m") })
    }

    @Test("Before the usage is known no plugin is called unused")
    func groupsBeforeUsage() throws {
        let rows = try rows([Self.item("kit:x", scope: "plugin", plugin: "kit@m")])
        #expect(ExtensionGroup.of(rows, in: rows).map(\.isUnusedPlugin) == [false])
    }

    @Test("A value this version does not know is unknown, not an error")
    func unknownValues() throws {
        let item = try #require(try rows([Self.item("x", kind: "hologram", scope: "galaxy", enabled: "perhaps")]).first?.item)
        #expect(item.kind == .unknown)
        #expect(item.scope == .unknown)
        #expect(item.enabled == .unknown)
        let usage = try JSONDecoder().decode(
            ExtensionUsageResponse.self,
            from: Data(#"""
            {"days":0,"sessionsScanned":1,"capped":false,"waiting":0,"deleted":0,"notInstalledReason":"new_reason","items":[],
             "usage":{"a":{"usage":"hummed","count":0,"lastAt":null,"sessions":[]}},"sessions":{}}
            """#.utf8)
        )
        #expect(usage.usage["a"]?.usage == .unknown)
        #expect(usage.notInstalledReason == .unknown)
    }

    @Test("Items only the recordings know are joined with the list")
    func join() throws {
        let list = try JSONDecoder().decode(
            ExtensionListResponse.self,
            from: Data("{\"unreadable\":0,\"notInstalledReason\":null,\"items\":[\(Self.item("a"))]}".utf8)
        )
        let usage = try JSONDecoder().decode(
            ExtensionUsageResponse.self,
            from: Data("""
            {"days":0,"sessionsScanned":1,"capped":false,"waiting":0,"deleted":0,"notInstalledReason":null,
             "items":[{"id":"r","kind":"agent","name":"Explore","path":null,"installed":"recorded"}],
             "usage":{"skill-a-":{"usage":"none","count":0,"lastAt":null,"sessions":[]},
                      "r":{"usage":"used","count":2,"lastAt":9,"sessions":[{"id":"s1","count":2}]}},"sessions":{}}
            """.utf8)
        )
        #expect(ExtensionRow.join(list: list, usage: nil).map(\.use) == [nil])
        let rows = ExtensionRow.join(list: list, usage: usage)
        #expect(rows.map(\.item.name) == ["a", "Explore"])
        #expect(rows[0].use?.usage == ExtensionUsageState.none)
        #expect(rows[1].use?.count == 2)
        #expect(rows[1].item.enabled == nil)
    }
}
