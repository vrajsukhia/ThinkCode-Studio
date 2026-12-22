import AppKit
import SwiftUI

struct ChatStreamView: View {
    @ObservedObject var vm: WorkspaceViewModel
    @State private var isComposerFocused = false
    @State private var composerHeight: CGFloat = 36
    @State private var isScrolledUp = false
    @State private var scrollToBottomTrigger = 0

    @Environment(\.colorScheme) private var colorScheme

    private var activeActionCards: [ProposedAction] {
        vm.messages.flatMap { msg in
            msg.actions.filter { $0.status == .pending || $0.status == .running }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            chatHeader
            Divider()

            ZStack(alignment: .bottomTrailing) {
                ChatTranscriptRepresentable(
                    messages: vm.messages,
                    isDark: colorScheme == .dark,
                    isGenerating: vm.isGenerating,
                    scrollToBottomTrigger: scrollToBottomTrigger,
                    onScrolledAwayFromBottom: { scrolledUp in
                        isScrolledUp = scrolledUp
                    },
                    onToggleThinking: { msgID in
                        vm.toggleThinkingExpanded(messageID: msgID)
                    },
                    onToggleTool: { msgID, actID in
                        vm.toggleToolActivityExpanded(messageID: msgID, activityID: actID)
                    },
                    onCopyText: { label, _ in
                        vm.showBanner(label, kind: .success, autoDismiss: 1.4)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if isScrolledUp {
                    Button {
                        scrollToBottomTrigger += 1
                        isScrolledUp = false
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 10, weight: .bold))
                            Text("Latest")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.95))
                                .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                        )
                        .overlay(
                            Capsule()
                                .stroke(Color.primary.opacity(0.14), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 16)
                    .padding(.bottom, 12)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(.easeInOut(duration: 0.16), value: isScrolledUp)

            if !activeActionCards.isEmpty {
                Divider()
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(activeActionCards) { action in
                            ActionPermissionCard(action: action, vm: vm)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .frame(maxHeight: 220)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
            }

            Divider()

            if vm.showMentionPopover && !vm.mentionCandidates.isEmpty {
                mentionAutocompleteBar
                Divider()
            }

            composerArea
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var chatHeader: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: vm.mode.icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(vm.mode.title)
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(vm.mode == .think ? Color.purple : Color.accentColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule().fill((vm.mode == .think ? Color.purple : Color.accentColor).opacity(0.12))
            )

            Text(vm.mode == .think ? "Read-only planning" : "Diffs & commands require approval")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer()

            if vm.selectedProvider.isOfflineLocal {
                HStack(spacing: 4) {
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                    Text("Offline")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.trailing, 4)
            }

            Button {
                vm.clearChat()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 12))
            }
            .buttonStyle(.borderless)
            .help("New Conversation")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var mentionAutocompleteBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Image(systemName: "at")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)

                ForEach(vm.mentionCandidates) { file in
                    Button {
                        vm.insertMention(for: file)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: file.systemIcon)
                                .font(.system(size: 10))
                            Text(file.name)
                                .font(.system(size: 11, weight: .medium))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var composerArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !vm.attachedFiles.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(vm.attachedFiles) { file in
                            HStack(spacing: 5) {
                                Image(systemName: "doc.text.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(Color.accentColor)
                                Text("@\(file.fileName)")
                                    .font(.system(size: 11, weight: .medium))
                                Text("(\(file.lineCount)L)")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                                Button {
                                    vm.removeAttachedFile(file)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                        }
                    }
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    if vm.flatFiles.isEmpty {
                        Text("Open a project folder to attach files")
                    } else {
                        if let active = vm.activeDocument {
                            Button {
                                vm.attachFile(at: active.url)
                            } label: {
                                Label("Current File: \(active.fileName)", systemImage: "doc.text")
                            }
                            Divider()
                        }
                        ForEach(vm.flatFiles.prefix(25)) { node in
                            Button {
                                vm.attachFile(from: node)
                            } label: {
                                Label(node.relativePath(from: vm.projectURL), systemImage: node.systemIcon)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 19))
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 24)
                .help("Attach file context (@filename)")
                .padding(.bottom, 6)

                ZStack(alignment: .topLeading) {
                    if vm.draftPrompt.isEmpty {
                        Text(vm.mode == .think
                             ? "Ask to plan, architect, or debug… (Return to send, Shift+Return newline)"
                             : "Describe a change, feature, or command… (Return to send, Shift+Return newline)")
                            .font(.system(size: 13))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }

                    ChatComposerRepresentable(
                        text: $vm.draftPrompt,
                        measuredHeight: $composerHeight,
                        onTextChanged: { val in
                            vm.handleDraftChanged(val)
                        },
                        onSubmit: {
                            if !vm.isGenerating && !vm.draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                vm.sendUserMessage()
                            }
                        }
                    )
                    .frame(height: max(34, min(120, composerHeight)))
                }

                if vm.isGenerating {
                    Button {
                        vm.stopGeneration()
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(Color.red)
                    }
                    .buttonStyle(.borderless)
                    .help("Stop Generating")
                    .padding(.bottom, 4)
                } else {
                    Button {
                        vm.sendUserMessage()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(
                                vm.draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? Color.secondary.opacity(0.45)
                                    : Color.accentColor
                            )
                    }
                    .buttonStyle(.borderless)
                    .disabled(vm.draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Send Message (Return · Shift+Return for new line)")
                    .padding(.bottom, 4)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.primary.opacity(0.12), lineWidth: 1)
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
    }
}

private enum ChatDisplayGroup: Identifiable {
    case user(ChatMessage)
    case standaloneFeedback(ChatMessage)
    case assistantTurn(UnifiedAssistantTurn)

    var id: UUID {
        switch self {
        case .user(let msg), .standaloneFeedback(let msg):
            return msg.id
        case .assistantTurn(let turn):
            return turn.id
        }
    }
}

private struct UnifiedAssistantTurn: Identifiable {
    let steps: [ChatMessage]
    let commandFeedbacks: [ChatMessage]

    var id: UUID {
        steps.first?.id ?? UUID()
    }

    var primaryMessage: ChatMessage {
        steps.last ?? steps[0]
    }

    var isStreaming: Bool {
        steps.contains(where: \.isStreaming)
    }

    var isCurrentlyThinking: Bool {
        steps.contains(where: \.isCurrentlyThinking)
    }

    var modelLabel: String {
        steps.last?.modelLabel ?? steps.first?.modelLabel ?? "Assistant"
    }

    var modeUsed: WorkspaceMode? {
        steps.last?.modeUsed ?? steps.first?.modeUsed
    }

    var combinedThinkingContent: String {
        steps
            .map { $0.thinkingContent.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n---\n\n")
    }

    var totalThinkingDuration: TimeInterval? {
        let durations = steps.compactMap(\.thinkingDuration)
        guard !durations.isEmpty else { return nil }
        return durations.reduce(0, +)
    }

    var formattedThinkingDuration: String? {
        guard let d = totalThinkingDuration else { return nil }
        if d < 60 { return String(format: "%.1fs", d) }
        return "\(Int(d) / 60)m \(Int(d) % 60)s"
    }

    var thinkingToggleTargetID: UUID {
        steps.last(where: { !$0.thinkingContent.isEmpty || $0.isCurrentlyThinking })?.id ?? primaryMessage.id
    }

    var isThinkingExpanded: Bool {
        steps.contains(where: \.isThinkingExpanded) && !combinedThinkingContent.isEmpty
            || isCurrentlyThinking
    }

    var toolItems: [(messageID: UUID, activity: ToolActivity)] {
        steps.flatMap { step in
            step.toolActivities.map { (messageID: step.id, activity: $0) }
        }
    }

    var allActions: [ProposedAction] {
        steps.flatMap(\.actions)
    }

    var combinedContent: String {
        steps
            .map { $0.content.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    var lastErrorMessage: String? {
        steps.compactMap(\.errorMessage).last
    }
}

private struct CommandFeedbackPill: View {
    let message: ChatMessage

    var body: some View {
        let isFailure = message.content.contains("exit_code=") && !message.content.contains("exit_code=0")
        let isStopped = message.content.contains("[COMMAND STOPPED BY USER]")
        let isSkipped = message.content.contains("[COMMAND SKIPPED BY USER]")
        let label: String = {
            if isSkipped { return "Skipped command → continued" }
            if isStopped { return "Stopped command (Ctrl+C)" }
            if isFailure { return "Command failed → AI analyzing & fixing" }
            return "Command succeeded (exit 0)"
        }()
        let color: Color = isSkipped ? .secondary : (isStopped ? .yellow : (isFailure ? .orange : .green))
        let icon: String = isSkipped ? "forward.end.fill" : (isStopped ? "stop.circle.fill" : (isFailure ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"))

        return HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(color)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4.5)
        .background(RoundedRectangle(cornerRadius: 8).fill(color.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(color.opacity(0.22), lineWidth: 1))
    }
}

private struct UserMessageRow: View {
    let message: ChatMessage

    var body: some View {
        HStack {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: 6) {
                if !message.attachedFiles.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(message.attachedFiles) { file in
                            Label("@\(file.fileName)", systemImage: "doc.text")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.primary.opacity(0.06)))
                        }
                    }
                }

                Text(message.content)
                    .font(.system(size: 13))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .foregroundStyle(.white)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.accentColor)
                    )
            }
        }
    }
}

private struct UnifiedAssistantCard: View {
    let turn: UnifiedAssistantTurn
    @ObservedObject var vm: WorkspaceViewModel
    @State private var copiedResponse = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(turn.modeUsed == .think ? Color.purple : Color.accentColor)
                Text(turn.modelLabel)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                if turn.isStreaming && !turn.isCurrentlyThinking {
                    ProgressView()
                        .controlSize(.mini)
                }

