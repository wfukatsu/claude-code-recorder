import CCRecCore
import AppKit
import SwiftUI

/// Adaptive color palette aligned with `engine/src/main/resources/ui/app.css`.
enum CCRecTheme {
    static let canvas = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(hex: 0x181715)
            : NSColor(hex: 0xFBFAF8)
    })

    static let surface = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(hex: 0x201F1C)
            : NSColor(hex: 0xFFFFFF)
    })

    static let codeBg = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(hex: 0x262420)
            : NSColor(hex: 0xF3F1ED)
    })

    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(hex: 0xE08A5F)
            : NSColor(hex: 0xB4532A)
    })

    static let good = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(hex: 0x6FBF8C)
            : NSColor(hex: 0x2F7D4F)
    })

    static let bad = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(hex: 0xF08A80)
            : NSColor(hex: 0xB3261E)
    })

    static let info = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(hex: 0x7FB6D3)
            : NSColor(hex: 0x2F6F8F)
    })

    static let muted = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(hex: 0xA09A90)
            : NSColor(hex: 0x6F6A62)
    })
}

private extension NSColor {
    convenience init(hex: UInt32) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }
}

enum Formatters {
    static func tokens(_ value: Int64) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1fM", Double(value) / 1_000_000.0)
        }
        if value >= 10_000 {
            return String(format: "%.1fK", Double(value) / 1_000.0)
        }
        return NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
    }

    static func usd(_ value: Double?) -> String {
        guard let value else { return "–" }
        return String(format: "$%.2f", value)
    }

    static func duration(ms: Int64?) -> String {
        guard let ms else { return "–" }
        let seconds = Int((Double(ms) / 1000.0).rounded())
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return String(format: "%dm%02ds", seconds / 60, seconds % 60) }
        return String(format: "%dh%02dm%02ds", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
    }

    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    static func relativeDate(_ date: Date, _ l: L10n) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: l.isJa ? "ja_JP" : "en_US")
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
