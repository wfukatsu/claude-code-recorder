import Foundation
import Testing
@testable import CCRecCore

/// End-to-end contract test between Swift `EngineClient` / `HookProcessor` and the real Java
/// `ccrec-engine.jar` `daemon` command over a temporary SQLite store.
@Suite("Engine Daemon Integration Tests")
struct EngineIntegrationTests {
    @Test("Swift client and HookProcessor work end-to-end with real Java engine daemon")
    func swiftClientSpeaksToRealJavaEngineDaemon() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let java = EngineLocator.findJava(environment: env),
              let jar = EngineLocator.findJar(environment: env)
        else {
            // Skip cleanly when Java or built JAR is not present in this environment.
            return
        }
        let runtime = EngineRuntime(javaExecutable: java, jarURL: jar)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ccrec-e2e-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let home = dir.appendingPathComponent("home", isDirectory: true)
        let paths = CCRecPaths(home: home, claudeConfigDir: dir)
        try paths.ensureHome()

        let sessionId = "e2e-session-001"
        let transcript = dir.appendingPathComponent("\(sessionId).jsonl")
        let transcriptText = [
            #"{"type":"user","uuid":"u1","timestamp":"2026-12-15T01:00:01.000Z","cwd":"/work/demo","promptSource":"typed","message":{"role":"user","content":"Hello native app"}}"#,
            #"{"type":"assistant","uuid":"a1","timestamp":"2026-12-15T01:00:05.000Z","attributionSkill":"prompt-coach","message":{"id":"m1","model":"claude-opus-5-5","stop_reason":"end_turn","usage":{"input_tokens":12,"output_tokens":34},"content":[{"type":"text","text":"Hi from Claude!"}]}}"#,
            #"{"type":"ai-title","aiTitle":"Native App E2E"}"#,
        ].joined(separator: "\n") + "\n"
        try transcriptText.write(to: transcript, atomically: true, encoding: .utf8)

        // The person's Claude Code folder for this test; the real one is not looked at.
        let claudeConfig = dir.appendingPathComponent("claude", isDirectory: true)
        for name in ["prompt-coach", "idle"] {
            let skill = claudeConfig.appendingPathComponent("skills/\(name)", isDirectory: true)
            try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
            try "---\ndescription: About \(name)\n---\nBody".write(
                to: skill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        }

        let identity = ResolvedIdentity(
            hostId: "test-host",
            account: .init(accountId: "acct-e2e", email: "e2e@example.com", displayName: "E2E User", orgId: "org-1", orgName: "Org", authMethod: "env")
        )

        let proc = Process()
        proc.executableURL = runtime.javaExecutable
        proc.arguments = runtime.javaArguments(home: paths.home, engineArgs: ["daemon"], daemonSizing: true)
        var procEnv = env
        procEnv["CCREC_IDENTITY_JSON"] = identity.jsonString()
        procEnv["CLAUDE_CONFIG_DIR"] = claudeConfig.path
        proc.environment = procEnv

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()

        defer {
            try? inPipe.fileHandleForWriting.close()
            if proc.isRunning {
                proc.waitUntilExit()
            }
        }

        let endpoint: DaemonEndpoint = try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global().async {
                var buf = Data()
                while true {
                    let chunk = outPipe.fileHandleForReading.availableData
                    if chunk.isEmpty {
                        let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                        cont.resume(throwing: NSError(domain: "E2E", code: 1, userInfo: [NSLocalizedDescriptionKey: "EOF: \(err)"]))
                        return
                    }
                    buf.append(chunk)
                    if let idx = buf.firstIndex(of: 0x0A) {
                        do {
                            let ep = try JSONDecoder().decode(DaemonEndpoint.self, from: buf.prefix(upTo: idx))
                            cont.resume(returning: ep)
                        } catch {
                            cont.resume(throwing: error)
                        }
                        return
                    }
                }
            }
        }

        #expect(endpoint.port > 0)
        #expect(DaemonEndpoint.load(from: paths) == endpoint)

        let client = EngineClient(endpoint: endpoint)
        let health = try await client.health()
        #expect(health.status == "ok")
        #expect(health.protocolVersion == 1)

        // Queue via HookProcessor — discovers daemon.json and notifies the running daemon.
        let hookJSON = #"{"session_id":"\#(sessionId)","transcript_path":"\#(transcript.path)","cwd":"/work/demo","hook_event_name":"Stop"}"#
        let dispatch = HookProcessor.run(
            input: hookJSON,
            paths: paths,
            environment: ["CCREC_ACCOUNT_ID": "acct-e2e", "CCREC_ACCOUNT_EMAIL": "e2e@example.com"],
            notifyTimeout: 30 // a slow machine takes longer than a hook would wait
        )
        try #require(dispatch == .notifiedDaemon)

