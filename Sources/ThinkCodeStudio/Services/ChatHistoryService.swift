import Foundation

struct SavedToolActivity: Codable, Equatable {
    let id: UUID
    let toolName: String
    let pillLabel: String
    let detailOutput: String
    let failed: Bool
    let durationMs: Int?
}

struct SavedProposedAction: Codable, Equatable {
    let id: UUID
    let kind: ActionKind
    let status: ActionStatus
    let title: String
    let path: String?
    let explanation: String?
    let originalContent: String?
    let proposedContent: String?
    let command: String?
    let resultSummary: String?
    let exitCode: Int32?
    let outputSnippet: String?
    let durationSeconds: TimeInterval?
}

struct SavedChatMessage: Codable, Equatable {
    let id: UUID
    let role: MessageRole
    let content: String
    let thinkingContent: String
    let thinkingDuration: TimeInterval?
    let attachedFiles: [AttachedFileContext]
    let toolActivities: [SavedToolActivity]
    let actions: [SavedProposedAction]
    let errorMessage: String?
    let createdAt: Date
    let modelLabel: String?
    let modeUsed: WorkspaceMode?
    let isCommandFeedback: Bool
    let responseDurationSeconds: Double?
    let inputTokens: Int?
    let outputTokens: Int?
}

struct SavedChatSession: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var projectName: String?
    var projectPath: String?
    let createdAt: Date
    var updatedAt: Date
    var messages: [SavedChatMessage]
    var chatSummary: String?
    var sessionSummaries: [String]?
}

struct ChatSessionSummary: Identifiable, Equatable {
    let id: UUID
    let title: String
    let projectName: String?
    let projectPath: String?
    let updatedAt: Date
    let messageCount: Int
    var chatSummary: String?
    var sessionSummaries: [String]?

    var hasSummaries: Bool {
        let hasChat = !(chatSummary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasSession = sessionSummaries?.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) ?? false
        return hasChat || hasSession
    }

    enum DateBucket: String, CaseIterable, Identifiable {
        case today = "Today"
        case yesterday = "Yesterday"
        case earlier = "Earlier"
        var id: String { rawValue }
    }

    var dateBucket: DateBucket {
        let cal = Calendar.current
        if cal.isDateInToday(updatedAt) { return .today }
        if cal.isDateInYesterday(updatedAt) { return .yesterday }
        return .earlier
    }

    var relativeTime: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: updatedAt, relativeTo: Date())
    }
}

final class ChatHistoryService {
    static let shared = ChatHistoryService()

    let chatsDirectoryURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    private init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.chatsDirectoryURL = home
            .appendingPathComponent(".thinkcodestudio", isDirectory: true)
            .appendingPathComponent("chats", isDirectory: true)

        self.encoder = JSONEncoder()
        self.encoder.dateEncodingStrategy = .iso8601
        self.encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        self.decoder = JSONDecoder()
        self.decoder.dateDecodingStrategy = .iso8601

