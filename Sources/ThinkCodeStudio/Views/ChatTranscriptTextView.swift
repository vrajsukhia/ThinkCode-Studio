import AppKit
import SwiftUI

/// `NSTextView` subclass that strips `NSTextAttachment` placeholder characters (`\u{FFFC}`)
/// when copying so drag-selecting across messages never copies non-text UI footers.
private final class TranscriptTextView: NSTextView {
    override func copy(_ sender: Any?) {
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage else {
            super.copy(sender)
            return
        }
        let raw = (storage.string as NSString).substring(with: range)
        let cleaned = raw.replacingOccurrences(of: "\u{FFFC}", with: "")
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(cleaned, forType: .string)
    }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage else {
            return super.writeSelection(to: pboard, types: types)
        }
        let raw = (storage.string as NSString).substring(with: range)
        let cleaned = raw.replacingOccurrences(of: "\u{FFFC}", with: "")
        pboard.clearContents()
        return pboard.setString(cleaned, forType: .string)
    }
}

/// Non-copyable AppKit attachment cell rendering `[Copy response]  [⚡ 14.2s · 3.1k in · 640 out (3.7k tok)]`.
private final class TurnFooterAttachmentCell: NSTextAttachmentCell {
    let responseText: String
    let statsText: String?
    let isDark: Bool
    let onCopy: () -> Void
    private var lastCopyButtonRect: NSRect = .zero

    private let buttonFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)
    private let statsFont = NSFont.monospacedSystemFont(ofSize: 10.0, weight: .medium)

    init(responseText: String, statsText: String?, isDark: Bool, onCopy: @escaping () -> Void) {
        self.responseText = responseText
        self.statsText = statsText
        self.isDark = isDark
        self.onCopy = onCopy
        super.init(textCell: "")
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func cellSize() -> NSSize {
        let copyAttrs: [NSAttributedString.Key: Any] = [.font: buttonFont]
        let copySize = ("Copy response" as NSString).size(withAttributes: copyAttrs)
        let copyPillWidth = copySize.width + 16
        var totalWidth = copyPillWidth
        if let stats = statsText, !stats.isEmpty {
            let statsAttrs: [NSAttributedString.Key: Any] = [.font: statsFont]
            let statsSize = (stats as NSString).size(withAttributes: statsAttrs)
            totalWidth += 8 + statsSize.width + 14
        }
        return NSSize(width: ceil(totalWidth), height: 22)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        let copyAttrs: [NSAttributedString.Key: Any] = [
            .font: buttonFont,
            .foregroundColor: isDark ? NSColor.secondaryLabelColor : NSColor.labelColor.withAlphaComponent(0.75)
        ]
        let copyLabel = "Copy response" as NSString
        let copySize = copyLabel.size(withAttributes: copyAttrs)
        let copyRect = NSRect(
            x: cellFrame.origin.x,
            y: cellFrame.origin.y + 1,
            width: copySize.width + 16,
            height: 20
        )
        lastCopyButtonRect = copyRect

        let pillPath = NSBezierPath(roundedRect: copyRect, xRadius: 5, yRadius: 5)
        (isDark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.05)).setFill()
        pillPath.fill()
        (isDark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.10)).setStroke()
        pillPath.lineWidth = 0.75
        pillPath.stroke()

        copyLabel.draw(
            at: NSPoint(x: copyRect.origin.x + 8, y: copyRect.origin.y + (copyRect.height - copySize.height) / 2),
            withAttributes: copyAttrs
        )

        if let stats = statsText, !stats.isEmpty {
            let statsAttrs: [NSAttributedString.Key: Any] = [
                .font: statsFont,
                .foregroundColor: isDark ? NSColor.white.withAlphaComponent(0.92) : NSColor.labelColor.withAlphaComponent(0.85)
            ]
            let statsNS = stats as NSString
            let statsSize = statsNS.size(withAttributes: statsAttrs)
            let statsRect = NSRect(
                x: copyRect.maxX + 8,
                y: cellFrame.origin.y + 1,
                width: statsSize.width + 14,
                height: 20
            )
            let statsPath = NSBezierPath(roundedRect: statsRect, xRadius: 5, yRadius: 5)
            (isDark ? NSColor.white.withAlphaComponent(0.04) : NSColor.black.withAlphaComponent(0.03)).setFill()
            statsPath.fill()
            statsNS.draw(
                at: NSPoint(x: statsRect.origin.x + 7, y: statsRect.origin.y + (statsRect.height - statsSize.height) / 2),
                withAttributes: statsAttrs
            )
        }
    }

    override func wantsToTrackMouse() -> Bool { true }

    override func wantsToTrackMouse(for theEvent: NSEvent, in cellFrame: NSRect, of controlView: NSView?, atCharacterIndex charIndex: Int) -> Bool {
        guard let controlView else { return false }
        let point = controlView.convert(theEvent.locationInWindow, from: nil)
        let copyAttrs: [NSAttributedString.Key: Any] = [.font: buttonFont]
        let copyWidth = ("Copy response" as NSString).size(withAttributes: copyAttrs).width + 16
        let hitRect = NSRect(x: cellFrame.origin.x, y: cellFrame.origin.y, width: copyWidth, height: cellFrame.height)
        return hitRect.contains(point)
    }

    override func trackMouse(with theEvent: NSEvent, in cellFrame: NSRect, of controlView: NSView?, untilMouseUp flag: Bool) -> Bool {
        guard let controlView else { return false }
        let point = controlView.convert(theEvent.locationInWindow, from: nil)
        if lastCopyButtonRect.contains(point) || point.x <= cellFrame.origin.x + cellFrame.width {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(responseText, forType: .string)
            onCopy()
            return true
        }
        return false
    }
}