                Spacer()

                if let mode = turn.modeUsed {
                    Text(mode.shortTitle.uppercased())
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(mode == .think ? Color.purple : Color.accentColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill((mode == .think ? Color.purple : Color.accentColor).opacity(0.12)))
                }
            }

            if !turn.combinedThinkingContent.isEmpty || turn.isCurrentlyThinking {
                UnifiedThinkingLogicCard(
                    thinkingText: turn.combinedThinkingContent,
                    isCurrentlyThinking: turn.isCurrentlyThinking,
                    isExpanded: turn.isThinkingExpanded,
                    formattedDuration: turn.formattedThinkingDuration
                ) {
                    vm.toggleThinkingExpanded(messageID: turn.thinkingToggleTargetID)
                }
            }

            if !turn.toolItems.isEmpty || !turn.commandFeedbacks.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(turn.toolItems, id: \.activity.id) { item in
                        ToolActivityPillView(activity: item.activity) {
                            vm.toggleToolActivityExpanded(messageID: item.messageID, activityID: item.activity.id)
                        }
                    }
                    ForEach(turn.commandFeedbacks) { fb in
                        CommandFeedbackPill(message: fb)
                    }
                }
            }

            if !turn.combinedContent.isEmpty {
                MarkdownMessageView(text: turn.combinedContent)
            } else if turn.isStreaming && !turn.isCurrentlyThinking && turn.lastErrorMessage == nil {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Generating response…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            if !turn.allActions.isEmpty {
                VStack(spacing: 8) {
                    ForEach(turn.allActions) { action in
                        ActionPermissionCard(action: action, vm: vm)
                    }
                }
                .padding(.top, 2)
            }

            if let error = turn.lastErrorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Connection / Model Error")
                            .font(.system(size: 12, weight: .semibold))
                        Text(error)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer()
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.orange.opacity(0.10)))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.orange.opacity(0.30), lineWidth: 1))
            }

            if !turn.combinedContent.isEmpty && !turn.isStreaming {
                HStack(spacing: 10) {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(turn.combinedContent, forType: .string)
                        copiedResponse = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copiedResponse = false
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: copiedResponse ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10.5))
                            Text(copiedResponse ? "Copied" : "Copy")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(copiedResponse ? Color.green : Color.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.04)))
                    }
                    .buttonStyle(.plain)
                    .help("Copy full response")

                    if turn.steps.count > 1 {
                        Text("\(turn.steps.count) steps combined")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }

                    Spacer()
                }
                .padding(.top, 2)
            }

            Divider()
                .opacity(0.4)
                .padding(.top, 6)
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct UnifiedThinkingLogicCard: View {
    let thinkingText: String
    let isCurrentlyThinking: Bool
    let isExpanded: Bool
    let formattedDuration: String?
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: 7) {
                    if isCurrentlyThinking {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "brain.head.profile")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.purple)
                    }

                    Text(headerTitle)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isCurrentlyThinking ? Color.purple : .secondary)

                    Spacer()

                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider().opacity(0.6)
                ScrollView {
                    Text(thinkingText.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(10)
                }
                .frame(maxHeight: 220)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.purple.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(Color.purple.opacity(0.22), lineWidth: 1)
        )
    }

    private var headerTitle: String {
        if isCurrentlyThinking {
            if let elapsed = formattedDuration {
                return "Thinking logic… \(elapsed)"
            }
            return "Thinking logic…"
        }
        if let duration = formattedDuration {
            return "Thought for \(duration)"
        }
        return "Thinking logic"
    }
}

