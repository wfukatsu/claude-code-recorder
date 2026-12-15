import AppKit
import CCRecCore
import SwiftUI

/// Native SwiftUI Markdown preview renderer supporting headings, GFM tables, fenced code blocks
/// (with copy button), blockquotes, nested lists, horizontal rules, and inline formatting.
struct MarkdownPreviewView: View {
    let markdown: String
    var compact: Bool = false

    private var blocks: [MarkdownBlock] {
        MarkdownParser.parse(markdown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            headingView(level: level, text: text)

        case .paragraph(let text):
            inlineText(text)
                .font(compact ? .body : .body)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)

        case .codeBlock(let language, let code):
            CodeBlockCardView(language: language, code: code)

        case .blockquote(let lines):
            HStack(alignment: .top, spacing: 0) {
                Rectangle()
                    .fill(CCRecTheme.accent)
                    .frame(width: 3)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        if line.trimmingCharacters(in: .whitespaces).isEmpty {
                            Spacer().frame(height: 4)
                        } else {
                            inlineText(line)
                                .font(.callout)
                                .foregroundStyle(.primary.opacity(0.9))
                                .lineSpacing(3)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(CCRecTheme.codeBg.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
            .clipShape(RoundedRectangle(cornerRadius: 6))

        case .unorderedList(let items), .orderedList(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.marker)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(CCRecTheme.accent)
                            .frame(minWidth: 16, alignment: .trailing)
                        inlineText(item.text)
                            .font(.body)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(min(item.indent, 4) * 16))
                }
            }

        case .table(let headers, let alignments, let rows):
            MarkdownTableView(headers: headers, alignments: alignments, rows: rows)

        case .divider:
            Divider()
                .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func headingView(level: Int, text: String) -> some View {
        switch level {
        case 1:
            inlineText(text)
                .font(compact ? .title3 : .title)
                .fontWeight(.bold)
                .padding(.top, compact ? 2 : 6)
        case 2:
            VStack(alignment: .leading, spacing: 6) {
                inlineText(text)
                    .font(compact ? .headline : .title2)
                    .fontWeight(.semibold)
                Divider()
            }
            .padding(.top, compact ? 4 : 10)
        case 3:
            inlineText(text)
                .font(compact ? .subheadline : .title3)
                .fontWeight(.semibold)
                .foregroundStyle(CCRecTheme.accent)
                .padding(.top, compact ? 2 : 6)
        default:
            inlineText(text)
                .font(.headline)
                .fontWeight(.semibold)
                .padding(.top, 2)
        }
    }

    private func inlineText(_ raw: String) -> Text {
        if let attr = try? AttributedString(
            markdown: raw,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attr)
        }
        return Text(raw)
    }
}

private struct CodeBlockCardView: View {
    let language: String?
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language?.isEmpty == false ? language! : "text")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption2)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.05))

            Divider()

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(.callout, design: .monospaced))
                    .lineSpacing(3)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(CCRecTheme.codeBg, in: RoundedRectangle(cornerRadius: 7))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(Color.primary.opacity(0.1), lineWidth: 1)
        )
    }
}

private struct MarkdownTableView: View {
    let headers: [String]
    let alignments: [MarkdownBlock.TableAlignment]
    let rows: [[String]]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                // Header row
                GridRow {
                    ForEach(Array(headers.enumerated()), id: \.offset) { col, text in
                        cellText(text, bold: true)
                            .frame(maxWidth: .infinity, alignment: alignment(for: col))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(CCRecTheme.codeBg)
                    }
                }

                Divider().gridCellUnsizedAxes(.horizontal)

                // Data rows
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, cells in
                    GridRow {
                        ForEach(Array(cells.enumerated()), id: \.offset) { col, text in
                            cellText(text, bold: false)
                                .frame(maxWidth: .infinity, alignment: alignment(for: col))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(rowIdx % 2 == 1 ? CCRecTheme.codeBg.opacity(0.4) : Color.clear)
                        }
                    }
                    if rowIdx < rows.count - 1 {
                        Divider().gridCellUnsizedAxes(.horizontal)
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.primary.opacity(0.12), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    private func alignment(for col: Int) -> Alignment {
        guard col < alignments.count else { return .leading }
        switch alignments[col] {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func cellText(_ raw: String, bold: Bool) -> some View {
        let base: Text = {
            if let attr = try? AttributedString(
                markdown: raw,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            ) {
                return Text(attr)
            }
            return Text(raw)
        }()
        return base
            .font(bold ? .caption.weight(.semibold) : .caption)
            .monospacedDigit()
    }
}
