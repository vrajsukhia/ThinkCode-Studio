import AppKit
import SwiftUI

struct CodeEditorView: View {
    @ObservedObject var vm: WorkspaceViewModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if case .diff = vm.rightPaneMode, let action = vm.activeDiffAction {
                DiffViewerView(action: action, vm: vm)
            } else {
                editorPane
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var editorPane: some View {
        VStack(spacing: 0) {
            if !vm.openDocuments.isEmpty {
                tabBar
                Divider()
            }

            if let doc = vm.activeDocument {
                NativeCodeEditorRepresentable(
                    documentURL: doc.url,
                    text: Binding(
                        get: { doc.content },
                        set: { vm.updateActiveDocumentContent($0) }
                    ),
                    language: doc.language,
                    fontSize: vm.editorFontSize,
                    isDark: colorScheme == .dark,
                    onCursorChange: { line, col in
                        vm.updateCursorPosition(line: line, column: col)
                    },
                    onSaveShortcut: {
                        vm.saveActiveDocument()
                    }
                )

                Divider()
                editorStatusBar(doc: doc)
            } else {
                emptyEditorState
            }
        }
    }

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(vm.openDocuments) { doc in
                    let isActive = doc.url == vm.activeDocumentURL
                    HStack(spacing: 6) {
                        if doc.isDirty {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 7, height: 7)
                        } else {
                            Image(systemName: "doc.text")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }

                        Text(doc.fileName)
                            .font(.system(size: 11.5, weight: isActive ? .semibold : .regular))
                            .lineLimit(1)

                        Button {
                            vm.closeDocument(at: doc.url)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(isActive ? Color(nsColor: .textBackgroundColor) : Color(nsColor: .controlBackgroundColor).opacity(0.6))
                    .overlay(
                        Rectangle()
                            .fill(isActive ? Color.accentColor : Color.clear)
                            .frame(height: 2),
                        alignment: .bottom
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        vm.activeDocumentURL = doc.url
                        vm.selectedFileURL = doc.url
                        vm.rightPaneMode = .editor
                    }

                    Divider().frame(height: 26)
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
    }

    private func editorStatusBar(doc: EditorDocument) -> some View {
        HStack(spacing: 12) {
            Text(doc.language.rawValue)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(Capsule().fill(Color.primary.opacity(0.06)))

            Text("Ln \(doc.cursorLine), Col \(doc.cursorColumn)")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)

            if doc.isDirty {
                Text("Unsaved")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.orange)
            }

            Spacer()

            HStack(spacing: 4) {
                Button {
                    vm.editorFontSize = max(10, vm.editorFontSize - 1)
                } label: {
                    Image(systemName: "textformat.size.smaller")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.borderless)
                .help("Decrease font size")

                Text("\(Int(vm.editorFontSize))pt")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)

                Button {
                    vm.editorFontSize = min(22, vm.editorFontSize + 1)
                } label: {
                    Image(systemName: "textformat.size.larger")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.borderless)
                .help("Increase font size")
            }

            Button {
                vm.attachFile(at: doc.url)
            } label: {
                Label("Attach", systemImage: "paperclip")
                    .font(.system(size: 10.5))
            }
            .buttonStyle(.borderless)
            .help("Attach current file to AI chat")

            Button {
                vm.saveActiveDocument()
            } label: {
                Label("Save", systemImage: "square.and.arrow.down")
                    .font(.system(size: 10.5, weight: .medium))
            }
            .buttonStyle(.borderless)
            .disabled(!doc.isDirty)
            .help("Save File (⌘S)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
    }

    private var emptyEditorState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
            Text("Code Editor & Diff Viewer")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("Select a file from the left explorer to edit with syntax highlighting and line numbers, or review proposed AI diffs here.")
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - AppKit NSTextView + Synchronized Line Number Gutter

final class CodeEditorTextView: NSTextView {
    var onSaveShortcut: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "s" {
            onSaveShortcut?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func insertTab(_ sender: Any?) {
        insertText("  ", replacementRange: selectedRange())
    }

    override func insertNewline(_ sender: Any?) {
        let nsString = string as NSString
        let sel = selectedRange()
        let lineRange = nsString.lineRange(for: NSRange(location: sel.location, length: 0))
        let currentLine = nsString.substring(with: lineRange)
        let leadingSpaces = currentLine.prefix(while: { $0 == " " || $0 == "\t" })
        super.insertNewline(sender)
        if !leadingSpaces.isEmpty {
            insertText(String(leadingSpaces), replacementRange: selectedRange())
        }
    }
}

final class LineNumberRulerView: NSRulerView {
    var font: NSFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    var textColor: NSColor = .secondaryLabelColor
    var gutterBackgroundColor: NSColor = NSColor.controlBackgroundColor.withAlphaComponent(0.6)

    init(scrollView: NSScrollView) {
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        self.ruleThickness = 44
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView = clientView as? NSTextView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else { return }

        gutterBackgroundColor.setFill()
        rect.fill()

        NSColor.separatorColor.withAlphaComponent(0.35).setStroke()
        let dividerPath = NSBezierPath()
        dividerPath.move(to: NSPoint(x: bounds.width - 0.5, y: rect.minY))
        dividerPath.line(to: NSPoint(x: bounds.width - 0.5, y: rect.maxY))
        dividerPath.lineWidth = 1
        dividerPath.stroke()

        let relativePoint = convert(NSPoint.zero, from: textView)
        let visibleGlyphRange = layoutManager.glyphRange(forBoundingRect: textView.visibleRect, in: textContainer)
        let fullText = textView.string as NSString

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor
        ]

        // Count line number up to first visible character
        let firstVisibleChar = layoutManager.characterRange(forGlyphRange: visibleGlyphRange, actualGlyphRange: nil).location
        var lineNumber = 1
        if firstVisibleChar > 0 {
            let prefixRange = NSRange(location: 0, length: min(firstVisibleChar, fullText.length))
            fullText.enumerateSubstrings(in: prefixRange, options: [.byLines, .substringNotRequired]) { _, _, _, _ in
                lineNumber += 1
            }
            if prefixRange.length > 0 && fullText.character(at: prefixRange.length - 1) != 0x0A {
                lineNumber = max(1, lineNumber - 1)
            }
        }

        var glyphIndex = visibleGlyphRange.location
        let maxGlyph = NSMaxRange(visibleGlyphRange)

        while glyphIndex < maxGlyph {
            let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
            let lineRange = fullText.lineRange(for: NSRange(location: charIndex, length: 0))
            let lineGlyphRange = layoutManager.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)

            var lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil, withoutAdditionalLayout: true)
            lineRect.origin.y += relativePoint.y + textView.textContainerInset.height

            let label = "\(lineNumber)" as NSString
            let size = label.size(withAttributes: attributes)
            let drawPoint = NSPoint(
                x: ruleThickness - size.width - 8,
                y: lineRect.origin.y + (lineRect.height - size.height) * 0.5
            )
            label.draw(at: drawPoint, withAttributes: attributes)

            glyphIndex = NSMaxRange(lineGlyphRange)
            lineNumber += 1
        }

        // Draw line 1 for empty documents
        if fullText.length == 0 {
            let label = "1" as NSString
            let size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: relativePoint.y + textView.textContainerInset.height), withAttributes: attributes)
        }
    }
}

