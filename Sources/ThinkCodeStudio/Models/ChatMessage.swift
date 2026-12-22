import Foundation

enum MessageRole: String, Codable {
    case system
    case user
    case assistant
}

struct AttachedFileContext: Identifiable, Hashable, Codable {
    var id: String { relativePath }
    let relativePath: String
    let absolutePath: String
    let content: String
    let lineCount: Int

    var fileName: String {
        URL(fileURLWithPath: relativePath).lastPathComponent
    }
}

enum ActionStatus: String, Codable, Equatable {
    case pending
    case running
    case accepted
    case rejected
    case executed
    case failed
    case stopped
    case skipped
}

enum ActionKind: String, Codable, Equatable {
    case readFile
    case editFile
    case createFile
    case runCommand
}

struct ToolActivity: Identifiable, Equatable {
    let id: UUID
    let toolName: String
    var pillLabel: String
    var detailOutput: String
    var isExpanded: Bool
    var isRunning: Bool
    var failed: Bool
    var durationMs: Int?

    var iconName: String {
        switch toolName {
        case "search_code": return "magnifyingglass"
        case "list_project_files": return "folder.badge.gearshape"
        case "read_file_range", "read_file": return "doc.text.magnifyingglass"
        default: return "wrench.and.screwdriver"
        }
    }

    init(
        id: UUID = UUID(),
        toolName: String,
        pillLabel: String,
        detailOutput: String = "",
        isExpanded: Bool = false,
        isRunning: Bool = false,
        failed: Bool = false,
        durationMs: Int? = nil
    ) {
        self.id = id
        self.toolName = toolName
        self.pillLabel = pillLabel
        self.detailOutput = detailOutput
        self.isExpanded = isExpanded
        self.isRunning = isRunning
        self.failed = failed
        self.durationMs = durationMs
    }
}

struct ProposedAction: Identifiable, Equatable {
    let id: UUID
    let kind: ActionKind
    var status: ActionStatus
    let title: String
    let path: String?
    let explanation: String?
    let originalContent: String?
    let proposedContent: String?
    let command: String?
    var resultSummary: String?
    var exitCode: Int32?
    var outputSnippet: String?
    var startedAt: Date?
    var durationSeconds: TimeInterval?
    var isOutputExpanded: Bool

    var isNewFile: Bool {
        kind == .createFile || (kind == .editFile && (originalContent == nil || originalContent!.isEmpty))
    }

    var diffStats: (added: Int, removed: Int) {
        guard let proposed = proposedContent else { return (0, 0) }
        let diff = DiffEngine.computeDiff(original: originalContent ?? "", modified: proposed)
        return (diff.addedCount, diff.removedCount)
    }

    var formattedDuration: String? {
        guard let durationSeconds else { return nil }
        if durationSeconds < 60 {
            return String(format: "%.1fs", durationSeconds)
        }
        let mins = Int(durationSeconds) / 60
        let secs = Int(durationSeconds) % 60
        return "\(mins)m \(secs)s"
    }

    init(
        id: UUID = UUID(),
        kind: ActionKind,
        status: ActionStatus = .pending,
        title: String,
        path: String? = nil,
        explanation: String? = nil,
        originalContent: String? = nil,
        proposedContent: String? = nil,
        command: String? = nil,
        resultSummary: String? = nil,
        exitCode: Int32? = nil,
        outputSnippet: String? = nil,
        startedAt: Date? = nil,
        durationSeconds: TimeInterval? = nil,
        isOutputExpanded: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.status = status
        self.title = title
        self.path = path
        self.explanation = explanation
        self.originalContent = originalContent
        self.proposedContent = proposedContent
        self.command = command
        self.resultSummary = resultSummary
        self.exitCode = exitCode
        self.outputSnippet = outputSnippet
        self.startedAt = startedAt
        self.durationSeconds = durationSeconds
        self.isOutputExpanded = isOutputExpanded
    }
}

