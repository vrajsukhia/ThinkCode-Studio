import Darwin
import Foundation

struct CommandExecutionResult {
    let exitCode: Int32
    let cleanOutput: String
    let lineCount: Int
    let wasStopped: Bool
    let wasSkipped: Bool
    let durationSeconds: TimeInterval
}

final class RunningCommandHandle {
    private let process: Process
    private let lock = NSLock()
    private var _wasStopped = false
    private var _wasSkipped = false
    private var _completed = false

    init(process: Process) {
        self.process = process
    }

    var wasStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _wasStopped
    }

    var wasSkipped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _wasSkipped
    }

    func markCompletedOnce() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if _completed { return false }
        _completed = true
        return true
    }

    func stop() {
        lock.lock()
        _wasStopped = true
        lock.unlock()

        guard process.isRunning else { return }
        let pid = process.processIdentifier
        // Send SIGINT cleanly (matches Ctrl+C)
        process.interrupt()
        if pid > 0 {
            kill(pid, SIGINT)
        }
        // Escalate to SIGTERM if still alive after 1.5s
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) { [process] in
            if process.isRunning {
                process.terminate()
            }
        }
    }

    func skip() {
        lock.lock()
        _wasSkipped = true
        lock.unlock()

        if process.isRunning {
            let pid = process.processIdentifier
            process.interrupt()
            if pid > 0 {
                kill(pid, SIGINT)
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) { [process] in
                if process.isRunning {
                    process.terminate()
                }
            }
        }
    }
}

enum CommandRunnerService {
    static let maxCapturedBytes = 96_000
    static let maxReturnedLines = 120

    @discardableResult
    static func run(
        command: String,
        workingDirectory: URL?,
        onOutputChunk: @escaping (String) -> Void,
        onCompletion: @escaping (CommandExecutionResult) -> Void
    ) -> RunningCommandHandle {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.currentDirectoryURL = workingDirectory ?? FileManager.default.homeDirectoryForCurrentUser

        var env = ProcessInfo.processInfo.environment
        let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(existingPath)"
        env["TERM"] = "xterm-256color"
        env["FORCE_COLOR"] = "0"
        env["CLICOLOR"] = "0"
        env["PYTHONUNBUFFERED"] = "1"
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice

        let handle = RunningCommandHandle(process: process)
        let startedAt = Date()
        let bufferLock = NSLock()
        var rawCapturedData = Data()

        func appendCaptured(_ data: Data) {
            guard !data.isEmpty else { return }
            bufferLock.lock()
            rawCapturedData.append(data)
            if rawCapturedData.count > maxCapturedBytes {
                let dropCount = rawCapturedData.count - maxCapturedBytes
                rawCapturedData = Data(rawCapturedData.dropFirst(dropCount))
            }
            bufferLock.unlock()

            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async {
                onOutputChunk(text)
            }
        }

        let readHandle = pipe.fileHandleForReading
        readHandle.readabilityHandler = { fh in
            let chunk = fh.availableData
            if !chunk.isEmpty {
                appendCaptured(chunk)
            } else {
                fh.readabilityHandler = nil
            }
        }

        process.terminationHandler = { proc in
            readHandle.readabilityHandler = nil
            let tail = readHandle.readDataToEndOfFile()
            if !tail.isEmpty {
                appendCaptured(tail)
            }

            guard handle.markCompletedOnce() else { return }

            bufferLock.lock()
            let finalRaw = String(decoding: rawCapturedData, as: UTF8.self)
            bufferLock.unlock()

            let stripped = stripANSI(from: finalRaw)
            let (trimmedText, lineCount) = lastLines(of: stripped, maxLines: maxReturnedLines)
            let elapsed = Date().timeIntervalSince(startedAt)

            let result = CommandExecutionResult(
                exitCode: proc.terminationStatus,
                cleanOutput: trimmedText,
                lineCount: lineCount,
                wasStopped: handle.wasStopped,
                wasSkipped: handle.wasSkipped,
                durationSeconds: elapsed
            )
            DispatchQueue.main.async {
                onCompletion(result)
            }
        }

        do {
            try process.run()
        } catch {
            readHandle.readabilityHandler = nil
            if handle.markCompletedOnce() {
                let msg = "Failed to launch command: \(error.localizedDescription)"
                DispatchQueue.main.async {
                    onOutputChunk(msg + "\n")
                    onCompletion(
                        CommandExecutionResult(
                            exitCode: 127,
                            cleanOutput: msg,
                            lineCount: 1,
                            wasStopped: false,
                            wasSkipped: false,
                            durationSeconds: Date().timeIntervalSince(startedAt)
                        )
                    )
                }
            }
        }

        return handle
    }

    static func stripANSI(from text: String) -> String {
        var cleaned = text.replacingOccurrences(of: "\r\n", with: "\n")
        // Remove CSI escape sequences (e.g. colors, cursor movement)
        cleaned = cleaned.replacingOccurrences(
            of: #"\u{001B}\[[0-9;?]*[ -/]*[@-~]"#,
            with: "",
            options: .regularExpression
        )
        // Remove OSC escape sequences (e.g. window title)
        cleaned = cleaned.replacingOccurrences(
            of: #"\u{001B}\][^\u{0007}\u{001B}]*(?:\u{0007}|\u{001B}\\)"#,
            with: "",
            options: .regularExpression
        )
        // Remove bare carriage returns by keeping text after last \r on a line
        let lines = cleaned.components(separatedBy: "\n").map { line -> String in
            if let lastCR = line.lastIndex(of: "\r") {
                return String(line[line.index(after: lastCR)...])
            }
            return line
        }
        return lines.joined(separator: "\n")
    }

    static func lastLines(of text: String, maxLines: Int) -> (text: String, lineCount: Int) {
        var lines = text.components(separatedBy: "\n")
        while lines.last?.isEmpty == true {
            lines.removeLast()
        }
        guard !lines.isEmpty else { return ("", 0) }
        if lines.count > maxLines {
            let sliced = Array(lines.suffix(maxLines))
            let note = "… (showing last \(maxLines) of \(lines.count) lines)"
            return (([note] + sliced).joined(separator: "\n"), sliced.count)
        }
        return (lines.joined(separator: "\n"), lines.count)
    }
}
