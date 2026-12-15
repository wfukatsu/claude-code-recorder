import Foundation

/// Reads `prompt-coach` reports and run history under `~/.ccrec/prompt-coach/` (read-only).
public struct PromptCoachReport: Identifiable, Equatable, Sendable {
    public let id: String
    public let url: URL
    public let fileName: String
    public let modifiedAt: Date
    public let title: String
    public let markdown: String

    public init(url: URL, modifiedAt: Date, markdown: String) {
        self.id = url.lastPathComponent
        self.url = url
        self.fileName = url.lastPathComponent
        self.modifiedAt = modifiedAt
        self.markdown = markdown
        let firstHeading = markdown
            .split(separator: "\n", maxSplits: 10, omittingEmptySubsequences: true)
            .first(where: { $0.hasPrefix("#") })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) }
        self.title = firstHeading ?? url.deletingPathExtension().lastPathComponent
    }
}

public struct PromptCoachRun: Identifiable, Equatable, Sendable {
    public let id: String
    public let timestamp: Date
    public let targetKind: String
    public let sessionId: String?
    public let since: String?
    public let until: String?
    public let rates: [String: Double]
    public let findings: [String]
}

public enum PromptCoachStore {
    public static func reportsDirectory(paths: CCRecPaths) -> URL {
        paths.home.appendingPathComponent("prompt-coach/reports", isDirectory: true)
    }

    public static func runsDirectory(paths: CCRecPaths) -> URL {
        paths.home.appendingPathComponent("prompt-coach/runs", isDirectory: true)
    }

    public static func loadReports(paths: CCRecPaths) -> [PromptCoachReport] {
        let dir = reportsDirectory(paths: paths)
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var reports: [PromptCoachReport] = []
        for url in urls where url.pathExtension.lowercased() == "md" {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            reports.append(PromptCoachReport(url: url, modifiedAt: mtime, markdown: text))
        }
        return reports.sorted { $0.modifiedAt > $1.modifiedAt }
    }

    public static func loadRuns(paths: CCRecPaths) -> [PromptCoachRun] {
        let dir = runsDirectory(paths: paths)
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var runs: [PromptCoachRun] = []
        for url in urls where url.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: url),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                continue
            }
            let target = obj["target"] as? [String: Any]
            let targetKind = target?["kind"] as? String ?? "all"
            let sessionId = target?["sessionId"] as? String
            let since = obj["since"] as? String
            let until = obj["until"] as? String
            let rawRates = obj["rates"] as? [String: Any] ?? [:]
            var rates: [String: Double] = [:]
            for (k, v) in rawRates {
                if let num = v as? NSNumber {
                    rates[k] = num.doubleValue
                }
            }
            let findings = obj["findings"] as? [String] ?? []
            let ts = SpoolQueue.parseISO8601(obj["at"] as? String)
                ?? SpoolQueue.parseISO8601(until)
                ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? Date()
            runs.append(PromptCoachRun(
                id: url.lastPathComponent,
                timestamp: ts,
                targetKind: targetKind,
                sessionId: sessionId,
                since: since,
                until: until,
                rates: rates,
                findings: findings
            ))
        }
        return runs.sorted { $0.timestamp < $1.timestamp }
    }
}
