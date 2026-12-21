import AppKit
import SwiftUI

struct TerminalDrawerView: View {
    @ObservedObject var vm: WorkspaceViewModel
    @ObservedObject var terminal: PTYTerminalSession
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            terminalHeader
            Divider()

            InteractivePTYTerminalView(
                session: terminal,
                isDark: colorScheme == .dark
            )
            .background(colorScheme == .dark
                ? Color(nsColor: NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.11, alpha: 1.0))
                : Color(nsColor: NSColor(calibratedRed: 0.98, green: 0.98, blue: 0.99, alpha: 1.0)))
        }
        .onAppear {
            terminal.updateAppearance(isDark: colorScheme == .dark)
            if !terminal.isRunning {
                terminal.start(in: vm.projectURL)
            }
        }
        .onChange(of: colorScheme) { _, newScheme in
            terminal.updateAppearance(isDark: newScheme == .dark)
        }
    }

    private var terminalHeader: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(terminal.hasActiveForegroundProcess ? Color.green : (terminal.isRunning ? Color.accentColor : Color.secondary))
                    .frame(width: 7, height: 7)
                Image(systemName: "apple.terminal")
                    .font(.system(size: 11.5, weight: .semibold))
                Text("Terminal (/bin/zsh)")
                    .font(.system(size: 11.5, weight: .semibold))
            }

            if let dir = terminal.currentDirectory ?? vm.projectURL {
                Text(dir.lastPathComponent)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
            }

            if terminal.hasActiveForegroundProcess {
                Text("Running…")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.green)
            }

            Spacer()

            if !terminal.isRunning {
                Button {
                    terminal.start(in: vm.projectURL)
                } label: {
                    Label("Restart Shell", systemImage: "arrow.clockwise")
                        .font(.system(size: 11))
                }
                .controlSize(.small)
            }

            Button {
                terminal.clear()
            } label: {
                Label("Clear", systemImage: "trash")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .help("Clear terminal output")

            Button {
                terminal.sendInterrupt()
            } label: {
                Label("Stop Process (Ctrl+C)", systemImage: "stop.fill")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.small)
            .help("Send SIGINT (Ctrl+C) to stop running dev server or command")

            Button {
                vm.isTerminalVisible = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Hide Terminal (⌘J)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor))
    }
}

final class PTYTerminalTextView: NSTextView {
    weak var session: PTYTerminalSession?

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard let session else { return }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Allow Cmd+C copy, Cmd+A select all, Cmd+V paste
        if mods.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c":
                copy(nil)
                return
            case "a":
                selectAll(nil)
                return
            case "v":
                if let str = NSPasteboard.general.string(forType: .string) {
                    session.sendRaw(str)
                }
                return
            case "k":
                session.clear()
                return
            default:
                break
            }
            super.keyDown(with: event)
            return
        }

        // Control key combinations
        if mods.contains(.control), let chars = event.charactersIgnoringModifiers?.lowercased(), let scalar = chars.unicodeScalars.first {
            let val = scalar.value
            if val >= 97 && val <= 122 {
                let ctrlByte = UInt8(val - 96) // a=1, c=3, d=4, l=12, etc.
                if let str = String(bytes: [ctrlByte], encoding: .ascii) {
                    session.sendRaw(str)
                    return
                }
            }
        }

        // Special keys
        switch event.keyCode {
        case 36, 76: // Return / Enter
            session.sendRaw("\r")
        case 51: // Backspace / Delete
            session.sendRaw("\u{7F}")
        case 48: // Tab
            session.sendRaw("\t")
        case 53: // Escape
            session.sendRaw("\u{1B}")
        case 123: // Left Arrow
            session.sendRaw("\u{1B}[D")
        case 124: // Right Arrow
            session.sendRaw("\u{1B}[C")
        case 125: // Down Arrow
            session.sendRaw("\u{1B}[B")
        case 126: // Up Arrow
            session.sendRaw("\u{1B}[A")
        case 117: // Forward Delete
            session.sendRaw("\u{1B}[3~")
        default:
            if let chars = event.characters, !chars.isEmpty {
                session.sendRaw(chars)
            }
        }
    }

    override func paste(_ sender: Any?) {
        if let str = NSPasteboard.general.string(forType: .string) {
            session?.sendRaw(str)
        }
    }
}

struct InteractivePTYTerminalView: NSViewRepresentable {
    @ObservedObject var session: PTYTerminalSession
    let isDark: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true

        let textView = PTYTerminalTextView(frame: .zero)
        textView.session = session
        textView.isEditable = false
        textView.isSelectable = true
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 10, height: 8)
        textView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

        scrollView.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.scrollView = scrollView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView else { return }
        textView.session = session
        textView.backgroundColor = isDark
            ? NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.11, alpha: 1.0)
            : NSColor(calibratedRed: 0.98, green: 0.98, blue: 0.99, alpha: 1.0)
        scrollView.backgroundColor = textView.backgroundColor

        if context.coordinator.lastVersion != session.outputVersion {
            context.coordinator.lastVersion = session.outputVersion
            textView.textStorage?.setAttributedString(session.renderedOutput)
            textView.scrollToEndOfDocument(nil)
        }

        // Update PTY dimensions from current view bounds
        let size = scrollView.contentSize
        if size.width > 40 && size.height > 40 {
            let cols = Int((size.width - 20) / 7.25)
            let rows = Int((size.height - 16) / 15.5)
            if cols != context.coordinator.lastCols || rows != context.coordinator.lastRows {
                context.coordinator.lastCols = cols
                context.coordinator.lastRows = rows
                session.resize(columns: cols, rows: rows)
            }
        }
    }

    final class Coordinator {
        weak var textView: PTYTerminalTextView?
        weak var scrollView: NSScrollView?
        var lastVersion: Int = -1
        var lastCols: Int = 0
        var lastRows: Int = 0
    }
}
