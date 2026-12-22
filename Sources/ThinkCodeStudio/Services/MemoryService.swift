import Foundation

struct SessionSummaryEntry: Identifiable, Equatable {
    let id: UUID
    var timestamp: String
    var topic: String
    var bullets: String
    var chatID: String?
    var chatTitle: String?

    init(
        id: UUID = UUID(),
        timestamp: String,
        topic: String,
        bullets: String,
        chatID: String? = nil,
        chatTitle: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.topic = topic
        self.bullets = bullets
        self.chatID = chatID
        self.chatTitle = chatTitle
    }

    var shortChatID: String? {
        guard let chatID = chatID?.trimmingCharacters(in: .whitespacesAndNewlines), !chatID.isEmpty else {
            return nil
        }
        return String(chatID.prefix(6)).lowercased()
    }

    var displayTitle: String {
        if let title = chatTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        return topic
    }

    var headerLine: String {
        let trimmedTitle = chatTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let idSuffix: String
        if let cid = chatID?.trimmingCharacters(in: .whitespacesAndNewlines), !cid.isEmpty {
            idSuffix = " [id:\(cid)]"
        } else {
            idSuffix = ""
        }
        if !trimmedTitle.isEmpty {
            return "### [\(timestamp)] \(trimmedTitle) | \(topic)\(idSuffix)"
        }
        return "### [\(timestamp)] \(topic)\(idSuffix)"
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
        self.sessionSummariesURL = directoryURL.appendingPathComponent("chat_summaries.md")
        self.archiveSummariesURL = directoryURL.appendingPathComponent("chat_summaries_archive.md")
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

        // Migrate legacy `session_summaries.md` -> `chat_summaries.md` seamlessly
        let legacySummariesURL = directoryURL.appendingPathComponent("session_summaries.md")
        if !fm.fileExists(atPath: sessionSummariesURL.path) {
            if fm.fileExists(atPath: legacySummariesURL.path) {
                try? fm.copyItem(at: legacySummariesURL, to: sessionSummariesURL)
            } else {
                let header = "# ThinkCode Studio — Chat Summaries\n\n"
                try? header.write(to: sessionSummariesURL, atomically: true, encoding: .utf8)
            }
        }

        // Migrate legacy `session_summaries_archive.md` -> `chat_summaries_archive.md` seamlessly
        let legacyArchiveURL = directoryURL.appendingPathComponent("session_summaries_archive.md")
        if !fm.fileExists(atPath: archiveSummariesURL.path) && fm.fileExists(atPath: legacyArchiveURL.path) {
            try? fm.copyItem(at: legacyArchiveURL, to: archiveSummariesURL)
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
            ? "# ThinkCode Studio — Chat Summaries\n\n"
            : "# ThinkCode Studio — Chat Summaries\n\n\(body)\n"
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

    /// Updates an existing card matching `chatID` in place (moving it to top),
    /// or creates a brand-new card when `chatID` is seen for the first time.
    @discardableResult
    func upsertChatSummary(
        chatID: String,
        chatTitle: String,
        projectName: String,
        stackTag: String? = nil,
        bullets: [String],
        date: Date = Date()
    ) -> [SessionSummaryEntry] {
        let cleanBullets = bullets
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleanBullets.isEmpty else { return loadSessionSummaries() }

        let baseProject = projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "General Session"
            : projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedStack = stackTag?.trimmingCharacters(in: .whitespacesAndNewlines)
        let formattedTopic: String
        if let cleanedStack, !cleanedStack.isEmpty, !baseProject.contains("(") {
            formattedTopic = "\(baseProject) (\(cleanedStack))"
        } else {
            formattedTopic = baseProject
        }
        let resolvedTitle = chatTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? baseProject
            : chatTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        let formattedBody = cleanBullets.joined(separator: "\n")
        let timestamp = Self.timestampFormatter.string(from: date)

        var current = loadSessionSummaries()
        if let existingIdx = current.firstIndex(where: { $0.chatID?.caseInsensitiveCompare(chatID) == .orderedSame }) {
            var updated = current.remove(at: existingIdx)
            updated.timestamp = timestamp
            updated.topic = formattedTopic
            updated.chatTitle = resolvedTitle
            updated.bullets = formattedBody
            current.insert(updated, at: 0)
        } else {
            let entry = SessionSummaryEntry(
                timestamp: timestamp,
                topic: formattedTopic,
                bullets: formattedBody,
                chatID: chatID,
                chatTitle: resolvedTitle
            )
            current.insert(entry, at: 0)
        }

        saveSessionSummaries(current)
        return Array(current.prefix(Self.maxActiveSummaries))
    }

    /// Removes any summary entry matching `chatID` from both `chat_summaries.md`
    /// and `chat_summaries_archive.md`.
    @discardableResult
    func deleteChatSummary(chatID: String) -> [SessionSummaryEntry] {
        let target = chatID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return loadSessionSummaries() }

        let current = loadSessionSummaries()
        let filteredActive = current.filter {
            $0.chatID?.caseInsensitiveCompare(target) != .orderedSame
        }
        if filteredActive.count != current.count {
            saveSessionSummaries(filteredActive)
        }

        if let rawArchive = try? String(contentsOf: archiveSummariesURL, encoding: .utf8) {
            let archived = parseSummaries(from: rawArchive)
            let filteredArchive = archived.filter {
                $0.chatID?.caseInsensitiveCompare(target) != .orderedSame
            }
            if filteredArchive.count != archived.count {
                let body = filteredArchive.map(\.markdownBlock).joined(separator: "\n\n")
                let fullText = body.isEmpty
                    ? "# ThinkCode Studio — Archived Chat Summaries\n\n"
                    : "# ThinkCode Studio — Archived Chat Summaries\n\n\(body)\n"
                try? fullText.write(to: archiveSummariesURL, atomically: true, encoding: .utf8)
            }
        }

        return Array(filteredActive.prefix(Self.maxActiveSummaries))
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
        excludingChatID: String? = nil,
        projectLimit: Int = 5,
        globalLimit: Int = 2
    ) -> String {
        let all = loadSessionSummaries().filter { entry in
            guard let excludeID = excludingChatID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !excludeID.isEmpty,
                  let entryID = entry.chatID else {
                return true
            }
            return entryID.caseInsensitiveCompare(excludeID) != .orderedSame
        }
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
        var currentChatID: String?
        var currentChatTitle: String?
        var currentLines: [String] = []

        func flushCurrent() {
            guard let ts = currentTimestamp, let topic = currentTopic else { return }
            let body = currentLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty {
                entries.append(
                    SessionSummaryEntry(
                        timestamp: ts,
                        topic: topic,
                        bullets: body,
                        chatID: currentChatID,
                        chatTitle: currentChatTitle
                    )
                )
            }
            currentTimestamp = nil
            currentTopic = nil
            currentChatID = nil
            currentChatTitle = nil
            currentLines.removeAll()
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("### [") {
                flushCurrent()
                let afterPrefix = String(trimmed.dropFirst(5))
                if let closeBracket = afterPrefix.firstIndex(of: "]") {
                    currentTimestamp = String(afterPrefix[..<closeBracket]).trimmingCharacters(in: .whitespaces)
                    var remainder = String(afterPrefix[afterPrefix.index(after: closeBracket)...]).trimmingCharacters(in: .whitespaces)

                    // Parse optional trailing `[id:<chatID>]`
                    if let idRegex = try? NSRegularExpression(pattern: #"\s*\[id:([^\]]+)\]\s*$"#, options: []),
                       let match = idRegex.firstMatch(in: remainder, range: NSRange(location: 0, length: (remainder as NSString).length)) {
                        let ns = remainder as NSString
                        currentChatID = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
                        remainder = ns.replacingCharacters(in: match.range, with: "").trimmingCharacters(in: .whitespaces)
                    }

                    // Parse optional `<Chat Title> | <ProjectName (Stack)>`
                    if let sepRange = remainder.range(of: " | ") {
                        let parsedTitle = String(remainder[..<sepRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                        let parsedTopic = String(remainder[sepRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                        currentChatTitle = parsedTitle.isEmpty ? nil : parsedTitle
                        currentTopic = parsedTopic.isEmpty ? "Session" : parsedTopic
                    } else {
                        currentTopic = remainder.isEmpty ? "Session" : remainder
                    }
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
