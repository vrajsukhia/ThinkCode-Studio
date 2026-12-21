import Foundation

enum LLMError: LocalizedError {
    case invalidURL(String)
    case httpError(Int, String)
    case missingAPIKey(String)
    case connectionFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return "Invalid API endpoint URL: \(raw)"
        case .httpError(let code, let body):
            let clipped = body.count > 260 ? String(body.prefix(260)) + "…" : body
            return "Server returned HTTP \(code): \(clipped)"
        case .missingAPIKey(let provider):
            return "\(provider) requires an API key. Open Provider Settings to add one securely in Keychain."
        case .connectionFailed(let msg):
            return msg
        }
    }
}

struct LLMStreamDelta {
    var contentDelta: String = ""
    var reasoningDelta: String = ""
    var finishReason: String?
}

struct RawToolInvocation: Equatable {
    let id: String
    let name: String
    let rawJSON: String
}

struct LLMStreamResult {
    var toolCalls: [RawToolInvocation] = []
    var finishReason: String?
}

enum ParsedToolKind: Equatable {
    case searchCode(query: String, filePattern: String?)
    case listProjectFiles(directory: String?, maxDepth: Int)
    case readFileRange(path: String, startLine: Int, endLine: Int?)
    case readFile(path: String, explanation: String?)
    case editFile(path: String, content: String, explanation: String?)
    case createFile(path: String, content: String, explanation: String?)
    case runCommand(command: String, explanation: String?)

    var isReadOnlyAutoRunnable: Bool {
        switch self {
        case .searchCode, .listProjectFiles, .readFileRange:
            return true
        case .readFile, .editFile, .createFile, .runCommand:
            return false
        }
    }

    var canonicalName: String {
        switch self {
        case .searchCode: return "search_code"
        case .listProjectFiles: return "list_project_files"
        case .readFileRange: return "read_file_range"
        case .readFile: return "read_file"
        case .editFile: return "edit_file"
        case .createFile: return "write_file"
        case .runCommand: return "run_command"
        }
    }
}

struct ParsedActionBlock {
    let kind: ActionKind
    let path: String?
    let explanation: String?
    let content: String?
    let command: String?
}

struct ExtractedResponse {
    let cleanText: String
    let toolCalls: [ParsedToolKind]
    let actions: [ParsedActionBlock]
}

final class ThinkTagStreamSplitter {
    private enum Mode {
        case normal
        case afterMessageModel
        case xmlThinking
        case inklingThinking
        case inklingText
        case inklingToolInvoke

        var isThinking: Bool {
            switch self {
            case .xmlThinking, .inklingThinking: return true
            case .normal, .afterMessageModel, .inklingText, .inklingToolInvoke: return false
            }
        }
    }

    private enum Token: String, CaseIterable {
        case xmlThinkOpen = "<think>"
        case xmlThinkClose = "</think>"
        case inklingThinkingOpen = "<|content_thinking|>"
        case inklingTextOpen = "<|content_text|>"
        case inklingToolInvokeOpen = "<|content_invoke_tool_json|>"
        case inklingEndMessage = "<|end_message|>"
        case inklingMessageModel = "<|message_model|>"
        case inklingEndSampling = "<|content_model_end_sampling|>"
    }

    private var mode: Mode = .normal
    private var buffer = ""
    private var pendingModelHeader = ""
    private var pendingToolName = ""
    private var pendingToolJSON = ""
    private var stripLeadingNewline = false

