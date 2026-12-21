import AppKit
import Combine
import Foundation
import SwiftUI

@MainActor
final class WorkspaceViewModel: ObservableObject {
    // MARK: - Layout State
    @Published var isSidebarVisible: Bool = true
    @Published var isEditorVisible: Bool = true
    @Published var isTerminalVisible: Bool = false
    @Published var terminalHeight: CGFloat = 230
    @Published var rightPaneMode: RightPaneMode = .editor
    @Published var diffDisplayMode: DiffDisplayMode = .sideBySide
    @Published var editorFontSize: CGFloat = 12.5
    @Published var showProviderSheet: Bool = false
    @Published var showMemorySheet: Bool = false
    @Published var statusBanner: StatusBanner?

    // MARK: - Persistent Memory & Rules
    @Published var userRulesText: String = ""
    @Published var sessionSummaries: [SessionSummaryEntry] = []
    @Published var archivedSummaryCount: Int = 0
    @Published var isSummarizingSession: Bool = false

    // MARK: - Project & Files
    @Published var projectURL: URL?
    @Published var detectedStack: WorkspaceStackInfo?
    @Published var hasProjectPermission: Bool = false
    @Published var recentProjects: [RecentProject] = []
    @Published var fileTree: [FileNode] = []
    @Published var flatFiles: [FileNode] = []
    @Published var showHiddenFiles: Bool = false
    @Published var selectedFileURL: URL?
    @Published var autoAllowReadsInProject: Bool = false
    @Published var fileSearchQuery: String = ""

    // MARK: - File Management Dialogs
    @Published var pendingNewItem: FileDialogTarget?
    @Published var pendingRenameNode: FileNode?
    @Published var pendingDeleteNode: FileNode?

    // MARK: - Editor
    @Published var openDocuments: [EditorDocument] = []
    @Published var activeDocumentURL: URL?

    // MARK: - AI Mode & Providers
    @Published var mode: WorkspaceMode = .code {
        didSet {
            if mode != oldValue {
                thinkingEffort = (mode == .think) ? .high : .low
            }
        }
    }
    @Published var thinkingEffort: ThinkingEffort = .low
    @Published var providers: [LLMProviderConfig] = []
    @Published var selectedProviderID: UUID = LLMProviderConfig.defaultProviders[0].id
    @Published var isFetchingModels: Bool = false
    @Published var modelFetchError: String?

    // MARK: - Git & Checkpoints
    @Published var checkpointStack: [CheckpointRecord] = []
    @Published var gitStatus: GitStatusSnapshot = .notARepo
    @Published var showGitPopover: Bool = false
    @Published var commitMessageDraft: String = ""
    @Published var isGeneratingCommitMessage: Bool = false
    @Published var isCommittingGit: Bool = false
    @Published var gitActionFeedback: (isError: Bool, text: String)?

    var canUndoLastAIChange: Bool {
        !checkpointStack.isEmpty
    }

    var lastCheckpointSummary: String? {
        checkpointStack.last?.fileNamesSummary
    }

    // MARK: - Chat & Streaming
    @Published var messages: [ChatMessage] = []
    @Published var draftPrompt: String = ""
    @Published var attachedFiles: [AttachedFileContext] = []
    @Published var isGenerating: Bool = false
    @Published var showMentionPopover: Bool = false
    @Published var mentionQuery: String = ""

    // MARK: - Services
    let terminal = PTYTerminalSession()
    private let llmClient = LLMClient()
    private let bookmarkService = BookmarkService.shared
    private let memoryService = MemoryService.shared
    private let checkpointService = CheckpointService.shared
    private var streamTask: Task<Void, Never>?
    private var thinkingTimer: Timer?
    private var statusDismissTask: Task<Void, Never>?
    private var lastSummarizedFingerprint: String?

    private let providersKey = "ThinkCodeStudio.providers.v1"
    private let selectedProviderKey = "ThinkCodeStudio.selectedProviderID.v1"

    struct StatusBanner: Equatable {
        enum Kind { case info, success, warning, error }
        let kind: Kind
        let message: String
    }

    struct FileDialogTarget: Identifiable {
        let id = UUID()
        let directory: URL
        let isFolder: Bool
    }

    // MARK: - Computed Properties
    var selectedProvider: LLMProviderConfig {
        providers.first(where: { $0.id == selectedProviderID }) ?? providers.first ?? LLMProviderConfig.defaultProviders[0]
    }

    var activeDocument: EditorDocument? {
        guard let url = activeDocumentURL else { return nil }
        return openDocuments.first(where: { $0.url == url })
    }

    var activeDiffAction: ProposedAction? {
        guard case .diff(let actionID) = rightPaneMode else { return nil }
        for message in messages {
            if let action = message.actions.first(where: { $0.id == actionID }) {
                return action
            }
        }
        return nil
    }