/// Renders the entire conversation transcript as ONE continuous, read-only, selectable
/// AppKit `NSTextView` so users can click, drag, and auto-scroll across ANY number of
/// messages, headings, lists, thinking blocks, tool pills, and code blocks and press ⌘C.
struct ChatTranscriptRepresentable: NSViewRepresentable {
    let messages: [ChatMessage]
    let isDark: Bool
    let isGenerating: Bool
    var scrollToBottomTrigger: Int = 0
    var onScrolledAwayFromBottom: ((Bool) -> Void)? = nil
    let onToggleThinking: (UUID) -> Void
    let onToggleTool: (UUID, UUID) -> Void
    let onCopyText: (String, String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.borderType = .noBorder

        let textView = TranscriptTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.usesFindBar = true
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 18, height: 14)
        textView.linkTextAttributes = [
            .cursor: NSCursor.pointingHand,
            .underlineStyle: 0
        ]

        scrollView.documentView = textView
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.userDidLiveScroll(_:)),
            name: NSScrollView.willStartLiveScrollNotification,
            object: scrollView
        )
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.userDidLiveScroll(_:)),
            name: NSScrollView.didLiveScrollNotification,
            object: scrollView
        )
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.clipViewBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        context.coordinator.textView = textView
        context.coordinator.scrollView = scrollView
        updateTranscript(in: scrollView, coordinator: context.coordinator, initial: true)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.lastScrollTrigger != scrollToBottomTrigger {
            context.coordinator.lastScrollTrigger = scrollToBottomTrigger
            context.coordinator.isPinnedToBottom = true
            if let textView = context.coordinator.textView {
                scrollToExactBottom(textView: textView, scrollView: scrollView)
                context.coordinator.reportScrollPosition()
            }
        }
        updateTranscript(in: scrollView, coordinator: context.coordinator, initial: false)
    }

    private func scrollToExactBottom(textView: NSTextView, scrollView: NSScrollView) {
        if let lm = textView.layoutManager, let tc = textView.textContainer {
            lm.ensureLayout(for: tc)
        }
        let clipView = scrollView.contentView
        let targetY = max(0, textView.bounds.height - clipView.bounds.height)
        clipView.scroll(to: NSPoint(x: 0, y: targetY))
        scrollView.reflectScrolledClipView(clipView)
    }

    private func updateTranscript(in scrollView: NSScrollView, coordinator: Coordinator, initial: Bool) {
        guard let textView = coordinator.textView,
              let storage = textView.textStorage else { return }

        let bg = isDark
            ? NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.14, alpha: 1.0)
            : NSColor.windowBackgroundColor
        scrollView.backgroundColor = bg
        textView.backgroundColor = bg

        // Skip rebuild if nothing visible changed
        let signature = transcriptSignature(messages: messages, isDark: isDark)
        if !initial && coordinator.lastSignature == signature {
            return
        }
        coordinator.lastSignature = signature

        let clipView = scrollView.contentView
        let savedOrigin = clipView.bounds.origin
        let prevSelection = textView.selectedRange()
        let justToggledDisclosure = coordinator.didJustToggleDisclosure
        coordinator.didJustToggleDisclosure = false

        // When a new message is appended, immediately re-pin to bottom so streaming follows live
        if initial || (!justToggledDisclosure && messages.count > coordinator.lastMessageCount) {
            coordinator.isPinnedToBottom = true
        }

        let (attributed, copyPayloads) = TranscriptAttributedBuilder.build(
            messages: messages,
            isDark: isDark,
            onCopyFooter: { [weak coordinator] text in
                coordinator?.parent.onCopyText("Copied response", text)
            }
        )
        coordinator.copyPayloads = copyPayloads

        // Disable implicit Core Animation actions during textStorage replacement to eliminate flicker
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        coordinator.isProgrammaticUpdate = true
        storage.beginEditing()
        storage.setAttributedString(attributed)
        storage.endEditing()

        // Force layout so textView.bounds.height reflects true final height immediately
        if let lm = textView.layoutManager, let tc = textView.textContainer {
            lm.ensureLayout(for: tc)
        }

        // Preserve user selection safely across streaming updates
        let newLength = storage.length
        if prevSelection.length > 0 && NSMaxRange(prevSelection) <= newLength {
            textView.setSelectedRange(prevSelection)
        } else if prevSelection.length == 0 {
            let safeLoc = min(prevSelection.location, newLength)
            textView.setSelectedRange(NSRange(location: safeLoc, length: 0))
        }

        if coordinator.isPinnedToBottom && !justToggledDisclosure && prevSelection.length == 0 {
            scrollToExactBottom(textView: textView, scrollView: scrollView)
        } else {
            clipView.scroll(to: savedOrigin)
            scrollView.reflectScrolledClipView(clipView)
        }
        coordinator.isProgrammaticUpdate = false

        CATransaction.commit()
        coordinator.lastMessageCount = messages.count
        coordinator.reportScrollPosition()
    }

    private func transcriptSignature(messages: [ChatMessage], isDark: Bool) -> Int {
        var hasher = Hasher()
        hasher.combine(isDark)
        hasher.combine(messages.count)
        for m in messages {
            hasher.combine(m.id)
            hasher.combine(m.content)
            hasher.combine(m.thinkingContent)
            hasher.combine(m.isThinkingExpanded)
            hasher.combine(m.isCurrentlyThinking)
            hasher.combine(m.isStreaming)
            hasher.combine(m.thinkingDuration.map { Int($0 * 5) } ?? -1)
            hasher.combine(m.responseDurationSeconds.map { Int($0 * 10) } ?? -1)
            hasher.combine(m.inputTokens ?? -1)
            hasher.combine(m.outputTokens ?? -1)
            hasher.combine(m.errorMessage ?? "")
            hasher.combine(m.toolActivities.count)
            for t in m.toolActivities {
                hasher.combine(t.id)
                hasher.combine(t.pillLabel)
                hasher.combine(t.isExpanded)
                hasher.combine(t.isRunning)
                hasher.combine(t.durationMs ?? -1)
            }
            hasher.combine(m.actions.count)
            for a in m.actions {
                hasher.combine(a.id)
                hasher.combine(a.status.rawValue)
                hasher.combine(a.resultSummary ?? "")
            }
        }
        return hasher.finalize()
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChatTranscriptRepresentable
        weak var textView: NSTextView?
        weak var scrollView: NSScrollView?
        var lastSignature: Int = 0
        var lastMessageCount: Int = 0
        var lastScrollTrigger: Int = 0
        var isPinnedToBottom: Bool = true
        var isProgrammaticUpdate: Bool = false
        var didJustToggleDisclosure: Bool = false
        private var lastReportedScrolledUp: Bool = false
        var copyPayloads: [String: (label: String, text: String)] = [:]

        init(_ parent: ChatTranscriptRepresentable) {
            self.parent = parent
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        @objc func userDidLiveScroll(_ notification: Notification) {
            guard !isProgrammaticUpdate, let scrollView, let textView else { return }
            isPinnedToBottom = scrollView.contentView.bounds.maxY >= textView.bounds.maxY - 80
            reportScrollPosition()
        }

        @objc func clipViewBoundsDidChange(_ notification: Notification) {
            guard !isProgrammaticUpdate, let scrollView, let textView else { return }
            isPinnedToBottom = scrollView.contentView.bounds.maxY >= textView.bounds.maxY - 80
            reportScrollPosition()
        }

        func reportScrollPosition() {
            let scrolledUp = !isPinnedToBottom
            if scrolledUp != lastReportedScrolledUp {
                lastReportedScrolledUp = scrolledUp
                DispatchQueue.main.async { [weak self] in
                    self?.parent.onScrolledAwayFromBottom?(scrolledUp)
                }
            }
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let urlString: String
            if let url = link as? URL {
                urlString = url.absoluteString
            } else if let str = link as? String {
                urlString = str
            } else {
                return false
            }

            guard let url = URL(string: urlString), url.scheme == "thinkcode" else {
                if let external = URL(string: urlString) {
                    NSWorkspace.shared.open(external)
                    return true
                }
                return false
            }

            let action = url.host ?? ""
            let parts = url.pathComponents.filter { $0 != "/" }

            switch action {
            case "toggle-think":
                if let raw = parts.first, let id = UUID(uuidString: raw) {
                    didJustToggleDisclosure = true
                    parent.onToggleThinking(id)
                    return true
                }
            case "toggle-tool":
                if parts.count >= 2,
                   let msgID = UUID(uuidString: parts[0]),
                   let actID = UUID(uuidString: parts[1]) {
                    didJustToggleDisclosure = true
                    parent.onToggleTool(msgID, actID)
                    return true
                }
            case "copy":
                if let key = parts.first, let payload = copyPayloads[key] {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(payload.text, forType: .string)
                    parent.onCopyText(payload.label, payload.text)
                    return true
                }
            default:
                break
            }
            return false
        }
    }
}

