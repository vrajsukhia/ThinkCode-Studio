import Foundation

enum WorkspaceMode: String, CaseIterable, Identifiable, Codable {
    case think = "think"
    case code = "code"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .think: return "Think / Architect"
        case .code: return "Code / Build"
        }
    }

    var shortTitle: String {
        switch self {
        case .think: return "Think"
        case .code: return "Code"
        }
    }

    var icon: String {
        switch self {
        case .think: return "brain.head.profile"
        case .code: return "hammer.fill"
        }
    }

    var description: String {
        switch self {
        case .think:
            return "Read-only planning, architecture, and debugging logic. File edits and terminal commands are disabled."
        case .code:
            return "Full collaboration: read files, propose diffs for review, and propose terminal commands for approval."
        }
    }

    var allowsEditsAndCommands: Bool {
        self == .code
    }
}

enum DiffDisplayMode: String, CaseIterable, Identifiable {
    case sideBySide = "Side by Side"
    case unified = "Unified"

    var id: String { rawValue }
}

enum RightPaneMode: Equatable {
    case editor
    case diff(actionID: UUID)
}
