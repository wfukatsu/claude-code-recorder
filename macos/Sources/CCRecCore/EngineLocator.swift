import Foundation

public struct DaemonEndpoint: Codable, Equatable, Sendable {
    public let port: Int
    public let token: String
    public let pid: Int32
    public let protocolVersion: Int

    public init(port: Int, token: String, pid: Int32, protocolVersion: Int = 1) {
        self.port = port
        self.token = token
        self.pid = pid
        self.protocolVersion = protocolVersion
    }

    public var baseURL: URL {
        URL(string: "http://127.0.0.1:\(port)")!
    }

    public static func load(from paths: CCRecPaths) -> DaemonEndpoint? {
        guard let data = try? Data(contentsOf: paths.daemonFile),
              let endpoint = try? JSONDecoder().decode(DaemonEndpoint.self, from: data),
              endpoint.port > 0,
              !endpoint.token.isEmpty
        else {
            return nil
        }
        return endpoint
    }
}

public struct EngineRuntime: Sendable {
    public let javaExecutable: URL
    public let jarURL: URL
    public let nativeLibDir: URL?
    public let sharedArchive: URL?

    public init(javaExecutable: URL, jarURL: URL, nativeLibDir: URL? = nil, sharedArchive: URL? = nil) {
        self.javaExecutable = javaExecutable
        self.jarURL = jarURL
        self.nativeLibDir = nativeLibDir
        self.sharedArchive = sharedArchive
    }

    /// Builds JVM arguments for launching `dev.ccrec.cli.Main`.
    public func javaArguments(home: URL, engineArgs: [String], daemonSizing: Bool = false) -> [String] {
        var args: [String] = []
        args.append("-Djava.awt.headless=true")
        if daemonSizing {
            // Screens that read whole sessions hold one in memory at a time, and a session of tens of
            // thousands of records takes a quarter of a gigabyte.
            args.append(contentsOf: ["-Xms24m", "-Xmx512m", "-XX:+UseSerialGC"])
        }
        if let nativeLibDir {
            args.append("-Dorg.sqlite.lib.path=\(nativeLibDir.path)")
        }
        if let sharedArchive, FileManager.default.fileExists(atPath: sharedArchive.path) {
            args.append("-XX:SharedArchiveFile=\(sharedArchive.path)")
        }
        let drivers = home.appendingPathComponent("drivers", isDirectory: true).appendingPathComponent("*").path
        let classpath = "\(jarURL.path):\(drivers)"
        args.append(contentsOf: ["-cp", classpath, "dev.ccrec.cli.Main"])
        args.append(contentsOf: engineArgs)
        args.append(contentsOf: ["--home", home.path])
        return args
    }
}