private enum TranscriptAttributedBuilder {
    static func build(
        messages: [ChatMessage],
        isDark: Bool,
        onCopyFooter: @escaping (String) -> Void
    ) -> (NSAttributedString, [String: (label: String, text: String)]) {
        let out = NSMutableAttributedString()
        var copyPayloads: [String: (label: String, text: String)] = [:]
        var nextCopyIndex = 0

        let labelColor = NSColor.labelColor
        let secondaryColor = NSColor.secondaryLabelColor
        let tertiaryColor = NSColor.tertiaryLabelColor
        let accentColor = NSColor.controlAccentColor
        let thinkColor = isDark
            ? NSColor(calibratedRed: 0.74, green: 0.56, blue: 0.99, alpha: 1.0)
            : NSColor(calibratedRed: 0.45, green: 0.18, blue: 0.75, alpha: 1.0)
        let thinkBG = thinkColor.withAlphaComponent(isDark ? 0.12 : 0.08)
        let codeBG = isDark
            ? NSColor(calibratedRed: 0.06, green: 0.07, blue: 0.09, alpha: 1.0)
            : NSColor(calibratedRed: 0.94, green: 0.95, blue: 0.97, alpha: 1.0)
        let userBG = accentColor.withAlphaComponent(isDark ? 0.22 : 0.12)
        let toolBG = NSColor.labelColor.withAlphaComponent(isDark ? 0.07 : 0.05)

        func paraStyle(spacingBefore: CGFloat = 0, spacingAfter: CGFloat = 4, lineSpacing: CGFloat = 3.5, headIndent: CGFloat = 0) -> NSMutableParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.paragraphSpacingBefore = spacingBefore
            p.paragraphSpacing = spacingAfter
            p.lineSpacing = lineSpacing
            p.firstLineHeadIndent = headIndent
            p.headIndent = headIndent
            return p
        }