    var filteredFileTree: [FileNode] {
        let q = fileSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return fileTree }
        return filterNodes(fileTree, query: q)
    }

    var mentionCandidates: [FileNode] {
        let q = mentionQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = flatFiles.filter { file in
            let rel = file.relativePath(from: projectURL)
            return !attachedFiles.contains(where: { $0.relativePath == rel })
        }
        if q.isEmpty { return Array(base.prefix(12)) }
        return Array(base.filter {
            $0.name.lowercased().contains(q) || $0.relativePath(from: projectURL).lowercased().contains(q)
        }.prefix(12))
    }

    // MARK: - Init
    init() {
        loadProviders()
        reloadMemoryFromDisk()
        recentProjects = bookmarkService.loadRecentProjects()
        restoreLastProjectIfAvailable()
        seedWelcomeMessage()
    }

    deinit {
        thinkingTimer?.invalidate()
        streamTask?.cancel()
    }

    private func seedWelcomeMessage() {
        guard messages.isEmpty else { return }
        messages.append(
            ChatMessage(
                role: .assistant,
                content: """
                Welcome to **ThinkCode Studio** — your lightweight, native macOS AI thinking & coding workspace.

                - **100% Offline Ready:** Defaults to Local Ollama (`inkling-2-mini` at `http://localhost:11434/v1`). Switch to OpenAI, OpenRouter, or custom endpoints anytime from the toolbar.
                - **Think / Architect Mode:** Read-only planning, architecture review, and debugging logic.
                - **Code / Build Mode:** Proposes diffs in the right pane and terminal commands with explicit approval cards before anything touches disk or runs.
                - **Shortcuts:** `Cmd + O` Open Folder · `Cmd + S` Save File · `Cmd + J` Toggle Terminal · Type `@` to attach files.
                """,
                modelLabel: "ThinkCode Studio"
            )
        )
    }

    // MARK: - Banner Helpers
    func showBanner(_ message: String, kind: StatusBanner.Kind = .info, autoDismiss: TimeInterval = 3.2) {
        statusDismissTask?.cancel()
        statusBanner = StatusBanner(kind: kind, message: message)
        statusDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(autoDismiss * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.statusBanner = nil
        }
    }

    // MARK: - Project & Bookmark Management
    func openFolderPicker() {
        guard let url = bookmarkService.pickProjectFolder() else { return }
        openProject(at: url, autoAllowReads: false)
    }

    func openRecentProject(_ project: RecentProject) {
        if !project.bookmarkData.isEmpty, let resolved = bookmarkService.resolveBookmark(project.bookmarkData) {
            guard FileManager.default.fileExists(atPath: resolved.url.path) else {
                showBanner("Folder no longer exists: \(project.name)", kind: .error)
                return
            }
            openProject(at: resolved.url, autoAllowReads: project.autoAllowReads)
        } else {
            let url = project.url
            guard FileManager.default.fileExists(atPath: url.path) else {
                showBanner("Folder no longer exists: \(project.name)", kind: .error)
                return
            }
            openProject(at: url, autoAllowReads: project.autoAllowReads)
        }
    }

    func openProject(at url: URL, autoAllowReads: Bool) {
        if let current = projectURL, current.standardizedFileURL != url.standardizedFileURL {
            triggerBackgroundSummaryIfNeeded()
        }
        let granted = bookmarkService.beginAccessing(url)
        projectURL = url
        detectedStack = WorkspaceStackDetector.detect(at: url)
        hasProjectPermission = granted
        autoAllowReadsInProject = autoAllowReads
        bookmarkService.saveProject(url, autoAllowReads: autoAllowReads)
        recentProjects = bookmarkService.loadRecentProjects()
        refreshFileTree()
        refreshGitStatus()
        terminal.changeDirectory(to: url)
        if let tag = detectedStack?.shortTag, !tag.isEmpty {
            showBanner("Opened \(url.lastPathComponent) (\(tag))", kind: .success)
        } else {
            showBanner("Opened \(url.lastPathComponent)", kind: .success)
        }
    }

    private func restoreLastProjectIfAvailable() {
        guard let restored = bookmarkService.restoreLastProject() else { return }
        projectURL = restored.url
        detectedStack = WorkspaceStackDetector.detect(at: restored.url)
        hasProjectPermission = true
        autoAllowReadsInProject = restored.autoAllowReads
        refreshFileTree()
        refreshGitStatus()
        terminal.start(in: restored.url)
    }

    func setAutoAllowReads(_ enabled: Bool) {
        autoAllowReadsInProject = enabled
        if let projectURL {
            bookmarkService.updateAutoAllowReads(enabled, for: projectURL)
            recentProjects = bookmarkService.loadRecentProjects()
        }
    }

    func refreshFileTree() {
        guard let root = projectURL else {
            fileTree = []
            flatFiles = []
            return
        }
        let showHidden = showHiddenFiles
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let tree = FileSystemService.loadTree(at: root, showHidden: showHidden)
            let flat = FileSystemService.flattenFiles(from: tree)
            DispatchQueue.main.async {
                self?.fileTree = tree
                self?.flatFiles = flat
            }
        }
    }

    func toggleHiddenFiles() {
        showHiddenFiles.toggle()
        refreshFileTree()
    }

    private func filterNodes(_ nodes: [FileNode], query: String) -> [FileNode] {
        var result: [FileNode] = []
        for node in nodes {
            if node.isDirectory {
                let filteredChildren = filterNodes(node.children ?? [], query: query)
                if !filteredChildren.isEmpty || node.name.lowercased().contains(query) {
                    var copy = node
                    copy.children = filteredChildren
                    result.append(copy)
                }
            } else if node.name.lowercased().contains(query) {
                result.append(node)
            }
        }
        return result
    }

    // MARK: - File CRUD
    func createItem(named name: String, in directory: URL, isFolder: Bool) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            if isFolder {
                _ = try FileSystemService.createFolder(named: trimmed, in: directory)
                showBanner("Created folder \(trimmed)", kind: .success)
            } else {
                let fileURL = try FileSystemService.createFile(named: trimmed, in: directory)
                openFile(fileURL)
                showBanner("Created \(trimmed)", kind: .success)
            }
            refreshFileTree()
        } catch {
            showBanner(error.localizedDescription, kind: .error)
        }
    }

    func renameNode(_ node: FileNode, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != node.name else { return }
        do {
            let newURL = try FileSystemService.renameItem(at: node.url, to: trimmed)
            // Update open tabs if matching
            if let idx = openDocuments.firstIndex(where: { $0.url == node.url }) {
                let old = openDocuments[idx]
                openDocuments[idx] = EditorDocument(
                    url: newURL,
                    content: old.content,
                    savedContent: old.savedContent,
                    lastLoadedAt: old.lastLoadedAt,
                    cursorLine: old.cursorLine,
                    cursorColumn: old.cursorColumn
                )
                if activeDocumentURL == node.url {
                    activeDocumentURL = newURL
                }
            }
            refreshFileTree()
            showBanner("Renamed to \(trimmed)", kind: .success)
        } catch {
            showBanner(error.localizedDescription, kind: .error)
        }
    }

    func deleteNode(_ node: FileNode) {
        do {
            try FileSystemService.deleteItem(at: node.url)
            closeDocument(at: node.url, force: true)
            refreshFileTree()
            showBanner("Moved \(node.name) to Trash", kind: .info)
        } catch {
            showBanner(error.localizedDescription, kind: .error)
        }
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Code Editor Management
    func openFile(_ url: URL) {
        isEditorVisible = true
        rightPaneMode = .editor
        selectedFileURL = url

        if openDocuments.contains(where: { $0.url == url }) {
            activeDocumentURL = url
            return
        }

        do {
            let content = try FileSystemService.readTextFile(at: url)
            let doc = EditorDocument(url: url, content: content, savedContent: content)
            openDocuments.append(doc)
            activeDocumentURL = url
        } catch {
            showBanner(error.localizedDescription, kind: .error)
        }
    }

    func updateActiveDocumentContent(_ newContent: String) {
        guard let activeURL = activeDocumentURL,
              let idx = openDocuments.firstIndex(where: { $0.url == activeURL }) else { return }
        if openDocuments[idx].content != newContent {
            openDocuments[idx].content = newContent
        }
    }

    func updateCursorPosition(line: Int, column: Int) {
        guard let activeURL = activeDocumentURL,
              let idx = openDocuments.firstIndex(where: { $0.url == activeURL }) else { return }
        openDocuments[idx].cursorLine = line
        openDocuments[idx].cursorColumn = column
    }

    func saveActiveDocument() {
        guard let activeURL = activeDocumentURL,
              let idx = openDocuments.firstIndex(where: { $0.url == activeURL }) else { return }
        do {
            try FileSystemService.writeTextFile(openDocuments[idx].content, to: activeURL)
            openDocuments[idx].savedContent = openDocuments[idx].content
            refreshGitStatus()
            showBanner("Saved \(activeURL.lastPathComponent)", kind: .success, autoDismiss: 1.8)
        } catch {
            showBanner("Save failed: \(error.localizedDescription)", kind: .error)
        }
    }

    func closeDocument(at url: URL, force: Bool = false) {
        guard let idx = openDocuments.firstIndex(where: { $0.url == url }) else { return }
        if !force && openDocuments[idx].isDirty {
            let alert = NSAlert()
            alert.messageText = "Unsaved changes in \"\(openDocuments[idx].fileName)\""
            alert.informativeText = "Do you want to save your changes before closing?"
            alert.addButton(withTitle: "Save & Close")
            alert.addButton(withTitle: "Discard")
            alert.addButton(withTitle: "Cancel")
            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                do {
                    try FileSystemService.writeTextFile(openDocuments[idx].content, to: url)
                } catch {
                    showBanner("Save failed: \(error.localizedDescription)", kind: .error)
                    return
                }
            } else if response == .alertThirdButtonReturn {
                return
            }
        }
        openDocuments.remove(at: idx)
        if activeDocumentURL == url {
            activeDocumentURL = openDocuments.last?.url
        }
    }

    // MARK: - Context Attachment (@filename)
    func attachFile(from node: FileNode) {
        guard !node.isDirectory else { return }
        attachFile(at: node.url)
    }

    func attachFile(at url: URL) {
        do {
            let text = try FileSystemService.readTextFile(at: url)
            let rel: String
            if let root = projectURL, url.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/") {
                rel = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
            } else {
                rel = url.lastPathComponent
            }
            let lines = text.components(separatedBy: "\n").count
            let ctx = AttachedFileContext(relativePath: rel, absolutePath: url.path, content: text, lineCount: lines)
            if let idx = attachedFiles.firstIndex(where: { $0.relativePath == rel }) {
                attachedFiles[idx] = ctx
            } else {
                attachedFiles.append(ctx)
            }
            showBanner("Attached @\(url.lastPathComponent)", kind: .info, autoDismiss: 1.8)
        } catch {
            showBanner(error.localizedDescription, kind: .error)
        }
    }

    func removeAttachedFile(_ ctx: AttachedFileContext) {
        attachedFiles.removeAll { $0.id == ctx.id }
    }

    func handleDraftChanged(_ newValue: String) {
        // Trigger @mention autocomplete when cursor/tail has @token
        if let atIndex = newValue.lastIndex(of: "@") {
            let afterAt = newValue[newValue.index(after: atIndex)...]
            if !afterAt.contains(" ") && !afterAt.contains("\n") && projectURL != nil {
                // Ensure @ is at start or preceded by whitespace
                if atIndex == newValue.startIndex || newValue[newValue.index(before: atIndex)].isWhitespace {
                    mentionQuery = String(afterAt)
                    showMentionPopover = true
                    return
                }
            }
        }
        showMentionPopover = false
    }

    func insertMention(for node: FileNode) {
        attachFile(from: node)
        if let atIndex = draftPrompt.lastIndex(of: "@") {
            draftPrompt = String(draftPrompt[..<atIndex]) + "@\(node.name) "
        }
        showMentionPopover = false
        mentionQuery = ""
    }

    // MARK: - Provider Management
    private func loadProviders() {
        if let data = UserDefaults.standard.data(forKey: providersKey),
           let decoded = try? JSONDecoder().decode([LLMProviderConfig].self, from: data),
           !decoded.isEmpty {
            providers = decoded
        } else {
            providers = LLMProviderConfig.defaultProviders
        }

        if let rawID = UserDefaults.standard.string(forKey: selectedProviderKey),
           let uuid = UUID(uuidString: rawID),
           providers.contains(where: { $0.id == uuid }) {
            selectedProviderID = uuid
        } else {
            selectedProviderID = providers[0].id
        }
    }

    func persistProviders() {
        if let encoded = try? JSONEncoder().encode(providers) {
            UserDefaults.standard.set(encoded, forKey: providersKey)
        }
        UserDefaults.standard.set(selectedProviderID.uuidString, forKey: selectedProviderKey)
    }

    func selectProvider(_ provider: LLMProviderConfig, model: String? = nil) {
        if let idx = providers.firstIndex(where: { $0.id == provider.id }) {
            if let model {
                providers[idx].selectedModel = model
                if !providers[idx].models.contains(model) {
                    providers[idx].models.insert(model, at: 0)
                }
            }
            selectedProviderID = provider.id
            persistProviders()
        }
    }

    func upsertProvider(_ config: LLMProviderConfig, apiKey: String?) {
        if let idx = providers.firstIndex(where: { $0.id == config.id }) {
            providers[idx] = config
        } else {
            providers.append(config)
        }
        if let apiKey {
            KeychainService.saveAPIKey(apiKey, account: config.keychainAccount)
        }
        selectedProviderID = config.id
        persistProviders()
    }

    func deleteProvider(_ config: LLMProviderConfig) {
        guard providers.count > 1 else { return }
        KeychainService.deleteAPIKey(account: config.keychainAccount)
        providers.removeAll { $0.id == config.id }
        if selectedProviderID == config.id {
            selectedProviderID = providers[0].id
        }
        persistProviders()
    }

    func fetchModelsForProvider(_ provider: LLMProviderConfig, apiKeyOverride: String? = nil) async -> [String] {
        isFetchingModels = true
        modelFetchError = nil
        defer { isFetchingModels = false }

        let key = apiKeyOverride ?? KeychainService.loadAPIKey(account: provider.keychainAccount)
        do {
            let discovered = try await llmClient.fetchModels(provider: provider, apiKey: key)
            if !discovered.isEmpty, let idx = providers.firstIndex(where: { $0.id == provider.id }) {
                var merged = providers[idx].models
                for m in discovered where !merged.contains(m) {
                    merged.append(m)
                }
                providers[idx].models = merged
                persistProviders()
            }
            return discovered
        } catch {
            modelFetchError = error.localizedDescription
            return []
        }
    }

    // MARK: - Chat & Streaming
    func sendUserMessage() {
        let prompt = draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isGenerating else { return }

        let currentAttachments = attachedFiles
        let userMsg = ChatMessage(
            role: .user,
            content: prompt,
            attachedFiles: currentAttachments,
            modeUsed: mode
        )
        messages.append(userMsg)
        draftPrompt = ""
        attachedFiles = []
        showMentionPopover = false

        runAssistantTurn()
    }

    func clearChat() {
        stopGeneration()
        triggerBackgroundSummaryIfNeeded()
        messages.removeAll()
        lastSummarizedFingerprint = nil
        rightPaneMode = .editor
        seedWelcomeMessage()
    }

    // MARK: - Persistent Memory & Rules Helpers
    func reloadMemoryFromDisk() {
        userRulesText = memoryService.loadUserRules()
        sessionSummaries = memoryService.loadSessionSummaries()
        archivedSummaryCount = memoryService.archivedSummaryCount()
    }

    func saveUserRules(_ content: String) {
        if memoryService.saveUserRules(content) {
            userRulesText = content
            showBanner("Saved user_rules.md", kind: .success, autoDismiss: 2.0)
        } else {
            showBanner("Failed to save user_rules.md", kind: .error)
        }
    }

    func updateSessionSummary(_ entry: SessionSummaryEntry) {
        guard let idx = sessionSummaries.firstIndex(where: { $0.id == entry.id }) else { return }
        sessionSummaries[idx] = entry
        memoryService.saveSessionSummaries(sessionSummaries)
        archivedSummaryCount = memoryService.archivedSummaryCount()
    }

    func deleteSessionSummary(id: UUID) {
        sessionSummaries.removeAll { $0.id == id }
        memoryService.saveSessionSummaries(sessionSummaries)
        archivedSummaryCount = memoryService.archivedSummaryCount()
    }

    func revealMemoryFolderInFinder() {
        memoryService.ensureStorageInitialized()
        NSWorkspace.shared.activateFileViewerSelecting([memoryService.directoryURL])
    }

    private func substantiveConversationMessages() -> [[String: String]] {
        messages
            .filter { $0.modelLabel != "ThinkCode Studio" && $0.errorMessage == nil && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { ["role": $0.role.rawValue, "content": $0.content] }
    }

    private func conversationFingerprint(_ items: [[String: String]]) -> String {
        let joined = items.map { "\($0["role"] ?? ""):\($0["content"] ?? "")" }.joined(separator: "|")
        return "\(items.count):\(joined.hashValue)"
    }

    var shouldSummarizeCurrentSession: Bool {
        let items = substantiveConversationMessages()
        guard items.count >= 4 else { return false }
        return conversationFingerprint(items) != lastSummarizedFingerprint
    }

    private func triggerBackgroundSummaryIfNeeded() {
        let items = substantiveConversationMessages()
        guard items.count >= 4 else { return }
        let fingerprint = conversationFingerprint(items)
        guard fingerprint != lastSummarizedFingerprint else { return }
        lastSummarizedFingerprint = fingerprint

        let provider = selectedProvider
        let apiKey = KeychainService.loadAPIKey(account: provider.keychainAccount)
        let topic = projectURL?.lastPathComponent ?? deriveTopic(from: items)
        let stackTag = projectURL != nil ? detectedStack?.shortTag : nil
        let client = self.llmClient

        Task.detached(priority: .utility) { [weak self] in
            do {
                let bullets = try await client.summarizeConversation(
                    provider: provider,
                    apiKey: apiKey,
                    messages: items,
                    projectName: stackTag.flatMap { $0.isEmpty ? nil : "\(topic) (\($0))" } ?? topic,
                    timeoutInterval: 20
                )
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.sessionSummaries = self.memoryService.appendSummary(topic: topic, stackTag: stackTag, bullets: bullets)
                    self.archivedSummaryCount = self.memoryService.archivedSummaryCount()
                }
            } catch {
                // Silent on automatic background summary if offline
            }
        }
    }

    func summarizeBeforeQuit() async {
        let items = substantiveConversationMessages()
        guard items.count >= 4 else { return }
        let fingerprint = conversationFingerprint(items)
        guard fingerprint != lastSummarizedFingerprint else { return }
        lastSummarizedFingerprint = fingerprint

        let provider = selectedProvider
        let apiKey = KeychainService.loadAPIKey(account: provider.keychainAccount)
        let topic = projectURL?.lastPathComponent ?? deriveTopic(from: items)
        let stackTag = projectURL != nil ? detectedStack?.shortTag : nil

        // Bound quit wait time strictly to 3.5 seconds so quitting never hangs
        if let bullets = try? await llmClient.summarizeConversation(
            provider: provider,
            apiKey: apiKey,
            messages: items,
            projectName: stackTag.flatMap { $0.isEmpty ? nil : "\(topic) (\($0))" } ?? topic,
            timeoutInterval: 3.5
        ) {
            sessionSummaries = memoryService.appendSummary(topic: topic, stackTag: stackTag, bullets: bullets)
            archivedSummaryCount = memoryService.archivedSummaryCount()
        }
    }

    func summarizeCurrentChatNow() async -> (success: Bool, message: String) {
        let items = substantiveConversationMessages()
        guard !items.isEmpty else {
            return (false, "No conversation messages to summarize yet.")
        }

        isSummarizingSession = true
        defer { isSummarizingSession = false }

        let provider = selectedProvider
        let apiKey = KeychainService.loadAPIKey(account: provider.keychainAccount)
        let topic = projectURL?.lastPathComponent ?? deriveTopic(from: items)
        let stackTag = projectURL != nil ? detectedStack?.shortTag : nil

        do {
            let bullets = try await llmClient.summarizeConversation(
                provider: provider,
                apiKey: apiKey,
                messages: items,
                projectName: stackTag.flatMap { $0.isEmpty ? nil : "\(topic) (\($0))" } ?? topic,
                timeoutInterval: 30
            )
            lastSummarizedFingerprint = conversationFingerprint(items)
            sessionSummaries = memoryService.appendSummary(topic: topic, stackTag: stackTag, bullets: bullets)
            archivedSummaryCount = memoryService.archivedSummaryCount()
            return (true, "Saved summary to session_summaries.md")
        } catch {
            return (false, "Summarization failed: \(error.localizedDescription)")
        }
    }

    private func deriveTopic(from items: [[String: String]]) -> String {
        if let firstUser = items.first(where: { $0["role"] == "user" })?["content"] {
            let cleaned = firstUser
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                return cleaned.count > 44 ? String(cleaned.prefix(44)) + "…" : cleaned
            }
        }
        return "General Session"
    }

    func stopGeneration() {
        streamTask?.cancel()
        streamTask = nil
        stopThinkingTimer()
        if let lastIdx = messages.indices.last, messages[lastIdx].isStreaming {
            messages[lastIdx].isStreaming = false
            messages[lastIdx].isCurrentlyThinking = false
            if let started = messages[lastIdx].thinkingStartedAt, messages[lastIdx].thinkingDuration == nil {
                messages[lastIdx].thinkingDuration = Date().timeIntervalSince(started)
            }
            finalizeAssistantActions(at: lastIdx)
        }
        isGenerating = false
    }

    private func buildAPIMessages() -> [[String: String]] {
        let projectSummary = projectURL.map { FileSystemService.projectSummary(rootURL: $0, maxEntries: 90) }
        let rules = memoryService.loadUserRules()
        let recentMemory = memoryService.latestSummariesForPrompt(
            currentProjectName: projectURL?.lastPathComponent,
            projectLimit: 5,
            globalLimit: 2
        )
        let stackSummary = detectedStack?.promptSummary
        let sysPrompt = llmClient.buildSystemPrompt(
            mode: mode,
            projectName: projectURL?.lastPathComponent,
            projectStructure: projectSummary,
            userRules: rules,
            recentSessionMemory: recentMemory,
            workspaceStack: stackSummary
        )

        var payload: [[String: String]] = [
            ["role": "system", "content": sysPrompt]
        ]

        // Include recent conversation history (excluding welcome blurb with nil modeUsed)
        let relevant = messages.filter { $0.modelLabel != "ThinkCode Studio" && $0.errorMessage == nil }
        for msg in relevant.suffix(18) {
            var body = msg.content
            if msg.role == .user && !msg.attachedFiles.isEmpty {
                var fileBlocks = "\n\nAttached Context Files:\n"
                for file in msg.attachedFiles {
                    let lang = CodeLanguage.detect(fromHint: URL(fileURLWithPath: file.relativePath).pathExtension).rawValue.lowercased()
                    fileBlocks += "\n### File: `\(file.relativePath)`\n```\(lang)\n\(file.content)\n```\n"
                }
                body += fileBlocks
            }
            payload.append([
                "role": msg.role.rawValue,
                "content": body
            ])
        }

        return payload
    }

    private func runAssistantTurn() {
        let provider = selectedProvider
        let apiKey = KeychainService.loadAPIKey(account: provider.keychainAccount)
        let activeMode = mode
        let activeEffort = thinkingEffort
        let rootURL = projectURL
        let maxToolSteps = 8

        let assistantMsg = ChatMessage(
            role: .assistant,
            content: "",
            thinkingContent: "",
            isThinkingExpanded: true,
            isStreaming: true,
            isCurrentlyThinking: false,
            modelLabel: "\(provider.name) · \(provider.selectedModel)",
            modeUsed: activeMode
        )
        messages.append(assistantMsg)
        let messageID = assistantMsg.id
        isGenerating = true

        var turnMessages = buildAPIMessages()
        startThinkingTimer(for: messageID)

        streamTask = Task { [weak self] in
            guard let self else { return }
            var toolStepsUsed = 0
            var accumulatedProse = ""
            var finalPendingActions: [ProposedAction] = []
            var autoReadURLs: [URL] = []

            do {
                while !Task.isCancelled {
                    let splitter = ThinkTagStreamSplitter()
                    var stepContentBuffer = ""
                    var stepToolCalls: [RawToolInvocation] = []

                    let stepBaseProse = accumulatedProse
                    let stepPrefix = stepBaseProse.isEmpty ? "" : "\n\n"

                    let streamResult = try await llmClient.streamChatCompletion(
                        provider: provider,
                        apiKey: apiKey,
                        mode: activeMode,
                        messages: turnMessages,
                        reasoningEffort: activeEffort
                    ) { delta in
                        guard let idx = self.messages.firstIndex(where: { $0.id == messageID }) else { return }

                        if !delta.reasoningDelta.isEmpty {
                            if self.messages[idx].thinkingStartedAt == nil {
                                self.messages[idx].thinkingStartedAt = Date()
                            }
                            self.messages[idx].isCurrentlyThinking = true
                            self.messages[idx].thinkingContent += delta.reasoningDelta
                        }

                        if !delta.contentDelta.isEmpty {
                            let split = splitter.consume(delta.contentDelta)
                            if !split.toolCalls.isEmpty {
                                stepToolCalls.append(contentsOf: split.toolCalls)
                            }
                            if !split.thinking.isEmpty {
                                if self.messages[idx].thinkingStartedAt == nil {
                                    self.messages[idx].thinkingStartedAt = Date()
                                }
                                self.messages[idx].isCurrentlyThinking = true
                                self.messages[idx].thinkingContent += split.thinking
                            }
                            if !split.content.isEmpty {
                                if self.messages[idx].isCurrentlyThinking && !split.isCurrentlyThinking && delta.reasoningDelta.isEmpty {
                                    self.finishThinkingPhase(at: idx)
                                }
                                stepContentBuffer += split.content
                                self.messages[idx].content = stepBaseProse + (stepContentBuffer.isEmpty ? "" : stepPrefix + stepContentBuffer)
                            } else if self.messages[idx].isCurrentlyThinking && !split.isCurrentlyThinking && delta.reasoningDelta.isEmpty {
                                self.finishThinkingPhase(at: idx)
                            }
                        }
                    }

                    // Flush remaining splitter buffer
                    let flushed = splitter.flush()
                    if !flushed.toolCalls.isEmpty {
                        stepToolCalls.append(contentsOf: flushed.toolCalls)
                    }
                    stepToolCalls.append(contentsOf: streamResult.toolCalls)

                    if let idx = self.messages.firstIndex(where: { $0.id == messageID }) {
                        if !flushed.thinking.isEmpty {
                            self.messages[idx].thinkingContent += flushed.thinking
                        }
                        if !flushed.content.isEmpty {
                            stepContentBuffer += flushed.content
                        }
                        self.finishThinkingPhase(at: idx)
                    }

                    // Extract structured tool calls (OpenAI, Inkling 2 native, and XML fallback)
                    let extracted = ActionBlockParser.extract(
                        from: stepContentBuffer,
                        mode: activeMode,
                        streamedToolCalls: stepToolCalls
                    )

                    if !extracted.cleanText.isEmpty {
                        accumulatedProse = stepBaseProse.isEmpty
                            ? extracted.cleanText
                            : stepBaseProse + "\n\n" + extracted.cleanText
                    }
                    if let idx = self.messages.firstIndex(where: { $0.id == messageID }) {
                        self.messages[idx].content = accumulatedProse
                    }

                    // Partition read-only auto-runnable tools vs approval-gated actions
                    let autoRunnable = extracted.toolCalls.filter { $0.isReadOnlyAutoRunnable }
                    let approvalActions = self.buildProposedActions(from: extracted.actions, autoReadURLs: &autoReadURLs)

                    // Collect any approval-gated actions (Code Mode edits/commands, or whole-file read prompts)
                    if !approvalActions.isEmpty {
                        finalPendingActions.append(contentsOf: approvalActions)
                    }

                    // If no read-only tool calls OR step budget exhausted OR no project open, finalize turn
                    guard !autoRunnable.isEmpty, toolStepsUsed < maxToolSteps, let root = rootURL else {
                        break
                    }

                    var toolResultsForModel: [String] = []
                    for call in autoRunnable {
                        try Task.checkCancellation()
                        if toolStepsUsed >= maxToolSteps {
                            toolResultsForModel.append("Tool step limit (\(maxToolSteps)) reached. Provide your best final answer now using the evidence already gathered.")
                            break
                        }
                        toolStepsUsed += 1

                        let initialLabel = self.runningToolLabel(for: call)
                        let activity = ToolActivity(
                            toolName: call.canonicalName,
                            pillLabel: initialLabel,
                            detailOutput: "",
                            isExpanded: false,
                            isRunning: true
                        )
                        if let idx = self.messages.firstIndex(where: { $0.id == messageID }) {
                            self.messages[idx].toolActivities.append(activity)
                        }

                        let startTime = Date()
                        let execution = await Task.detached(priority: .userInitiated) {
                            WorkspaceViewModel.executeReadOnlyTool(call, rootURL: root)
                        }.value
                        let elapsedMs = max(1, Int(Date().timeIntervalSince(startTime) * 1000))

                        if let idx = self.messages.firstIndex(where: { $0.id == messageID }),
                           let actIdx = self.messages[idx].toolActivities.firstIndex(where: { $0.id == activity.id }) {
                            self.messages[idx].toolActivities[actIdx].pillLabel = execution.pillLabel
                            self.messages[idx].toolActivities[actIdx].detailOutput = execution.output
                            self.messages[idx].toolActivities[actIdx].failed = execution.failed
                            self.messages[idx].toolActivities[actIdx].durationMs = elapsedMs
                            self.messages[idx].toolActivities[actIdx].isRunning = false
                        }

                        toolResultsForModel.append(execution.output)
                    }

                    // Feed compact read-only tool results back into the conversation for the next reasoning step
                    let assistantStub = extracted.cleanText.isEmpty
                        ? "Called read-only workspace tool(s): " + autoRunnable.map(\.canonicalName).joined(separator: ", ")
                        : extracted.cleanText
                    turnMessages.append(["role": "assistant", "content": assistantStub])

                    let remainingSteps = max(0, maxToolSteps - toolStepsUsed)
                    let budgetNote = remainingSteps == 0
                        ? "\n\n(Tool step budget reached — please write your final answer now.)"
                        : "\n\n(Remaining tool steps this turn: \(remainingSteps). Call another read-only tool if needed, or answer concisely.)"
                    turnMessages.append([
                        "role": "user",
                        "content": "Tool results:\n\n" + toolResultsForModel.joined(separator: "\n\n---\n\n") + budgetNote
                    ])
                }

                if let idx = self.messages.firstIndex(where: { $0.id == messageID }) {
                    self.finishThinkingPhase(at: idx)
                    self.messages[idx].isStreaming = false
                    self.messages[idx].actions = finalPendingActions

                    // Auto-open the first file change diff in right pane
                    if let firstDiff = finalPendingActions.first(where: { $0.kind == .editFile || $0.kind == .createFile }) {
                        self.isEditorVisible = true
                        self.rightPaneMode = .diff(actionID: firstDiff.id)
                    }
                }
            } catch is CancellationError {
                // Handled by stopGeneration()
            } catch {
                if let idx = self.messages.firstIndex(where: { $0.id == messageID }) {
                    self.finishThinkingPhase(at: idx)
                    self.messages[idx].isStreaming = false
                    self.messages[idx].errorMessage = error.localizedDescription
                }
            }

            self.stopThinkingTimer()
            self.isGenerating = false
            self.streamTask = nil

            // If user opted in to auto-allow whole-file <read_file> prompts, follow up automatically
            if !Task.isCancelled && !autoReadURLs.isEmpty && !self.isGenerating {
                self.followUpWithAutoReadFiles(autoReadURLs)
            }
        }
    }

    private func runningToolLabel(for call: ParsedToolKind) -> String {
        switch call {
        case .searchCode(let query, _):
            return "Searching for \"\(query)\"…"
        case .listProjectFiles(let dir, _):
            let label = (dir?.isEmpty == false) ? dir! : "project root"
            return "Listing \(label)…"
        case .readFileRange(let path, let start, let end):
            let name = URL(fileURLWithPath: path).lastPathComponent
            if let end { return "Reading \(name) lines \(start)–\(end)…" }
            return "Reading \(name) from line \(start)…"
        default:
            return "Running \(call.canonicalName)…"
        }
    }

    nonisolated private static func executeReadOnlyTool(
        _ call: ParsedToolKind,
        rootURL: URL
    ) -> (pillLabel: String, output: String, failed: Bool) {
        switch call {
        case .searchCode(let query, let pattern):
            let result = WorkspaceSearchService.searchCode(query: query, filePattern: pattern, in: rootURL)
            return (result.pillSummary, result.formattedForModel, false)

        case .listProjectFiles(let dir, let depth):
            let result = WorkspaceSearchService.listProjectFiles(directory: dir, maxDepth: depth, in: rootURL)
            return (result.pillSummary, result.formattedOutput, result.formattedOutput.hasPrefix("Error:"))

        case .readFileRange(let path, let start, let end):
            do {
                let result = try WorkspaceSearchService.readFileRange(path: path, startLine: start, endLine: end, in: rootURL)
                return (result.pillSummary, result.formattedForModel, false)
            } catch {
                let name = URL(fileURLWithPath: path).lastPathComponent
                return ("Failed to read \(name)", "Error reading `\(path)`: \(error.localizedDescription)", true)
            }

        default:
            return ("Unsupported tool", "Tool `\(call.canonicalName)` is not auto-runnable.", true)
        }
    }

    func toggleToolActivityExpanded(messageID: UUID, activityID: UUID) {
        guard let mIdx = messages.firstIndex(where: { $0.id == messageID }),
              let aIdx = messages[mIdx].toolActivities.firstIndex(where: { $0.id == activityID }) else { return }
        messages[mIdx].toolActivities[aIdx].isExpanded.toggle()
    }

    private func startThinkingTimer(for messageID: UUID) {
        thinkingTimer?.invalidate()
        thinkingTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                guard let idx = self.messages.firstIndex(where: { $0.id == messageID }),
                      self.messages[idx].isCurrentlyThinking,
                      let started = self.messages[idx].thinkingStartedAt else { return }
                self.messages[idx].thinkingDuration = Date().timeIntervalSince(started)
            }
        }
    }

    private func stopThinkingTimer() {
        thinkingTimer?.invalidate()
        thinkingTimer = nil
    }

    private func finishThinkingPhase(at idx: Int) {
        if messages[idx].isCurrentlyThinking {
            messages[idx].isCurrentlyThinking = false
            if let started = messages[idx].thinkingStartedAt {
                messages[idx].thinkingDuration = Date().timeIntervalSince(started)
            }
            // Gently collapse completed thinking block so final response shines
            if !messages[idx].thinkingContent.isEmpty {
                messages[idx].isThinkingExpanded = false
            }
        }
    }

    private func buildProposedActions(
        from parsedBlocks: [ParsedActionBlock],
        autoReadURLs: inout [URL]
    ) -> [ProposedAction] {
        var builtActions: [ProposedAction] = []

        for parsed in parsedBlocks {
            switch parsed.kind {
            case .readFile:
                guard let path = parsed.path else { continue }
                let action = ProposedAction(
                    kind: .readFile,
                    status: autoAllowReadsInProject ? .accepted : .pending,
                    title: "Read File: \(path)",
                    path: path,
                    explanation: parsed.explanation
                )
                builtActions.append(action)
                if autoAllowReadsInProject, let root = projectURL,
                   let resolved = try? FileSystemService.resolveProjectURL(relativePath: path, rootURL: root) {
                    autoReadURLs.append(resolved)
                }

            case .editFile:
                guard let path = parsed.path, let newContent = parsed.content else { continue }
                var original: String?
                if let root = projectURL,
                   let resolved = try? FileSystemService.resolveProjectURL(relativePath: path, rootURL: root),
                   FileManager.default.fileExists(atPath: resolved.path) {
                    original = try? FileSystemService.readTextFile(at: resolved)
                }
                let actionKind: ActionKind = (original == nil) ? .createFile : .editFile
                builtActions.append(
                    ProposedAction(
                        kind: actionKind,
                        status: .pending,
                        title: actionKind == .createFile ? "Create File" : "Edit File",
                        path: path,
                        explanation: parsed.explanation,
                        originalContent: original ?? "",
                        proposedContent: newContent
                    )
                )

            case .createFile:
                guard let path = parsed.path, let newContent = parsed.content else { continue }
                builtActions.append(
                    ProposedAction(
                        kind: .createFile,
                        status: .pending,
                        title: "Create File",
                        path: path,
                        explanation: parsed.explanation,
                        originalContent: "",
                        proposedContent: newContent
                    )
                )

            case .runCommand:
                guard let cmd = parsed.command else { continue }
                builtActions.append(
                    ProposedAction(
                        kind: .runCommand,
                        status: .pending,
                        title: "Run Terminal Command",
                        explanation: parsed.explanation,
                        command: cmd
                    )
                )
            }
        }

        return builtActions
    }

    private func followUpWithAutoReadFiles(_ autoReadURLs: [URL]) {
        let loaded = autoReadURLs.compactMap { url -> AttachedFileContext? in
            guard let text = try? FileSystemService.readTextFile(at: url) else { return nil }
            let rel = projectURL.map { root -> String in
                let rp = root.standardizedFileURL.path
                return url.path.hasPrefix(rp + "/") ? String(url.path.dropFirst(rp.count + 1)) : url.lastPathComponent
            } ?? url.lastPathComponent
            return AttachedFileContext(
                relativePath: rel,
                absolutePath: url.path,
                content: text,
                lineCount: text.components(separatedBy: "\n").count
            )
        }
        if !loaded.isEmpty {
            let names = loaded.map(\.relativePath).joined(separator: ", ")
            messages.append(ChatMessage(
                role: .user,
                content: "Here are the requested file(s) (`\(names)`). Please continue.",
                attachedFiles: loaded,
                modeUsed: mode
            ))
            runAssistantTurn()
        }
    }

    private func finalizeAssistantActions(at idx: Int) {
        let modeUsed = messages[idx].modeUsed ?? mode
        let extracted = ActionBlockParser.extract(from: messages[idx].content, mode: modeUsed)
        messages[idx].content = extracted.cleanText

        var autoReadURLs: [URL] = []
        let builtActions = buildProposedActions(from: extracted.actions, autoReadURLs: &autoReadURLs)
        messages[idx].actions = builtActions

        if let firstDiff = builtActions.first(where: { $0.kind == .editFile || $0.kind == .createFile }) {
            isEditorVisible = true
            rightPaneMode = .diff(actionID: firstDiff.id)
        }

        if !autoReadURLs.isEmpty {
            followUpWithAutoReadFiles(autoReadURLs)
        }
    }

    // MARK: - Action Card Handlers
    func approveReadFile(actionID: UUID) {
        guard let (msgIdx, actIdx) = findAction(id: actionID) else { return }
        guard let path = messages[msgIdx].actions[actIdx].path else { return }

        guard let root = projectURL else {
            messages[msgIdx].actions[actIdx].status = .failed
            messages[msgIdx].actions[actIdx].resultSummary = "No project folder open."
            return
        }

        do {
            let resolved = try FileSystemService.resolveProjectURL(relativePath: path, rootURL: root)
            let text = try FileSystemService.readTextFile(at: resolved)
            let ctx = AttachedFileContext(
                relativePath: path,
                absolutePath: resolved.path,
                content: text,
                lineCount: text.components(separatedBy: "\n").count
            )
            messages[msgIdx].actions[actIdx].status = .accepted
            messages[msgIdx].actions[actIdx].resultSummary = "Read \(ctx.lineCount) lines"

            if !isGenerating {
                messages.append(
                    ChatMessage(
                        role: .user,
                        content: "Approved reading `\(path)`. Please continue your analysis.",
                        attachedFiles: [ctx],
                        modeUsed: mode
                    )
                )
                runAssistantTurn()
            }
        } catch {
            messages[msgIdx].actions[actIdx].status = .failed
            messages[msgIdx].actions[actIdx].resultSummary = error.localizedDescription
            showBanner(error.localizedDescription, kind: .error)
        }
    }

    func reviewDiff(actionID: UUID) {
        isEditorVisible = true
        rightPaneMode = .diff(actionID: actionID)
    }

    func acceptFileChange(actionID: UUID) {
        guard let (msgIdx, actIdx) = findAction(id: actionID) else { return }
        let action = messages[msgIdx].actions[actIdx]
        guard let path = action.path, let newContent = action.proposedContent else { return }

        guard let root = projectURL else {
            showBanner("Open a project folder before applying edits.", kind: .warning)
            return
        }

        do {
            let resolved = try FileSystemService.resolveProjectURL(relativePath: path, rootURL: root)
            let turnID = messages[msgIdx].id
            let existingTurnCheckpoint = (checkpointStack.last?.turnMessageID == turnID && checkpointStack.last?.projectRoot.standardizedFileURL == root.standardizedFileURL)
                ? checkpointStack.last
                : nil
            let updatedCheckpoint = checkpointService.recordBeforeEdit(
                targetURL: resolved,
                relativePath: path,
                projectRoot: root,
                turnMessageID: turnID,
                existingTurnCheckpoint: existingTurnCheckpoint
            )
            if existingTurnCheckpoint != nil, !checkpointStack.isEmpty {
                checkpointStack[checkpointStack.count - 1] = updatedCheckpoint
            } else {
                checkpointStack.append(updatedCheckpoint)
            }

            try FileSystemService.writeTextFile(newContent, to: resolved)
            messages[msgIdx].actions[actIdx].status = .accepted
            messages[msgIdx].actions[actIdx].resultSummary = "Saved to disk"

            // Update or open tab
            if let docIdx = openDocuments.firstIndex(where: { $0.url == resolved }) {
                openDocuments[docIdx].content = newContent
                openDocuments[docIdx].savedContent = newContent
                activeDocumentURL = resolved
            } else {
                let doc = EditorDocument(url: resolved, content: newContent, savedContent: newContent)
                openDocuments.append(doc)
                activeDocumentURL = resolved
            }

            if case .diff(let currentID) = rightPaneMode, currentID == actionID {
                rightPaneMode = .editor
            }
            refreshFileTree()
            refreshGitStatus()
            showBanner("Applied changes to \(resolved.lastPathComponent)", kind: .success)
        } catch {
            messages[msgIdx].actions[actIdx].status = .failed
            messages[msgIdx].actions[actIdx].resultSummary = error.localizedDescription
            showBanner("Failed to apply change: \(error.localizedDescription)", kind: .error)
        }
    }

    // MARK: - 1-Click Checkpoint Undo
    func undoLastAIChange() {
        guard let checkpoint = checkpointStack.popLast() else { return }
        do {
            let touchedURLs = try checkpointService.restore(checkpoint)
            for url in touchedURLs {
                if FileManager.default.fileExists(atPath: url.path) {
                    if let restoredContent = try? FileSystemService.readTextFile(at: url),
                       let docIdx = openDocuments.firstIndex(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
                        openDocuments[docIdx].content = restoredContent
                        openDocuments[docIdx].savedContent = restoredContent
                    }
                } else {
                    openDocuments.removeAll { $0.url.standardizedFileURL == url.standardizedFileURL }
                    if activeDocumentURL?.standardizedFileURL == url.standardizedFileURL {
                        activeDocumentURL = openDocuments.last?.url
                    }
                }
            }
            if case .diff = rightPaneMode {
                rightPaneMode = .editor
            }
            refreshFileTree()
            refreshGitStatus()
            showBanner("Reverted \(checkpoint.fileNamesSummary)", kind: .info)
        } catch {
            showBanner("Undo failed: \(error.localizedDescription)", kind: .error)
        }
    }

    // MARK: - Git & GitHub Integration
    func refreshGitStatus() {
        guard let root = projectURL else {
            gitStatus = .notARepo
            return
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let snapshot = GitService.fetchStatus(at: root)
            DispatchQueue.main.async {
                self?.gitStatus = snapshot
            }
        }
    }

    func generateAICommitMessage() async {
        guard let root = projectURL, gitStatus.isGitRepo else { return }
        isGeneratingCommitMessage = true
        gitActionFeedback = nil
        defer { isGeneratingCommitMessage = false }

        let diffSummary = await Task.detached(priority: .userInitiated) {
            GitService.diffSummaryForCommitMessage(at: root)
        }.value
        guard !diffSummary.isEmpty else {
            gitActionFeedback = (true, "No changes detected to summarize.")
            return
        }

        let provider = selectedProvider
        let apiKey = KeychainService.loadAPIKey(account: provider.keychainAccount)
        let branch = gitStatus.branch

        do {
            let msg = try await llmClient.generateCommitMessage(
                provider: provider,
                apiKey: apiKey,
                diffSummary: diffSummary,
                branch: branch
            )
            commitMessageDraft = msg
            gitActionFeedback = nil
        } catch {
            gitActionFeedback = (true, "Failed to draft message: \(error.localizedDescription)")
        }
    }

    func performGitCommit(push: Bool) {
        guard let root = projectURL, gitStatus.isGitRepo else { return }
        let message = commitMessageDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else {
            gitActionFeedback = (true, "Enter a commit message first.")
            return
        }

        isCommittingGit = true
        gitActionFeedback = nil

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = GitService.commitAndPush(message: message, push: push, at: root)
            let updatedSnapshot = GitService.fetchStatus(at: root)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isCommittingGit = false
                self.gitStatus = updatedSnapshot
                self.gitActionFeedback = (!result.success, result.output)
                if result.success {
                    self.commitMessageDraft = ""
                    self.showBanner(result.output, kind: .success)
                } else {
                    self.showBanner(result.output, kind: .error)
                }
            }
        }
    }

    func rejectAction(actionID: UUID) {
        guard let (msgIdx, actIdx) = findAction(id: actionID) else { return }
        messages[msgIdx].actions[actIdx].status = .rejected
        messages[msgIdx].actions[actIdx].resultSummary = "Rejected"
        if case .diff(let currentID) = rightPaneMode, currentID == actionID {
            rightPaneMode = .editor
        }
        showBanner("Action rejected", kind: .info, autoDismiss: 1.8)
    }

    func runProposedCommand(actionID: UUID) {
        guard let (msgIdx, actIdx) = findAction(id: actionID) else { return }
        guard let cmd = messages[msgIdx].actions[actIdx].command else { return }

        isTerminalVisible = true
        if !terminal.isRunning {
            terminal.start(in: projectURL)
        }
        terminal.sendCommand(cmd)
        messages[msgIdx].actions[actIdx].status = .executed
        messages[msgIdx].actions[actIdx].resultSummary = "Sent to terminal"
        showBanner("Running command in terminal", kind: .info, autoDismiss: 2.0)
    }

    func toggleThinkingExpanded(messageID: UUID) {
        guard let idx = messages.firstIndex(where: { $0.id == messageID }) else { return }
        messages[idx].isThinkingExpanded.toggle()
    }

    func toggleTerminal() {
        isTerminalVisible.toggle()
        if isTerminalVisible && !terminal.isRunning {
            terminal.start(in: projectURL)
        }
    }

    private func findAction(id: UUID) -> (Int, Int)? {
        for (mIdx, message) in messages.enumerated() {
            if let aIdx = message.actions.firstIndex(where: { $0.id == id }) {
                return (mIdx, aIdx)
            }
        }
        return nil
    }
}