struct ChatMessage: Identifiable, Equatable {
    let id: UUID
    let role: MessageRole
    var content: String
    var thinkingContent: String
    var isThinkingExpanded: Bool
    var isStreaming: Bool
    var isCurrentlyThinking: Bool
    var thinkingStartedAt: Date?
    var thinkingDuration: TimeInterval?
    var attachedFiles: [AttachedFileContext]
    var toolActivities: [ToolActivity]
    var actions: [ProposedAction]
    var errorMessage: String?
    let createdAt: Date
    var modelLabel: String?
    var modeUsed: WorkspaceMode?
    var isCommandFeedback: Bool
    var responseDurationSeconds: Double?
    var inputTokens: Int?
    var outputTokens: Int?

    init(
        id: UUID = UUID(),
        role: MessageRole,
        content: String = "",
        thinkingContent: String = "",
        isThinkingExpanded: Bool = false,
        isStreaming: Bool = false,
        isCurrentlyThinking: Bool = false,
        thinkingStartedAt: Date? = nil,
        thinkingDuration: TimeInterval? = nil,
        attachedFiles: [AttachedFileContext] = [],
        toolActivities: [ToolActivity] = [],
        actions: [ProposedAction] = [],
        errorMessage: String? = nil,
        createdAt: Date = Date(),
        modelLabel: String? = nil,
        modeUsed: WorkspaceMode? = nil,
        isCommandFeedback: Bool = false,
        responseDurationSeconds: Double? = nil,
        inputTokens: Int? = nil,
        outputTokens: Int? = nil
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.thinkingContent = thinkingContent
        self.isThinkingExpanded = isThinkingExpanded
        self.isStreaming = isStreaming
        self.isCurrentlyThinking = isCurrentlyThinking
        self.thinkingStartedAt = thinkingStartedAt
        self.thinkingDuration = thinkingDuration
        self.attachedFiles = attachedFiles
        self.toolActivities = toolActivities
        self.actions = actions
        self.errorMessage = errorMessage
        self.createdAt = createdAt
        self.modelLabel = modelLabel
        self.modeUsed = modeUsed
        self.isCommandFeedback = isCommandFeedback
        self.responseDurationSeconds = responseDurationSeconds
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }

    var formattedStatsBadge: String? {
        var parts: [String] = []
        if let d = responseDurationSeconds, d > 0 {
            parts.append(String(format: "⚡ %.1fs", d))
        }
        if let inp = inputTokens, let out = outputTokens, (inp > 0 || out > 0) {
            let total = inp + out
            parts.append("\(Self.compactTokenCount(inp)) in · \(Self.compactTokenCount(out)) out (\(Self.compactTokenCount(total)) tok)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func compactTokenCount(_ value: Int) -> String {
        if value >= 1000 {
            return String(format: "%.1fk", Double(value) / 1000.0)
        }
        return "\(value)"
    }

    var formattedThinkingDuration: String? {
        guard let d = thinkingDuration else { return nil }
        if d < 1.0 {
            return String(format: "%.1fs", d)
        } else if d < 60.0 {
            return String(format: "%.1fs", d)
        } else {
            let mins = Int(d) / 60
            let secs = Int(d) % 60
            return "\(mins)m \(secs)s"
        }
    }
}

enum DiffLineKind: Equatable {
    case context
    case added
    case removed
    case spacer
}

struct DiffLine: Identifiable, Equatable {
    let id = UUID()
    let kind: DiffLineKind
    let leftLineNumber: Int?
    let rightLineNumber: Int?
    let text: String
}

struct DiffSideBySideRow: Identifiable, Equatable {
    let id = UUID()
    let leftLineNumber: Int?
    let leftText: String
    let leftKind: DiffLineKind
    let rightLineNumber: Int?
    let rightText: String
    let rightKind: DiffLineKind
}

struct DiffResult: Equatable {
    let unifiedLines: [DiffLine]
    let sideBySideRows: [DiffSideBySideRow]
    let addedCount: Int
    let removedCount: Int
}
