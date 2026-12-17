import CCRecCore
import Foundation
import Testing
@testable import CCRecApp

@Suite("Language of the app")
struct LanguageTests {
    private let en = L10n(language: .en)
    private let ja = L10n(language: .ja)

    private func isJapanese(_ text: String) -> Bool {
        text.range(of: "[ぁ-んァ-ヶ一-龠]", options: .regularExpression) != nil
    }

    @Test("The engine's modes, states and errors are said in the app's language")
    func engine() {
        let states: [EngineState] = [
            .sleeping, .starting, .running(DaemonEndpoint(port: 1, token: "t", pid: 2)),
            .failed(.runtimeMissing), .failed(.handshakeFailed("x")), .failed(.terminatedEarly), .failed(.other("x")),
        ]
        for state in states {
            #expect(!isJapanese(state.label(en)))
            #expect(isJapanese(state.label(ja)))
        }
        for mode in EngineMode.allCases {
            #expect(!isJapanese(mode.title(en) + mode.subtitle(en)))
            #expect(isJapanese(mode.title(ja)) && isJapanese(mode.subtitle(ja)))
        }
    }

    @Test("The reviews' errors are said in the app's language")
    func reviews() {
        let errors: [PromptCoachError] = [
            .missingAPIKey, .claudeCLINotFound, .claudeCLIFailed(1, "x"), .emptyAnalysis,
            .anthropicHTTPError(500, "x"), .invalidAnthropicResponse,
        ]
        for error in errors {
            #expect(!isJapanese(error.text(en)))
            #expect(isJapanese(error.text(ja)))
        }
    }

    @Test("How long ago is said in the app's language")
    func ago() {
        let date = Date().addingTimeInterval(-7200)
        #expect(!isJapanese(Formatters.relativeDate(date, en)))
        #expect(isJapanese(Formatters.relativeDate(date, ja)))
    }

    /// The screens are not run here: their source must not show Japanese that has no English beside it.
    @Test("The status screen and the menu bar window have no text in Japanese only")
    func screens() throws {
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/CCRecApp/Views", isDirectory: true)
        for name in ["StatusView.swift", "MenuBarView.swift"] {
            let source = try String(contentsOf: views.appendingPathComponent(name), encoding: .utf8)
            let localized = #"l\.t\(\s*"(?:[^"\\]|\\.)*","#
            let rest = source.replacingOccurrences(of: localized, with: "", options: .regularExpression)
            #expect(!isJapanese(rest), "\(name)")
        }
    }
}