        let sessions = try await client.sessions(account: "acct-e2e")
        try #require(sessions.count == 1)
        #expect(sessions[0].sessionId == sessionId)
        #expect(sessions[0].displayTitle == "Native App E2E")

        let summary = try await client.sessionSummary(sessionId: sessionId)
        #expect(summary.prompts == 1)

        let page = try await client.records(sessionId: sessionId, order: "asc")
        #expect(page.total == 2)
        #expect(page.records[0].kind == "user_prompt")
        #expect(page.records[1].kind == "assistant_text")

        let md = try await client.exportMarkdown(sessionId: sessionId, lang: "ja")
        #expect(md.contains("Hello native app"))

        let cache = SummaryCacheSnapshot.load(from: paths)
        #expect(cache?.accountId == "acct-e2e")
        #expect(cache?.recentSessions.first?.sessionId == sessionId)

        // Usage by skill E2E check.
        let bySkill = try await client.usageBySkill(account: "acct-e2e", days: 0, includeInferred: true)
        #expect(bySkill.skills.first?.skill == "prompt-coach")
        #expect(bySkill.skills.first?.outputTokens == 34)
        #expect(bySkill.skills.first?.attributedMessages == 1)
        #expect((bySkill.skills.first?.estCostUsd ?? 0) > 0)

        // The installed extensions, then what was used of them, then one in full.
        let extensions = try await client.extensions(account: "acct-e2e")
        #expect(extensions.notInstalledReason == nil)
        let installed = extensions.items.filter { $0.scope == .personal }
        #expect(installed.map(\.name).sorted() == ["idle", "prompt-coach"])
        let extensionUsage = try await client.extensionUsage(account: "acct-e2e", days: 0)
        let rows = ExtensionListQuery().apply(to: ExtensionRow.join(list: extensions, usage: extensionUsage))
            .filter { $0.item.scope == .personal }
        #expect(rows.map(\.item.name) == ["idle", "prompt-coach"])
        #expect(rows.last?.use?.usage == .usedUncounted)
        #expect(rows.last?.use?.spent?.attributedMessages == 1)
        #expect(extensionUsage.sessions[sessionId]?.title == "Native App E2E")
        let detail = try await client.extensionDetail(id: try #require(rows.first?.item.id))
        #expect(detail.body.hasSuffix("Body"))
        #expect(detail.item.description == "About idle")
        await #expect(throws: EngineClientError.self) { try await client.extensionDetail(id: "unknown") }

        // Prompt Coach analyze E2E check.
        let analysisData = try await client.coachAnalyzeRaw(
            CoachAnalyzeRequest(targetKind: "session", sessionId: sessionId, accountId: "acct-e2e")
        )
        let analysisJSON = try JSONSerialization.jsonObject(with: analysisData) as? [String: Any]
        let coachScope = analysisJSON?["scope"] as? [String: Any]
        #expect(coachScope?["sessionCount"] as? Int == 1)

        // Setup optimizer E2E check.
        let optimizeData = try await client.optimizeAnalyzeRaw(
            OptimizeAnalyzeRequest(target: .session(sessionId), accountId: "acct-e2e"))
        let optimized = try JSONSerialization.jsonObject(with: optimizeData) as? [String: Any]
        #expect((optimized?["scope"] as? [String: Any])?["sessions"] as? Int == 1)
        #expect((optimized?["setup"] as? [String: Any])?["known"] as? Bool == true)

        // Database purge dry-run by date range + project filter, then actual purge with VACUUM.
        let preview = try await client.purgeDatabase(
            PurgeRequest(
                scope: .dateRange,
                from: "2026-12-15",
                to: "2026-12-15",
                accountId: "acct-e2e",
                projectPath: "/work/demo",
                vacuum: true,
                dryRun: true
            )
        )
        #expect(preview.matchedSessions == 1)
        #expect(preview.deletedSessions == 0)

        let purged = try await client.purgeDatabase(
            PurgeRequest(
                scope: .dateRange,
                from: "2026-12-15",
                to: "2026-12-15",
                accountId: "acct-e2e",
                projectPath: "/work/demo",
                vacuum: true,
                dryRun: false
            )
        )
        #expect(purged.deletedSessions == 1)
        #expect(purged.vacuumed == true)
        #expect(try await client.sessions(account: "acct-e2e").isEmpty)

        // Close stdin -> daemon must exit cleanly and delete daemon.json.
        try inPipe.fileHandleForWriting.close()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)
        #expect(!FileManager.default.fileExists(atPath: paths.daemonFile.path))
    }
}
