import SwiftUI

struct ChatHistoryPopoverView: View {
    @ObservedObject var vm: WorkspaceViewModel
    @State private var searchQuery: String = ""
    @State private var hoveredID: UUID?
    @State private var expandedSummaryIDs: Set<UUID> = []

    private var filteredSessions: [ChatSessionSummary] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return vm.savedChatSessions }
        return vm.savedChatSessions.filter { session in
            session.title.lowercased().contains(q)
                || (session.projectName?.lowercased().contains(q) ?? false)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            searchBar
            Divider()

            if filteredSessions.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(ChatSessionSummary.DateBucket.allCases) { bucket in
                            let items = filteredSessions.filter { $0.dateBucket == bucket }
                            if !items.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(bucket.rawValue.uppercased())
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                        .padding(.horizontal, 8)
                                        .padding(.top, 2)

                                    ForEach(items) { session in
                                        sessionRow(session)
                                    }
                                }
                            }
                        }
                    }
                    .padding(8)
                }
            }
        }
        .frame(width: 345, height: 430)
        .onAppear {
            vm.refreshSavedChatSessions()
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text("Chat History")
                .font(.system(size: 13, weight: .semibold))
            Text("\(vm.savedChatSessions.count)")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.primary.opacity(0.07)))

            Spacer()

            Button {
                vm.clearChat()
                vm.showChatHistoryPopover = false
            } label: {
                Label("New Chat", systemImage: "plus")
                    .font(.system(size: 11, weight: .medium))
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            TextField("Search conversations…", text: $searchQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.45))
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
            Text(searchQuery.isEmpty ? "No Saved Chats Yet" : "No Matching Chats")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(searchQuery.isEmpty
                 ? "Your conversations auto-save to ~/.thinkcodestudio/chats/ after every message turn."
                 : "Try a different title or project name.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sessionRow(_ session: ChatSessionSummary) -> some View {
        let isActive = session.id == vm.currentSessionID
        let isHovered = hoveredID == session.id
        let isExpanded = expandedSummaryIDs.contains(session.id)

        return VStack(alignment: .leading, spacing: 4) {
            Button {
                vm.restoreChatSession(id: session.id)
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    Circle()
                        .fill(isActive ? Color.accentColor : Color.clear)
                        .frame(width: 6, height: 6)
                        .padding(.top, 5)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(session.title)
                            .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            if let project = session.projectName, !project.isEmpty {
                                Text(project)
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                                    .lineLimit(1)
                            }
                            Text("\(session.messageCount) msg\(session.messageCount == 1 ? "" : "s")")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text(session.relativeTime)
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Spacer(minLength: 4)

                    if session.hasSummaries {
                        Button {
                            if isExpanded {
                                expandedSummaryIDs.remove(session.id)
                            } else {
                                expandedSummaryIDs.insert(session.id)
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "text.alignleft")
                                    .font(.system(size: 9, weight: .semibold))
                                Text("Summary")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 8, weight: .bold))
                            }
                            .foregroundStyle(Color.purple)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.purple.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                        .help("Show Chat Summary")
                    }

                    if isHovered {
                        Button(role: .destructive) {
                            vm.deleteChatSession(id: session.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("Delete Conversation")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded && session.hasSummaries {
                VStack(alignment: .leading, spacing: 6) {
                    if let overall = session.chatSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !overall.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("CHAT SUMMARY (EARLIER STEPS)")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Color.purple)
                            Text(overall)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }

                    if let list = session.sessionSummaries?.filter({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }), !list.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("CHAT SUMMARY")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(Color.accentColor)
                            ForEach(Array(list.enumerated()), id: \.offset) { idx, entry in
                                Text(entry.trimmingCharacters(in: .whitespacesAndNewlines))
                                    .font(.system(size: 10))
                                    .foregroundStyle(idx == list.count - 1 ? .primary : .secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
                .padding(.leading, 14)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(isActive ? Color.accentColor.opacity(0.13) : (isHovered ? Color.primary.opacity(0.05) : Color.clear))
        )
        .onHover { hovering in
            hoveredID = hovering ? session.id : (hoveredID == session.id ? nil : hoveredID)
        }
    }
}
