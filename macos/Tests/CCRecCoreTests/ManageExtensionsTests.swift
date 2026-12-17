import Foundation
import Testing
@testable import CCRecCore

/// Everything here happens in a temporary folder, with a `claude` that only writes down how it was called.
@Suite("Managing extensions")
struct ManageExtensionsTests {
    private let folder: URL
    private let config: URL
    private let project: URL
    private let paths: CCRecPaths
    private let fm = FileManager.default

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ccrec-manage-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        config = folder.appendingPathComponent("claude", isDirectory: true)
        project = folder.appendingPathComponent("shop", isDirectory: true)
        paths = CCRecPaths(home: folder.appendingPathComponent("home"), claudeConfigDir: config)
        try paths.ensureHome()
        for one in [config, project] { try fm.createDirectory(at: one, withIntermediateDirectories: true) }
    }

    private func write(_ text: String, _ path: String, in root: URL? = nil) throws -> URL {
        let file = (root ?? config).appendingPathComponent(path)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    private func read(_ file: URL) throws -> String { try String(contentsOf: file, encoding: .utf8) }

    private func item(_ kind: ExtensionKind, _ name: String, _ file: URL, project: URL? = nil, plugin: Bool = false) throws -> ExtensionItem {
        var object: [String: Any] = [
            "id": name, "kind": kind.rawValue, "name": name, "path": file.path, "installed": "installed",
            "scope": plugin ? "plugin" : project == nil ? "personal" : "project",
        ]
        object["project"] = project?.path
        if plugin { object["plugin"] = ["id": "p@m", "projects": []] as [String: Any] }
        return try JSONDecoder().decode(ExtensionItem.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private let skill = "---\nname: notes\ndescription: Writes the notes\n---\n\n1. Look\n"

    private func fakeClaude(_ body: String) throws -> ClaudePlugins {
        let file = try write("#!/bin/sh\necho \"$PWD|$CCREC_DISABLE|$*\" >> '\(folder.path)/calls'\n\(body)\n", "bin/claude", in: folder)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return ClaudePlugins(executable: file, environment: ["PATH": "/usr/bin:/bin"], timeout: 20)
    }

    // MARK: Plugins

    @Test("commands run where the plugin is installed, and say what came of them")
    func commands() async throws {
        defer { try? fm.removeItem(at: folder) }
        let plugins = try fakeClaude(#"""
            echo "Updating…"
            echo '{"command":"update","outcome":"ok","updateOutcome":"updated","oldVersion":"1.0.0","newVersion":"1.1.0"}'
            """#)
        let plugin = InstalledPlugin(pluginId: "p@m", version: "1.0.0", scope: "project", enabled: true, projectPath: project.path)
        let outcome = try await plugins.perform(plugin.update)
        #expect(outcome.succeeded && outcome.newVersion == "1.1.0")
        #expect(try read(folder.appendingPathComponent("calls")).hasSuffix("\(project.path)|1|plugin update p@m --scope project --json\n"))
        #expect(plugin.uninstall(keepData: true).display == "claude plugin uninstall p@m --scope project --keep-data --json")
        #expect(PluginMarketplace.add("/a b/c").display == "claude plugin marketplace add '/a b/c' --json")
        let gone = InstalledPlugin(pluginId: "p@m", version: nil, scope: "local", enabled: true, projectPath: "/no/such")
        await #expect(throws: PluginError.folderMissing("/no/such")) { try await plugins.perform(gone.update) }
    }

    @Test("already being so is no failure; a real one carries what claude said")
    func failures() async throws {
        defer { try? fm.removeItem(at: folder) }
        let plugin = InstalledPlugin(pluginId: "p@m", version: nil, scope: "user", enabled: false)
        let same = try fakeClaude(#"echo '{"outcome":"failed","alreadyInGoalState":true,"message":"already disabled"}'; exit 1"#)
        #expect(try await same.perform(plugin.setEnabled(false)).succeeded)
        let refused = try fakeClaude(#"echo '{"outcome":"failed","message":"run it yourself","shownCommand":"curl x"}'; exit 1"#)
        let outcome = try await refused.perform(plugin.setEnabled(true))
        #expect(!outcome.succeeded && outcome.needsTerminal)
        let broken = try fakeClaude("echo 'error: unknown option --json' >&2; exit 1")
        await #expect(throws: PluginError.failed("error: unknown option --json")) { try await broken.perform(plugin.update) }
    }

    @Test("whether a project's plugin is enabled is asked in that project")
    func listing() async throws {
        defer { try? fm.removeItem(at: folder) }
        let plugins = try fakeClaude(#"""
            case "$PWD" in */shop) on=true;; *) on=false;; esac
            case "$*" in *--available*) echo '{"installed":[],"available":[{"pluginId":"x@m","name":"x","marketplaceName":"m","source":{"source":"github","repo":"a/b"}},{"pluginId":"y@m","name":"y","marketplaceName":"m","source":"./y"}]}'; exit;; esac
            echo '[{"id":"p@m","version":"1","scope":"project","enabled":'$on',"projectPath":"\#(project.path)"},{"id":"b@builtin","version":"1","scope":"user","enabled":true},{"id":"s@m","scope":"synced","enabled":true}]'
            """#)
        let installed = try await plugins.installed()
        #expect(installed[0].enabled)
        #expect(installed.map(\.isManageable) == [true, false, false])
        #expect(try await plugins.available().map(\.source) == ["github a/b", "./y"])
    }

    @Test("a plugin's options are given on standard input, not as arguments")
    func options() async throws {
        defer { try? fm.removeItem(at: folder) }
        let plugins = try fakeClaude(#"""
            case "$*" in *--values-stdin*) cat > "$(dirname "$0")/given"; echo '{"saved":["token"]}'; exit;; esac
            echo '{"schema":{"token":{"title":"Token","sensitive":true},"url":{"title":"URL","required":true}},"inputs":{"url":"http://x","token":""},"configured":["url"]}'
            """#)
        let options = try await plugins.options(of: "p@m")
        #expect(options.map(\.name) == ["url", "token"] && options[0].value == "http://x" && options[1].isSecret && !options[1].isSet)
        try await plugins.set(["token": "a \"b\""], of: "p@m")
        #expect(try SettingsFile.read(folder.appendingPathComponent("bin/given"))["token"] as? String == "a \"b\"")
        #expect(try !read(folder.appendingPathComponent("calls")).contains("a \""))
    }

    // MARK: Settings

    @Test("one value changes and the rest stays as it was written")
    func settingsText() throws {
        let text = "{\n  \"b\": 1.10,\n  \"a\": { \"z\": [1,2], \"y\": \"}\\\"{\" },\n  \"url\": \"http://x/y\"\n}\n"
        #expect(try JSONText.setting(["a", "z"], to: "true", in: text) == text.replacingOccurrences(of: "[1,2]", with: "true"))
        #expect(try JSONText.setting(["a", "y"], to: nil, in: text) == text.replacingOccurrences(of: ", \"y\": \"}\\\"{\"", with: ""))
        #expect(try JSONText.setting(["b"], to: nil, in: text) == text.replacingOccurrences(of: "\"b\": 1.10,\n  ", with: ""))
        #expect(try JSONText.setting(["a", "n"], to: "1", in: text) == text.replacingOccurrences(of: "\"{\" }", with: "\"{\", \"n\": 1 }"))
        #expect(try JSONText.setting(["new", "in"], to: "\"off\"", in: text).hasSuffix("\"http://x/y\",\n  \"new\": {\n    \"in\": \"off\"\n  }\n}\n"))
        #expect(try JSONText.setting(["s", "n"], to: "1", in: "") == "{\n  \"s\": {\n    \"n\": 1\n  }\n}\n")
        #expect(throws: (any Error).self) { try JSONText.setting(["b", "c"], to: "1", in: text) }
        #expect(throws: (any Error).self) { try JSONText.setting(["b"], to: "1", in: "{ // no\n}") }
    }

    @Test("a settings file keeps its link and its mode, is copied first, and is left alone when it changed")
    func settingsFile() throws {
        defer { try? fm.removeItem(at: folder) }
        let real = try write("{\n  \"model\": \"x\"\n}\n", "dotfiles/settings.json", in: folder)
        try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: real.path)
        try fm.createSymbolicLink(at: paths.userSettingsFile, withDestinationURL: real)
        let file = try write(skill, "skills/notes/SKILL.md")
        let notes = try item(.skill, "notes", file)
        let backups = paths.home.appendingPathComponent("backups")

        let off = try OwnExtensions.switching(notes, on: false, paths: paths)
        #expect(off.map(\.key) == ["skillOverrides.notes"] && off[0].after == "\"off\"")
        try SettingsFile.apply(off, backups: backups)
        #expect(try read(real).contains("\"notes\": \"off\""))
        #expect(try fm.destinationOfSymbolicLink(atPath: paths.userSettingsFile.path) == real.path)
        #expect(try fm.attributesOfItem(atPath: real.path)[.posixPermissions] as? Int == 0o640)
        #expect(try fm.contentsOfDirectory(atPath: backups.path).count == 1)
        #expect(try OwnExtensions.switching(notes, on: false, paths: paths).isEmpty)
        // Shown as not there, and it is by now.
        #expect(throws: SettingsError.self) { try SettingsFile.apply(off, backups: backups) }

        try SettingsFile.apply(try OwnExtensions.switching(notes, on: true, paths: paths), backups: backups)
        #expect(try !read(real).contains("notes"))
        try "{ broken".write(to: real, atomically: true, encoding: .utf8)
        #expect(throws: SettingsError.self) { try OwnExtensions.switching(notes, on: false, paths: paths) }
        #expect(try read(real) == "{ broken")
    }

    @Test("a project's is switched in the project's local settings, and a subagent by what is denied")
    func switchingInAProject() throws {
        defer { try? fm.removeItem(at: folder) }
        _ = try write(#"{"skillOverrides":{"notes":"off"},"permissions":{"deny":["Agent(look)","Read(x)"]}}"#, "settings.json")
        let local = project.appendingPathComponent(".claude/settings.local.json")
        let notes = try item(.skill, "notes", write(skill, ".claude/skills/notes/SKILL.md", in: project), project: project)
        let on = try OwnExtensions.switching(notes, on: true, paths: paths)
        #expect(on.map(\.file) == [local] && on[0].after == "\"on\"")

        let look = try item(.agent, "look", write("---\nname: look\ndescription: d\n---\n", "agents/look.md"))
        #expect(try OwnExtensions.switching(look, on: false, paths: paths).isEmpty)
        let allow = try OwnExtensions.switching(look, on: true, paths: paths)
        #expect(allow[0].listChanges == ["- Agent(look)"] && on[0].listChanges == nil)
        try SettingsFile.apply(allow, backups: paths.home.appendingPathComponent("backups"))
        let left = try SettingsFile.read(paths.userSettingsFile)
        #expect(SettingsFile.value(at: ["permissions", "deny"], in: left) as? [String] == ["Read(x)"])
        _ = try write(#"{"skillOverrides":{"notes":"off"}}"#, "managed/managed-settings.json", in: folder)
        #expect(throws: ExtensionProblem.managed("notes")) {
            try OwnExtensions.switching(notes, on: true, paths: paths, managed: folder.appendingPathComponent("managed"))
        }
        let rule = try item(.rule, "api", write("x", "rules/api.md"))
        #expect(!OwnExtensions.canSwitch(rule))
    }

    @Test("auto-update is set where the marketplace is declared")
    func autoUpdate() throws {
        defer { try? fm.removeItem(at: folder) }
        let settings = try write(#"{"extraKnownMarketplaces":{"a":{"source":{}}},"env":{"DISABLE_AUTOUPDATER":"1"}}"#, "settings.json")
        let known = try write(#"{"a":{"autoUpdate":false},"b":{"autoUpdate":true}}"#, "plugins/known_marketplaces.json")
        #expect(AutoUpdate.state(of: "b", settings: settings, configDir: config) == true)
        #expect(try AutoUpdate.change("a", to: true, settings: settings, configDir: config).map(\.file) == [settings])
        #expect(try AutoUpdate.change("b", to: false, settings: settings, configDir: config).map(\.file) == [known])
        #expect(AutoUpdate.stoppedBy(settings: settings, environment: [:]) == "DISABLE_AUTOUPDATER")
        #expect(AutoUpdate.stoppedBy(settings: settings, environment: ["FORCE_AUTOUPDATE_PLUGINS": "1"]) == nil)
    }

    // MARK: Own files

    @Test("a skill is made whole or not at all, and never over another")
    func creating() throws {
        defer { try? fm.removeItem(at: folder) }
        let draft = ExtensionDraft(kind: .skill, name: "notes", content: skill, files: ["references/a.md": "x"])
        let file = try OwnExtensions.create(draft, in: .project(project.path), paths: paths)
        #expect(file.path == project.path + "/.claude/skills/notes/SKILL.md")
        #expect(try read(file.deletingLastPathComponent().appendingPathComponent("references/a.md")) == "x\n")
        #expect(throws: ExtensionProblem.self) { try OwnExtensions.create(draft, in: .project(project.path), paths: paths) }
        #expect(try fm.contentsOfDirectory(atPath: project.path + "/.claude/skills") == ["notes"])

        var other = draft
        other.files = ["../../x": "x"]
        #expect(OwnExtensions.problem(with: other) == .badFile("../../x"))
        #expect(OwnExtensions.problem(with: ExtensionDraft(kind: .skill, name: "../x", content: skill)) == .badName)
        #expect(OwnExtensions.problem(with: ExtensionDraft(kind: .skill, name: "other", content: skill)) == .otherName("notes"))
        #expect(OwnExtensions.problem(with: .empty(.skill, name: "n")) == .noDescription)
        #expect(OwnExtensions.problem(with: ExtensionDraft(kind: .agent, name: "a", content: "x")) == .noFrontmatter)
        #expect(OwnExtensions.problem(with: ExtensionDraft(kind: .skill, name: "n", content: "---\nname: n\ndescription: >\n  Two\n  lines\n---\n")) == nil)
    }

    @Test("an edit is not written over somebody else's")
    func editing() throws {
        defer { try? fm.removeItem(at: folder) }
        let file = try write(skill, "skills/notes/SKILL.md")
        let notes = try item(.skill, "notes", file)
        let opened = try OwnExtensions.text(of: notes)
        try OwnExtensions.save(opened + "2. Write\n", opened: opened, item: notes, paths: paths)
        #expect(try read(file).hasSuffix("2. Write\n"))
        #expect(throws: ExtensionProblem.changedMeanwhile(file.path)) {
            try OwnExtensions.save(opened, opened: opened, item: notes, paths: paths)
        }
    }

    @Test("only what lies where Claude Code looks can be changed")
    func staysInItsPlace() throws {
        defer { try? fm.removeItem(at: folder) }
        let elsewhere = try write(skill, "skills/notes/SKILL.md", in: folder)
        #expect(throws: ExtensionProblem.self) { try OwnExtensions.trash(try item(.skill, "notes", elsewhere), paths: paths) }
        #expect(throws: ExtensionProblem.self) { try OwnExtensions.trash(try item(.skill, "notes", elsewhere, project: project), paths: paths) }
        let top = try write(skill, "skills/SKILL.md")
        #expect(throws: ExtensionProblem.self) { try OwnExtensions.trash(try item(.skill, "skills", top), paths: paths) }
        let plugins = try write(skill, "skills/p/SKILL.md")
        #expect(throws: ExtensionProblem.self) { try OwnExtensions.trash(try item(.skill, "p", plugins, plugin: true), paths: paths) }
        #expect(fm.fileExists(atPath: elsewhere.path) && fm.fileExists(atPath: plugins.path))
    }

    @Test("deleting moves to the Trash, and of a link only the link")
    func deleting() throws {
        defer { try? fm.removeItem(at: folder) }
        let real = try write(skill, "dotfiles/notes/SKILL.md", in: folder)
        try fm.createDirectory(at: config.appendingPathComponent("skills"), withIntermediateDirectories: true)
        let link = config.appendingPathComponent("skills/notes")
        try fm.createSymbolicLink(at: link, withDestinationURL: real.deletingLastPathComponent())
        let notes = try item(.skill, "notes", link.appendingPathComponent("SKILL.md"))
        #expect(OwnExtensions.linkTarget(of: notes, paths: paths) == real.deletingLastPathComponent().path)

        let copy = try OwnExtensions.copy(notes, to: .project(project.path), paths: paths)
        #expect(try read(copy.appendingPathComponent("SKILL.md")) == skill)
        #expect(throws: ExtensionProblem.self) { try OwnExtensions.copy(notes, to: .project(project.path), paths: paths) }

        let moved = try #require(try OwnExtensions.trash(notes, paths: paths))
        try fm.removeItem(at: moved)
        #expect(fm.fileExists(atPath: real.path))
        #expect((try? fm.attributesOfItem(atPath: link.path)) == nil)
    }

    // MARK: Packaging

    @Test("a package is a marketplace with the files, without what is private")
    func packaging() throws {
        defer { try? fm.removeItem(at: folder) }
        let home = "/Users/somebody"
        let file = try write(skill + "See \(home)/x\ntoken: ghp_abcdefghijklmnop\nto a@corp.co.jp\n", "skills/notes/SKILL.md")
        for (path, text) in [("scripts/run.sh", "#!/bin/sh"), (".env", "KEY=1"), (".git/config", "x"), ("id_rsa", "x")] { _ = try write(text, "skills/notes/\(path)") }
        try fm.createSymbolicLink(at: config.appendingPathComponent("skills/notes/out"), withDestinationURL: folder)
        let items = [
            try item(.skill, "notes", file), try item(.agent, "look", write("---\nname: look\ndescription: d\n---\n", "agents/look.md")),
            try item(.rule, "api", write("x", "rules/api.md")),
        ]
        #expect(items.map(ExtensionPackage.canHold) == [true, true, false])
        let findings = try ExtensionPackage.review(items, paths: paths, home: home)
        #expect(Set(findings.map(\.kind)) == [.secret, .homePath, .email, .link, .leftOut])
        #expect(findings.contains { $0.kind == .secret && $0.place == "skills/notes/SKILL.md:8" })

        let target = folder.appendingPathComponent("out", isDirectory: true)
        var package = ExtensionPackage(name: "team-tools", description: "Ours", author: "Team")
        #expect(ExtensionPackage.nextVersion(of: "team-tools", in: target) == "1.0.0")
        let made = try package.write(items, to: target, paths: paths)
        let plugin = target.appendingPathComponent("plugins/team-tools")
        #expect(try fm.subpathsOfDirectory(atPath: plugin.path).sorted() == [
            ".claude-plugin", ".claude-plugin/plugin.json", "agents", "agents/look.md", "skills", "skills/notes", "skills/notes/SKILL.md",
            "skills/notes/scripts", "skills/notes/scripts/run.sh",
        ])
        #expect(fm.fileExists(atPath: made.archive.path) && made.marketplace == "team-tools-marketplace")
        #expect(ExtensionPackage.nextVersion(of: "team-tools", in: target) == "1.0.1")

        package.name = "more"
        _ = try package.write([items[1]], to: target, paths: paths)
        let market = try SettingsFile.read(target.appendingPathComponent(".claude-plugin/marketplace.json"))
        #expect((market["plugins"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == ["team-tools", "more"])
        #expect(market["name"] as? String == "team-tools-marketplace")

        #expect(throws: ExtensionPackage.Failure.self) { try package.write(items, to: project.deletingLastPathComponent(), paths: paths) }
        package.version = "1"
        #expect(throws: ExtensionPackage.Failure.badVersion) { try package.write(items, to: target, paths: paths) }
    }

    // MARK: Making from what was recorded

    @Test("what was asked for again and again is proposed first, and only what would be a new file")
    func proposing() throws {
        defer { try? fm.removeItem(at: folder) }
        func candidate(_ kind: String, _ action: String, _ path: String, _ language: String = "markdown") -> [String: Any] {
            ["id": kind, "kind": kind, "action": action, "title": kind, "roi": ["occurrences": 3, "sessions": 2],
             "evidence": [["quote": "do it"]], "draft": ["path": path, "language": language, "content": skill]]
        }
        let data = try JSONSerialization.data(withJSONObject: ["candidates": [
            candidate("context-bloat", "new", "/c/agents/a.md"), candidate("repeated-prompt", "new", "/c/skills/notes/SKILL.md"),
            candidate("repeated-sequence", "improve", "/c/skills/x/SKILL.md"), candidate("repeated-instruction", "new", "/c/CLAUDE.md", "diff"),
            candidate("allow", "new", "/c/settings.json", "json"),
        ]])
        let found = ExtensionProposal.all(in: data)
        #expect(found.map(\.reason) == [.repeatedPrompt, .contextBloat])
        #expect(found[0].draft.kind == .skill && found[0].quotes == ["do it"] && found[0].occurrences == 3)
    }

    @Test("a plugin is looked into only inside its marketplace's folder")
    func previewing() throws {
        defer { try? fm.removeItem(at: folder) }
        _ = try write(skill, "m/p/skills/notes/SKILL.md", in: folder)
        _ = try write("{}", "m/p/.mcp.json", in: folder)
        let market = PluginMarketplace(name: "m", source: "", autoUpdate: nil, folder: folder.path + "/m")
        func plugin(_ source: String) throws -> AvailablePlugin {
            try JSONDecoder().decode(AvailablePlugin.self, from: Data(#"{"pluginId":"p@m","name":"p","source":"\#(source)"}"#.utf8))
        }
        let preview = try #require(PluginPreview(try plugin("./p"), in: market))
        #expect(preview.skills == ["notes"] && preview.hasServers && !preview.hasHooks)
        #expect(PluginPreview(try plugin("./../shop"), in: market) == nil)
        #expect(PluginPreview(try plugin("https://x"), in: market) == nil)
    }

    @Test("a model's answer becomes a draft with its files, and the request reaches it")
    func making() async throws {
        defer { try? fm.removeItem(at: folder) }
        let answer = "Because it was asked 3 times.\n\n`skills/notes/SKILL.md`\n\n````markdown\n\(skill)````\n\n`skills/notes/scripts/a.sh`\n\n````sh\nls\n````\n"
        let claude = try write("#!/bin/sh\ncat > '\(folder.path)/prompt'\ncat <<'END'\n\(answer)\nEND\n", "bin/claude", in: folder)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        let analysis = try JSONSerialization.data(withJSONObject: ["related": [["prompt": "earlier one"]], "candidates": [], "setup": [:]] as [String: Any])
        let made = try await ExtensionMaker.make(
            request: "release notes", kind: nil, place: .personal, analysisData: analysis, backend: .claudeCLI(claude, model: nil), languageCode: "en")
        #expect(made.draft.kind == .skill && made.draft.name == "notes" && made.draft.files.keys.sorted() == ["scripts/a.sh"])
        #expect(made.notes == "Because it was asked 3 times.")
        #expect(OwnExtensions.problem(with: made.draft) == nil)
        let prompt = try read(folder.appendingPathComponent("prompt"))
        #expect(prompt.contains("<request>\nrelease notes\n</request>") && prompt.contains("earlier one"))
        #expect(throws: ExtensionMaker.Failure.self) { try ExtensionMaker.parse("I cannot.") }
        #expect(ExtensionDraft(path: "/w/.claude/settings.json", content: "") == nil)
    }
}