    func consume(_ chunk: String) -> (content: String, thinking: String, toolCalls: [RawToolInvocation], isCurrentlyThinking: Bool) {
        buffer.append(chunk)
        var contentOut = ""
        var thinkingOut = ""
        var toolCallsOut: [RawToolInvocation] = []

        func emit(_ slice: Substring) {
            guard !slice.isEmpty else { return }
            let raw = String(slice)

            switch mode {
            case .inklingToolInvoke:
                pendingToolJSON.append(raw)
                return

            case .afterMessageModel:
                pendingModelHeader.append(raw)
                // Hold short identifier-like header until we know whether <|content_invoke_tool_json|> follows
                let trimmed = pendingModelHeader.trimmingCharacters(in: .whitespacesAndNewlines)
                let looksLikeToolName = pendingModelHeader.count <= 48
                    && !pendingModelHeader.contains("\n")
                    && trimmed.range(of: #"^[A-Za-z0-9_.\-]*$"#, options: .regularExpression) != nil
                if !looksLikeToolName {
                    contentOut.append(pendingModelHeader)
                    pendingModelHeader = ""
                    mode = .normal
                    stripLeadingNewline = false
                }
                return

            case .xmlThinking, .inklingThinking:
                var text = raw
                if stripLeadingNewline {
                    while text.hasPrefix("\r") || text.hasPrefix("\n") {
                        text.removeFirst()
                    }
                    if !text.isEmpty { stripLeadingNewline = false }
                }
                if !text.isEmpty { thinkingOut.append(text) }

            case .normal, .inklingText:
                var text = raw
                if stripLeadingNewline {
                    while text.hasPrefix("\r") || text.hasPrefix("\n") {
                        text.removeFirst()
                    }
                    if !text.isEmpty { stripLeadingNewline = false }
                }
                if !text.isEmpty { contentOut.append(text) }
            }
        }

        func finalizeToolCallIfReady() {
            let trimmedJSON = pendingToolJSON.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedJSON.isEmpty {
                let fallbackName = pendingToolName.trimmingCharacters(in: .whitespacesAndNewlines)
                toolCallsOut.append(
                    RawToolInvocation(
                        id: "inkling-\(UUID().uuidString.prefix(8))",
                        name: fallbackName,
                        rawJSON: trimmedJSON
                    )
                )
            }
            pendingToolName = ""
            pendingToolJSON = ""
        }

        while !buffer.isEmpty {
            if let next = earliestToken(in: buffer) {
                emit(buffer[..<next.range.lowerBound])
                buffer.removeSubrange(..<next.range.upperBound)

                switch next.token {
                case .xmlThinkOpen:
                    pendingModelHeader = ""
                    mode = .xmlThinking
                    stripLeadingNewline = true

                case .xmlThinkClose:
                    mode = .normal
                    stripLeadingNewline = true

                case .inklingMessageModel:
                    if mode == .inklingToolInvoke {
                        finalizeToolCallIfReady()
                    }
                    pendingModelHeader = ""
                    mode = .afterMessageModel
                    stripLeadingNewline = true

                case .inklingThinkingOpen:
                    pendingModelHeader = ""
                    mode = .inklingThinking
                    stripLeadingNewline = true

                case .inklingTextOpen:
                    pendingModelHeader = ""
                    mode = .inklingText
                    stripLeadingNewline = true

                case .inklingToolInvokeOpen:
                    pendingToolName = pendingModelHeader.trimmingCharacters(in: .whitespacesAndNewlines)
                    pendingModelHeader = ""
                    pendingToolJSON = ""
                    mode = .inklingToolInvoke
                    stripLeadingNewline = false

                case .inklingEndMessage:
                    if mode == .inklingToolInvoke {
                        finalizeToolCallIfReady()
                        mode = .normal
                    } else if mode == .inklingThinking || mode == .inklingText || mode == .afterMessageModel {
                        pendingModelHeader = ""
                        mode = .normal
                    }
                    stripLeadingNewline = true

                case .inklingEndSampling:
                    if mode == .inklingToolInvoke {
                        finalizeToolCallIfReady()
                        mode = .normal
                    } else if mode == .afterMessageModel {
                        pendingModelHeader = ""
                        mode = .normal
                    }
                    stripLeadingNewline = true
                }
            } else {
                let holdback = longestTokenPrefixSuffixLength(in: buffer)
                let emitCount = buffer.count - holdback
                if emitCount > 0 {
                    let splitIndex = buffer.index(buffer.startIndex, offsetBy: emitCount)
                    emit(buffer[..<splitIndex])
                    buffer.removeSubrange(..<splitIndex)
                }
                break
            }
        }

        return (contentOut, thinkingOut, toolCallsOut, mode.isThinking)
    }

    func flush() -> (content: String, thinking: String, toolCalls: [RawToolInvocation]) {
        defer {
            buffer = ""
            pendingModelHeader = ""
            pendingToolName = ""
            pendingToolJSON = ""
            mode = .normal
            stripLeadingNewline = false
        }

        var toolCallsOut: [RawToolInvocation] = []
        if mode == .inklingToolInvoke {
            let combined = Self.stripControlTokens(from: pendingToolJSON + buffer).trimmingCharacters(in: .whitespacesAndNewlines)
            if !combined.isEmpty {
                toolCallsOut.append(
                    RawToolInvocation(
                        id: "inkling-\(UUID().uuidString.prefix(8))",
                        name: pendingToolName.trimmingCharacters(in: .whitespacesAndNewlines),
                        rawJSON: combined
                    )
                )
            }
            return ("", "", toolCallsOut)
        }

        var remainder = Self.stripControlTokens(from: (mode == .afterMessageModel ? pendingModelHeader : "") + buffer)
        if stripLeadingNewline {
            while remainder.hasPrefix("\r") || remainder.hasPrefix("\n") {
                remainder.removeFirst()
            }
        }
        if mode.isThinking {
            return ("", remainder, toolCallsOut)
        } else {
            return (remainder, "", toolCallsOut)
        }
    }

    static func stripControlTokens(from text: String) -> String {
        var result = text
        for token in Token.allCases {
            result = result.replacingOccurrences(of: token.rawValue, with: "", options: .caseInsensitive)
        }
        return result
    }

    private func earliestToken(in text: String) -> (token: Token, range: Range<String.Index>)? {
        var best: (token: Token, range: Range<String.Index>)?
        for token in Token.allCases {
            if let range = text.range(of: token.rawValue, options: .caseInsensitive) {
                if let current = best {
                    if range.lowerBound < current.range.lowerBound {
                        best = (token, range)
                    }
                } else {
                    best = (token, range)
                }
            }
        }
        return best
    }

    private func longestTokenPrefixSuffixLength(in text: String) -> Int {
        guard text.contains("<") else { return 0 }
        let lower = text.lowercased()
        let maxTokenLen = Token.allCases.map(\.rawValue.count).max() ?? 0
        let maxCheck = min(lower.count, maxTokenLen - 1)
        guard maxCheck > 0 else { return 0 }

        for length in stride(from: maxCheck, through: 1, by: -1) {
            let start = lower.index(lower.endIndex, offsetBy: -length)
            let suffix = lower[start...]
            for token in Token.allCases {
                let raw = token.rawValue.lowercased()
                if raw.count > length && raw.hasPrefix(suffix) {
                    return length
                }
            }
        }
        return 0
    }
}

enum ActionBlockParser {
    // Convert normalized OpenAI or Inkling 2 raw tool JSON into typed ParsedToolKind (enforcing Think vs Code Mode)
    static func parseRawToolCall(_ raw: RawToolInvocation, mode: WorkspaceMode) -> ParsedToolKind? {
        let jsonString = raw.rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = jsonString.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        // Inkling 2 format uses {"name":"...","args":{...}}; OpenAI tool_calls passes raw args dict directly
        let jsonName = (object["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let toolName = ((jsonName?.isEmpty == false) ? jsonName! : raw.name).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let args: [String: Any]
        if let nestedArgs = object["args"] as? [String: Any] {
            args = nestedArgs
        } else if let nestedArguments = object["arguments"] as? [String: Any] {
            args = nestedArguments
        } else if let argString = (object["arguments"] as? String) ?? (object["args"] as? String),
                  let argData = argString.data(using: .utf8),
                  let parsedArgDict = try? JSONSerialization.jsonObject(with: argData) as? [String: Any] {
            args = parsedArgDict
        } else {
            args = object
        }

        return buildToolKind(name: toolName, args: args, mode: mode)
    }

    private static func buildToolKind(name: String, args: [String: Any], mode: WorkspaceMode) -> ParsedToolKind? {
        func stringVal(_ keys: String...) -> String? {
            for key in keys {
                if let val = args[key] as? String {
                    let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return val }
                }
            }
            return nil
        }

        func intVal(_ keys: String...) -> Int? {
            for key in keys {
                if let num = args[key] as? Int { return num }
                if let dbl = args[key] as? Double { return Int(dbl) }
                if let str = args[key] as? String, let parsed = Int(str.trimmingCharacters(in: .whitespaces)) {
                    return parsed
                }
            }
            return nil
        }

        switch name {
        case "search_code", "search", "grep", "ripgrep":
            guard let query = stringVal("query", "pattern", "q") else { return nil }
            return .searchCode(query: query, filePattern: stringVal("file_pattern", "glob", "pattern_glob", "include"))

        case "list_project_files", "list_files", "list_dir", "list_directory":
            let dir = stringVal("directory", "dir", "path")
            let depth = intVal("max_depth", "depth") ?? 3
            return .listProjectFiles(directory: dir, maxDepth: depth)

        case "read_file_range", "read_lines":
            guard let path = stringVal("path", "file", "file_path") else { return nil }
            let start = intVal("start_line", "start", "from_line") ?? 1
            let end = intVal("end_line", "end", "to_line")
            return .readFileRange(path: path, startLine: start, endLine: end)

        case "read_file":
            guard let path = stringVal("path", "file", "file_path") else { return nil }
            if let start = intVal("start_line", "start") {
                return .readFileRange(path: path, startLine: start, endLine: intVal("end_line", "end"))
            }
            return .readFile(path: path, explanation: stringVal("explanation", "reason"))

        case "edit_file", "propose_edit":
            guard mode.allowsEditsAndCommands,
                  let path = stringVal("path", "file", "file_path"),
                  let content = args["content"] as? String ?? args["new_content"] as? String else { return nil }
            return .editFile(path: path, content: content, explanation: stringVal("explanation", "summary", "reason"))

        case "write_file", "create_file":
            guard mode.allowsEditsAndCommands,
                  let path = stringVal("path", "file", "file_path"),
                  let content = args["content"] as? String else { return nil }
            return .createFile(path: path, content: content, explanation: stringVal("explanation", "summary", "reason"))

        case "run_command", "bash", "shell", "execute_command":
            guard mode.allowsEditsAndCommands,
                  let cmd = stringVal("command", "cmd")?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !cmd.isEmpty else { return nil }
            return .runCommand(command: cmd, explanation: stringVal("explanation", "reason"))

        default:
            return nil
        }
    }

    static func extract(from text: String, mode: WorkspaceMode, streamedToolCalls: [RawToolInvocation] = []) -> ExtractedResponse {
        var remaining = text
        var toolCalls: [ParsedToolKind] = []
        var actions: [ParsedActionBlock] = []

        // 0. Parse any streamed OpenAI / Inkling 2 raw tool invocations first
        for raw in streamedToolCalls {
            if let parsed = parseRawToolCall(raw, mode: mode) {
                toolCalls.append(parsed)
                if let action = toActionBlock(parsed) {
                    actions.append(action)
                }
            }
        }

        // 0b. Fallback: parse inline Inkling 2 tool format if present in unsplit text
        remaining = replaceMatches(
            in: remaining,
            pattern: #"(?:<\|message_model\|>\s*([A-Za-z0-9_.\-]+)\s*)?<\|content_invoke_tool_json\|>([\s\S]*?)(?:<\|end_message\|>|<\|content_model_end_sampling\|>|$)"#,
            options: [.caseInsensitive]
        ) { match, source in
            let fallbackName = capture(1, match, in: source) ?? ""
            let rawJSON = capture(2, match, in: source) ?? ""
            let raw = RawToolInvocation(id: "inkling-fallback-\(UUID().uuidString.prefix(8))", name: fallbackName, rawJSON: rawJSON)
            if let parsed = parseRawToolCall(raw, mode: mode) {
                toolCalls.append(parsed)
                if let action = toActionBlock(parsed) {
                    actions.append(action)
                }
            }
            return ""
        }

        // 1. <search_code query="..." file_pattern="..." />
        remaining = replaceMatches(
            in: remaining,
            pattern: #"<search_code\s+([^>]*?)/?>"#,
            options: [.caseInsensitive]
        ) { match, source in
            let attrs = capture(1, match, in: source) ?? ""
            if let query = attribute("query", in: attrs) ?? attribute("pattern", in: attrs) {
                toolCalls.append(.searchCode(
                    query: query,
                    filePattern: attribute("file_pattern", in: attrs) ?? attribute("glob", in: attrs)
                ))
            }
            return ""
        }

        // 2. <list_project_files directory="..." max_depth="3" />
        remaining = replaceMatches(
            in: remaining,
            pattern: #"<list_project_files(?:\s+([^>]*?))?/?>"#,
            options: [.caseInsensitive]
        ) { match, source in
            let attrs = capture(1, match, in: source) ?? ""
            let dir = attribute("directory", in: attrs) ?? attribute("path", in: attrs)
            let depth = attribute("max_depth", in: attrs).flatMap(Int.init) ?? 3
            toolCalls.append(.listProjectFiles(directory: dir, maxDepth: depth))
            return ""
        }

        // 3. <read_file_range path="..." start_line="1" end_line="120" />
        remaining = replaceMatches(
            in: remaining,
            pattern: #"<read_file_range\s+([^>]*?)/?>"#,
            options: [.caseInsensitive]
        ) { match, source in
            let attrs = capture(1, match, in: source) ?? ""
            if let path = attribute("path", in: attrs) {
                let start = attribute("start_line", in: attrs).flatMap(Int.init) ?? 1
                let end = attribute("end_line", in: attrs).flatMap(Int.init)
                toolCalls.append(.readFileRange(path: path, startLine: start, endLine: end))
            }
            return ""
        }

        // 4. Self-closing <read_file path="..." />
        remaining = replaceMatches(
            in: remaining,
            pattern: #"<read_file\s+path="([^"]+)"(?:\s+explanation="([^"]*)")?\s*/?>"#,
            options: [.caseInsensitive]
        ) { match, source in
            let path = capture(1, match, in: source)
            let explanation = capture(2, match, in: source)
            if let path, !path.isEmpty {
                let parsed = ParsedToolKind.readFile(path: path, explanation: explanation?.isEmpty == false ? explanation : "Read project file for context")
                toolCalls.append(parsed)
                if let action = toActionBlock(parsed) { actions.append(action) }
            }
            return ""
        }

        // Also handle paired <read_file path="..."></read_file>
        remaining = replaceMatches(
            in: remaining,
            pattern: #"<read_file\s+path="([^"]+)"(?:\s+explanation="([^"]*)")?\s*>[\s\S]*?</read_file>"#,
            options: [.caseInsensitive]
        ) { match, source in
            let path = capture(1, match, in: source)
            let explanation = capture(2, match, in: source)
            if let path, !path.isEmpty, !actions.contains(where: { $0.kind == .readFile && $0.path == path }) {
                let parsed = ParsedToolKind.readFile(path: path, explanation: explanation?.isEmpty == false ? explanation : "Read project file for context")
                toolCalls.append(parsed)
                if let action = toActionBlock(parsed) { actions.append(action) }
            }
            return ""
        }

        if mode.allowsEditsAndCommands {
            // 5. <propose_edit path="..." explanation="...">...</propose_edit>
            remaining = replaceMatches(
                in: remaining,
                pattern: #"<propose_edit\s+([^>]+)>([\s\S]*?)</propose_edit>"#,
                options: [.caseInsensitive]
            ) { match, source in
                let attrs = capture(1, match, in: source) ?? ""
                let body = trimBoundaryNewlines(capture(2, match, in: source) ?? "")
                if let path = attribute("path", in: attrs) {
                    let parsed = ParsedToolKind.editFile(path: path, content: body, explanation: attribute("explanation", in: attrs))
                    toolCalls.append(parsed)
                    if let action = toActionBlock(parsed) { actions.append(action) }
                }
                return ""
            }

            // 6. <create_file path="..." explanation="...">...</create_file>
            remaining = replaceMatches(
                in: remaining,
                pattern: #"<create_file\s+([^>]+)>([\s\S]*?)</create_file>"#,
                options: [.caseInsensitive]
            ) { match, source in
                let attrs = capture(1, match, in: source) ?? ""
                let body = trimBoundaryNewlines(capture(2, match, in: source) ?? "")
                if let path = attribute("path", in: attrs) {
                    let parsed = ParsedToolKind.createFile(path: path, content: body, explanation: attribute("explanation", in: attrs))
                    toolCalls.append(parsed)
                    if let action = toActionBlock(parsed) { actions.append(action) }
                }
                return ""
            }

            // 7. <run_command explanation="...">...</run_command>
            remaining = replaceMatches(
                in: remaining,
                pattern: #"<run_command(?:\s+([^>]*))?>([\s\S]*?)</run_command>"#,
                options: [.caseInsensitive]
            ) { match, source in
                let attrs = capture(1, match, in: source) ?? ""
                let cmd = (capture(2, match, in: source) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !cmd.isEmpty {
                    let parsed = ParsedToolKind.runCommand(command: cmd, explanation: attribute("explanation", in: attrs))
                    toolCalls.append(parsed)
                    if let action = toActionBlock(parsed) { actions.append(action) }
                }
                return ""
            }
        }

        // Collapse excessive blank lines left by removed XML blocks and strip any stray control tokens
        let collapsed = ThinkTagStreamSplitter.stripControlTokens(from: remaining)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return ExtractedResponse(cleanText: collapsed, toolCalls: toolCalls, actions: actions)
    }

    private static func toActionBlock(_ parsed: ParsedToolKind) -> ParsedActionBlock? {
        switch parsed {
        case .readFile(let path, let explanation):
            return ParsedActionBlock(kind: .readFile, path: path, explanation: explanation ?? "Read project file for context", content: nil, command: nil)
        case .editFile(let path, let content, let explanation):
            return ParsedActionBlock(kind: .editFile, path: path, explanation: explanation, content: content, command: nil)
        case .createFile(let path, let content, let explanation):
            return ParsedActionBlock(kind: .createFile, path: path, explanation: explanation, content: content, command: nil)
        case .runCommand(let command, let explanation):
            return ParsedActionBlock(kind: .runCommand, path: nil, explanation: explanation, content: nil, command: command)
        case .searchCode, .listProjectFiles, .readFileRange:
            return nil
        }
    }

    private static func trimBoundaryNewlines(_ raw: String) -> String {
        var result = raw
        if result.hasPrefix("\r\n") { result.removeFirst(2) }
        else if result.hasPrefix("\n") { result.removeFirst(1) }
        if result.hasSuffix("\r\n") { result.removeLast(2) }
        else if result.hasSuffix("\n") { result.removeLast(1) }
        return result
    }

    private static func attribute(_ name: String, in text: String) -> String? {
        let pattern = "\(name)\\s*=\\s*\"([^\"]*)\""
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(location: 0, length: (text as NSString).length)
        guard let match = regex.firstMatch(in: text, options: [], range: range) else { return nil }
        return capture(1, match, in: text)
    }

    private static func capture(_ index: Int, _ match: NSTextCheckingResult, in text: String) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let range = match.range(at: index)
        guard range.location != NSNotFound else { return nil }
        return (text as NSString).substring(with: range)
    }

    private static func replaceMatches(
        in source: String,
        pattern: String,
        options: NSRegularExpression.Options,
        handler: (NSTextCheckingResult, String) -> String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return source }
        let nsSource = source as NSString
        let matches = regex.matches(in: source, options: [], range: NSRange(location: 0, length: nsSource.length))
        guard !matches.isEmpty else { return source }

        let mutable = NSMutableString(string: source)
        for match in matches.reversed() {
            let replacement = handler(match, source)
            mutable.replaceCharacters(in: match.range, with: replacement)
        }
        return mutable as String
    }
}

final class LLMClient {
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 600
        self.session = URLSession(configuration: config)
    }

