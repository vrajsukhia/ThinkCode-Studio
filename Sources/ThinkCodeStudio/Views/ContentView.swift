import SwiftUI

struct ContentView: View {
    @ObservedObject var vm: WorkspaceViewModel

    @State private var newItemName: String = ""
    @State private var renameText: String = ""
    @State private var terminalDragStartHeight: CGFloat?

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                mainWorkspacePanes
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if vm.isTerminalVisible {
                    terminalResizeHandle
                    TerminalDrawerView(vm: vm, terminal: vm.terminal)
                        .frame(height: vm.terminalHeight)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            if let banner = vm.statusBanner {
                statusToast(banner)
                    .padding(.bottom, vm.isTerminalVisible ? vm.terminalHeight + 14 : 14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: vm.isTerminalVisible)
        .animation(.easeInOut(duration: 0.16), value: vm.statusBanner)
        .toolbar {
            workspaceToolbar
        }
        .sheet(isPresented: $vm.showProviderSheet) {
            ProviderSettingsView(vm: vm)
        }
        .sheet(isPresented: $vm.showMemorySheet) {
            MemorySettingsView(vm: vm)
        }
        .sheet(item: $vm.pendingNewItem) { target in
            newItemSheet(target: target)
        }
        .sheet(item: $vm.pendingRenameNode) { node in
            renameSheet(node: node)
        }
        .alert(
            "Move \"\(vm.pendingDeleteNode?.name ?? "")\" to Trash?",
            isPresented: Binding(
                get: { vm.pendingDeleteNode != nil },
                set: { if !$0 { vm.pendingDeleteNode = nil } }
            )
        ) {
            Button("Move to Trash", role: .destructive) {
                if let node = vm.pendingDeleteNode {
                    vm.deleteNode(node)
                }
                vm.pendingDeleteNode = nil
            }
            Button("Cancel", role: .cancel) {
                vm.pendingDeleteNode = nil
            }
        } message: {
            Text("This item will be moved to the macOS Trash and can be restored from Finder if needed.")
        }
    }

    private var mainWorkspacePanes: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { vm.isSidebarVisible ? .all : .detailOnly },
            set: { vm.isSidebarVisible = ($0 != .detailOnly) }
        )) {
            FileExplorerView(vm: vm)
                .navigationSplitViewColumnWidth(min: 200, ideal: 245, max: 360)
        } detail: {
            HSplitView {
                ChatStreamView(vm: vm)
                    .frame(minWidth: 360, idealWidth: 500, maxWidth: .infinity, maxHeight: .infinity)

                if vm.isEditorVisible {
                    CodeEditorView(vm: vm)
                        .frame(minWidth: 340, idealWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private var terminalResizeHandle: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor).opacity(0.6))
            .frame(height: 5)
            .overlay(
                Capsule()
                    .fill(Color.primary.opacity(0.22))
                    .frame(width: 36, height: 2.5)
            )
            .onHover { hovering in
                if hovering {
                    NSCursor.resizeUpDown.push()
                } else {
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if terminalDragStartHeight == nil {
                            terminalDragStartHeight = vm.terminalHeight
                        }
                        let base = terminalDragStartHeight ?? vm.terminalHeight
                        let next = base - value.translation.height
                        vm.terminalHeight = max(130, min(520, next))
                    }
                    .onEnded { _ in
                        terminalDragStartHeight = nil
                    }
            )
    }

    @ToolbarContentBuilder
    private var workspaceToolbar: some ToolbarContent {
        // Folder Picker + Permission Badge
        ToolbarItem(placement: .navigation) {
            Button {
                vm.openFolderPicker()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: vm.projectURL == nil ? "folder.badge.plus" : "folder.fill")
                        .foregroundStyle(vm.projectURL == nil ? Color.accentColor : Color.primary)
                    Text(vm.projectURL?.lastPathComponent ?? "Open Project Folder")
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    if vm.hasProjectPermission {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.green)
                            .help("Read/Write access granted via macOS bookmark")
                    }
                }
                .padding(.horizontal, 4)
            }
            .help("Open Project Folder (⌘O)")
        }

        // Mode Switcher Segmented Control + Thinking Effort Pill
        ToolbarItem(placement: .principal) {
            HStack(spacing: 8) {
                Picker("Mode", selection: $vm.mode) {
                    ForEach(WorkspaceMode.allCases) { mode in
                        Label(mode.shortTitle, systemImage: mode.icon)
                            .tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 170)
                .help(vm.mode.description)

                Picker("Effort", selection: $vm.thinkingEffort) {
                    ForEach(ThinkingEffort.allCases) { effort in
                        Text(effort.shortTitle).tag(effort)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 128)
                .controlSize(.small)
                .help("Thinking effort: \(vm.thinkingEffort.description)")
            }
        }

        // Git Branch Badge + Undo Last AI Edit
        ToolbarItemGroup(placement: .primaryAction) {
            if vm.canUndoLastAIChange {
                Button {
                    vm.undoLastAIChange()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward.circle.fill")
                            .foregroundStyle(Color.orange)
                        Text("Undo")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.orange.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .help("Undo Last AI Edit (\(vm.lastCheckpointSummary ?? ""))")
            }

            if vm.gitStatus.isGitRepo {
                Button {
                    vm.showGitPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(vm.gitStatus.changedCount > 0 ? Color.accentColor : Color.secondary)
                        Text(vm.gitStatus.branch)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .lineLimit(1)
                        if vm.gitStatus.changedCount > 0 {
                            Text("\(vm.gitStatus.changedCount)")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 0.5)
                                .background(Capsule().fill(Color.accentColor))
                        }
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $vm.showGitPopover, arrowEdge: .bottom) {
                    GitPopoverView(vm: vm)
                }
                .help("Git Branch, AI Commit Message & Push to GitHub")
            }
        }

        // Live Context Token & Model RAM Pill + Clean Context Button
        ToolbarItemGroup(placement: .primaryAction) {
            HStack(spacing: 5) {
                Circle()
                    .fill(vm.telemetryTintColor)
                    .frame(width: 6, height: 6)
                Text("\(vm.formattedContextTokens) · \(vm.modelRAMUsageText)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(vm.telemetryTintColor)
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(vm.telemetryTintColor.opacity(0.11)))
            .help("Active prompt context size (estimated from characters ÷ 4) and live mlx_lm.server RSS RAM usage. Green <10k · Amber 10k–16k · Red >16k.")

            Button {
                Task { await vm.summarizeAndCleanContext() }
            } label: {
                if vm.isCleaningContext {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "sparkles")
                        .foregroundStyle(vm.estimatedContextTokens >= 10_000 ? vm.telemetryTintColor : Color.secondary)
                }
            }
            .disabled(vm.isCleaningContext)
            .help("Summarize & Clean Context (save checkpoint to session_summaries.md, purge raw tool outputs & older turns)")
        }

        // Model Switcher Dropdown
        ToolbarItem(placement: .primaryAction) {
            Menu {
                ForEach(vm.providers) { provider in
                    Section {
                        ForEach(provider.models, id: \.self) { model in
                            Button {
                                vm.selectProvider(provider, model: model)
                            } label: {
                                HStack {
                                    Text(model)
                                    if provider.id == vm.selectedProviderID && provider.selectedModel == model {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } header: {
                        Text("\(provider.name)\(provider.isOfflineLocal ? " (Offline)" : "")")
                    }
                }
                Divider()
                Button {
                    vm.showProviderSheet = true
                } label: {
                    Label("+ Add / Manage Providers…", systemImage: "slider.horizontal.3")
                }
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(vm.selectedProvider.isOfflineLocal ? Color.green : Color.accentColor)
                        .frame(width: 7, height: 7)
                    Text(vm.selectedProvider.selectedModel)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
            }
            .help("Switch AI Provider & Model (\(vm.selectedProvider.baseURL))")
        }

        // Pane Toggles
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                vm.clearChat()
            } label: {
                Image(systemName: "plus.message")
                    .foregroundStyle(.secondary)
            }
            .help("New Chat (⌘⇧N)")

            Button {
                vm.showChatHistoryPopover.toggle()
            } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(vm.showChatHistoryPopover ? Color.accentColor : Color.secondary)
            }
            .popover(isPresented: $vm.showChatHistoryPopover, arrowEdge: .bottom) {
                ChatHistoryPopoverView(vm: vm)
            }
            .help("Chat History (⌘H)")

            Button {
                vm.copyFullChatToClipboard()
            } label: {
                Image(systemName: "doc.on.clipboard")
                    .foregroundStyle(.secondary)
            }
            .help("Copy Full Chat")

            Button {
                vm.showMemorySheet = true
            } label: {
                Image(systemName: "brain.head.profile")
                    .foregroundStyle(vm.showMemorySheet ? Color.purple : Color.secondary)
            }
            .help("Memory & Rules (⌘M)")

            Button {
                vm.isSidebarVisible.toggle()
            } label: {
                Image(systemName: "sidebar.left")
                    .foregroundStyle(vm.isSidebarVisible ? Color.accentColor : Color.secondary)
            }
            .help("Toggle File Explorer")

            Button {
                vm.isEditorVisible.toggle()
            } label: {
                Image(systemName: "sidebar.right")
                    .foregroundStyle(vm.isEditorVisible ? Color.accentColor : Color.secondary)
            }
            .help("Toggle Code Editor & Diff Viewer")

            Button {
                vm.toggleTerminal()
            } label: {
                Image(systemName: "apple.terminal")
                    .foregroundStyle(vm.isTerminalVisible ? Color.accentColor : Color.secondary)
            }
            .help("Toggle Integrated Terminal (⌘J)")
        }
    }

    private func statusToast(_ banner: WorkspaceViewModel.StatusBanner) -> some View {
        let icon: String
        let color: Color
        switch banner.kind {
        case .info: (icon, color) = ("info.circle.fill", .accentColor)
        case .success: (icon, color) = ("checkmark.circle.fill", .green)
        case .warning: (icon, color) = ("exclamationmark.triangle.fill", .orange)
        case .error: (icon, color) = ("xmark.octagon.fill", .red)
        }
        return HStack(spacing: 7) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(banner.message)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.1), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.16), radius: 10, y: 3)
        .allowsHitTesting(false)
    }

    private func newItemSheet(target: WorkspaceViewModel.FileDialogTarget) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(target.isFolder ? "Create New Folder" : "Create New File")
                .font(.system(size: 14, weight: .semibold))
            Text("Inside \(target.directory.lastPathComponent)")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            TextField(target.isFolder ? "folder-name" : "filename.swift", text: $newItemName)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    vm.createItem(named: newItemName, in: target.directory, isFolder: target.isFolder)
                    newItemName = ""
                    vm.pendingNewItem = nil
                }
            HStack {
                Spacer()
                Button("Cancel") {
                    newItemName = ""
                    vm.pendingNewItem = nil
                }
                .keyboardShortcut(.cancelAction)
                Button("Create") {
                    vm.createItem(named: newItemName, in: target.directory, isFolder: target.isFolder)
                    newItemName = ""
                    vm.pendingNewItem = nil
                }
                .buttonStyle(.borderedProminent)
                .disabled(newItemName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 340)
        .onAppear { newItemName = "" }
    }

    private func renameSheet(node: FileNode) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename \"\(node.name)\"")
                .font(.system(size: 14, weight: .semibold))
            TextField("New name", text: $renameText)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    vm.renameNode(node, to: renameText)
                    vm.pendingRenameNode = nil
                }
            HStack {
                Spacer()
                Button("Cancel") {
                    vm.pendingRenameNode = nil
                }
                .keyboardShortcut(.cancelAction)
                Button("Rename") {
                    vm.renameNode(node, to: renameText)
                    vm.pendingRenameNode = nil
                }
                .buttonStyle(.borderedProminent)
                .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 340)
        .onAppear { renameText = node.name }
    }
}