        func append(_ string: String, font: NSFont, color: NSColor, bg: NSColor? = nil, style: NSParagraphStyle? = nil, link: String? = nil) {
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color
            ]
            if let bg { attrs[.backgroundColor] = bg }
            if let style { attrs[.paragraphStyle] = style }
            if let link, let url = URL(string: link) { attrs[.link] = url }
            out.append(NSAttributedString(string: string, attributes: attrs))
        }

        for (index, msg) in messages.enumerated() {
            if index > 0 {
                append("\n", font: .systemFont(ofSize: 8), color: .clear, style: paraStyle(spacingBefore: 4, spacingAfter: 4))
            }

            if msg.role == .user {
                if msg.isCommandFeedback {
                    let isFailure = msg.content.contains("exit_code=") && !msg.content.contains("exit_code=0")
                    let isStopped = msg.content.contains("[COMMAND STOPPED BY USER]")
                    let isSkipped = msg.content.contains("[COMMAND SKIPPED BY USER]")
                    let pillColor: NSColor = isSkipped ? secondaryColor : (isStopped ? .systemYellow : (isFailure ? .systemOrange : .systemGreen))
                    let text: String = {
                        if isSkipped { return "  ⏭ Skipped command → continued  " }
                        if isStopped { return "  ■ Stopped command (Ctrl+C)  " }
                        if isFailure { return "  ⚠ Command failed → AI analyzing & fixing  " }
                        return "  ✓ Command succeeded (exit 0)  "
                    }()
                    append(text + "\n", font: .systemFont(ofSize: 11, weight: .medium), color: pillColor, bg: pillColor.withAlphaComponent(0.11), style: paraStyle(spacingBefore: 2, spacingAfter: 6))
                } else {
                    // User prompt block
                    var header = "YOU"
                    if !msg.attachedFiles.isEmpty {
                        let names = msg.attachedFiles.map { "@\($0.fileName)" }.joined(separator: " ")
                        header += "  ·  \(names)"
                    }
                    append(header + "\n", font: .systemFont(ofSize: 10, weight: .bold), color: accentColor, style: paraStyle(spacingBefore: 8, spacingAfter: 2))
                    append(
                        msg.content + "\n",
                        font: .systemFont(ofSize: 13, weight: .medium),
                        color: labelColor,
                        bg: userBG,
                        style: paraStyle(spacingBefore: 1, spacingAfter: 8, lineSpacing: 3.5, headIndent: 4)
                    )
                }
                continue
            }

            // Assistant header
            let modeBadge = msg.modeUsed.map { "  [\($0.shortTitle.uppercased())]" } ?? ""
            append(
                "✦ \(msg.modelLabel ?? "Assistant")\(modeBadge)\n",
                font: .systemFont(ofSize: 11, weight: .semibold),
                color: msg.modeUsed == .think ? thinkColor : accentColor,
                style: paraStyle(spacingBefore: 8, spacingAfter: 3)
            )

            // Collapsible Thinking Logic block
            if !msg.thinkingContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || msg.isCurrentlyThinking {
                let arrow = msg.isThinkingExpanded ? "▾" : "▸"
                let title: String
                if msg.isCurrentlyThinking {
                    title = msg.formattedThinkingDuration.map { "Thinking logic… \($0)" } ?? "Thinking logic…"
                } else if let d = msg.formattedThinkingDuration {
                    title = "Thought for \(d)"
                } else {
                    title = "Thinking logic"
                }
                append(
                    "\(arrow) \(title)\n",
                    font: .systemFont(ofSize: 11.5, weight: .semibold),
                    color: thinkColor,
                    bg: thinkBG,
                    style: paraStyle(spacingBefore: 2, spacingAfter: msg.isThinkingExpanded ? 1 : 5),
                    link: "thinkcode://toggle-think/\(msg.id.uuidString)"
                )
                if msg.isThinkingExpanded {
                    let cleanThink = msg.thinkingContent.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleanThink.isEmpty {
                        append(
                            cleanThink + "\n",
                            font: .monospacedSystemFont(ofSize: 11, weight: .regular),
                            color: secondaryColor,
                            bg: thinkBG,
                            style: paraStyle(spacingBefore: 1, spacingAfter: 6, lineSpacing: 2.8, headIndent: 8)
                        )
                    }
                }
            }

            // Collapsible Tool Activity pills
            for activity in msg.toolActivities {
                let arrow = activity.isExpanded && !activity.detailOutput.isEmpty ? "▾" : "▸"
                let icon = activity.isRunning ? "⏳" : (activity.failed ? "⚠" : (activity.toolName == "search_code" ? "🔍" : "📄"))
                let msText = activity.durationMs.map { " · \($0)ms" } ?? ""
                let link = activity.detailOutput.isEmpty ? nil : "thinkcode://toggle-tool/\(msg.id.uuidString)/\(activity.id.uuidString)"
                append(
                    "  \(arrow) \(icon) \(activity.pillLabel)\(msText)  \n",
                    font: .systemFont(ofSize: 11, weight: .medium),
                    color: activity.failed ? .systemOrange : secondaryColor,
                    bg: toolBG,
                    style: paraStyle(spacingBefore: 1, spacingAfter: 2),
                    link: link
                )
                if activity.isExpanded && !activity.detailOutput.isEmpty {
                    append(
                        activity.detailOutput + "\n",
                        font: .monospacedSystemFont(ofSize: 10.5, weight: .regular),
                        color: secondaryColor,
                        bg: codeBG,
                        style: paraStyle(spacingBefore: 1, spacingAfter: 5, lineSpacing: 2.2, headIndent: 10)
                    )
                }
            }

            // Main response Markdown (rendered into the SAME continuous NSTextView!)
            let body = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty {
                appendMarkdown(
                    body,
                    to: out,
                    isDark: isDark,
                    codeBG: codeBG,
                    labelColor: labelColor,
                    secondaryColor: secondaryColor,
                    accentColor: accentColor,
                    copyPayloads: &copyPayloads,
                    nextCopyIndex: &nextCopyIndex
                )
            } else if msg.isStreaming && !msg.isCurrentlyThinking && msg.errorMessage == nil {
                append("Generating response…\n", font: .systemFont(ofSize: 12), color: tertiaryColor, style: paraStyle(spacingBefore: 2, spacingAfter: 4))
            }

            // Summary lines for completed actions (pending/running cards also show interactively below)
            for action in msg.actions where action.status != .pending && action.status != .running {
                let badge: String
                let color: NSColor
                switch action.status {
                case .accepted: (badge, color) = ("✓ Applied", .systemGreen)
                case .rejected: (badge, color) = ("✕ Rejected", .systemRed)
                case .executed: (badge, color) = ("✓ \(action.resultSummary ?? "exit 0")", .systemGreen)
                case .failed: (badge, color) = ("⚠ \(action.resultSummary ?? "Failed")", .systemOrange)
                case .stopped: (badge, color) = ("■ \(action.resultSummary ?? "Stopped")", .systemYellow)
                case .skipped: (badge, color) = ("⏭ Skipped", secondaryColor)
                case .pending, .running: (badge, color) = ("", secondaryColor)
                }
                let target = action.path ?? action.command ?? action.title
                append(
                    "  \(badge) · \(target)\n",
                    font: .monospacedSystemFont(ofSize: 11, weight: .medium),
                    color: color,
                    bg: color.withAlphaComponent(0.08),
                    style: paraStyle(spacingBefore: 2, spacingAfter: 3)
                )
            }

            // Error display
            if let error = msg.errorMessage {
                append(
                    "⚠ Error: \(error)\n",
                    font: .systemFont(ofSize: 12, weight: .medium),
                    color: .systemOrange,
                    bg: NSColor.systemOrange.withAlphaComponent(0.10),
                    style: paraStyle(spacingBefore: 4, spacingAfter: 6, headIndent: 6)
                )
            }

            // Non-copyable attachment footer: [Copy response] + [⚡ 14.2s · 3.1k in · 640 out (3.7k tok)]
            if !body.isEmpty && !msg.isStreaming {
                let attachment = NSTextAttachment()
                let cell = TurnFooterAttachmentCell(
                    responseText: body,
                    statsText: msg.formattedStatsBadge,
                    isDark: isDark,
                    onCopy: { onCopyFooter(body) }
                )
                attachment.attachmentCell = cell
                let footerAttr = NSMutableAttributedString(attachment: attachment)
                footerAttr.addAttribute(.paragraphStyle, value: paraStyle(spacingBefore: 6, spacingAfter: 6), range: NSRange(location: 0, length: footerAttr.length))
                out.append(footerAttr)
                out.append(NSAttributedString(string: "\n"))
            }

            // Subtle horizontal rule separator
            if index < messages.count - 1 {
                append(
                    "────────────────────────────────────────────────────────────────\n",
                    font: .systemFont(ofSize: 7),
                    color: NSColor.separatorColor.withAlphaComponent(0.28),
                    style: paraStyle(spacingBefore: 2, spacingAfter: 2)
                )
            }
        }

        return (out, copyPayloads)
    }

    private static func appendMarkdown(
        _ markdown: String,
        to out: NSMutableAttributedString,
        isDark: Bool,
        codeBG: NSColor,
        labelColor: NSColor,
        secondaryColor: NSColor,
        accentColor: NSColor,
        copyPayloads: inout [String: (label: String, text: String)],
        nextCopyIndex: inout Int
    ) {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var inCode = false
        var codeLang = ""
        var codeLines: [String] = []

        func makeParagraphStyle(before: CGFloat = 2, after: CGFloat = 5, lineSpacing: CGFloat = 3.5, indent: CGFloat = 0) -> NSMutableParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.paragraphSpacingBefore = before
            p.paragraphSpacing = after
            p.lineSpacing = lineSpacing
            p.firstLineHeadIndent = indent
            p.headIndent = indent
            return p
        }

        func appendInline(_ raw: String, fontSize: CGFloat, weight: NSFont.Weight = .regular, color: NSColor? = nil, style: NSParagraphStyle) {
            let resolvedColor = color ?? labelColor
            let baseFont = NSFont.systemFont(ofSize: fontSize, weight: weight)
            if let swiftAttr = try? AttributedString(
                markdown: raw,
                options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            ) {
                let mutable = NSMutableAttributedString(string: String(swiftAttr.characters), attributes: [
                    .font: baseFont,
                    .foregroundColor: resolvedColor,
                    .paragraphStyle: style
                ])
                var offset = 0
                for run in swiftAttr.runs {
                    let runStr = String(swiftAttr[run.range].characters)
                    let utf16Len = (runStr as NSString).length
                    let nsRange = NSRange(location: offset, length: utf16Len)
                    offset += utf16Len
                    let intent = run.inlinePresentationIntent ?? []
                    if intent.contains(.code) {
                        mutable.addAttributes([
                            .font: NSFont.monospacedSystemFont(ofSize: max(11, fontSize - 0.8), weight: weight),
                            .backgroundColor: NSColor.labelColor.withAlphaComponent(isDark ? 0.12 : 0.07)
                        ], range: nsRange)
                    } else if intent.contains(.stronglyEmphasized) {
                        mutable.addAttribute(.font, value: NSFont.systemFont(ofSize: fontSize, weight: .bold), range: nsRange)
                    } else if intent.contains(.emphasized) {
                        let italic = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
                        mutable.addAttribute(.font, value: italic, range: nsRange)
                    }
                    if let link = run.link {
                        mutable.addAttribute(.link, value: link, range: nsRange)
                    }
                }
                out.append(mutable)
                out.append(NSAttributedString(string: "\n", attributes: [.font: baseFont, .paragraphStyle: style]))
            } else {
                out.append(NSAttributedString(string: raw + "\n", attributes: [
                    .font: baseFont,
                    .foregroundColor: resolvedColor,
                    .paragraphStyle: style
                ]))
            }
        }

        func flushCodeBlock() {
            let code = codeLines.joined(separator: "\n")
            let key = "code-\(nextCopyIndex)"
            nextCopyIndex += 1
            copyPayloads[key] = (label: "Copied code block", text: code)

            let headerStyle = makeParagraphStyle(before: 6, after: 1, lineSpacing: 1, indent: 8)
            let langLabel = codeLang.isEmpty ? "code" : codeLang.lowercased()
            let header = NSMutableAttributedString(string: "\(langLabel)   ", attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: secondaryColor,
                .backgroundColor: codeBG,
                .paragraphStyle: headerStyle
            ])
            if let copyURL = URL(string: "thinkcode://copy/\(key)") {
                header.append(NSAttributedString(string: "[Copy]\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
                    .foregroundColor: accentColor,
                    .backgroundColor: codeBG,
                    .paragraphStyle: headerStyle,
                    .link: copyURL
                ]))
            }
            out.append(header)

            let codeStorage = NSTextStorage(string: code)
            let codeFont = NSFont.monospacedSystemFont(ofSize: 11.8, weight: .regular)
            SyntaxHighlighter.highlight(
                textStorage: codeStorage,
                language: CodeLanguage.detect(fromHint: codeLang),
                font: codeFont,
                isDark: isDark
            )
            let codeStyle = makeParagraphStyle(before: 1, after: 8, lineSpacing: 2.5, indent: 10)
            let fullRange = NSRange(location: 0, length: codeStorage.length)
            codeStorage.addAttributes([
                .backgroundColor: codeBG,
                .paragraphStyle: codeStyle
            ], range: fullRange)
            out.append(codeStorage)
            out.append(NSAttributedString(string: "\n", attributes: [.font: codeFont, .backgroundColor: codeBG, .paragraphStyle: codeStyle]))

            codeLines.removeAll()
            codeLang = ""
        }

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    flushCodeBlock()
                    inCode = false
                } else {
                    codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    inCode = true
                }
                continue
            }

            if inCode {
                codeLines.append(rawLine)
                continue
            }

            if trimmed.isEmpty {
                out.append(NSAttributedString(string: "\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 5),
                    .paragraphStyle: makeParagraphStyle(before: 0, after: 2, lineSpacing: 1)
                ]))
                continue
            }

            if trimmed.hasPrefix("### ") {
                appendInline(String(trimmed.dropFirst(4)), fontSize: 13.5, weight: .semibold, style: makeParagraphStyle(before: 8, after: 3))
            } else if trimmed.hasPrefix("## ") {
                appendInline(String(trimmed.dropFirst(3)), fontSize: 15, weight: .semibold, style: makeParagraphStyle(before: 10, after: 4))
            } else if trimmed.hasPrefix("# ") {
                appendInline(String(trimmed.dropFirst(2)), fontSize: 17, weight: .bold, style: makeParagraphStyle(before: 10, after: 4))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                appendInline("•  " + String(trimmed.dropFirst(2)), fontSize: 13, style: makeParagraphStyle(before: 1, after: 2.5, indent: 10))
            } else if let dotRange = trimmed.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
                let numPart = trimmed[..<dotRange.upperBound].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
                let rest = String(trimmed[dotRange.upperBound...])
                appendInline("\(numPart).  \(rest)", fontSize: 13, style: makeParagraphStyle(before: 1, after: 2.5, indent: 10))
            } else if trimmed.hasPrefix("> ") {
                appendInline("│  " + String(trimmed.dropFirst(2)), fontSize: 12.5, color: secondaryColor, style: makeParagraphStyle(before: 2, after: 4, indent: 8))
            } else {
                appendInline(rawLine, fontSize: 13, style: makeParagraphStyle(before: 1, after: 4))
            }
        }

        if inCode && !codeLines.isEmpty {
            flushCodeBlock()
        }
    }
}