struct NativeCodeEditorRepresentable: NSViewRepresentable {
    let documentURL: URL
    @Binding var text: String
    let language: CodeLanguage
    let fontSize: CGFloat
    let isDark: Bool
    let onCursorChange: (Int, Int) -> Void
    let onSaveShortcut: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true

        let textView = CodeEditorTextView(frame: .zero)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainerInset = NSSize(width: 8, height: 10)
        textView.allowsUndo = true
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.usesFindBar = true
        textView.delegate = context.coordinator
        textView.onSaveShortcut = onSaveShortcut

        let ruler = LineNumberRulerView(scrollView: scrollView)
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true
        scrollView.documentView = textView

        context.coordinator.textView = textView
        context.coordinator.ruler = ruler

        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.boundsDidChange),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        scrollView.contentView.postsBoundsChangedNotifications = true
        applyContentAndStyling(to: textView, ruler: ruler, coordinator: context.coordinator, forceTextReset: true)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView,
              let ruler = context.coordinator.ruler else { return }

        textView.onSaveShortcut = onSaveShortcut

        let urlChanged = context.coordinator.lastURL != documentURL
        let styleChanged = context.coordinator.lastLanguage != language
            || context.coordinator.lastFontSize != fontSize
            || context.coordinator.lastIsDark != isDark
        let externalTextChanged = textView.string != text

        if urlChanged || externalTextChanged {
            applyContentAndStyling(to: textView, ruler: ruler, coordinator: context.coordinator, forceTextReset: true)
        } else if styleChanged {
            applyContentAndStyling(to: textView, ruler: ruler, coordinator: context.coordinator, forceTextReset: false)
        }
    }

    private func applyContentAndStyling(
        to textView: CodeEditorTextView,
        ruler: LineNumberRulerView,
        coordinator: Coordinator,
        forceTextReset: Bool
    ) {
        let selectedRange = textView.selectedRange()
        coordinator.isUpdatingProgrammatically = true

        if forceTextReset {
            textView.string = text
        }

        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        textView.font = font
        textView.backgroundColor = isDark
            ? NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.14, alpha: 1.0)
            : NSColor(calibratedRed: 0.99, green: 0.99, blue: 1.00, alpha: 1.0)
        textView.insertionPointColor = isDark ? .white : .black

        ruler.font = NSFont.monospacedSystemFont(ofSize: max(10, fontSize - 1.5), weight: .regular)
        ruler.textColor = isDark ? NSColor.white.withAlphaComponent(0.35) : NSColor.black.withAlphaComponent(0.38)
        ruler.gutterBackgroundColor = isDark
            ? NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.12, alpha: 1.0)
            : NSColor(calibratedRed: 0.95, green: 0.96, blue: 0.97, alpha: 1.0)

        if let storage = textView.textStorage {
            SyntaxHighlighter.highlight(textStorage: storage, language: language, font: font, isDark: isDark)
        }

        let maxLoc = (textView.string as NSString).length
        let clampedLoc = min(selectedRange.location, maxLoc)
        textView.setSelectedRange(NSRange(location: clampedLoc, length: 0))

        coordinator.lastURL = documentURL
        coordinator.lastLanguage = language
        coordinator.lastFontSize = fontSize
        coordinator.lastIsDark = isDark
        coordinator.isUpdatingProgrammatically = false
        ruler.needsDisplay = true
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NativeCodeEditorRepresentable
        weak var textView: CodeEditorTextView?
        weak var ruler: LineNumberRulerView?
        var isUpdatingProgrammatically = false
        var lastURL: URL?
        var lastLanguage: CodeLanguage?
        var lastFontSize: CGFloat?
        var lastIsDark: Bool?
        private var highlightWorkItem: DispatchWorkItem?

        init(_ parent: NativeCodeEditorRepresentable) {
            self.parent = parent
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        @objc func boundsDidChange() {
            ruler?.needsDisplay = true
        }

        func textDidChange(_ notification: Notification) {
            guard !isUpdatingProgrammatically, let textView else { return }
            let newString = textView.string
            parent.text = newString
            ruler?.needsDisplay = true

            highlightWorkItem?.cancel()
            let lang = parent.language
            let fontSize = parent.fontSize
            let isDark = parent.isDark
            let item = DispatchWorkItem { [weak self] in
                guard let tv = self?.textView, let storage = tv.textStorage else { return }
                let sel = tv.selectedRange()
                let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
                SyntaxHighlighter.highlight(textStorage: storage, language: lang, font: font, isDark: isDark)
                let maxLoc = (tv.string as NSString).length
                tv.setSelectedRange(NSRange(location: min(sel.location, maxLoc), length: min(sel.length, max(0, maxLoc - sel.location))))
            }
            highlightWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: item)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView else { return }
            let nsString = textView.string as NSString
            let loc = min(textView.selectedRange().location, nsString.length)
            let prefix = nsString.substring(to: loc)
            let lines = prefix.components(separatedBy: "\n")
            let line = lines.count
            let col = (lines.last?.count ?? 0) + 1
            parent.onCursorChange(line, col)
        }
    }
}
