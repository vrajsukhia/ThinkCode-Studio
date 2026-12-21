import AppKit
import SwiftUI

enum SyntaxHighlighter {
    struct Palette {
        let plain: NSColor
        let keyword: NSColor
        let string: NSColor
        let comment: NSColor
        let number: NSColor
        let typeName: NSColor
        let attribute: NSColor
        let key: NSColor

        static func adaptive(for isDark: Bool) -> Palette {
            if isDark {
                return Palette(
                    plain: NSColor(calibratedRed: 0.90, green: 0.91, blue: 0.93, alpha: 1.0),
                    keyword: NSColor(calibratedRed: 0.99, green: 0.42, blue: 0.65, alpha: 1.0),
                    string: NSColor(calibratedRed: 0.99, green: 0.56, blue: 0.45, alpha: 1.0),
                    comment: NSColor(calibratedRed: 0.48, green: 0.54, blue: 0.61, alpha: 1.0),
                    number: NSColor(calibratedRed: 0.82, green: 0.72, blue: 0.99, alpha: 1.0),
                    typeName: NSColor(calibratedRed: 0.42, green: 0.82, blue: 0.99, alpha: 1.0),
                    attribute: NSColor(calibratedRed: 0.96, green: 0.78, blue: 0.41, alpha: 1.0),
                    key: NSColor(calibratedRed: 0.51, green: 0.86, blue: 0.68, alpha: 1.0)
                )
            } else {
                return Palette(
                    plain: NSColor(calibratedRed: 0.14, green: 0.15, blue: 0.17, alpha: 1.0),
                    keyword: NSColor(calibratedRed: 0.68, green: 0.10, blue: 0.47, alpha: 1.0),
                    string: NSColor(calibratedRed: 0.77, green: 0.10, blue: 0.09, alpha: 1.0),
                    comment: NSColor(calibratedRed: 0.42, green: 0.47, blue: 0.53, alpha: 1.0),
                    number: NSColor(calibratedRed: 0.11, green: 0.00, blue: 0.81, alpha: 1.0),
                    typeName: NSColor(calibratedRed: 0.09, green: 0.38, blue: 0.58, alpha: 1.0),
                    attribute: NSColor(calibratedRed: 0.51, green: 0.31, blue: 0.00, alpha: 1.0),
                    key: NSColor(calibratedRed: 0.15, green: 0.47, blue: 0.25, alpha: 1.0)
                )
            }
        }
    }

    private struct Rule {
        let regex: NSRegularExpression
        let colorKeyPath: KeyPath<Palette, NSColor>
    }

    private static var ruleCache: [CodeLanguage: [Rule]] = [:]
    private static let cacheLock = NSLock()

    static func highlight(
        textStorage: NSTextStorage,
        language: CodeLanguage,
        font: NSFont,
        isDark: Bool
    ) {
        let source = textStorage.string
        let fullRange = NSRange(location: 0, length: (source as NSString).length)
        guard fullRange.length > 0 else { return }

        let palette = Palette.adaptive(for: isDark)

        // Skip expensive regex pass on very large files (> 250k chars)
        let shouldColor = fullRange.length <= 250_000

        textStorage.beginEditing()
        textStorage.setAttributes([
            .font: font,
            .foregroundColor: palette.plain
        ], range: fullRange)

        if shouldColor, language != .plain {
            let rules = compiledRules(for: language)
            for rule in rules {
                let color = palette[keyPath: rule.colorKeyPath]
                rule.regex.enumerateMatches(in: source, options: [], range: fullRange) { match, _, _ in
                    guard let match else { return }
                    let targetRange = match.numberOfRanges > 1 && match.range(at: 1).location != NSNotFound
                        ? match.range(at: 1)
                        : match.range
                    textStorage.addAttribute(.foregroundColor, value: color, range: targetRange)
                }
            }
        }
        textStorage.endEditing()
    }

