import Foundation
import Testing
@testable import CCRecCore

@Suite("Setup optimizer")
struct SetupOptimizerTests {
    private let folder: URL
    private let paths: CCRecPaths

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ccrec-optimizer-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        paths = CCRecPaths(home: folder.appendingPathComponent("home"), claudeConfigDir: folder)
        try paths.ensureHome()
    }

    private func analysis(candidates: Int = 2, sessions: Int = 4) -> [String: Any] {
        [
            "scope": ["category": "all", "since": NSNull(), "until": "2026-12-15T00:00:00Z", "sessions": sessions] as [String: Any],
            "totals": ["prompts": 9],
            "setup": ["known": true],
            "signals": ["commands": []],
            "candidateKeys": ["k1", "k2"],
            "candidates": (1...candidates).map { number -> [String: Any] in
                ["id": "hooks-\(number)", "key": "k\(number)", "category": "hooks", "action": "new", "title": "T\(number)",
                 "why": String(repeating: "x", count: 500), "roi": ["occurrences": 5]]
            },
        ]
    }

    private let answer = """
        # Setup review (all / 30d)

        `/w/shop/.claude/rules/api.md`

        ````markdown
        # API

        ```ts
        x
        ```
        ````

        <proposals_json>
        [{"id":"hooks-1","title":"Lint"},{"id":"made-up","title":"No"}]
        </proposals_json>
        """

    private func permissions(_ url: URL) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    @Test("claude -p writes a report and a run that the next one goes on from")
    func runsThroughTheCLI() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let claude = folder.appendingPathComponent("claude")
        let script = "#!/bin/sh\n[ \"$CCREC_DISABLE\" = 1 ] || exit 2\ngrep -q hooks-2 || exit 3\ncat <<'END'\n\(answer)\nEND\n"
        try script.write(to: claude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)

        let target = OptimizeTarget.project("/w/shop")
        let data = try JSONSerialization.data(withJSONObject: analysis())
        let result = try await SetupOptimizerRunner.run(
            analysisData: data, target: target, paths: paths, backend: .claudeCLI(claude, model: nil), languageCode: "ja")
        #expect(result.backend == "claude -p")
        #expect(!result.report.markdown.contains("proposals_json"))
        #expect(try permissions(result.report.url) == 0o600)
        #expect(SetupOptimizerStore.loadReports(paths: paths).map(\.title) == ["Setup review (all / 30d)"])

        #expect(SetupOptimizerStore.lastRunUntil(paths: paths, target: target, category: .all) == "2026-12-15T00:00:00Z")
        #expect(SetupOptimizerStore.lastRunUntil(paths: paths, target: .all, category: .all) == nil)
        #expect(SetupOptimizerStore.lastRunUntil(paths: paths, target: target, category: .hooks) == nil)
        let runs = folder.appendingPathComponent("home/setup-optimizer/runs")
        let file = try #require(FileManager.default.contentsOfDirectory(at: runs, includingPropertiesForKeys: nil).first)
        #expect(try permissions(file) == 0o600)
        let run = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let proposals = try #require(run["proposals"] as? [[String: Any]])
        #expect(proposals.map { $0["key"] as? String } == ["k1"])
        #expect(proposals.first?["title"] as? String == "Lint")

        try SetupOptimizerStore.deleteReport(result.report, paths: paths)
        #expect(SetupOptimizerStore.loadReports(paths: paths).isEmpty)
        #expect(SetupOptimizerStore.lastRunUntil(paths: paths, target: target, category: .all) != nil)
    }

    @Test("Only reports can be deleted")
    func deletesNothingElse() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let other = folder.appendingPathComponent("notes.md")
        try "x".write(to: other, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) {
            try SetupOptimizerStore.deleteReport(PromptCoachReport(url: other, modifiedAt: Date(), markdown: "x"), paths: paths)
        }
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test("Without a session there is nothing to ask a model")
    func emptyAnalysis() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = try JSONSerialization.data(withJSONObject: analysis(sessions: 0))
        await #expect(throws: PromptCoachError.self) {
            try await SetupOptimizerRunner.run(
                analysisData: data, target: .all, paths: paths, backend: .claudeCLI(URL(fileURLWithPath: "/nowhere"), model: nil),
                languageCode: "en")
        }
    }

    @Test("What is too long loses its weakest candidates and stays JSON")
    func fits() throws {
        let text = SetupOptimizerRunner.fitted(analysis(candidates: 60), most: 10_000)
        #expect(text.count <= 10_000)
        let kept = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let ids = try #require(kept["candidates"] as? [[String: Any]]).compactMap { $0["id"] as? String }
        #expect(ids.first == "hooks-1")
        #expect(ids.count < 60 && ids.count > 5)
    }

    @Test("Drafts are the blocks under a path, and are never written over a file")
    func drafts() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("shop/.claude/rules/api.md").path
        let drafts = OptimizeDraft.all(in: answer.replacingOccurrences(of: "/w/shop/.claude/rules/api.md", with: path) + "\n\n```sh\nls\n```\n")
        #expect(drafts.count == 1)
        let draft = try #require(drafts.first)
        #expect(draft.path == path)
        #expect(draft.content == "# API\n\n```ts\nx\n```")

        let file = try draft.destination()
        #expect(file.path == path)
        try draft.save(to: file)
        #expect(try String(contentsOf: file, encoding: .utf8) == draft.content + "\n")
        #expect(throws: (any Error).self) { try draft.save(to: file) }
        #expect(try draft.destination().path == path + ".proposed")
    }

    @Test("A draft for any other file cannot be saved", arguments: [
        "/etc/hosts", "relative/.claude/x.md", "/w/.claude/../../etc/x", "~/.ssh/authorized_keys", "shell",
    ])
    func refusesOtherFiles(path: String) {
        #expect(throws: OptimizeDraft.SaveError.notASetupFile) {
            try OptimizeDraft(id: 0, path: path, content: "x").destination()
        }
    }
}
