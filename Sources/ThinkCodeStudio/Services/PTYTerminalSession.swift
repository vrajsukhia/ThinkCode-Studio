import AppKit
import Darwin
import Foundation

final class PTYTerminalSession: ObservableObject {
    @Published private(set) var renderedOutput: NSAttributedString = NSAttributedString(string: "")
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var currentDirectory: URL?
    @Published private(set) var outputVersion: Int = 0
    @Published private(set) var hasActiveForegroundProcess: Bool = false

    private var masterFD: Int32 = -1
    private var shellPID: pid_t = -1
    private var readSource: DispatchSourceRead?
    private let ioQueue = DispatchQueue(label: "com.thinkcodestudio.pty.io", qos: .userInitiated)
    private var foregroundTimer: Timer?

    private var rawBuffer = ""
    private var ansiState = ANSIParserState()
    private var currentTextStorage = NSMutableAttributedString()
    private var cursorOffset: Int = 0
    private let maxCharacters = 140_000
    private var currentFont: NSFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private var isDarkTheme: Bool = true
    private var pendingChunks: [Data] = []
    private var isFlushScheduled = false

    struct ANSIParserState {
        var foreground: NSColor?
        var background: NSColor?
        var isBold: Bool = false
        var isDim: Bool = false
        var isUnderline: Bool = false
        var escapeBuffer: String = ""
        var inEscape: Bool = false
    }

    init() {}

    deinit {
        stopSession()
    }

    func updateAppearance(isDark: Bool, fontSize: CGFloat = 12) {
        self.isDarkTheme = isDark
        self.currentFont = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
    }

    func start(in directory: URL?) {
        stopSession()

        let startDir = directory ?? FileManager.default.homeDirectoryForCurrentUser
        currentDirectory = startDir

        var winSize = winsize(ws_row: 24, ws_col: 100, ws_xpixel: 0, ws_ypixel: 0)
        var master: Int32 = -1

        let shellPath = "/bin/zsh"
        let home = NSHomeDirectory()
        let existingPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let augmentedPath = "/opt/homebrew/bin:/usr/local/bin:\(existingPath)"
        let envStrings = [
            "TERM=xterm-256color",
            "COLORTERM=truecolor",
            "SHELL=\(shellPath)",
            "HOME=\(home)",
            "USER=\(NSUserName())",
            "LANG=en_US.UTF-8",
            "LC_ALL=en_US.UTF-8",
            "PATH=\(augmentedPath)",
            "PROMPT_EOL_MARK="
        ]

        // Pre-allocate C strings before forkpty so child only uses async-signal-safe calls
        let cShell = strdup(shellPath)
        let cArg1 = strdup("-i")
        let cDir = strdup(startDir.path)
        let cEnv = envStrings.map { strdup($0) }

        var argv: [UnsafeMutablePointer<CChar>?] = [cShell, cArg1, nil]
        var envp: [UnsafeMutablePointer<CChar>?] = cEnv + [nil]

        let pid = argv.withUnsafeMutableBufferPointer { argvPtr in
            envp.withUnsafeMutableBufferPointer { envpPtr in
                let forked = forkpty(&master, nil, nil, &winSize)
                if forked == 0 {
                    // Child process: async-signal-safe operations only
                    if let cDir {
                        _ = chdir(cDir)
                    }
                    if let cShell {
                        execve(cShell, argvPtr.baseAddress, envpPtr.baseAddress)
                    }
                    _exit(127)
                }
                return forked
            }
        }

        free(cShell)
        free(cArg1)
        free(cDir)
        for ptr in cEnv { free(ptr) }

        guard pid > 0, master >= 0 else {
            appendPlainText("Failed to launch /bin/zsh pseudo-terminal (errno: \(errno)).\n")
            return
        }

        self.shellPID = pid
        self.masterFD = master
        self.isRunning = true

        // Set non-blocking mode on master descriptor
        let flags = fcntl(master, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(master, F_SETFL, flags | O_NONBLOCK)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: master, queue: ioQueue)
        source.setEventHandler { [weak self] in
            self?.readAvailableBytes()
        }
        source.setCancelHandler { [master] in
            close(master)
        }
        self.readSource = source
        source.resume()

        startForegroundMonitor()
    }