    static func attributedString(
        code: String,
        language: CodeLanguage,
        fontSize: CGFloat = 12,
        isDark: Bool = true
    ) -> AttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let storage = NSTextStorage(string: code)
        highlight(textStorage: storage, language: language, font: font, isDark: isDark)
        return (try? AttributedString(storage, including: \.appKit)) ?? AttributedString(code)
    }

    private static func compiledRules(for language: CodeLanguage) -> [Rule] {
        cacheLock.lock()
        if let existing = ruleCache[language] {
            cacheLock.unlock()
            return existing
        }
        cacheLock.unlock()

        let built = buildRules(for: language)
        cacheLock.lock()
        ruleCache[language] = built
        cacheLock.unlock()
        return built
    }

    private static func makeRule(_ pattern: String, _ keyPath: KeyPath<Palette, NSColor>, options: NSRegularExpression.Options = []) -> Rule? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }
        return Rule(regex: regex, colorKeyPath: keyPath)
    }

    private static func buildRules(for language: CodeLanguage) -> [Rule] {
        var rules: [Rule?] = []

        switch language {
        case .swift:
            let keywords = "import|struct|class|enum|protocol|extension|func|var|let|if|else|switch|case|default|for|in|while|repeat|return|guard|defer|do|try|catch|throw|throws|rethrows|async|await|actor|some|any|where|as|is|self|Self|super|init|deinit|private|fileprivate|internal|public|open|static|final|override|mutating|nonmutating|weak|unowned|lazy|true|false|nil|typealias|associatedtype|inout|break|continue|fallthrough"
            rules = [
                makeRule(#"\b\d+(?:\.\d+)?\b"#, \.number),
                makeRule("\\b(?:\(keywords))\\b", \.keyword),
                makeRule(#"\b[A-Z][A-Za-z0-9_]*\b"#, \.typeName),
                makeRule(#"@[A-Za-z_][A-Za-z0-9_]*"#, \.attribute),
                makeRule(#"\"\"\"[\s\S]*?\"\"\"|\"(?:\\.|[^\"\\\n])*\""#, \.string),
                makeRule(#"//.*$"#, \.comment, options: [.anchorsMatchLines]),
                makeRule(#"/\*[\s\S]*?\*/"#, \.comment)
            ]
        case .javascript, .typescript:
            let keywords = "import|export|from|default|const|let|var|function|return|if|else|switch|case|for|of|in|while|do|try|catch|finally|throw|async|await|class|extends|implements|interface|type|enum|new|this|super|true|false|null|undefined|typeof|instanceof|void|yield|break|continue|as|readonly|public|private|protected|static"
            rules = [
                makeRule(#"\b\d+(?:\.\d+)?\b"#, \.number),
                makeRule("\\b(?:\(keywords))\\b", \.keyword),
                makeRule(#"\b[A-Z][A-Za-z0-9_]*\b"#, \.typeName),
                makeRule(#"`(?:\\.|[^`\\])*`|\"(?:\\.|[^\"\\\n])*\"|'(?:\\.|[^'\\\n])*'"#, \.string),
                makeRule(#"//.*$"#, \.comment, options: [.anchorsMatchLines]),
                makeRule(#"/\*[\s\S]*?\*/"#, \.comment)
            ]
        case .python:
            let keywords = "import|from|as|def|class|return|if|elif|else|for|in|while|try|except|finally|raise|with|pass|break|continue|lambda|yield|async|await|and|or|not|is|None|True|False|global|nonlocal|assert|del|match|case"
            rules = [
                makeRule(#"\b\d+(?:\.\d+)?\b"#, \.number),
                makeRule("\\b(?:\(keywords))\\b", \.keyword),
                makeRule(#"@[A-Za-z_][A-Za-z0-9_.]*"#, \.attribute),
                makeRule(#"\b[A-Z][A-Za-z0-9_]*\b"#, \.typeName),
                makeRule(#"\"\"\"[\s\S]*?\"\"\"|'''[\s\S]*?'''|\"(?:\\.|[^\"\\\n])*\"|'(?:\\.|[^'\\\n])*'"#, \.string),
                makeRule(#"#.*$"#, \.comment, options: [.anchorsMatchLines])
            ]
        case .json:
            rules = [
                makeRule(#"\b(?:true|false|null)\b"#, \.keyword),
                makeRule(#"-?\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b"#, \.number),
                makeRule(#"\"(?:\\.|[^\"\\\n])*\""#, \.string),
                makeRule(#"(\"(?:\\.|[^\"\\\n])*\")\s*:"#, \.key)
            ]
        case .yaml:
            rules = [
                makeRule(#"\b(?:true|false|null|yes|no)\b"#, \.keyword),
                makeRule(#"\b\d+(?:\.\d+)?\b"#, \.number),
                makeRule(#"^[\s-]*([A-Za-z0-9_.-]+)\s*:"#, \.key, options: [.anchorsMatchLines]),
                makeRule(#"\"(?:\\.|[^\"\\\n])*\"|'(?:\\.|[^'\\\n])*'"#, \.string),
                makeRule(#"#.*$"#, \.comment, options: [.anchorsMatchLines])
            ]
        case .shell:
            let keywords = "if|then|elif|else|fi|for|in|do|done|while|case|esac|function|return|export|local|readonly|source|echo|exit|cd|set|unset|trap"
            rules = [
                makeRule("\\b(?:\(keywords))\\b", \.keyword),
                makeRule(#"\$[A-Za-z_][A-Za-z0-9_]*|\$\{[^}]+\}"#, \.attribute),
                makeRule(#"\"(?:\\.|[^\"\\])*\"|'[^']*'"#, \.string),
                makeRule(#"#.*$"#, \.comment, options: [.anchorsMatchLines])
            ]
        case .markdown:
            rules = [
                makeRule(#"^#{1,6}\s+.*$"#, \.keyword, options: [.anchorsMatchLines]),
                makeRule(#"`[^`\n]+`"#, \.attribute),
                makeRule(#"\*\*[^*\n]+\*\*"#, \.typeName),
                makeRule(#"\[[^\]]+\]\([^)]+\)"#, \.string),
                makeRule(#"^>\s.*$"#, \.comment, options: [.anchorsMatchLines])
            ]
        case .html:
            rules = [
                makeRule(#"</?[A-Za-z][A-Za-z0-9-]*|/?>|>"#, \.keyword),
                makeRule(#"\s([A-Za-z-:]+)\s*="#, \.attribute),
                makeRule(#"\"(?:\\.|[^\"\\\n])*\"|'(?:\\.|[^'\\\n])*'"#, \.string),
                makeRule(#"<!--[\s\S]*?-->"#, \.comment)
            ]
        case .css:
            rules = [
                makeRule(#"([.#]?[A-Za-z_-][A-Za-z0-9_-]*)\s*\{"#, \.typeName),
                makeRule(#"([a-z-]+)\s*:"#, \.key),
                makeRule(#"#[0-9A-Fa-f]{3,8}\b|\b\d+(?:\.\d+)?(?:px|em|rem|%|vh|vw|s|ms)?\b"#, \.number),
                makeRule(#"\"(?:\\.|[^\"\\\n])*\"|'(?:\\.|[^'\\\n])*'"#, \.string),
                makeRule(#"/\*[\s\S]*?\*/"#, \.comment)
            ]
        case .rust:
            let keywords = "fn|let|mut|const|struct|enum|trait|impl|for|in|while|loop|if|else|match|return|pub|use|mod|crate|self|Self|super|where|as|ref|move|async|await|true|false|Some|None|Ok|Err|unsafe|type|dyn|break|continue"
            rules = [
                makeRule(#"\b\d+(?:\.\d+)?\b"#, \.number),
                makeRule("\\b(?:\(keywords))\\b", \.keyword),
                makeRule(#"\b[A-Z][A-Za-z0-9_]*\b"#, \.typeName),
                makeRule(#"#\[[^\]]+\]"#, \.attribute),
                makeRule(#"\"(?:\\.|[^\"\\\n])*\""#, \.string),
                makeRule(#"//.*$"#, \.comment, options: [.anchorsMatchLines]),
                makeRule(#"/\*[\s\S]*?\*/"#, \.comment)
            ]
        case .go:
            let keywords = "package|import|func|var|const|type|struct|interface|map|chan|go|defer|select|case|default|if|else|switch|for|range|return|break|continue|nil|true|false|make|new|len|append"
            rules = [
                makeRule(#"\b\d+(?:\.\d+)?\b"#, \.number),
                makeRule("\\b(?:\(keywords))\\b", \.keyword),
                makeRule(#"\b[A-Z][A-Za-z0-9_]*\b"#, \.typeName),
                makeRule(#"`[^`]*`|\"(?:\\.|[^\"\\\n])*\""#, \.string),
                makeRule(#"//.*$"#, \.comment, options: [.anchorsMatchLines]),
                makeRule(#"/\*[\s\S]*?\*/"#, \.comment)
            ]
        case .cFamily:
            let keywords = "include|define|ifdef|endif|if|else|switch|case|default|for|while|do|return|break|continue|struct|class|enum|typedef|const|static|extern|void|int|char|float|double|bool|auto|public|private|protected|virtual|override|new|delete|nullptr|true|false|namespace|using|template"
            rules = [
                makeRule(#"\b\d+(?:\.\d+)?[fFuUlL]*\b"#, \.number),
                makeRule("\\b(?:\(keywords))\\b", \.keyword),
                makeRule(#"#\s*[A-Za-z_]+"#, \.attribute),
                makeRule(#"\b[A-Z][A-Za-z0-9_]*\b"#, \.typeName),
                makeRule(#"\"(?:\\.|[^\"\\\n])*\"|'(?:\\.|[^'\\\n])*'"#, \.string),
                makeRule(#"//.*$"#, \.comment, options: [.anchorsMatchLines]),
                makeRule(#"/\*[\s\S]*?\*/"#, \.comment)
            ]
        case .plain:
            rules = []
        }

        return rules.compactMap { $0 }
    }
}