/// Locates the bundled or system Java runtime and `ccrec-engine.jar`.
public enum EngineLocator {
    public static func resolve(
        bundle: Bundle = .main,
        executableURL: URL? = Bundle.main.executableURL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> EngineRuntime? {
        guard let java = findJava(bundle: bundle, executableURL: executableURL, environment: environment),
              let jar = findJar(bundle: bundle, executableURL: executableURL, environment: environment)
        else {
            return nil
        }
        let resources = resourcesDirectory(bundle: bundle, executableURL: executableURL)
        let nativeDir = resources?.appendingPathComponent("engine/native", isDirectory: true)
        let existingNative = nativeDir.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        let archive = resources?.appendingPathComponent("engine/ccrec.jsa", isDirectory: false)
        let existingArchive = archive.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        return EngineRuntime(javaExecutable: java, jarURL: jar, nativeLibDir: existingNative, sharedArchive: existingArchive)
    }

    public static func findJava(
        bundle: Bundle = .main,
        executableURL: URL? = Bundle.main.executableURL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        let fm = FileManager.default
        if let res = resourcesDirectory(bundle: bundle, executableURL: executableURL) {
            let bundled = res.appendingPathComponent("runtime/bin/java", isDirectory: false)
            if fm.isExecutableFile(atPath: bundled.path) {
                return bundled
            }
        }
        if let override = environment["CCREC_JAVA"], !override.isEmpty {
            let url = URL(fileURLWithPath: override)
            if fm.isExecutableFile(atPath: url.path) { return url }
        }
        if let javaHome = environment["JAVA_HOME"], !javaHome.isEmpty {
            let url = URL(fileURLWithPath: javaHome).appendingPathComponent("bin/java")
            if fm.isExecutableFile(atPath: url.path) { return url }
        }
        let candidates = [
            "/usr/bin/java",
            "/opt/homebrew/opt/openjdk@17/bin/java",
            "/opt/homebrew/opt/openjdk/bin/java",
            "/usr/local/opt/openjdk@17/bin/java",
            "/usr/local/opt/openjdk/bin/java",
        ]
        if let pathEnv = environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent("java")
                if fm.isExecutableFile(atPath: candidate.path) {
                    return candidate
                }
            }
        }
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    public static func findJar(
        bundle: Bundle = .main,
        executableURL: URL? = Bundle.main.executableURL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        let fm = FileManager.default
        if let override = environment["CCREC_JAR"], !override.isEmpty {
            let url = URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
            if fm.fileExists(atPath: url.path) { return url }
        }
        if let res = resourcesDirectory(bundle: bundle, executableURL: executableURL) {
            let bundled = res.appendingPathComponent("engine/ccrec-engine.jar", isDirectory: false)
            if fm.fileExists(atPath: bundled.path) { return bundled }
        }
        // Development fallback: search upwards from executable and current working directory for lib/ccrec-engine.jar.
        var searchStarts: [URL] = [URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)]
        if let exec = executableURL {
            searchStarts.append(exec.resolvingSymlinksInPath().deletingLastPathComponent())
        }
        for start in searchStarts {
            var dirPath = (start.path as NSString).standardizingPath
            for _ in 0..<8 {
                let candidatePath = (dirPath as NSString).appendingPathComponent("lib/ccrec-engine.jar")
                if fm.fileExists(atPath: candidatePath) {
                    return URL(fileURLWithPath: candidatePath, isDirectory: false)
                }
                let parent = (dirPath as NSString).deletingLastPathComponent
                if parent.isEmpty || parent == dirPath { break }
                dirPath = parent
            }
        }
        return nil
    }

    /// Detects the major Java version of `javaExecutable`, or `nil` if unrunnable.
    public static func javaMajorVersion(javaExecutable: URL) -> Int? {
        let process = Process()
        process.executableURL = javaExecutable
        process.arguments = ["-version"]
        let errPipe = Pipe()
        let outPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = outPipe
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        let combined = (String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
            + (String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
        guard let regex = try? NSRegularExpression(pattern: #"version "(\d+)(?:\.(\d+))?"#),
              let match = regex.firstMatch(in: combined, range: NSRange(combined.startIndex..., in: combined)),
              let r1 = Range(match.range(at: 1), in: combined)
        else {
            return nil
        }
        let major = String(combined[r1])
        if major == "1", let r2 = Range(match.range(at: 2), in: combined) {
            return Int(combined[r2])
        }
        return Int(major)
    }

    private static func resourcesDirectory(bundle: Bundle, executableURL: URL?) -> URL? {
        if let res = bundle.resourceURL, res.path.hasSuffix(".app/Contents/Resources") {
            return res
        }
        if let exec = executableURL?.resolvingSymlinksInPath() {
            // Case 1: CCRec.app/Contents/Resources/bin/ccrec -> CCRec.app/Contents/Resources
            let parent2 = exec.deletingLastPathComponent().deletingLastPathComponent()
            if parent2.lastPathComponent == "Resources", FileManager.default.fileExists(atPath: parent2.path) {
                return parent2
            }
            // Case 2: CCRec.app/Contents/MacOS/CCRec -> CCRec.app/Contents/Resources
            let res = parent2.appendingPathComponent("Resources", isDirectory: true)
            if FileManager.default.fileExists(atPath: res.path) {
                return res
            }
        }
        return nil
    }

    /// Spawns a detached background `ingest` process (fallback when the app daemon is not running).
    public static func spawnDetachedIngest(
        runtime: EngineRuntime,
        paths: CCRecPaths,
        sessionId: String,
        eventName: String
    ) {
        let fm = FileManager.default
        let logFile = paths.ingestLogFile
        if let attrs = try? fm.attributesOfItem(atPath: logFile.path),
           let size = attrs[.size] as? NSNumber,
           size.intValue > 1024 * 1024
        {
            let rotated = URL(fileURLWithPath: logFile.path + ".1")
            try? fm.removeItem(at: rotated)
            try? fm.moveItem(at: logFile, to: rotated)
        }
        if !fm.fileExists(atPath: logFile.path) {
            fm.createFile(atPath: logFile.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: logFile) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        let line = "\(SpoolQueue.formatISO8601()) \(eventName) \(sessionId)\n"
        try? handle.write(contentsOf: Data(line.utf8))

        let process = Process()
        process.executableURL = runtime.javaExecutable
        process.arguments = runtime.javaArguments(home: paths.home, engineArgs: ["ingest", "--session", sessionId])
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = handle
        try? process.run()
    }
}