    func changeDirectory(to url: URL) {
        currentDirectory = url
        guard isRunning else {
            start(in: url)
            return
        }
        let escaped = url.path.replacingOccurrences(of: "'", with: "'\\''")
        sendCommand("cd '\(escaped)'")
    }

    func stopSession() {
        foregroundTimer?.invalidate()
        foregroundTimer = nil

        if let source = readSource {
            readSource = nil
            source.cancel()
        } else if masterFD >= 0 {
            close(masterFD)
        }
        masterFD = -1

        if shellPID > 0 {
            let pid = shellPID
            shellPID = -1
            kill(pid, SIGHUP)
            DispatchQueue.global(qos: .utility).async {
                var status: Int32 = 0
                let result = waitpid(pid, &status, WNOHANG)
                if result == 0 {
                    usleep(120_000)
                    kill(pid, SIGKILL)
                    _ = waitpid(pid, &status, 0)
                }
            }
        }

        DispatchQueue.main.async {
            self.isRunning = false
            self.hasActiveForegroundProcess = false
        }
    }

    func resize(columns: Int, rows: Int) {
        guard masterFD >= 0 else { return }
        let clampedCols = UInt16(max(20, min(columns, 400)))
        let clampedRows = UInt16(max(5, min(rows, 200)))
        var size = winsize(ws_row: clampedRows, ws_col: clampedCols, ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(masterFD, TIOCSWINSZ, &size)
    }

    func sendRaw(_ text: String) {
        guard masterFD >= 0, let data = text.data(using: .utf8) else { return }
        let fd = masterFD
        ioQueue.async {
            data.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                var written = 0
                while written < rawBuf.count {
                    let result = write(fd, base.advanced(by: written), rawBuf.count - written)
                    if result > 0 {
                        written += result
                    } else if errno == EAGAIN || errno == EWOULDBLOCK {
                        usleep(1_000)
                    } else {
                        break
                    }
                }
            }
        }
    }

    func sendCommand(_ command: String) {
        if !isRunning {
            start(in: currentDirectory)
        }
        let cleaned = command.hasSuffix("\n") ? command : command + "\n"
        sendRaw(cleaned)
    }

    func sendInterrupt() {
        guard masterFD >= 0 else { return }

        // 1. Send SIGINT to the foreground process group if one is running
        let fgPGID = tcgetpgrp(masterFD)
        if fgPGID > 0 && fgPGID != getpgrp() {
            kill(-fgPGID, SIGINT)
        }
        // 2. Also send Ctrl+C (0x03) byte through PTY line discipline
        sendRaw("\u{03}")
    }

    func clear() {
        currentTextStorage = NSMutableAttributedString()
        cursorOffset = 0
        ansiState.escapeBuffer = ""
        ansiState.inEscape = false
        renderedOutput = NSAttributedString(string: "")
        outputVersion += 1
        // Ask shell to redraw prompt cleanly
        if isRunning {
            sendRaw("\u{0C}")
        }
    }

