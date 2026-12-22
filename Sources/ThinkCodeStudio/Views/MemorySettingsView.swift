import SwiftUI

struct MemorySettingsView: View {
    @ObservedObject var vm: WorkspaceViewModel
    @Environment(\.dismiss) private var dismiss

    enum Tab: String, CaseIterable, Identifiable {
        case rules = "My Profile & Rules"
        case history = "Chat Summary"
        var id: String { rawValue }
    }

    @State private var selectedTab: Tab = .rules
    @State private var draftRules: String = ""
    @State private var editingEntryID: UUID?
    @State private var editTopic: String = ""
    @State private var editBullets: String = ""
    @State private var statusMessage: String?
    @State private var statusIsError: Bool = false

    private var isRulesDirty: Bool {
        draftRules != vm.userRulesText
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            Picker("", selection: $selectedTab) {
                ForEach(Tab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if selectedTab == .rules {
                rulesTab
            } else {
                historyTab
            }

            Divider()
            footer
        }
        .frame(width: 740, height: 540)
        .onAppear {
            vm.reloadMemoryFromDisk()
            draftRules = vm.userRulesText
        }
    }

    private var header: some View {
        HStack {
            HStack(spacing: 10) {
                Image(systemName: "brain.head.profile")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.purple)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Memory & Rules")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Two-tier persistent memory injected into every turn from ~/.thinkcodestudio/")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button {
                vm.revealMemoryFolderInFinder()
            } label: {
                Label("Open Folder", systemImage: "folder")
                    .font(.system(size: 11.5))
            }
            .controlSize(.small)

            Button("Done") {
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(16)
    }

    // MARK: - Tab 1: My Profile & Rules
    private var rulesTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("user_rules.md", systemImage: "doc.text")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                if isRulesDirty {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 7, height: 7)
                    Text("Unsaved changes")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.orange)
                }
                Spacer()
                Button("Reset Template") {
                    draftRules = MemoryService.defaultUserRulesTemplate
                    showStatus("Loaded starter template — click Save to apply.", isError: false)
                }
                .controlSize(.small)
            }

            TextEditor(text: $draftRules)
                .font(.system(size: 12.5, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )

            HStack {
                Text("Injected at the top of the system prompt under [USER PROFILE & STRICT RULES].")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button {
                    vm.saveUserRules(draftRules)
                    showStatus("Saved user_rules.md", isError: false)
                } label: {
                    Label("Save Rules", systemImage: "checkmark.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!isRulesDirty)
            }
        }
        .padding(16)
    }

    // MARK: - Tab 2: Session History Log
    private var historyTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("chat_summaries.md", systemImage: "clock.arrow.circlepath")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)

                Text("\(vm.sessionSummaries.count) active (up to 5 project + 2 global injected)")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)

                if vm.archivedSummaryCount > 0 {
                    Text("· \(vm.archivedSummaryCount) archived")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                Button {
                    Task {
                        let result = await vm.syncSessionSummary(timeoutInterval: 30)
                        showStatus(result.message, isError: !result.success)
                    }
                } label: {
                    HStack(spacing: 5) {
                        if vm.isSummarizingSession {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "sparkles")
                        }
                        Text(vm.isSummarizingSession ? "Summarizing…" : "Summarize Current Chat Now")
                    }
                    .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .controlSize(.small)
                .disabled(vm.isSummarizingSession)
            }

            if vm.sessionSummaries.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "tray")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("No chat summaries yet")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("Every AI response appends a compact inline 1. 2. 3... Chat Summary automatically with zero extra LLM calls.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    let prioritized = MemoryService.shared.prioritizedEntries(
                        from: vm.sessionSummaries,
                        currentProjectName: vm.projectURL?.lastPathComponent,
                        projectLimit: 5,
                        globalLimit: 2
                    )
                    let projectIDs = Set(prioritized.projectMatched.map(\.id))
                    let globalIDs = Set(prioritized.globalRecent.map(\.id))
                    LazyVStack(spacing: 10) {
                        ForEach(vm.sessionSummaries) { entry in
                            let badge: String? = projectIDs.contains(entry.id)
                                ? "PROJECT"
                                : (globalIDs.contains(entry.id) ? "GLOBAL" : nil)
                            summaryCard(entry: entry, activeBadge: badge)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(16)
    }

    private func summaryCard(entry: SessionSummaryEntry, activeBadge: String?) -> some View {
        let isInjected = activeBadge != nil
        return VStack(alignment: .leading, spacing: 8) {
            if editingEntryID == entry.id {
                TextField("Project / Topic", text: $editTopic)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, weight: .semibold))

                TextEditor(text: $editBullets)
                    .font(.system(size: 12, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 82, maxHeight: 140)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12), lineWidth: 1))

                HStack {
                    Spacer()
                    Button("Cancel") {
                        editingEntryID = nil
                    }
                    .controlSize(.small)
                    Button("Save Changes") {
                        var updated = entry
                        updated.topic = editTopic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? entry.topic : editTopic
                        updated.bullets = editBullets
                        vm.updateSessionSummary(updated)
                        editingEntryID = nil
                        showStatus("Updated summary entry.", isError: false)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            } else {
                HStack(spacing: 7) {
                    Text(entry.displayTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)

                    if let shortID = entry.shortChatID {
                        Text("#\(shortID)")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                            .help("Chat ID: \(entry.chatID ?? shortID)")
                    }

                    if entry.chatTitle != nil && !entry.topic.isEmpty {
                        Text(entry.topic)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.accentColor.opacity(0.11)))
                            .lineLimit(1)
                    }

                    if let badge = activeBadge {
                        Text(badge)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(badge == "PROJECT" ? Color.green : Color.purple)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill((badge == "PROJECT" ? Color.green : Color.purple).opacity(0.14)))
                    }

                    Spacer()

                    Text(entry.timestamp)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)

                    Button {
                        editTopic = entry.topic
                        editBullets = entry.bullets
                        editingEntryID = entry.id
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .help("Edit Summary")

                    Button(role: .destructive) {
                        vm.deleteSessionSummary(id: entry.id)
                        showStatus("Deleted summary entry.", isError: false)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .help("Delete Summary")
                }

                Text(entry.bullets)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(isInjected ? (activeBadge == "PROJECT" ? Color.green.opacity(0.28) : Color.purple.opacity(0.24)) : Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var footer: some View {
        HStack {
            if let statusMessage {
                Image(systemName: statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(statusIsError ? Color.orange : Color.green)
                    .font(.system(size: 11.5))
                Text(statusMessage)
                    .font(.system(size: 11.5))
                    .foregroundStyle(statusIsError ? Color.orange : .secondary)
            } else {
                Text("Keeps latest 10 summaries active; older entries archive to chat_summaries_archive.md.")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private func showStatus(_ message: String, isError: Bool) {
        statusMessage = message
        statusIsError = isError
    }
}
