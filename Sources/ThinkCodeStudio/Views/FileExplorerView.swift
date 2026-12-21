import SwiftUI

struct FileExplorerView: View {
    @ObservedObject var vm: WorkspaceViewModel
    @State private var expandedFolders: Set<URL> = []

    var body: some View {
        VStack(spacing: 0) {
            sidebarHeader
            Divider()

            if let root = vm.projectURL {
                searchBar
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(vm.filteredFileTree) { node in
                            FileTreeRowView(
                                node: node,
                                depth: 0,
                                vm: vm,
                                expandedFolders: $expandedFolders
                            )
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 6)
                }
                .contextMenu {
                    Button {
                        vm.pendingNewItem = .init(directory: root, isFolder: false)
                    } label: {
                        Label("New File…", systemImage: "doc.badge.plus")
                    }
                    Button {
                        vm.pendingNewItem = .init(directory: root, isFolder: true)
                    } label: {
                        Label("New Folder…", systemImage: "folder.badge.plus")
                    }
                    Divider()
                    Button {
                        vm.refreshFileTree()
                    } label: {
                        Label("Refresh Explorer", systemImage: "arrow.clockwise")
                    }
                }
                Divider()
                sidebarFooter(root: root)
            } else {
                emptyProjectState
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
        .onChange(of: vm.projectURL) { _, newURL in
            expandedFolders.removeAll()
            if let _ = newURL {
                // Expand top-level directories gently on open
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    for node in vm.fileTree where node.isDirectory {
                        expandedFolders.insert(node.url)
                    }
                }
            }
        }
    }

    private var sidebarHeader: some View {
        HStack(spacing: 6) {
            Text(vm.projectURL?.lastPathComponent.uppercased() ?? "EXPLORER")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            if let root = vm.projectURL {
                Button {
                    vm.pendingNewItem = .init(directory: root, isFolder: false)
                } label: {
                    Image(systemName: "doc.badge.plus")
                        .font(.system(size: 12))
                }
                .buttonStyle(.borderless)
                .help("New File")

                Button {
                    vm.pendingNewItem = .init(directory: root, isFolder: true)
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 12))
                }
                .buttonStyle(.borderless)
                .help("New Folder")

                Button {
                    vm.refreshFileTree()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5))
                }
                .buttonStyle(.borderless)
                .help("Refresh File Tree")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            TextField("Filter files…", text: $vm.fileSearchQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !vm.fileSearchQuery.isEmpty {
                Button {
                    vm.fileSearchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.45))
    }

    private func sidebarFooter(root: URL) -> some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(
                get: { vm.showHiddenFiles },
                set: { _ in vm.toggleHiddenFiles() }
            )) {
                Text("Hidden files")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)

            Spacer()

            Text("\(vm.flatFiles.count) files")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var emptyProjectState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "folder.badge.gearshape")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)

            Text("No Folder Open")
                .font(.system(size: 13.5, weight: .semibold))

            Text("Grant access to a local project folder to browse files, edit code, and run terminal commands.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)

            Button {
                vm.openFolderPicker()
            } label: {
                Label("Open Project Folder", systemImage: "folder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .padding(.horizontal, 20)

            if !vm.recentProjects.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("RECENT PROJECTS")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 20)
                        .padding(.top, 8)

                    ForEach(vm.recentProjects.prefix(4)) { project in
                        Button {
                            vm.openRecentProject(project)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(project.name)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(project.path)
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 16)
                    }
                }
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct FileTreeRowView: View {
    let node: FileNode
    let depth: Int
    @ObservedObject var vm: WorkspaceViewModel
    @Binding var expandedFolders: Set<URL>

    private var isExpanded: Bool {
        expandedFolders.contains(node.url) || !vm.fileSearchQuery.isEmpty
    }

    private var isSelected: Bool {
        vm.selectedFileURL == node.url
    }

    private var isAttached: Bool {
        let rel = node.relativePath(from: vm.projectURL)
        return vm.attachedFiles.contains(where: { $0.relativePath == rel })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Button {
                if node.isDirectory {
                    if expandedFolders.contains(node.url) {
                        expandedFolders.remove(node.url)
                    } else {
                        expandedFolders.insert(node.url)
                    }
                } else {
                    vm.openFile(node.url)
                }
            } label: {
                HStack(spacing: 5) {
                    if node.isDirectory {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .frame(width: 11)
                    } else {
                        Spacer().frame(width: 11)
                    }

                    Image(systemName: node.isDirectory && isExpanded ? "folder.fill" : node.systemIcon)
                        .font(.system(size: 12))
                        .foregroundStyle(iconColor)
                        .frame(width: 16)

                    Text(node.name)
                        .font(.system(size: 12.5))
                        .foregroundStyle(node.isHidden ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 4)

                    if isAttached {
                        Text("@")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                    }
                }
                .padding(.leading, CGFloat(depth * 13 + 4))
                .padding(.trailing, 6)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                if !node.isDirectory {
                    Button {
                        vm.openFile(node.url)
                    } label: {
                        Label("Open in Editor", systemImage: "doc.text")
                    }
                    Button {
                        vm.attachFile(from: node)
                    } label: {
                        Label("Attach to Chat (@\(node.name))", systemImage: "paperclip")
                    }
                    Divider()
                } else {
                    Button {
                        vm.pendingNewItem = .init(directory: node.url, isFolder: false)
                    } label: {
                        Label("New File Here…", systemImage: "doc.badge.plus")
                    }
                    Button {
                        vm.pendingNewItem = .init(directory: node.url, isFolder: true)
                    } label: {
                        Label("New Folder Here…", systemImage: "folder.badge.plus")
                    }
                    Divider()
                }

                Button {
                    vm.pendingRenameNode = node
                } label: {
                    Label("Rename…", systemImage: "pencil")
                }

                Button {
                    vm.revealInFinder(node.url)
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                }

                Divider()

                Button(role: .destructive) {
                    vm.pendingDeleteNode = node
                } label: {
                    Label("Move to Trash…", systemImage: "trash")
                }
            }

            if node.isDirectory, isExpanded, let children = node.children {
                ForEach(children) { child in
                    FileTreeRowView(
                        node: child,
                        depth: depth + 1,
                        vm: vm,
                        expandedFolders: $expandedFolders
                    )
                }
            }
        }
    }

    private var iconColor: Color {
        if node.isDirectory { return Color(nsColor: .systemBlue).opacity(0.85) }
        switch node.fileExtension {
        case "swift": return .orange
        case "py": return .yellow
        case "js", "jsx", "mjs", "cjs": return .yellow
        case "ts", "tsx": return .blue
        case "json", "yaml", "yml", "toml": return .mint
        case "md", "markdown": return .purple
        case "sh", "zsh", "bash": return .green
        default: return .secondary
        }
    }
}