    /// Streams output from captured command runs directly into the Terminal Drawer view.
    func appendExternalOutput(_ text: String) {
        guard let data = text.data(using: .utf8), !data.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            self?.enqueueChunk(data)
        }
    }

    private func startForegroundMonitor() {
        foregroundTimer?.invalidate()
        foregroundTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in
            guard let self, self.masterFD >= 0, self.shellPID > 0 else {
                self?.hasActiveForegroundProcess = false
                return
            }
            let fgPGID = tcgetpgrp(self.masterFD)
            let active = fgPGID > 0 && fgPGID != self.shellPID
            if self.hasActiveForegroundProcess != active {
                self.hasActiveForegroundProcess = active
            }

            // Reap shell if it exited
            var status: Int32 = 0
            if waitpid(self.shellPID, &status, WNOHANG) == self.shellPID {
                self.stopSession()
                self.appendPlainText("\n[Process exited]\n")
            }
        }
    }

    private func readAvailableBytes() {
        guard masterFD >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = read(masterFD, &buffer, buffer.count)
            if count > 0 {
                let chunk = Data(buffer[0 ..< count])
                DispatchQueue.main.async { [weak self] in
                    self?.enqueueChunk(chunk)
                }
            } else if count == 0 {
                DispatchQueue.main.async { [weak self] in
                    self?.stopSession()
                    self?.appendPlainText("\n[Shell closed]\n")
                }
                break
            } else {
                if errno != EAGAIN && errno != EWOULDBLOCK {
                    break
                }
                break
            }
        }
    }

    private func enqueueChunk(_ data: Data) {
        pendingChunks.append(data)
        guard !isFlushScheduled else { return }
        isFlushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
            self?.flushPendingChunks()
        }
    }

    private func flushPendingChunks() {
        isFlushScheduled = false
        guard !pendingChunks.isEmpty else { return }
        var combined = Data()
        for chunk in pendingChunks {
            combined.append(chunk)
        }
        pendingChunks.removeAll()

        let text = String(decoding: combined, as: UTF8.self)
        processANSIString(text)

        // Cap buffer length to keep memory minimal
        if currentTextStorage.length > maxCharacters {
            let trimCount = currentTextStorage.length - maxCharacters + 20_000
            currentTextStorage.deleteCharacters(in: NSRange(location: 0, length: trimCount))
            cursorOffset = max(0, cursorOffset - trimCount)
        }

        renderedOutput = currentTextStorage.copy() as! NSAttributedString
        outputVersion += 1
    }

    private func appendPlainText(_ text: String) {
        let attrs = currentAttributes()
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        currentTextStorage.append(attrStr)
        cursorOffset = currentTextStorage.length
        renderedOutput = currentTextStorage.copy() as! NSAttributedString
        outputVersion += 1
    }

    private func currentAttributes() -> [NSAttributedString.Key: Any] {
        let defaultFG = isDarkTheme
            ? NSColor(calibratedRed: 0.89, green: 0.91, blue: 0.94, alpha: 1.0)
            : NSColor(calibratedRed: 0.12, green: 0.13, blue: 0.15, alpha: 1.0)

        var fg = ansiState.foreground ?? defaultFG
        if ansiState.isDim {
            fg = fg.withAlphaComponent(0.6)
        }

        let font: NSFont = ansiState.isBold
            ? NSFont.monospacedSystemFont(ofSize: currentFont.pointSize, weight: .semibold)
            : currentFont

        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: fg
        ]
        if let bg = ansiState.background {
            attrs[.backgroundColor] = bg
        }
        if ansiState.isUnderline {
            attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        return attrs
    }

    private func processANSIString(_ input: String) {
        currentTextStorage.beginEditing()
        defer { currentTextStorage.endEditing() }

        var plainRun = ""

        func flushPlainRun() {
            guard !plainRun.isEmpty else { return }
            let attrs = currentAttributes()
            let piece = NSAttributedString(string: plainRun, attributes: attrs)
            let pieceLen = (plainRun as NSString).length

            if cursorOffset >= currentTextStorage.length {
                currentTextStorage.append(piece)
                cursorOffset = currentTextStorage.length
            } else {
                let overwriteLen = min(pieceLen, currentTextStorage.length - cursorOffset)
                // Don't overwrite newlines when using carriage return
                let existingSlice = (currentTextStorage.string as NSString).substring(with: NSRange(location: cursorOffset, length: overwriteLen)) as NSString
                let nlRange = existingSlice.range(of: "\n")
                if nlRange.location != NSNotFound {
                    currentTextStorage.replaceCharacters(in: NSRange(location: cursorOffset, length: nlRange.location), with: piece)
                } else {
                    currentTextStorage.replaceCharacters(in: NSRange(location: cursorOffset, length: overwriteLen), with: piece)
                }
                cursorOffset += pieceLen
            }
            plainRun = ""
        }

        for scalar in input.unicodeScalars {
            if ansiState.inEscape {
                ansiState.escapeBuffer.unicodeScalars.append(scalar)
                if isEscapeTerminator(scalar, buffer: ansiState.escapeBuffer) {
                    handleEscapeSequence(ansiState.escapeBuffer)
                    ansiState.escapeBuffer = ""
                    ansiState.inEscape = false
                } else if ansiState.escapeBuffer.count > 128 {
                    ansiState.escapeBuffer = ""
                    ansiState.inEscape = false
                }
                continue
            }

            switch scalar.value {
            case 0x1B: // ESC
                flushPlainRun()
                ansiState.inEscape = true
                ansiState.escapeBuffer = ""
            case 0x07: // BEL
                continue
            case 0x08: // Backspace
                flushPlainRun()
                if cursorOffset > 0 {
                    cursorOffset -= 1
                }
            case 0x0D: // CR
                flushPlainRun()
                let str = currentTextStorage.string as NSString
                let searchRange = NSRange(location: 0, length: min(cursorOffset, str.length))
                let lastNL = str.range(of: "\n", options: .backwards, range: searchRange)
                cursorOffset = lastNL.location == NSNotFound ? 0 : lastNL.location + 1
            case 0x0A: // LF
                flushPlainRun()
                cursorOffset = currentTextStorage.length
                let nl = NSAttributedString(string: "\n", attributes: currentAttributes())
                currentTextStorage.append(nl)
                cursorOffset = currentTextStorage.length
            case 0x0C: // FF (form feed)
                flushPlainRun()
                currentTextStorage.setAttributedString(NSAttributedString(string: ""))
                cursorOffset = 0
            default:
                if scalar.value >= 0x20 || scalar == "\t" {
                    plainRun.unicodeScalars.append(scalar)
                }
            }
        }
        flushPlainRun()
    }

    private func isEscapeTerminator(_ scalar: Unicode.Scalar, buffer: String) -> Bool {
        if buffer.hasPrefix("[") {
            // CSI sequence ends with byte in 0x40...0x7E
            return scalar.value >= 0x40 && scalar.value <= 0x7E
        } else if buffer.hasPrefix("]") {
            // OSC sequence ends with BEL (0x07) or backslash after ESC
            return scalar.value == 0x07 || buffer.hasSuffix("\u{1B}\\") || (scalar == "\\" && buffer.count > 2)
        } else {
            return buffer.count >= 1
        }
    }

    private func handleEscapeSequence(_ seq: String) {
        if seq.hasPrefix("[") && seq.count >= 2 {
            let finalChar = seq.last!
            let paramsRaw = String(seq.dropFirst().dropLast())
            let cleanedParams = paramsRaw.trimmingCharacters(in: CharacterSet(charactersIn: "?"))

            switch finalChar {
            case "m":
                applySGR(cleanedParams)
            case "J":
                let mode = Int(cleanedParams) ?? 0
                if mode == 2 || mode == 3 {
                    currentTextStorage.setAttributedString(NSAttributedString(string: ""))
                    cursorOffset = 0
                } else if mode == 0 && cursorOffset < currentTextStorage.length {
                    currentTextStorage.deleteCharacters(in: NSRange(location: cursorOffset, length: currentTextStorage.length - cursorOffset))
                }
            case "K":
                let str = currentTextStorage.string as NSString
                let lineEndRange = str.range(of: "\n", options: [], range: NSRange(location: cursorOffset, length: max(0, str.length - cursorOffset)))
                let end = lineEndRange.location == NSNotFound ? str.length : lineEndRange.location
                if end > cursorOffset {
                    currentTextStorage.deleteCharacters(in: NSRange(location: cursorOffset, length: end - cursorOffset))
                }
            case "D":
                let step = max(1, Int(cleanedParams) ?? 1)
                cursorOffset = max(0, cursorOffset - step)
            case "C":
                let step = max(1, Int(cleanedParams) ?? 1)
                cursorOffset = min(currentTextStorage.length, cursorOffset + step)
            default:
                break
            }
        }
    }

    private func applySGR(_ paramsString: String) {
        let codes = paramsString.isEmpty ? [0] : paramsString.split(separator: ";").compactMap { Int($0) }
        var i = 0
        while i < codes.count {
            let code = codes[i]
            switch code {
            case 0:
                ansiState.foreground = nil
                ansiState.background = nil
                ansiState.isBold = false
                ansiState.isDim = false
                ansiState.isUnderline = false
            case 1: ansiState.isBold = true
            case 2: ansiState.isDim = true
            case 4: ansiState.isUnderline = true
            case 22:
                ansiState.isBold = false
                ansiState.isDim = false
            case 24: ansiState.isUnderline = false
            case 30...37: ansiState.foreground = standardColor(code - 30, bright: false)
            case 39: ansiState.foreground = nil
            case 40...47: ansiState.background = standardColor(code - 40, bright: false)
            case 49: ansiState.background = nil
            case 90...97: ansiState.foreground = standardColor(code - 90, bright: true)
            case 100...107: ansiState.background = standardColor(code - 100, bright: true)
            case 38, 48:
                let isFG = (code == 38)
                if i + 2 < codes.count && codes[i + 1] == 5 {
                    let color = xterm256Color(codes[i + 2])
                    if isFG { ansiState.foreground = color } else { ansiState.background = color }
                    i += 2
                } else if i + 4 < codes.count && codes[i + 1] == 2 {
                    let r = CGFloat(max(0, min(255, codes[i + 2]))) / 255.0
                    let g = CGFloat(max(0, min(255, codes[i + 3]))) / 255.0
                    let b = CGFloat(max(0, min(255, codes[i + 4]))) / 255.0
                    let color = NSColor(calibratedRed: r, green: g, blue: b, alpha: 1.0)
                    if isFG { ansiState.foreground = color } else { ansiState.background = color }
                    i += 4
                }
            default:
                break
            }
            i += 1
        }
    }

    private func standardColor(_ idx: Int, bright: Bool) -> NSColor {
        let darkPalette: [NSColor] = [
            NSColor(calibratedRed: 0.25, green: 0.27, blue: 0.31, alpha: 1),
            NSColor(calibratedRed: 0.92, green: 0.36, blue: 0.36, alpha: 1),
            NSColor(calibratedRed: 0.34, green: 0.80, blue: 0.48, alpha: 1),
            NSColor(calibratedRed: 0.94, green: 0.78, blue: 0.34, alpha: 1),
            NSColor(calibratedRed: 0.36, green: 0.65, blue: 0.98, alpha: 1),
            NSColor(calibratedRed: 0.78, green: 0.48, blue: 0.96, alpha: 1),
            NSColor(calibratedRed: 0.32, green: 0.82, blue: 0.86, alpha: 1),
            NSColor(calibratedRed: 0.86, green: 0.88, blue: 0.90, alpha: 1)
        ]
        let brightPalette: [NSColor] = [
            NSColor(calibratedRed: 0.48, green: 0.52, blue: 0.58, alpha: 1),
            NSColor(calibratedRed: 1.00, green: 0.48, blue: 0.48, alpha: 1),
            NSColor(calibratedRed: 0.48, green: 0.91, blue: 0.59, alpha: 1),
            NSColor(calibratedRed: 1.00, green: 0.89, blue: 0.48, alpha: 1),
            NSColor(calibratedRed: 0.52, green: 0.76, blue: 1.00, alpha: 1),
            NSColor(calibratedRed: 0.88, green: 0.62, blue: 1.00, alpha: 1),
            NSColor(calibratedRed: 0.48, green: 0.93, blue: 0.96, alpha: 1),
            NSColor(calibratedRed: 1.00, green: 1.00, blue: 1.00, alpha: 1)
        ]
        let set = bright ? brightPalette : darkPalette
        return set[max(0, min(set.count - 1, idx))]
    }

    private func xterm256Color(_ index: Int) -> NSColor {
        if index < 8 { return standardColor(index, bright: false) }
        if index < 16 { return standardColor(index - 8, bright: true) }
        if index < 232 {
            let i = index - 16
            let r = i / 36
            let g = (i % 36) / 6
            let b = i % 6
            let map: [CGFloat] = [0, 95, 135, 175, 215, 255]
            return NSColor(calibratedRed: map[r] / 255, green: map[g] / 255, blue: map[b] / 255, alpha: 1)
        }
        let gray = CGFloat(8 + (index - 232) * 10) / 255.0
        return NSColor(calibratedRed: gray, green: gray, blue: gray, alpha: 1)
    }
}
