import Foundation

/// Structured Markdown block AST for native SwiftUI rendering (headings, GFM tables, fenced code
/// blocks, blockquotes, bullet/numbered lists, horizontal rules, and paragraphs).
public enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case codeBlock(language: String?, code: String)
    case blockquote([String])
    case unorderedList([ListItem])
    case orderedList([ListItem])
    case table(headers: [String], alignments: [TableAlignment], rows: [[String]])
    case divider

    public struct ListItem: Equatable, Sendable {
        public let indent: Int
        public let marker: String
        public let text: String

        public init(indent: Int, marker: String, text: String) {
            self.indent = indent
            self.marker = marker
            self.text = text
        }
    }

    public enum TableAlignment: Equatable, Sendable {
        case leading
        case center
        case trailing
    }
}

public enum MarkdownParser {
    public static func parse(_ markdown: String) -> [MarkdownBlock] {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [MarkdownBlock] = []
        var i = 0

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Skip blank lines
            if trimmed.isEmpty {
                i += 1
                continue
            }

            // 1. Fenced code block (``` or ```` or ~~~)
            if let fence = parseFenceOpen(trimmed) {
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    let closeTrimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    if isFenceClose(closeTrimmed, char: fence.char, minCount: fence.count) {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                blocks.append(.codeBlock(language: fence.lang, code: codeLines.joined(separator: "\n")))
                continue
            }

            // 2. Horizontal rule (---, ***, ___)
            if isHorizontalRule(trimmed) {
                blocks.append(.divider)
                i += 1
                continue
            }

            // 3. ATX Heading (# .. ######)
            if let heading = parseHeading(trimmed) {
                blocks.append(.heading(level: heading.level, text: heading.text))
                i += 1
                continue
            }

            // 4. GFM Table (header row + separator row)
            if i + 1 < lines.count,
               let alignments = parseTableSeparator(lines[i + 1]),
               line.contains("|")
            {
                let headers = splitTableRow(line)
                if headers.count == alignments.count && !headers.isEmpty {
                    var rows: [[String]] = []
                    i += 2
                    while i < lines.count {
                        let rowLine = lines[i]
                        let rowTrimmed = rowLine.trimmingCharacters(in: .whitespaces)
                        if rowTrimmed.isEmpty || !rowLine.contains("|") {
                            break
                        }
                        var cells = splitTableRow(rowLine)
                        if cells.count < headers.count {
                            cells.append(contentsOf: Array(repeating: "", count: headers.count - cells.count))
                        } else if cells.count > headers.count {
                            cells = Array(cells.prefix(headers.count))
                        }
                        rows.append(cells)
                        i += 1
                    }
                    blocks.append(.table(headers: headers, alignments: alignments, rows: rows))
                    continue
                }
            }

            // 5. Blockquote (> ...)
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count {
                    let qt = lines[i].trimmingCharacters(in: .whitespaces)
                    if qt.hasPrefix(">") {
                        var body = String(qt.dropFirst())
                        if body.hasPrefix(" ") { body.removeFirst() }
                        quoteLines.append(body)
                        i += 1
                    } else if qt.isEmpty {
                        break
                    } else {
                        break
                    }
                }
                blocks.append(.blockquote(quoteLines))
                continue
            }

            // 6. Unordered list (- / * / +)
            if let firstItem = parseUnorderedItem(line) {
                var items = [firstItem]
                i += 1
                while i < lines.count {
                    if let next = parseUnorderedItem(lines[i]) {
                        items.append(next)
                        i += 1
                    } else if lines[i].hasPrefix("  ") && !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                        // Continuation line of previous bullet
                        let prev = items.removeLast()
                        let cont = lines[i].trimmingCharacters(in: .whitespaces)
                        items.append(.init(indent: prev.indent, marker: prev.marker, text: prev.text + "\n" + cont))
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.unorderedList(items))
                continue
            }

            // 7. Ordered list (1. / 2.)
            if let firstItem = parseOrderedItem(line) {
                var items = [firstItem]
                i += 1
                while i < lines.count {
                    if let next = parseOrderedItem(lines[i]) {
                        items.append(next)
                        i += 1
                    } else if lines[i].hasPrefix("  ") && !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                        let prev = items.removeLast()
                        let cont = lines[i].trimmingCharacters(in: .whitespaces)
                        items.append(.init(indent: prev.indent, marker: prev.marker, text: prev.text + "\n" + cont))
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.orderedList(items))
                continue
            }

            // 8. Paragraph (collect until next blank line or block starter)
            var paraLines = [line]
            i += 1
            while i < lines.count {
                let next = lines[i]
                let nextTrim = next.trimmingCharacters(in: .whitespaces)
                if nextTrim.isEmpty
                    || parseFenceOpen(nextTrim) != nil
                    || parseHeading(nextTrim) != nil
                    || isHorizontalRule(nextTrim)
                    || nextTrim.hasPrefix(">")
                    || parseUnorderedItem(next) != nil
                    || parseOrderedItem(next) != nil
                    || (i + 1 < lines.count && next.contains("|") && parseTableSeparator(lines[i + 1]) != nil)
                {
                    break
                }
                paraLines.append(next)
                i += 1
            }
            blocks.append(.paragraph(paraLines.joined(separator: "\n")))
        }

