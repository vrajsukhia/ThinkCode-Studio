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
    @Published var statusBanner: StatusBanner?

    // MARK: - Project & Files
    @Published var projectURL: URL?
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
    @Published var mode: WorkspaceMode = .code
    @Published var providers: [LLMProviderConfig] = []
    @Published var selectedProviderID: UUID = LLMProviderConfig.defaultProviders[0].id
    @Published var isFetchingModels: Bool = false
    @Published var modelFetchError: String?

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
    private var streamTask: Task<Void, Never>?
    private var thinkingTimer: Timer?
    private var statusDismissTask: Task<Void, Never>?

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
        let granted = bookmarkService.beginAccessing(url)
        projectURL = url
        hasProjectPermission = granted
        autoAllowReadsInProject = autoAllowReads
        bookmarkService.saveProject(url, autoAllowReads: autoAllowReads)
        recentProjects = bookmarkService.loadRecentProjects()
        refreshFileTree()
        terminal.changeDirectory(to: url)
        showBanner("Opened \(url.lastPathComponent)", kind: .success)
    }

    private func restoreLastProjectIfAvailable() {
        guard let restored = bookmarkService.restoreLastProject() else { return }
        projectURL = restored.url
        hasProjectPermission = true
        autoAllowReadsInProject = restored.autoAllowReads
        refreshFileTree()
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
        messages.removeAll()
        rightPaneMode = .editor
        seedWelcomeMessage()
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
        let sysPrompt = llmClient.buildSystemPrompt(
            mode: mode,
            projectName: projectURL?.lastPathComponent,
            projectStructure: projectSummary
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
        let apiMessages = buildAPIMessages()
        let activeMode = mode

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

        let splitter = ThinkTagStreamSplitter()
        var rawContentBuffer = ""

        startThinkingTimer(for: messageID)

        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await llmClient.streamChatCompletion(
                    provider: provider,
                    apiKey: apiKey,
                    messages: apiMessages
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
                        if !split.thinking.isEmpty {
                            if self.messages[idx].thinkingStartedAt == nil {
                                self.messages[idx].thinkingStartedAt = Date()
                            }
                            self.messages[idx].isCurrentlyThinking = true
                            self.messages[idx].thinkingContent += split.thinking
                        }
                        if !split.content.isEmpty {
                            if self.messages[idx].isCurrentlyThinking && !split.isCurrentlyThinking {
                                self.finishThinkingPhase(at: idx)
                            }
                            rawContentBuffer += split.content
                            self.messages[idx].content = rawContentBuffer
                        }
                    }
                }

                // Flush remaining think-splitter buffer
                let flushed = splitter.flush()
                if let idx = self.messages.firstIndex(where: { $0.id == messageID }) {
                    if !flushed.thinking.isEmpty {
                        self.messages[idx].thinkingContent += flushed.thinking
                    }
                    if !flushed.content.isEmpty {
                        rawContentBuffer += flushed.content
                        self.messages[idx].content = rawContentBuffer
                    }
                    self.finishThinkingPhase(at: idx)
                    self.messages[idx].isStreaming = false
                    self.finalizeAssistantActions(at: idx)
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
        }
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

    private func finalizeAssistantActions(at idx: Int) {
        let modeUsed = messages[idx].modeUsed ?? mode
        let extracted = ActionBlockParser.extract(from: messages[idx].content, mode: modeUsed)
        messages[idx].content = extracted.cleanText

        var builtActions: [ProposedAction] = []
        var autoReadURLs: [URL] = []

        for parsed in extracted.actions {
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

        messages[idx].actions = builtActions

        // Auto-open the first file change diff in right pane if none pending
        if let firstDiff = builtActions.first(where: { $0.kind == .editFile || $0.kind == .createFile }) {
            isEditorVisible = true
            rightPaneMode = .diff(actionID: firstDiff.id)
        }

        // If auto-allow reads is enabled, read requested files and feed back seamlessly
        if !autoReadURLs.isEmpty {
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
            showBanner("Applied changes to \(resolved.lastPathComponent)", kind: .success)
        } catch {
            messages[msgIdx].actions[actIdx].status = .failed
            messages[msgIdx].actions[actIdx].resultSummary = error.localizedDescription
            showBanner("Failed to apply change: \(error.localizedDescription)", kind: .error)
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