    func openAIToolsSchema(for mode: WorkspaceMode) -> [[String: Any]] {
        var tools: [[String: Any]] = [
            [
                "type": "function",
                "function": [
                    "name": "search_code",
                    "description": "Fast regex/keyword search across the active project folder (returns top 40 matching file:line: snippet lines, excluding build caches and node_modules).",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "query": ["type": "string", "description": "Regex or keyword to search for."],
                            "file_pattern": ["type": "string", "description": "Optional glob pattern like *.swift or *.ts."]
                        ],
                        "required": ["query"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "list_project_files",
                    "description": "List a compact directory tree with extracted top-level symbol signatures (func, class, struct, def, export function).",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "directory": ["type": "string", "description": "Relative subdirectory path, or '.' for project root."],
                            "max_depth": ["type": "integer", "description": "Depth to traverse (1-6, default 3)."]
                        ]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "read_file_range",
                    "description": "Read a specific line range from a file (max 250 lines per call).",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "path": ["type": "string", "description": "Relative file path inside the project."],
                            "start_line": ["type": "integer", "description": "1-based start line."],
                            "end_line": ["type": "integer", "description": "1-based inclusive end line (at most 250 lines from start_line)."]
                        ],
                        "required": ["path", "start_line"]
                    ]
                ]
            ]
        ]

        if mode.allowsEditsAndCommands {
            tools.append(contentsOf: [
                [
                    "type": "function",
                    "function": [
                        "name": "edit_file",
                        "description": "Propose modifying an existing file (always reviewed by the user as a diff before saving).",
                        "parameters": [
                            "type": "object",
                            "properties": [
                                "path": ["type": "string"],
                                "content": ["type": "string", "description": "Complete updated file content."],
                                "explanation": ["type": "string"]
                            ],
                            "required": ["path", "content"]
                        ]
                    ]
                ],
                [
                    "type": "function",
                    "function": [
                        "name": "write_file",
                        "description": "Propose creating a new file (requires user approval).",
                        "parameters": [
                            "type": "object",
                            "properties": [
                                "path": ["type": "string"],
                                "content": ["type": "string"],
                                "explanation": ["type": "string"]
                            ],
                            "required": ["path", "content"]
                        ]
                    ]
                ],
                [
                    "type": "function",
                    "function": [
                        "name": "run_command",
                        "description": "Propose a shell command to run in the integrated terminal (requires user approval).",
                        "parameters": [
                            "type": "object",
                            "properties": [
                                "command": ["type": "string"],
                                "explanation": ["type": "string"]
                            ],
                            "required": ["command"]
                        ]
                    ]
                ]
            ])
        }

        return tools
    }

    func buildSystemPrompt(
        mode: WorkspaceMode,
        projectName: String?,
        projectStructure: String?,
        userRules: String? = nil,
        recentSessionMemory: String? = nil,
        workspaceStack: String? = nil
    ) -> String {
        var sections: [String] = []

        if let rules = userRules?.trimmingCharacters(in: .whitespacesAndNewlines), !rules.isEmpty {
            sections.append("""
            [USER PROFILE & STRICT RULES]
            \(rules)
            """)
        }

        if let stack = workspaceStack?.trimmingCharacters(in: .whitespacesAndNewlines), !stack.isEmpty {
            sections.append("""
            [ACTIVE WORKSPACE STACK]
            \(stack)
            Always match the active workspace's existing language, framework, and conventions unless explicitly asked to use something else.
            """)
        }

        if let memory = recentSessionMemory?.trimmingCharacters(in: .whitespacesAndNewlines), !memory.isEmpty {
            sections.append("""
            [RECENT SESSION MEMORY]
            \(memory)
            """)
        }

        var corePrompt = """
        You are ThinkCode Studio, a fast, precise, native macOS AI coding and architecture assistant.
        Give clear, concise, technically accurate responses with Markdown formatting and fenced code blocks.

        FAST WORKSPACE NAVIGATION TOOLS (auto-executed read-only, up to 8 steps per turn):
        Use these tools to inspect large repositories cleanly without wasting context:
        - `search_code(query, file_pattern)` — fast regex/keyword search (top 40 `file:line: snippet` matches).
        - `list_project_files(directory, max_depth)` — compact file tree + top-level symbol signatures.
        - `read_file_range(path, start_line, end_line)` — read up to 250 lines at a time.

        If native function calling is unavailable, you may invoke them with exact tags:
        <search_code query="regex_or_keyword" file_pattern="*.swift" />
        <list_project_files directory="." max_depth="3" />
        <read_file_range path="relative/path" start_line="1" end_line="120" />
        """

        if let projectName {
            corePrompt += "\n\nActive Project: \(projectName)"
        }
        if let projectStructure, !projectStructure.isEmpty {
            corePrompt += "\nProject File Layout:\n```\n\(projectStructure)\n```"
        }

        sections.append(corePrompt)
        var prompt = sections.joined(separator: "\n\n")

        switch mode {
        case .think:
            prompt += """

            CURRENT MODE: THINK / ARCHITECT (READ-ONLY)
            - Focus strictly on reasoning, architecture, debugging logic, trade-offs, and planning.
            - Use `search_code`, `list_project_files`, and `read_file_range` freely to verify exact code facts before answering.
            - DO NOT propose file edits, file creations, or shell commands in this mode.
            - Only if you need an entire file outside your attached context, emit:
              <read_file path="relative/path/to/file" explanation="Why you need to read it" />
            """
        case .code:
            prompt += """

            CURRENT MODE: CODE / BUILD
            - First use `search_code`, `list_project_files`, and `read_file_range` to locate the exact files and lines you need.
            - Never assume edits or commands run automatically — the user reviews and approves every change.
            - Use these exact tags (or native tool calls) to present interactive permission cards:
              1. Modify an existing file (FULL updated file content):
                 <propose_edit path="relative/path/to/file" explanation="Summary of change">
                 ...complete file content...
                 </propose_edit>
              2. Create a new file:
                 <create_file path="relative/path/to/newfile" explanation="Purpose of new file">
                 ...complete file content...
                 </create_file>
              3. Run a shell command in the integrated terminal:
                 <run_command explanation="Why this command should be run">npm test</run_command>
            - Put clear prose explaining your plan before any tags.
            """
        }

        return prompt
    }

    func streamChatCompletion(
        provider: LLMProviderConfig,
        apiKey: String?,
        mode: WorkspaceMode,
        messages: [[String: String]],
        reasoningEffort: ThinkingEffort? = nil,
        includeTools: Bool = true,
        includeReasoningEffort: Bool = true,
        onDelta: @escaping @MainActor (LLMStreamDelta) -> Void
    ) async throws -> LLMStreamResult {
        guard let url = provider.chatCompletionsURL else {
            throw LLMError.invalidURL(provider.baseURL)
        }

        if provider.kind.requiresAPIKey && (apiKey == nil || apiKey!.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            throw LLMError.missingAPIKey(provider.name)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        if provider.kind == .openrouter {
            request.setValue("ThinkCode Studio", forHTTPHeaderField: "X-Title")
        }

        var body: [String: Any] = [
            "model": provider.selectedModel,
            "messages": messages,
            "stream": true,
            "temperature": provider.temperature
        ]
        if includeReasoningEffort, let effort = reasoningEffort {
            body["reasoning_effort"] = effort.rawValue
        }
        if includeTools {
            body["tools"] = openAIToolsSchema(for: mode)
            body["tool_choice"] = "auto"
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch let err as URLError {
            if provider.isOfflineLocal {
                throw LLMError.connectionFailed(
                    "Could not reach \(provider.name) at \(provider.baseURL). Make sure Ollama is running (`ollama serve`) and model `\(provider.selectedModel)` is pulled."
                )
            }
            throw LLMError.connectionFailed(err.localizedDescription)
        }

        if let http = response as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
            var errorBody = ""
            for try await line in bytes.lines {
                errorBody.append(line + "\n")
                if errorBody.count > 1024 { break }
            }
            let trimmedError = errorBody.trimmingCharacters(in: .whitespacesAndNewlines)

            // Automatic graceful fallback if a local Ollama model/endpoint does not support OpenAI `tools`
            if includeTools && http.statusCode == 400 && trimmedError.lowercased().contains("tool") {
                return try await streamChatCompletion(
                    provider: provider,
                    apiKey: apiKey,
                    mode: mode,
                    messages: messages,
                    reasoningEffort: reasoningEffort,
                    includeTools: false,
                    includeReasoningEffort: includeReasoningEffort,
                    onDelta: onDelta
                )
            }
            // Automatic fallback if an endpoint rejects `reasoning_effort`
            if includeReasoningEffort && reasoningEffort != nil && http.statusCode == 400 && trimmedError.lowercased().contains("reasoning_effort") {
                return try await streamChatCompletion(
                    provider: provider,
                    apiKey: apiKey,
                    mode: mode,
                    messages: messages,
                    reasoningEffort: reasoningEffort,
                    includeTools: includeTools,
                    includeReasoningEffort: false,
                    onDelta: onDelta
                )
            }
            throw LLMError.httpError(http.statusCode, trimmedError)
        }

        // Accumulate streaming OpenAI tool_calls by index
        var toolCallBuffers: [Int: (id: String, name: String, arguments: String)] = [:]
        var finishReason: String?

        for try await rawLine in bytes.lines {
            try Task.checkCancellation()
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix(":") { continue }
            guard line.hasPrefix("data:") else { continue }

            let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" {
                break
            }

            guard let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            if let errObj = json["error"] as? [String: Any],
               let msg = errObj["message"] as? String {
                throw LLMError.connectionFailed(msg)
            }

            guard let choices = json["choices"] as? [[String: Any]],
                  let first = choices.first else {
                continue
            }

            var streamDelta = LLMStreamDelta()
            if let reason = first["finish_reason"] as? String {
                streamDelta.finishReason = reason
                finishReason = reason
            }

            if let delta = first["delta"] as? [String: Any] {
                if let reasoning = delta["reasoning_content"] as? String {
                    streamDelta.reasoningDelta = reasoning
                } else if let reasoning = delta["reasoning"] as? String {
                    streamDelta.reasoningDelta = reasoning
                }
                if let content = delta["content"] as? String {
                    streamDelta.contentDelta = content
                }
                if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
                    for (fallbackIdx, tc) in toolCalls.enumerated() {
                        let idx = (tc["index"] as? Int) ?? fallbackIdx
                        var existing = toolCallBuffers[idx] ?? (id: "call-\(idx)", name: "", arguments: "")
                        if let id = tc["id"] as? String, !id.isEmpty {
                            existing.id = id
                        }
                        if let fn = tc["function"] as? [String: Any] {
                            if let namePart = fn["name"] as? String {
                                existing.name += namePart
                            }
                            if let argPart = fn["arguments"] as? String {
                                existing.arguments += argPart
                            }
                        }
                        toolCallBuffers[idx] = existing
                    }
                }
            } else if let message = first["message"] as? [String: Any] {
                if let reasoning = message["reasoning_content"] as? String {
                    streamDelta.reasoningDelta = reasoning
                }
                if let content = message["content"] as? String {
                    streamDelta.contentDelta = content
                }
                if let toolCalls = message["tool_calls"] as? [[String: Any]] {
                    for (idx, tc) in toolCalls.enumerated() {
                        let id = (tc["id"] as? String) ?? "call-\(idx)"
                        if let fn = tc["function"] as? [String: Any] {
                            let name = (fn["name"] as? String) ?? ""
                            let args = (fn["arguments"] as? String) ?? "{}"
                            toolCallBuffers[idx] = (id: id, name: name, arguments: args)
                        }
                    }
                }
            }

            if !streamDelta.contentDelta.isEmpty || !streamDelta.reasoningDelta.isEmpty || streamDelta.finishReason != nil {
                await onDelta(streamDelta)
            }
        }

        let orderedCalls = toolCallBuffers
            .sorted { $0.key < $1.key }
            .map { RawToolInvocation(id: $0.value.id, name: $0.value.name, rawJSON: $0.value.arguments) }

        return LLMStreamResult(toolCalls: orderedCalls, finishReason: finishReason)
    }

    func summarizeConversation(
        provider: LLMProviderConfig,
        apiKey: String?,
        messages: [[String: String]],
        projectName: String?,
        timeoutInterval: TimeInterval = 25
    ) async throws -> String {
        guard let url = provider.chatCompletionsURL else {
            throw LLMError.invalidURL(provider.baseURL)
        }
        if provider.kind.requiresAPIKey && (apiKey == nil || apiKey!.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            throw LLMError.missingAPIKey(provider.name)
        }

        let transcript = messages.suffix(20).map { msg in
            let role = (msg["role"] ?? "user").uppercased()
            let text = (msg["content"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let clipped = text.count > 900 ? String(text.prefix(900)) + "…" : text
            return "\(role): \(clipped)"
        }.joined(separator: "\n\n")

        let topicHint = projectName.map { "Project: \($0)\n\n" } ?? ""
        let apiMessages: [[String: String]] = [
            [
                "role": "system",
                "content": """
                Summarize this coding/architecture session into 3 to 5 very concise markdown bullet points (`- ...`).
                Capture only concrete decisions, files inspected or edited, bugs fixed, and next steps.
                Output ONLY the bullet points — no heading, no intro, no outro.
                """
            ],
            [
                "role": "user",
                "content": "\(topicHint)Conversation:\n\(transcript)"
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutInterval
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        if provider.kind == .openrouter {
            request.setValue("ThinkCode Studio", forHTTPHeaderField: "X-Title")
        }

        let body: [String: Any] = [
            "model": provider.selectedModel,
            "messages": apiMessages,
            "stream": false,
            "temperature": 0.1,
            "max_tokens": 280
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
            throw LLMError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first else {
            throw LLMError.connectionFailed("Unexpected summary response format.")
        }

        var rawText = ""
        if let message = first["message"] as? [String: Any], let content = message["content"] as? String {
            rawText = content
        } else if let text = first["text"] as? String {
            rawText = text
        }

        // Strip any <think>...</think> or Inkling 2 control delimiters cleanly
        let splitter = ThinkTagStreamSplitter()
        let firstPass = splitter.consume(rawText)
        let flushed = splitter.flush()
        let cleaned = ThinkTagStreamSplitter.stripControlTokens(from: firstPass.content + flushed.content)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if cleaned.isEmpty {
            throw LLMError.connectionFailed("Model returned an empty summary.")
        }
        return cleaned
    }

    func generateCommitMessage(
        provider: LLMProviderConfig,
        apiKey: String?,
        diffSummary: String,
        branch: String,
        timeoutInterval: TimeInterval = 20
    ) async throws -> String {
        guard let url = provider.chatCompletionsURL else {
            throw LLMError.invalidURL(provider.baseURL)
        }
        if provider.kind.requiresAPIKey && (apiKey == nil || apiKey!.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            throw LLMError.missingAPIKey(provider.name)
        }

        let apiMessages: [[String: String]] = [
            [
                "role": "system",
                "content": """
                Write a single concise Git commit message (max 72 characters) using conventional commit format (e.g., feat:, fix:, refactor:, chore:, docs:).
                Output ONLY the commit message line — no quotes, no markdown, no explanation.
                """
            ],
            [
                "role": "user",
                "content": "Branch: \(branch)\n\n\(diffSummary)"
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutInterval
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        if provider.kind == .openrouter {
            request.setValue("ThinkCode Studio", forHTTPHeaderField: "X-Title")
        }

        let body: [String: Any] = [
            "model": provider.selectedModel,
            "messages": apiMessages,
            "stream": false,
            "temperature": 0.2,
            "max_tokens": 80
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
            throw LLMError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first else {
            throw LLMError.connectionFailed("Unexpected response format.")
        }

        var raw = ""
        if let message = first["message"] as? [String: Any], let content = message["content"] as? String {
            raw = content
        } else if let text = first["text"] as? String {
            raw = text
        }

        let splitter = ThinkTagStreamSplitter()
        let pass = splitter.consume(raw)
        let flushed = splitter.flush()
        let cleaned = ThinkTagStreamSplitter.stripControlTokens(from: pass.content + flushed.content)
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "`\""))) }
            .first(where: { !$0.isEmpty }) ?? ""

        if cleaned.isEmpty {
            throw LLMError.connectionFailed("Model returned an empty commit message.")
        }
        return String(cleaned.prefix(72))
    }

    func fetchModels(provider: LLMProviderConfig, apiKey: String?) async throws -> [String] {
        guard let url = provider.modelsURL else {
            throw LLMError.invalidURL(provider.baseURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
            throw LLMError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else {
            return []
        }

        return list.compactMap { $0["id"] as? String }.sorted()
    }
}