// MARK: - Native Chat Composer (Return to Send, Shift+Return for New Line)

private final class ChatComposerTextView: NSTextView {
    var onSubmit: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isReturn {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.shift) {
                insertNewline(nil)
                return
            }
            if !flags.contains(.control) && !flags.contains(.option) && !flags.contains(.command) {
                // Respect active IME marked text composition (e.g. Japanese/Chinese input)
                if hasMarkedText() {
                    super.keyDown(with: event)
                    return
                }
                onSubmit?()
                return
            }
        }
        super.keyDown(with: event)
    }
}

private struct ChatComposerRepresentable: NSViewRepresentable {
    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    let onTextChanged: (String) -> Void
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textView = ChatComposerTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.onSubmit = onSubmit
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = NSFont.systemFont(ofSize: 13)
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 2, height: 7)
        textView.string = text

        scrollView.documentView = textView
        context.coordinator.textView = textView

        DispatchQueue.main.async {
            context.coordinator.recalculateHeight()
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }
        textView.onSubmit = onSubmit
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor

        if textView.string != text {
            context.coordinator.isUpdatingProgrammatically = true
            textView.string = text
            let end = (text as NSString).length
            textView.setSelectedRange(NSRange(location: end, length: 0))
            context.coordinator.isUpdatingProgrammatically = false
            context.coordinator.recalculateHeight()
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChatComposerRepresentable
        weak var textView: ChatComposerTextView?
        var isUpdatingProgrammatically = false

        init(_ parent: ChatComposerRepresentable) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard !isUpdatingProgrammatically, let textView else { return }
            let val = textView.string
            parent.text = val
            parent.onTextChanged(val)
            recalculateHeight()
        }

        func recalculateHeight() {
            guard let textView,
                  let layoutManager = textView.layoutManager,
                  let textContainer = textView.textContainer else { return }
            layoutManager.ensureLayout(for: textContainer)
            let used = layoutManager.usedRect(for: textContainer)
            let target = max(34, min(120, ceil(used.height + textView.textContainerInset.height * 2 + 2)))
            if abs(parent.measuredHeight - target) > 0.5 {
                DispatchQueue.main.async {
                    self.parent.measuredHeight = target
                }
            }
        }
    }
}