        ensureDirectoryExists()
    }

    func ensureDirectoryExists() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: chatsDirectoryURL.path) {
            try? fm.createDirectory(at: chatsDirectoryURL, withIntermediateDirectories: true)
        }
    }

    func fileURL(for sessionID: UUID) -> URL {
        chatsDirectoryURL.appendingPathComponent("\(sessionID.uuidString).json")
    }

    /// Generates a short 4–6 word title from the user's first prompt.
    static func generateTitle(from prompt: String) -> String {
        let cleaned = prompt
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: #"[`#*_>]+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "New Chat" }

        let words = cleaned
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        let picked = Array(words.prefix(6)).joined(separator: " ")
        if picked.count > 48 {
            return String(picked.prefix(45)).trimmingCharacters(in: .whitespaces) + "…"
        }
        return words.count > 6 ? picked + "…" : picked
    }

    func save(
        sessionID: UUID,
        title: String,
        projectURL: URL?,
        messages: [ChatMessage],
        chatSummary: String? = nil,
        sessionSummaries: [String]? = nil
    ) {
        let substantive = messages.filter { $0.modelLabel != "ThinkCode Studio" }
        guard !substantive.isEmpty else { return }

        ensureDirectoryExists()
        let savedMessages = substantive.map { msg in
            SavedChatMessage(
                id: msg.id,
                role: msg.role,
                content: msg.content,
                thinkingContent: msg.thinkingContent,
                thinkingDuration: msg.thinkingDuration,
                attachedFiles: msg.attachedFiles,
                toolActivities: msg.toolActivities.map {
                    SavedToolActivity(
                        id: $0.id,
                        toolName: $0.toolName,
                        pillLabel: $0.pillLabel,
                        detailOutput: $0.detailOutput,
                        failed: $0.failed,
                        durationMs: $0.durationMs
                    )
                },
                actions: msg.actions.map {
                    SavedProposedAction(
                        id: $0.id,
                        kind: $0.kind,
                        status: $0.status == .running ? .stopped : $0.status,
                        title: $0.title,
                        path: $0.path,
                        explanation: $0.explanation,
                        originalContent: $0.originalContent,
                        proposedContent: $0.proposedContent,
                        command: $0.command,
                        resultSummary: $0.resultSummary,
                        exitCode: $0.exitCode,
                        outputSnippet: $0.outputSnippet,
                        durationSeconds: $0.durationSeconds
                    )
                },
                errorMessage: msg.errorMessage,
                createdAt: msg.createdAt,
                modelLabel: msg.modelLabel,
                modeUsed: msg.modeUsed,
                isCommandFeedback: msg.isCommandFeedback,
                responseDurationSeconds: msg.responseDurationSeconds,
                inputTokens: msg.inputTokens,
                outputTokens: msg.outputTokens
            )
        }

        let targetURL = fileURL(for: sessionID)
        let existing = loadSession(id: sessionID)
        let preservedCreatedAt = existing?.createdAt ?? substantive.first?.createdAt ?? Date()
        let preservedTitle: String
        if let existingTitle = existing?.title.trimmingCharacters(in: .whitespacesAndNewlines),
           !existingTitle.isEmpty,
           existingTitle != "New Chat" {
            preservedTitle = existingTitle
        } else {
            let candidate = title.trimmingCharacters(in: .whitespacesAndNewlines)
            preservedTitle = candidate.isEmpty ? "New Chat" : candidate
        }

        let preservedChatSummary: String? = chatSummary ?? existing?.chatSummary
        let preservedSessionSummaries: [String]? = sessionSummaries ?? existing?.sessionSummaries

        let session = SavedChatSession(
            id: sessionID,
            title: preservedTitle,
            projectName: projectURL?.lastPathComponent,
            projectPath: projectURL?.standardizedFileURL.path,
            createdAt: preservedCreatedAt,
            updatedAt: Date(),
            messages: savedMessages,
            chatSummary: preservedChatSummary,
            sessionSummaries: preservedSessionSummaries
        )

        if let data = try? encoder.encode(session) {
            try? data.write(to: targetURL, options: .atomic)
        }
    }

    func loadSession(id: UUID) -> SavedChatSession? {
        let url = fileURL(for: id)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(SavedChatSession.self, from: data)
    }

    func toChatMessages(_ saved: [SavedChatMessage]) -> [ChatMessage] {
        saved.map { s in
            ChatMessage(
                id: s.id,
                role: s.role,
                content: s.content,
                thinkingContent: s.thinkingContent,
                isThinkingExpanded: false,
                isStreaming: false,
                isCurrentlyThinking: false,
                thinkingStartedAt: nil,
                thinkingDuration: s.thinkingDuration,
                attachedFiles: s.attachedFiles,
                toolActivities: s.toolActivities.map {
                    ToolActivity(
                        id: $0.id,
                        toolName: $0.toolName,
                        pillLabel: $0.pillLabel,
                        detailOutput: $0.detailOutput,
                        isExpanded: false,
                        isRunning: false,
                        failed: $0.failed,
                        durationMs: $0.durationMs
                    )
                },
                actions: s.actions.map {
                    ProposedAction(
                        id: $0.id,
                        kind: $0.kind,
                        status: $0.status,
                        title: $0.title,
                        path: $0.path,
                        explanation: $0.explanation,
                        originalContent: $0.originalContent,
                        proposedContent: $0.proposedContent,
                        command: $0.command,
                        resultSummary: $0.resultSummary,
                        exitCode: $0.exitCode,
                        outputSnippet: $0.outputSnippet,
                        startedAt: nil,
                        durationSeconds: $0.durationSeconds,
                        isOutputExpanded: false
                    )
                },
                errorMessage: s.errorMessage,
                createdAt: s.createdAt,
                modelLabel: s.modelLabel,
                modeUsed: s.modeUsed,
                isCommandFeedback: s.isCommandFeedback,
                responseDurationSeconds: s.responseDurationSeconds,
                inputTokens: s.inputTokens,
                outputTokens: s.outputTokens
            )
        }
    }

    func loadSummaries() -> [ChatSessionSummary] {
        ensureDirectoryExists()
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: chatsDirectoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var summaries: [ChatSessionSummary] = []
        for url in files where url.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: url),
                  let session = try? decoder.decode(SavedChatSession.self, from: data) else {
                continue
            }
            let userAndAssistantCount = session.messages.filter { !$0.isCommandFeedback }.count
            summaries.append(
                ChatSessionSummary(
                    id: session.id,
                    title: session.title,
                    projectName: session.projectName,
                    projectPath: session.projectPath,
                    updatedAt: session.updatedAt,
                    messageCount: userAndAssistantCount,
                    chatSummary: session.chatSummary,
                    sessionSummaries: session.sessionSummaries
                )
            )
        }

        return summaries.sorted { $0.updatedAt > $1.updatedAt }
    }

    func deleteSession(id: UUID) {
        try? FileManager.default.removeItem(at: fileURL(for: id))
    }
}
