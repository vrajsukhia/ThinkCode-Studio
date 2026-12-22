import AppKit
import SwiftUI

struct MarkdownMessageView: View {
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(parseSections(text).enumerated()), id: \.offset) { _, section in
                switch section {
                case .prose(let attributed):
                    Text(attributed)
                        .lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                case .codeBlock(let language, let code):
                    CodeBlockCard(language: language, code: code, isDark: colorScheme == .dark)
                }
            }
        }
        .textSelection(.enabled)
    }

    private enum MarkdownSection {
        case prose(AttributedString)
        case codeBlock(language: String, code: String)
    }

    /// Merges consecutive headings, paragraphs, lists, and blockquotes into a single
    /// unified `AttributedString` so macOS drag-selection flows freely across sections.
    private func parseSections(_ source: String) -> [MarkdownSection] {
        var sections: [MarkdownSection] = []
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")

        var inCode = false
        var codeLang = ""
        var codeLines: [String] = []
        var proseAccumulator = AttributedString()
        var hasProseContent = false

        func appendLinebreakIfNeeded(_ spacing: String = "\n\n") {
            if hasProseContent {
                proseAccumulator.append(AttributedString(spacing))
            }
        }

        func flushProse() {
            if hasProseContent {
                sections.append(.prose(proseAccumulator))
                proseAccumulator = AttributedString()
                hasProseContent = false
            }
        }

        func makeInline(_ raw: String, fontSize: CGFloat, weight: Font.Weight = .regular, color: Color? = nil) -> AttributedString {
            var attr: AttributedString
            if let parsed = try? AttributedString(
                markdown: raw,
                options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            ) {
                attr = parsed
            } else {
                attr = AttributedString(raw)
            }
            let runSnapshots = attr.runs.map { ($0.range, $0.inlinePresentationIntent ?? []) }
            for (range, intent) in runSnapshots {
                if intent.contains(.code) {
                    attr[range].font = .system(size: max(11, fontSize - 0.5), weight: weight, design: .monospaced)
                    attr[range].backgroundColor = Color.primary.opacity(0.08)
                } else if intent.contains(.stronglyEmphasized) {
                    attr[range].font = .system(size: fontSize, weight: .bold)
                } else if intent.contains(.emphasized) {
                    attr[range].font = .system(size: fontSize, weight: weight).italic()
                } else {
                    attr[range].font = .system(size: fontSize, weight: weight)
                }
                if let color {
                    attr[range].foregroundColor = color
                }
            }
            return attr
        }

        var paraLines: [String] = []
        func flushParagraph() {
            let joined = paraLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            paraLines.removeAll()
            guard !joined.isEmpty else { return }
            appendLinebreakIfNeeded("\n\n")
            proseAccumulator.append(makeInline(joined, fontSize: 13))
            hasProseContent = true
        }

        var lastWasListItem = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                flushParagraph()
                lastWasListItem = false
                if inCode {
                    flushProse()
                    sections.append(.codeBlock(language: codeLang, code: codeLines.joined(separator: "\n")))
                    codeLines.removeAll()
                    codeLang = ""
                    inCode = false
                } else {
                    flushProse()
                    codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    inCode = true
                }
                continue
            }

            if inCode {
                codeLines.append(line)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                lastWasListItem = false
                continue
            }

            if trimmed.hasPrefix("### ") {
                flushParagraph()
                lastWasListItem = false
                appendLinebreakIfNeeded("\n\n")
                proseAccumulator.append(makeInline(String(trimmed.dropFirst(4)), fontSize: 13.5, weight: .semibold))
                hasProseContent = true
            } else if trimmed.hasPrefix("## ") {
                flushParagraph()
                lastWasListItem = false
                appendLinebreakIfNeeded("\n\n")
                proseAccumulator.append(makeInline(String(trimmed.dropFirst(3)), fontSize: 15, weight: .semibold))
                hasProseContent = true
            } else if trimmed.hasPrefix("# ") {
                flushParagraph()
                lastWasListItem = false
                appendLinebreakIfNeeded("\n\n")
                proseAccumulator.append(makeInline(String(trimmed.dropFirst(2)), fontSize: 17, weight: .semibold))
                hasProseContent = true
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flushParagraph()
                appendLinebreakIfNeeded(lastWasListItem ? "\n" : "\n\n")
                proseAccumulator.append(makeInline("•  " + String(trimmed.dropFirst(2)), fontSize: 13))
                hasProseContent = true
                lastWasListItem = true
            } else if let dotRange = trimmed.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
                flushParagraph()
                let numPart = trimmed[..<dotRange.upperBound].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
                let rest = String(trimmed[dotRange.upperBound...])
                appendLinebreakIfNeeded(lastWasListItem ? "\n" : "\n\n")
                proseAccumulator.append(makeInline("\(numPart). \(rest)", fontSize: 13))
                hasProseContent = true
                lastWasListItem = true
            } else if trimmed.hasPrefix("> ") {
                flushParagraph()
                lastWasListItem = false
                appendLinebreakIfNeeded("\n\n")
                proseAccumulator.append(makeInline("│ " + String(trimmed.dropFirst(2)), fontSize: 12.5, color: .secondary))
                hasProseContent = true
            } else {
                lastWasListItem = false
                paraLines.append(line)
            }
        }

        if inCode && !codeLines.isEmpty {
            flushProse()
            sections.append(.codeBlock(language: codeLang, code: codeLines.joined(separator: "\n")))
        } else {
            flushParagraph()
            flushProse()
        }

        return sections
    }
}

private struct CodeBlockCard: View {
    let language: String
    let code: String
    let isDark: Bool
    @State private var copied = false

    private var detectedLanguage: CodeLanguage {
        CodeLanguage.detect(fromHint: language)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language.lowercased())
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                        copied = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10))
                        Text(copied ? "Copied" : "Copy")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(copied ? Color.green : Color.secondary)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(isDark ? 0.06 : 0.04))

            Divider()

            ScrollView(.horizontal, showsIndicators: true) {
                Text(SyntaxHighlighter.attributedString(code: code, language: detectedLanguage, fontSize: 12, isDark: isDark))
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isDark ? Color(nsColor: .black).opacity(0.32) : Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.10), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