private struct ToolActivityPillView: View {
    let activity: ToolActivity
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: 6) {
                    if activity.isRunning {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: activity.failed ? "exclamationmark.circle" : activity.iconName)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(activity.failed ? Color.orange : Color.secondary)
                    }

                    Text(activity.pillLabel)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(activity.failed ? Color.orange : .secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let ms = activity.durationMs, !activity.isRunning {
                        Text("\(ms)ms")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }

                    if !activity.detailOutput.isEmpty {
                        Image(systemName: activity.isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if activity.isExpanded && !activity.detailOutput.isEmpty {
                Divider().opacity(0.5)
                ScrollView {
                    Text(activity.detailOutput)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(8)
                }
                .frame(maxHeight: 180)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: activity.isExpanded ? 8 : 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: activity.isExpanded ? 8 : 10, style: .continuous)
                .stroke(activity.failed ? Color.orange.opacity(0.35) : Color.primary.opacity(0.09), lineWidth: 1)
        )
    }
}

private struct ActionPermissionCard: View {
    let action: ProposedAction
    @ObservedObject var vm: WorkspaceViewModel

    var body: some View {
        switch action.kind {
        case .readFile:
            readFileCard
        case .editFile, .createFile:
            fileChangeCard
        case .runCommand:
            commandCard
        }
    }

