import CCRecCore
import Foundation

private let ccrecVersion = "1.8.0"

private let helpText = """
ccrec — record Claude Code exchanges per account, through ScalarDB (macOS native CLI)

Setup
  ccrec init                     create ~/.ccrec with a SQLite configuration
  ccrec install-hooks            add the recording hooks to ~/.claude/settings.json
      --project                  … to ./.claude/settings.json instead
      --settings <file>          … to a specific settings file
  ccrec uninstall-hooks          remove them (same options)
  ccrec doctor                   check Java, the engine, the configuration, the hooks and
                                 that what the hooks queued is being recorded

Recording
  ccrec import <file|dir>...     record existing transcripts (*.jsonl) under your account
  ccrec ingest                   record everything the hooks queued

Reading
  ccrec whoami                   the account recordings are filed under
  ccrec sessions [--limit n] [--account <id>] [--day yyyymmdd [--org <id>]] [--json]
  ccrec show <session-id> [--full] [--kind k1,k2] [--json]
  ccrec summary <session-id> [--json]
  ccrec usage [<session-id>...] [--json]
  ccrec optimize [all | session:<id> | <project dir>] [--days n | --since <date>] [--until <date>]
               [--category skills|instructions|hooks|agents|permissions] [--limit n]
                                 what your sessions say about your Claude Code setup: Skills,
                                 CLAUDE.md, hooks, subagents, permissions worth having, as JSON
                                 with drafts; it changes nothing
  ccrec export <session-id>... [--out <dir|file.md|->] [--lang en|ja] [--no-tools]
               [--no-thinking] [--max-output n]

Browsing & Daemon
  ccrec ui [--port n] [--no-open]
  ccrec daemon [--port n]

Deleting
  ccrec delete <session-id>...
  ccrec delete --before <yyyy-mm-dd> | --older-than <n>d [--dry-run] [--account <id>]

Other
  ccrec pause | resume           pause or resume hook recording (~/.ccrec/paused)
  ccrec version
  ccrec help
"""

private func settingsTarget(args: [String], paths: CCRecPaths) throws -> URL {
    if let idx = args.firstIndex(of: "--settings") {
        guard idx + 1 < args.count else {
            throw NSError(domain: "ccrec", code: 2, userInfo: [NSLocalizedDescriptionKey: "--settings needs a file"])
        }
        return URL(fileURLWithPath: (args[idx + 1] as NSString).expandingTildeInPath).standardizedFileURL
    }
    if args.contains("--project") {
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".claude/settings.json")
    }
    return paths.userSettingsFile
}

private func runEngineSync(paths: CCRecPaths, engineArgs: [String], identity: ResolvedIdentity, extraEnv: [String: String] = [:]) -> Int32 {
    guard let runtime = EngineLocator.resolve(executableURL: URL(fileURLWithPath: CommandLine.arguments[0])) else {
        fputs("ccrec: Java 17+ or ccrec-engine.jar not found\n", stderr)
        return 1
    }
    let process = Process()
    process.executableURL = runtime.javaExecutable
    process.arguments = runtime.javaArguments(home: paths.home, engineArgs: engineArgs)
    var env = ProcessInfo.processInfo.environment
    env["CCREC_IDENTITY_JSON"] = identity.jsonString()
    for (k, v) in extraEnv { env[k] = v }
    process.environment = env
    process.standardInput = FileHandle.standardInput
    process.standardOutput = FileHandle.standardOutput
    process.standardError = FileHandle.standardError
    do {
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    } catch {
        fputs("ccrec: could not start Java (\(error.localizedDescription))\n", stderr)
        return 1
    }
}

