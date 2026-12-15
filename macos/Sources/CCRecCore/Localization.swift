import Foundation

public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system = "system"
    case ja = "ja"
    case en = "en"

    public var id: String { rawValue }

    public var effectiveCode: String {
        switch self {
        case .ja: return "ja"
        case .en: return "en"
        case .system:
            let preferred = Locale.preferredLanguages.first ?? "en"
            return preferred.hasPrefix("ja") ? "ja" : "en"
        }
    }

    public var isJapanese: Bool { effectiveCode == "ja" }

    public var displayName: String {
        switch self {
        case .system: return "System / システム"
        case .ja: return "日本語"
        case .en: return "English"
        }
    }
}

/// Lightweight inline localizer supporting instant runtime switching between Japanese and English.
public struct L10n: Sendable {
    public let isJa: Bool

    public init(language: AppLanguage) {
        self.isJa = language.isJapanese
    }

    public func t(_ ja: String, _ en: String) -> String {
        isJa ? ja : en
    }
}