    private var readFileCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "eye.fill")
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(action.path ?? "Project File")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    Text(action.explanation ?? "AI wants to read this file for context.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if action.status != .pending {
                    actionStatusBadge(action.status, summary: action.resultSummary)
                }
            }

            if action.status == .pending {
                HStack(spacing: 10) {
                    Toggle("Auto-allow reads in this project", isOn: Binding(
                        get: { vm.autoAllowReadsInProject },
                        set: { vm.setAutoAllowReads($0) }
                    ))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                    Spacer()

                    Button("Deny") {
                        vm.rejectAction(actionID: action.id)
                    }
                    .controlSize(.small)

                    Button {
                        vm.approveReadFile(actionID: action.id)
                    } label: {
                        Label("Allow Read File", systemImage: "checkmark")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.accentColor.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.accentColor.opacity(0.24), lineWidth: 1))
    }

    private var fileChangeCard: some View {
        let stats = action.diffStats
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: action.isNewFile ? "doc.badge.plus" : "square.and.pencil")
                    .foregroundStyle(action.isNewFile ? Color.green : Color.orange)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(action.path ?? action.title)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        Text("+\(stats.added)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(.green)
                        Text("-\(stats.removed)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(.red)
                    }
                    if let exp = action.explanation, !exp.isEmpty {
                        Text(exp)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if action.status != .pending {
                    actionStatusBadge(action.status, summary: action.resultSummary)
                }
            }

            HStack(spacing: 8) {
                Button {
                    vm.reviewDiff(actionID: action.id)
                } label: {
                    Label("Review Diff", systemImage: "arrow.left.arrow.right")
                }
                .controlSize(.small)

                Spacer()

                if action.status == .pending {
                    Button("Reject") {
                        vm.rejectAction(actionID: action.id)
                    }
                    .controlSize(.small)

                    Button {
                        vm.acceptFileChange(actionID: action.id)
                    } label: {
                        Label("Accept & Save", systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .controlSize(.small)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.orange.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.orange.opacity(0.28), lineWidth: 1))
    }

    private var commandCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                if action.status == .running {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "apple.terminal.fill")
                        .foregroundStyle(Color.primary.opacity(0.8))
                }
                Text(action.explanation ?? "Proposed Terminal Command")
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                if action.status == .running {
                    Text("Running… \(action.formattedDuration ?? "0.0s")")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                } else if action.status != .pending {
                    actionStatusBadge(action.status, summary: action.resultSummary)
                }
            }

            Text(action.command ?? "")
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.25)))

            if action.status == .pending {
                HStack(spacing: 8) {
                    Spacer()
                    Button("Dismiss") {
                        vm.rejectAction(actionID: action.id)
                    }
                    .controlSize(.small)

                    Button {
                        vm.runProposedCommand(actionID: action.id)
                    } label: {
                        Label("Approve & Run", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            } else if action.status == .running {
                HStack(spacing: 8) {
                    Spacer()
                    Button {
                        vm.skipProposedCommand(actionID: action.id)
                    } label: {
                        Label("Skip & Go to Next", systemImage: "forward.end.fill")
                    }
                    .controlSize(.small)

                    Button {
                        vm.stopProposedCommand(actionID: action.id)
                    } label: {
                        Label("Stop Process (Ctrl+C)", systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                }
            }

            if let snippet = action.outputSnippet, !snippet.isEmpty, action.status != .pending && action.status != .running {
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        vm.toggleCommandOutputExpanded(actionID: action.id)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: action.isOutputExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                            Text("Captured Output (sent to AI)")
                                .font(.system(size: 10.5, weight: .medium))
                            Spacer()
                        }
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if action.isOutputExpanded {
                        ScrollView {
                            Text(snippet)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .padding(8)
                        }
                        .frame(maxHeight: 160)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.22)))
                        .padding(.top, 5)
                    }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(action.status == .running ? Color.accentColor.opacity(0.45) : (action.status == .failed ? Color.orange.opacity(0.4) : Color.primary.opacity(0.14)), lineWidth: 1))
    }

    private func actionStatusBadge(_ status: ActionStatus, summary: String?) -> some View {
        let color: Color
        let label: String
        switch status {
        case .accepted: (color, label) = (.green, summary ?? "Accepted")
        case .rejected: (color, label) = (.red, summary ?? "Rejected")
        case .running: (color, label) = (.accentColor, summary ?? "Running…")
        case .executed: (color, label) = (.green, summary ?? "exit 0")
        case .failed: (color, label) = (.orange, summary ?? "Failed")
        case .stopped: (color, label) = (.yellow, summary ?? "Stopped")
        case .skipped: (color, label) = (.secondary, summary ?? "Skipped")
        case .pending: (color, label) = (.secondary, "Pending")
        }
        return Text(label)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(Capsule().fill(color.opacity(0.14)))
    }
}