private func runDoctor(paths: CCRecPaths) -> Int32 {
    let execURL = URL(fileURLWithPath: CommandLine.arguments[0])
    let java = EngineLocator.findJava(executableURL: execURL)
    let major = java.flatMap { EngineLocator.javaMajorVersion(javaExecutable: $0) }
    let jar = EngineLocator.findJar(executableURL: execURL)
    let queue = SpoolQueue.status(paths: paths)
    let stuck = queue.waiting > 0 && (queue.oldestWaiting.map { Date().timeIntervalSince($0) > SpoolQueue.stuckThresholdSeconds } ?? false)
    let fm = FileManager.default

    let checks: [(String, Bool, String)] = [
        ("Java 17 or later", (major ?? 0) >= 17, major.map { "found \($0) at \(java?.path ?? "")" } ?? "java not runnable"),
        ("engine JAR", jar != nil, jar?.path ?? "not found"),
        ("ScalarDB configuration", fm.fileExists(atPath: paths.databaseProperties.path), paths.databaseProperties.path),
        ("hooks installed", HookInstaller.hooksInstalled(in: paths.userSettingsFile), paths.userSettingsFile.path),
        (
            "queued sessions recorded",
            !stuck,
            queue.waiting == 0
                ? "none waiting"
                : "\(queue.waiting) waiting since \(queue.oldestWaiting.map { SpoolQueue.formatISO8601($0) } ?? "?")"
        ),
        ("queue entries readable", queue.unreadable == 0, "\(queue.unreadable) unreadable in \(paths.spoolDir.path)"),
    ]

    for (name, ok, detail) in checks {
        print("\(ok ? "ok  " : "FAIL")  \(name)  (\(detail))")
    }
    if paths.isPaused {
        print("note  recording is currently paused (\(paths.pausedMarker.path))")
    }
    let identity = IdentityResolver.resolve(paths: paths)
    print("account  \(identity.account.accountId)  via \(identity.account.authMethod)")
    return checks.allSatisfy(\.1) ? 0 : 1
}

private func main() -> Int32 {
    let paths = CCRecPaths()
    let args = Array(CommandLine.arguments.dropFirst())
    guard let command = args.first else {
        print(helpText)
        return 0
    }
    let rest = Array(args.dropFirst())

    do {
        switch command {
        case "help", "--help", "-h":
            print(helpText)
            return 0
        case "version", "--version", "-v":
            print(ccrecVersion)
            return 0
        case "hook":
            let data = FileHandle.standardInput.readDataToEndOfFile()
            let text = String(data: data, encoding: .utf8) ?? ""
            let execURL = URL(fileURLWithPath: CommandLine.arguments[0])
            HookProcessor.run(
                input: text,
                paths: paths,
                runtimeProvider: { EngineLocator.resolve(executableURL: execURL) }
            )
            return 0
        case "init":
            let home = try paths.ensureHome()
            print(home.path)
            return 0
        case "install-hooks":
            try paths.ensureHome()
            let target = try settingsTarget(args: rest, paths: paths)
            let execURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
            try HookInstaller.install(in: target, command: HookInstaller.defaultHookCommand(cliExecutable: execURL))
            print("hooks added to \(target.path)")
            return 0
        case "uninstall-hooks":
            let target = try settingsTarget(args: rest, paths: paths)
            try HookInstaller.uninstall(from: target)
            print("hooks removed from \(target.path)")
            return 0
        case "pause":
            try paths.setPaused(true)
            print("recording paused")
            return 0
        case "resume":
            try paths.setPaused(false)
            print("recording resumed")
            return 0
        case "whoami":
            print(IdentityResolver.resolve(paths: paths).jsonString(pretty: true))
            return 0
        case "doctor":
            return runDoctor(paths: paths)
        case "ui":
            try paths.ensureHome()
            let info: [String: Any] = [
                "version": ccrecVersion,
                "hooksInstalled": HookInstaller.hooksInstalled(in: paths.userSettingsFile),
                "settingsPath": paths.userSettingsFile.path,
            ]
            let infoData = try JSONSerialization.data(withJSONObject: info)
            let infoJSON = String(data: infoData, encoding: .utf8) ?? "{}"
            let filtered = rest.filter { $0 != "--no-open" }
            return runEngineSync(
                paths: paths,
                engineArgs: ["ui"] + filtered,
                identity: IdentityResolver.resolve(paths: paths),
                extraEnv: ["CCREC_UI_INFO": infoJSON]
            )
        case "daemon", "ingest", "import", "sessions", "show", "delete", "usage", "summary", "export", "optimize":
            try paths.ensureHome()
            return runEngineSync(
                paths: paths,
                engineArgs: [command] + rest,
                identity: IdentityResolver.resolve(paths: paths)
            )
        default:
            fputs("ccrec: unknown command \"\(command)\"\n\n\(helpText)\n", stderr)
            return 2
        }
    } catch {
        fputs("ccrec: \(error.localizedDescription)\n", stderr)
        return 1
    }
}

exit(main())