        return blocks
    }

    // MARK: - Helpers

    private static func parseFenceOpen(_ trimmed: String) -> (char: Character, count: Int, lang: String?)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        var count = 0
        for ch in trimmed {
            if ch == first { count += 1 } else { break }
        }
        guard count >= 3 else { return nil }
        let rest = String(trimmed.dropFirst(count)).trimmingCharacters(in: .whitespaces)
        if first == "`" && rest.contains("`") { return nil }
        return (first, count, rest.isEmpty ? nil : rest)
    }

    private static func isFenceClose(_ trimmed: String, char: Character, minCount: Int) -> Bool {
        guard trimmed.count >= minCount else { return false }
        return trimmed.allSatisfy { $0 == char }
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let stripped = trimmed.replacingOccurrences(of: " ", with: "")
        guard stripped.count >= 3, let first = stripped.first, first == "-" || first == "*" || first == "_" else {
            return false
        }
        return stripped.allSatisfy { $0 == first }
    }

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        var level = 0
        for ch in trimmed {
            if ch == "#" { level += 1 } else { break }
        }
        guard (1...6).contains(level) else { return nil }
        let rest = String(trimmed.dropFirst(level))
        guard rest.hasPrefix(" ") || rest.hasPrefix("\t") else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : (level, text)
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func parseTableSeparator(_ line: String) -> [MarkdownBlock.TableAlignment]? {
        guard line.contains("|") else { return nil }
        let cells = splitTableRow(line)
        guard !cells.isEmpty else { return nil }
        var alignments: [MarkdownBlock.TableAlignment] = []
        for cell in cells {
            let trimmed = cell.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            let left = trimmed.hasPrefix(":")
            let right = trimmed.hasSuffix(":")
            let core = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard core.count >= 1 && core.allSatisfy({ $0 == "-" }) else { return nil }
            if left && right { alignments.append(.center) }
            else if right { alignments.append(.trailing) }
            else { alignments.append(.leading) }
        }
        return alignments
    }

    private static func leadingSpaces(_ line: String) -> Int {
        var count = 0
        for ch in line {
            if ch == " " { count += 1 }
            else if ch == "\t" { count += 2 }
            else { break }
        }
        return count
    }

    private static func parseUnorderedItem(_ line: String) -> MarkdownBlock.ListItem? {
        let indent = leadingSpaces(line)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2,
              let first = trimmed.first,
              (first == "-" || first == "*" || first == "+")
        else {
            return nil
        }
        let after = trimmed.dropFirst()
        guard after.first == " " || after.first == "\t" else { return nil }
        let text = String(after).trimmingCharacters(in: .whitespaces)
        return .init(indent: indent / 2, marker: "•", text: text)
    }

    private static func parseOrderedItem(_ line: String) -> MarkdownBlock.ListItem? {
        let indent = leadingSpaces(line)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var digits = ""
        for ch in trimmed {
            if ch.isNumber { digits.append(ch) } else { break }
        }
        guard !digits.isEmpty else { return nil }
        let rest = trimmed.dropFirst(digits.count)
        guard (rest.hasPrefix(". ") || rest.hasPrefix(") ")) else { return nil }
        let text = String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        return .init(indent: indent / 2, marker: "\(digits).", text: text)
    }
}
