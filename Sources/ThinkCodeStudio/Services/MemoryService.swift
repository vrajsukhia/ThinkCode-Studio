import Foundation

struct SessionSummaryEntry: Identifiable, Equatable {
    let id: UUID
    var timestamp: String
    var topic: String
    var bullets: String

    init(
        id: UUID = UUID(),
        timestamp: String,
        topic: String,
        bullets: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.topic = topic
        self.bullets = bullets
    }

    var headerLine: String {
        "### [\(timestamp)] \(topic)"
    }

    /// Extracts the project folder portion before an optional " (Stack)" suffix.
    var projectName: String {
        if let openParen = topic.range(of: " ("), topic.hasSuffix(")") {
            return String(topic[..<openParen.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return topic.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var stackTag: String? {
        guard let openParen = topic.range(of: " ("), topic.hasSuffix(")") else { return nil }
        let inner = String(topic[openParen.upperBound ..< topic.index(before: topic.endIndex)]).trimmingCharacters(in: .whitespacesAndNewlines)
        return inner.isEmpty ? nil : inner
    }

    var markdownBlock: String {
        let trimmedBullets = bullets.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(headerLine)\n\(trimmedBullets)"
    }
}

final class MemoryService {
    static let shared = MemoryService()
    static let maxActiveSummaries = 10
    static let promptSummariesCount = 5

    let directoryURL: URL
    let userRulesURL: URL
    let sessionSummariesURL: URL
    let archiveSummariesURL: URL

    static let defaultUserRulesTemplate = """
    ## About Me
    - Role: Software Developer
    - Primary Stack: Swift, SwiftUI, Python, TypeScript
    - Environment: macOS

    ## Output & Tone Preferences
    - Be concise, direct, and technically accurate.
    - Prefer complete, runnable code snippets with minimal filler.
    - Explain trade-offs briefly before major architectural changes.

    ## Coding Rules (Do / Don't)
    - DO inspect existing files and search the codebase before proposing edits.
    - DO keep changes minimal, modular, and aligned with existing project conventions.
    - DON'T overwrite files or run destructive shell commands without approval.
    - DON'T hallucinate file paths, APIs, or symbol names — verify first.
    """

    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.directoryURL = home.appendingPathComponent(".thinkcodestudio", isDirectory: true)
        self.userRulesURL = directoryURL.appendingPathComponent("user_rules.md")
        self.sessionSummariesURL = directoryURL.appendingPathComponent("session_summaries.md")
        self.archiveSummariesURL = directoryURL.appendingPathComponent("session_summaries_archive.md")
        ensureStorageInitialized()
    }

    func ensureStorageInitialized() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directoryURL.path) {
            try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }
        if !fm.fileExists(atPath: userRulesURL.path) {
            try? Self.defaultUserRulesTemplate.write(to: userRulesURL, atomically: true, encoding: .utf8)
        }
        if !fm.fileExists(atPath: sessionSummariesURL.path) {
            let header = "# ThinkCode Studio — Session Summaries\n\n"
            try? header.write(to: sessionSummariesURL, atomically: true, encoding: .utf8)
        }
    }

    // MARK: - User Rules (Tier 1)
    func loadUserRules() -> String {
        ensureStorageInitialized()
        return (try? String(contentsOf: userRulesURL, encoding: .utf8)) ?? Self.defaultUserRulesTemplate
    }

    @discardableResult
    func saveUserRules(_ content: String) -> Bool {
        ensureStorageInitialized()
        do {
            try content.write(to: userRulesURL, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Session Summaries (Tier 2)
    func loadSessionSummaries() -> [SessionSummaryEntry] {
        ensureStorageInitialized()
        guard let raw = try? String(contentsOf: sessionSummariesURL, encoding: .utf8) else {
            return []
        }
        return parseSummaries(from: raw)
    }

    func archivedSummaryCount() -> Int {
        guard let raw = try? String(contentsOf: archiveSummariesURL, encoding: .utf8) else {
            return 0
        }
        return parseSummaries(from: raw).count
    }

    @discardableResult
    func saveSessionSummaries(_ entries: [SessionSummaryEntry]) -> Bool {
        ensureStorageInitialized()
        let active = Array(entries.prefix(Self.maxActiveSummaries))
        let overflow = entries.count > Self.maxActiveSummaries ? Array(entries.dropFirst(Self.maxActiveSummaries)) : []

        if !overflow.isEmpty {
            appendToArchive(overflow)
        }

        let body = active.map(\.markdownBlock).joined(separator: "\n\n")
        let fullText = body.isEmpty
            ? "# ThinkCode Studio — Session Summaries\n\n"
            : "# ThinkCode Studio — Session Summaries\n\n\(body)\n"
        do {
            try fullText.write(to: sessionSummariesURL, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    func appendSummary(
        topic: String,
        stackTag: String? = nil,
        bullets: String,
        date: Date = Date()
    ) -> [SessionSummaryEntry] {
        let baseTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "General Session"
            : topic.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedStack = stackTag?.trimmingCharacters(in: .whitespacesAndNewlines)
        let formattedTopic: String
        if let cleanedStack, !cleanedStack.isEmpty, !baseTopic.contains("(") {
            formattedTopic = "\(baseTopic) (\(cleanedStack))"
        } else {
            formattedTopic = baseTopic
        }
        let cleanedBullets = normalizeBullets(bullets)
        guard !cleanedBullets.isEmpty else { return loadSessionSummaries() }

        let entry = SessionSummaryEntry(
            timestamp: Self.timestampFormatter.string(from: date),
            topic: formattedTopic,
            bullets: cleanedBullets
        )

        var current = loadSessionSummaries()
        current.insert(entry, at: 0)
        saveSessionSummaries(current)
        return Array(current.prefix(Self.maxActiveSummaries))
    }

    /// Prioritizes latest `projectLimit` summaries matching the active project folder,
    /// followed by `globalLimit` most recent other summaries.
    func prioritizedEntries(
        from allEntries: [SessionSummaryEntry],
        currentProjectName: String?,
        projectLimit: Int = 5,
        globalLimit: Int = 2
    ) -> (projectMatched: [SessionSummaryEntry], globalRecent: [SessionSummaryEntry]) {
        guard let rawProject = currentProjectName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawProject.isEmpty else {
            return ([], Array(allEntries.prefix(projectLimit)))
        }

        var matched: [SessionSummaryEntry] = []
        var others: [SessionSummaryEntry] = []
        for entry in allEntries {
            if entry.projectName.caseInsensitiveCompare(rawProject) == .orderedSame {
                if matched.count < projectLimit {
                    matched.append(entry)
                }
            } else {
                if others.count < globalLimit {
                    others.append(entry)
                }
            }
        }
        return (matched, others)
    }

    func latestSummariesForPrompt(
        currentProjectName: String? = nil,
        projectLimit: Int = 5,
        globalLimit: Int = 2
    ) -> String {
        let all = loadSessionSummaries()
        guard !all.isEmpty else { return "" }
        let (matched, global) = prioritizedEntries(
            from: all,
            currentProjectName: currentProjectName,
            projectLimit: projectLimit,
            globalLimit: globalLimit
        )
        let combined = matched + global
        guard !combined.isEmpty else { return "" }
        return combined.map(\.markdownBlock).joined(separator: "\n\n")
    }

    private func appendToArchive(_ entries: [SessionSummaryEntry]) {
        let existing = (try? String(contentsOf: archiveSummariesURL, encoding: .utf8)) ?? "# ThinkCode Studio — Archived Session Summaries\n\n"
        let newText = entries.map(\.markdownBlock).joined(separator: "\n\n")
        let combined: String
        if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            combined = "# ThinkCode Studio — Archived Session Summaries\n\n\(newText)\n"
        } else {
            let sep = existing.hasSuffix("\n\n") ? "" : (existing.hasSuffix("\n") ? "\n" : "\n\n")
            combined = existing + sep + newText + "\n"
        }
        try? combined.write(to: archiveSummariesURL, atomically: true, encoding: .utf8)
    }

    private func normalizeBullets(_ raw: String) -> String {
        let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("### ") }

        let formatted: [String] = lines.prefix(5).map { line in
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                return "- " + String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            return "- \(line)"
        }
        return formatted.joined(separator: "\n")
    }

    private func parseSummaries(from raw: String) -> [SessionSummaryEntry] {
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var entries: [SessionSummaryEntry] = []

        var currentTimestamp: String?
        var currentTopic: String?
        var currentLines: [String] = []

        func flushCurrent() {
            guard let ts = currentTimestamp, let topic = currentTopic else { return }
            let body = currentLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty {
                entries.append(SessionSummaryEntry(timestamp: ts, topic: topic, bullets: body))
            }
            currentTimestamp = nil
            currentTopic = nil
            currentLines.removeAll()
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("### [") {
                flushCurrent()
                let afterPrefix = String(trimmed.dropFirst(5))
                if let closeBracket = afterPrefix.firstIndex(of: "]") {
                    currentTimestamp = String(afterPrefix[..<closeBracket]).trimmingCharacters(in: .whitespaces)
                    let topicPart = String(afterPrefix[afterPrefix.index(after: closeBracket)...]).trimmingCharacters(in: .whitespaces)
                    currentTopic = topicPart.isEmpty ? "Session" : topicPart
                } else {
                    currentTimestamp = "Unknown"
                    currentTopic = afterPrefix.isEmpty ? "Session" : afterPrefix
                }
            } else if currentTimestamp != nil {
                if !trimmed.isEmpty {
                    currentLines.append(trimmed)
                }
            }
        }
        flushCurrent()

        return entries
    }
}
