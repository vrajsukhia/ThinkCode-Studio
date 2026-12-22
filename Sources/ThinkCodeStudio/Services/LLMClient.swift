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
    var promptTokens: Int = 0
    var completionTokens: Int = 0
}

enum ParsedToolKind: Equatable {
    case searchCode(query: String, filePattern: String?)
    case listProjectFiles(directory: String?, maxDepth: Int)
    case readFileRange(path: String, startLine: Int, endLine: Int?)
    case readFile(path: String, explanation: String?)
    case editFile(path: String, content: String?, oldText: String?, newText: String?, explanation: String?)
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
    var oldText: String? = nil
    var newText: String? = nil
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
        case xmlToolCall
        case inklingThinking
        case inklingText
        case inklingToolInvoke

        var isThinking: Bool {
            switch self {
            case .xmlThinking, .inklingThinking: return true
            case .normal, .afterMessageModel, .xmlToolCall, .inklingText, .inklingToolInvoke: return false
            }
        }
    }

    private enum Token: String, CaseIterable {
        case xmlThinkOpen = "<think>"
        case xmlThinkClose = "</think>"
        case xmlToolCallOpen = "<tool_call"
        case xmlToolCallClose = "</tool_call>"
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
    private var waitingForToolCallOpenCloseBracket = false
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
            case .inklingToolInvoke, .xmlToolCall:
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
            // Wait until the opening `<tool_call ...>` tag's closing `>` arrives so we can extract its `name` attribute cleanly
            if waitingForToolCallOpenCloseBracket {
                if let gtRange = buffer.range(of: ">") {
                    let attrText = String(buffer[..<gtRange.lowerBound])
                    buffer.removeSubrange(..<gtRange.upperBound)
                    waitingForToolCallOpenCloseBracket = false
                    pendingToolName = Self.extractXMLToolName(from: attrText) ?? ""
                    pendingToolJSON = ""
                    mode = .xmlToolCall
                    stripLeadingNewline = false
                } else {
                    break
                }
                continue
            }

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

                case .xmlToolCallOpen:
                    pendingModelHeader = ""
                    if let gtRange = buffer.range(of: ">") {
                        let attrText = String(buffer[..<gtRange.lowerBound])
                        buffer.removeSubrange(..<gtRange.upperBound)
                        pendingToolName = Self.extractXMLToolName(from: attrText) ?? ""
                        pendingToolJSON = ""
                        mode = .xmlToolCall
                        stripLeadingNewline = false
                    } else {
                        waitingForToolCallOpenCloseBracket = true
                    }

                case .xmlToolCallClose:
                    if mode == .xmlToolCall {
                        finalizeToolCallIfReady()
                        mode = .normal
                    }
                    stripLeadingNewline = true

                case .inklingMessageModel:
                    if mode == .inklingToolInvoke || mode == .xmlToolCall {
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
                    if mode == .inklingToolInvoke || mode == .xmlToolCall {
                        finalizeToolCallIfReady()
                        mode = .normal
                    } else if mode == .inklingThinking || mode == .inklingText || mode == .afterMessageModel {
                        pendingModelHeader = ""
                        mode = .normal
                    }
                    stripLeadingNewline = true

                case .inklingEndSampling:
                    if mode == .inklingToolInvoke || mode == .xmlToolCall {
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
            waitingForToolCallOpenCloseBracket = false
            mode = .normal
            stripLeadingNewline = false
        }

        var toolCallsOut: [RawToolInvocation] = []
        if mode == .inklingToolInvoke || mode == .xmlToolCall {
            let combined = Self.stripControlTokens(from: pendingToolJSON + buffer).trimmingCharacters(in: .whitespacesAndNewlines)
            if !combined.isEmpty {
                toolCallsOut.append(
                    RawToolInvocation(
                        id: "tool-\(UUID().uuidString.prefix(8))",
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

    static func extractXMLToolName(from attributes: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"name\s*=\s*["']([^"']+)["']"#, options: [.caseInsensitive]) else {
            return nil
        }
        let ns = attributes as NSString
        guard let match = regex.firstMatch(in: attributes, options: [], range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else {
            return nil
        }
        let r = match.range(at: 1)
        return r.location == NSNotFound ? nil : ns.substring(with: r)
    }

    static func stripControlTokens(from text: String) -> String {
        var result = text
        for token in Token.allCases where token != .xmlToolCallOpen {
            result = result.replacingOccurrences(of: token.rawValue, with: "", options: .caseInsensitive)
        }
        result = result.replacingOccurrences(of: #"<tool_call\b[^>]*>"#, with: "", options: [.regularExpression, .caseInsensitive])
        // Strip any remaining Inkling/chat-template `<|...|>` special tokens after tool extraction
        result = result.replacingOccurrences(of: #"<\|[a-zA-Z0-9_]+\|>"#, with: "", options: [.regularExpression])
        return result
    }

    private func earliestToken(in text: String) -> (token: Token, range: Range<String.Index>)? {
        let candidates: [Token]
        switch mode {
        case .xmlToolCall:
            candidates = [.xmlToolCallClose, .inklingEndMessage, .inklingEndSampling]
        case .inklingToolInvoke:
            candidates = [.inklingEndMessage, .inklingEndSampling, .inklingMessageModel]
        default:
            candidates = Token.allCases
        }
        var best: (token: Token, range: Range<String.Index>)?
        for token in candidates {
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
                  let path = stringVal("path", "file", "file_path") else { return nil }
            let fullContent = args["content"] as? String ?? args["new_content"] as? String
            let oldText = args["old_text"] as? String
            let newText = args["new_text"] as? String
            guard fullContent != nil || (oldText != nil && newText != nil) else { return nil }
            return .editFile(
                path: path,
                content: fullContent,
                oldText: oldText,
                newText: newText,
                explanation: stringVal("explanation", "summary", "reason")
            )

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

        func appendParsedIfUnique(_ parsed: ParsedToolKind) {
            // Avoid double-running an identical tool call caught by both stream splitter and raw-buffer regex
            if parsed.isReadOnlyAutoRunnable && toolCalls.contains(parsed) {
                return
            }
            toolCalls.append(parsed)
            if let action = toActionBlock(parsed) {
                actions.append(action)
            }
        }

        // 1. Extract Inkling 2 native tool format from the RAW unstripped text (fallback)
        //    `<|message_model|>tool_name<|content_invoke_tool_json|>{...}<|end_message|>`
        remaining = replaceMatches(
            in: remaining,
            pattern: #"<\|message_model\|>\s*([a-zA-Z0-9_.\-]+)\s*<\|content_invoke_tool_json\|>\s*(\{[\s\S]*?\})\s*(?:<\|end_message\|>|<\|content_model_end_sampling\|>|$)"#,
            options: [.caseInsensitive]
        ) { match, source in
            let fallbackName = capture(1, match, in: source) ?? ""
            let rawJSON = capture(2, match, in: source) ?? ""
            let raw = RawToolInvocation(id: "inkling-raw-\(UUID().uuidString.prefix(8))", name: fallbackName, rawJSON: rawJSON)
            if let parsed = parseRawToolCall(raw, mode: mode) {
                appendParsedIfUnique(parsed)
            }
            return ""
        }

        // 1b. Also catch `<|content_invoke_tool_json|>{...}<|end_message|>` even if `<|message_model|>tool_name` was omitted
        remaining = replaceMatches(
            in: remaining,
            pattern: #"(?:<\|message_model\|>\s*([a-zA-Z0-9_.\-]+)\s*)?<\|content_invoke_tool_json\|>\s*([\s\S]*?)(?:<\|end_message\|>|<\|content_model_end_sampling\|>|$)"#,
            options: [.caseInsensitive]
        ) { match, source in
            let fallbackName = capture(1, match, in: source) ?? ""
            let rawJSON = capture(2, match, in: source) ?? ""
            let raw = RawToolInvocation(id: "inkling-fallback-\(UUID().uuidString.prefix(8))", name: fallbackName, rawJSON: rawJSON)
            if let parsed = parseRawToolCall(raw, mode: mode) {
                appendParsedIfUnique(parsed)
            }
            return ""
        }

        // 2. Extract XML `<tool_call name="...">...</tool_call>` blocks BEFORE stripping tags
        remaining = replaceMatches(
            in: remaining,
            pattern: #"<tool_call\s+name=["']([^"']+)["'][^>]*>([\s\S]*?)</tool_call>"#,
            options: [.caseInsensitive]
        ) { match, source in
            let toolName = capture(1, match, in: source) ?? ""
            let rawJSON = capture(2, match, in: source) ?? ""
            let raw = RawToolInvocation(id: "xml-tool-\(UUID().uuidString.prefix(8))", name: toolName, rawJSON: rawJSON)
            if let parsed = parseRawToolCall(raw, mode: mode) {
                appendParsedIfUnique(parsed)
            }
            return ""
        }

        // 2b. Extract fenced ```tool ... ``` blocks (compact `tool_name :: arg1 :: arg2` syntax)
        //     and legacy fenced ```tool_call ... ``` JSON blocks (removing empty leftover fences).
        remaining = extractFencedToolBlocks(from: remaining, mode: mode, onParsed: appendParsedIfUnique)

        remaining = replaceMatches(
            in: remaining,
            pattern: #"```tool_call\s*([\s\S]*?)```"#,
            options: [.caseInsensitive]
        ) { match, source in
            let body = (capture(1, match, in: source) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty {
                // Handle JSON calls inside ```tool_call ... ```
                if body.hasPrefix("{") {
                    let raw = RawToolInvocation(id: "fenced-tool-\(UUID().uuidString.prefix(8))", name: "", rawJSON: body)
                    if let parsed = parseRawToolCall(raw, mode: mode) {
                        appendParsedIfUnique(parsed)
                    }
                }
            }
            return ""
        }

        // 2c. Also clean up empty ```xml / ``` fences that only wrapped a removed <tool_call> tag
        remaining = remaining.replacingOccurrences(
            of: #"```(?:xml|json)?\s*```"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )

        // 3. Remove `<|content_thinking|>...<|end_message|>` and `<think>...</think>` blocks
        //    so raw thinking text never leaks into visible prose or accidentally fires tools
        remaining = replaceMatches(
            in: remaining,
            pattern: #"<\|content_thinking\|>[\s\S]*?(?:<\|end_message\|>|$)"#,
            options: [.caseInsensitive]
        ) { _, _ in "" }
        remaining = replaceMatches(
            in: remaining,
            pattern: #"<think>[\s\S]*?(?:</think>|$)"#,
            options: [.caseInsensitive]
        ) { _, _ in "" }

        // 3b. Extract plain-text `TOOL_CALL: {...}` lines as a backward-compatible fallback
        //     using a balanced-brace scanner so nested `args` objects and escaped quotes parse 100% accurately.
        remaining = extractPlainToolCallLines(from: remaining, mode: mode, onParsed: appendParsedIfUnique)

        // 4. Parse any streamed OpenAI / Inkling 2 / XML raw tool invocations caught live during SSE
        for raw in streamedToolCalls {
            if let parsed = parseRawToolCall(raw, mode: mode) {
                appendParsedIfUnique(parsed)
            }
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
                    let parsed = ParsedToolKind.editFile(path: path, content: body, oldText: nil, newText: nil, explanation: attribute("explanation", in: attrs))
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

    /// Scans for `TOOL_CALL: {...}` lines using balanced JSON brace matching (respecting quoted strings & escapes).
    private static func extractPlainToolCallLines(
        from source: String,
        mode: WorkspaceMode,
        onParsed: (ParsedToolKind) -> Void
    ) -> String {
        guard source.range(of: "TOOL_CALL:", options: .caseInsensitive) != nil else {
            return source
        }

        let ns = source as NSString
        var output = ""
        var cursor = 0

        guard let markerRegex = try? NSRegularExpression(pattern: #"TOOL_CALL\s*:\s*\{"#, options: [.caseInsensitive]) else {
            return source
        }

        while cursor < ns.length {
            let searchRange = NSRange(location: cursor, length: ns.length - cursor)
            guard let match = markerRegex.firstMatch(in: source, options: [], range: searchRange) else {
                output += ns.substring(with: searchRange)
                break
            }

            let matchStart = match.range.location
            let jsonStart = match.range.location + match.range.length - 1 // points at '{'

            // Walk balanced braces starting from '{'
            var depth = 0
            var inString = false
            var escaped = false
            var idx = jsonStart
            var jsonEnd: Int?

            while idx < ns.length {
                let ch = ns.character(at: idx)
                if inString {
                    if escaped {
                        escaped = false
                    } else if ch == 0x5C { // '\'
                        escaped = true
                    } else if ch == 0x22 { // '"'
                        inString = false
                    }
                } else {
                    if ch == 0x22 {
                        inString = true
                    } else if ch == 0x7B { // '{'
                        depth += 1
                    } else if ch == 0x7D { // '}'
                        depth -= 1
                        if depth == 0 {
                            jsonEnd = idx + 1
                            break
                        }
                    }
                }
                idx += 1
            }

            if let end = jsonEnd {
                // Append text preceding this TOOL_CALL: marker
                output += ns.substring(with: NSRange(location: cursor, length: matchStart - cursor))
                let jsonStr = ns.substring(with: NSRange(location: jsonStart, length: end - jsonStart))
                let raw = RawToolInvocation(id: "plain-tool-\(UUID().uuidString.prefix(8))", name: "", rawJSON: jsonStr)
                if let parsed = parseRawToolCall(raw, mode: mode) {
                    onParsed(parsed)
                }
                cursor = end
                // Trim single trailing newline left after stripping the TOOL_CALL line
                if cursor < ns.length && ns.character(at: cursor) == 0x0D { cursor += 1 }
                if cursor < ns.length && ns.character(at: cursor) == 0x0A { cursor += 1 }
            } else {
                // Unclosed JSON — keep moving past marker so we never hang
                output += ns.substring(with: NSRange(location: cursor, length: match.range.length))
                cursor = match.range.location + match.range.length
            }
        }

        return output
    }

    /// Parses clean Markdown fenced ` ```tool ... ``` ` blocks using ` :: ` separators:
    ///   `search_code :: ExpertRouter`
    ///   `read_file_range :: README.md :: 1 :: 100`
    ///   `list_project_files :: . :: 2`
    ///   `edit_file :: Sources/App.swift :: old_text :: new_text` (supports multi-line bodies)
    ///   `write_file :: Sources/Helper.swift :: file_content` (supports multi-line content)
    ///   `run_command :: git status`
    private static func extractFencedToolBlocks(
        from source: String,
        mode: WorkspaceMode,
        onParsed: (ParsedToolKind) -> Void
    ) -> String {
        guard source.range(of: "```tool", options: .caseInsensitive) != nil else {
            return source
        }

        return replaceMatches(
            in: source,
            pattern: #"```tool[ \t]*\r?\n([\s\S]*?)```"#,
            options: [.caseInsensitive]
        ) { match, original in
            let body = trimBoundaryNewlines(capture(1, match, in: original) ?? "")
            let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedBody.isEmpty else { return "" }

            // Handle multi-line-capable single actions (`edit_file`, `write_file`, `run_command`) first
            if let firstSepRange = body.range(of: " :: ") {
                let firstToken = body[..<firstSepRange.lowerBound]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                let rest = String(body[firstSepRange.upperBound...])

                if firstToken == "write_file" {
                    let parts = splitByDelimiter(rest, delimiter: " :: ", maxSplits: 1)
                    if parts.count == 2 {
                        let path = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                        let content = parts[1]
                        if !path.isEmpty {
                            let dict: [String: Any] = ["path": path, "content": content]
                            if let data = try? JSONSerialization.data(withJSONObject: dict),
                               let rawJSON = String(data: data, encoding: .utf8) {
                                let raw = RawToolInvocation(id: "fence-wf-\(UUID().uuidString.prefix(8))", name: "write_file", rawJSON: rawJSON)
                                if let parsed = parseRawToolCall(raw, mode: mode) {
                                    onParsed(parsed)
                                }
                            }
                            return ""
                        }
                    }
                } else if firstToken == "edit_file" {
                    let parts = splitByDelimiter(rest, delimiter: " :: ", maxSplits: 2)
                    if parts.count == 3 {
                        let path = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                        let oldText = parts[1]
                        let newText = parts[2]
                        if !path.isEmpty {
                            let dict: [String: Any] = ["path": path, "old_text": oldText, "new_text": newText]
                            if let data = try? JSONSerialization.data(withJSONObject: dict),
                               let rawJSON = String(data: data, encoding: .utf8) {
                                let raw = RawToolInvocation(id: "fence-ef-\(UUID().uuidString.prefix(8))", name: "edit_file", rawJSON: rawJSON)
                                if let parsed = parseRawToolCall(raw, mode: mode) {
                                    onParsed(parsed)
                                }
                            }
                            return ""
                        }
                    }
                } else if firstToken == "run_command" {
                    let cmd = rest.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cmd.isEmpty {
                        let dict: [String: Any] = ["command": cmd]
                        if let data = try? JSONSerialization.data(withJSONObject: dict),
                           let rawJSON = String(data: data, encoding: .utf8) {
                            let raw = RawToolInvocation(id: "fence-rc-\(UUID().uuidString.prefix(8))", name: "run_command", rawJSON: rawJSON)
                            if let parsed = parseRawToolCall(raw, mode: mode) {
                                onParsed(parsed)
                            }
                        }
                        return ""
                    }
                }
            }

            // Otherwise parse line-by-line (handles multiple read-only calls inside one fence)
            let lines = body.components(separatedBy: .newlines)
            for line in lines {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let parts = splitByDelimiter(trimmed, delimiter: " :: ", maxSplits: 4)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                guard let name = parts.first?.lowercased(), !name.isEmpty else { continue }

                var dict: [String: Any] = [:]
                switch name {
                case "search_code":
                    if parts.count >= 2 && !parts[1].isEmpty {
                        dict["query"] = parts[1]
                        if parts.count >= 3 && !parts[2].isEmpty {
                            dict["file_pattern"] = parts[2]
                        }
                    }
                case "read_file_range":
                    if parts.count >= 2 && !parts[1].isEmpty {
                        dict["path"] = parts[1]
                        dict["start_line"] = parts.count >= 3 ? (Int(parts[2]) ?? 1) : 1
                        if parts.count >= 4, let end = Int(parts[3]) {
                            dict["end_line"] = end
                        }
                    }
                case "list_project_files":
                    dict["directory"] = (parts.count >= 2 && !parts[1].isEmpty) ? parts[1] : "."
                    dict["max_depth"] = parts.count >= 3 ? (Int(parts[2]) ?? 2) : 2
                case "run_command":
                    if parts.count >= 2 && !parts[1].isEmpty {
                        dict["command"] = parts[1...].joined(separator: " :: ")
                    }
                case "write_file":
                    if parts.count >= 3 && !parts[1].isEmpty {
                        dict["path"] = parts[1]
                        dict["content"] = parts[2...].joined(separator: " :: ")
                    }
                case "edit_file":
                    if parts.count >= 4 && !parts[1].isEmpty {
                        dict["path"] = parts[1]
                        dict["old_text"] = parts[2]
                        dict["new_text"] = parts[3...].joined(separator: " :: ")
                    }
                default:
                    continue
                }

                if !dict.isEmpty,
                   let data = try? JSONSerialization.data(withJSONObject: dict),
                   let rawJSON = String(data: data, encoding: .utf8) {
                    let raw = RawToolInvocation(id: "fence-tool-\(UUID().uuidString.prefix(8))", name: name, rawJSON: rawJSON)
                    if let parsed = parseRawToolCall(raw, mode: mode) {
                        onParsed(parsed)
                    }
                }
            }

            return ""
        }
    }

    private static func splitByDelimiter(_ text: String, delimiter: String, maxSplits: Int) -> [String] {
        var result: [String] = []
        var remainder = text[...]
        var splits = 0
        while splits < maxSplits, let range = remainder.range(of: delimiter) {
            result.append(String(remainder[..<range.lowerBound]))
            remainder = remainder[range.upperBound...]
            splits += 1
        }
        result.append(String(remainder))
        return result
    }

    static func findCompletedPlainReadOnlyToolCall(in rawText: String, mode: WorkspaceMode) -> Bool {
        var found = false
        _ = extractFencedToolBlocks(from: rawText, mode: mode) { parsed in
            if parsed.isReadOnlyAutoRunnable {
                found = true
            }
        }
        if found { return true }
        _ = extractPlainToolCallLines(from: rawText, mode: mode) { parsed in
            if parsed.isReadOnlyAutoRunnable {
                found = true
            }
        }
        return found
    }

    private static func toActionBlock(_ parsed: ParsedToolKind) -> ParsedActionBlock? {
        switch parsed {
        case .readFile(let path, let explanation):
            return ParsedActionBlock(kind: .readFile, path: path, explanation: explanation ?? "Read project file for context", content: nil, command: nil)
        case .editFile(let path, let content, let oldText, let newText, let explanation):
            return ParsedActionBlock(kind: .editFile, path: path, explanation: explanation, content: content, command: nil, oldText: oldText, newText: newText)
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

    enum ExpertProfile: String {
        case research = "Research & Architecture Expert"
        case builder = "Code Builder Expert"
        case terminal = "Terminal & Git Ops Expert"

        var allowedTools: [String] {
            switch self {
            case .research: return ["search_code", "read_file_range", "list_project_files"]
            case .builder: return ["search_code", "read_file_range", "edit_file", "write_file"]
            case .terminal: return ["run_command", "read_file_range"]
            }
        }
    }

    enum ExpertRouter {
        /// Deterministic <1ms classifier selecting the exact focused Expert Profile for a turn.
        static func classify(prompt: String, mode: WorkspaceMode) -> ExpertProfile {
            guard mode == .code else { return .research }
            let lower = prompt.lowercased()

            let strongTerminalKeywords = [
                "git", "commit", "push", "pull", "branch", "build",
                "test", "install", "terminal", "command", "pytest", "npm ", "cargo "
            ]
            if matchesAny(lower, keywords: strongTerminalKeywords) {
                return .terminal
            }

            let builderKeywords = [
                "edit", "add", "fix", "refactor", "update", "create",
                "write", "implement", "modify", "change", "replace", "remove", "delete", "patch"
            ]
            if matchesAny(lower, keywords: builderKeywords) {
                return .builder
            }

            if matchesAny(lower, keywords: ["run"]) {
                return .terminal
            }

            return .research
        }

        private static func matchesAny(_ text: String, keywords: [String]) -> Bool {
            for kw in keywords {
                if kw.contains(" ") {
                    if text.contains(kw) { return true }
                } else {
                    let pattern = "\\b" + NSRegularExpression.escapedPattern(for: kw) + "\\b"
                    if text.range(of: pattern, options: .regularExpression) != nil {
                        return true
                    }
                }
            }
            return false
        }
    }

    /// Extracts and strips `<!-- TURN_SUMMARY: ... -->` HTML comment tags (including incomplete streaming tails).
    static func extractTurnSummary(from text: String) -> (cleanText: String, summary: String?) {
        var extracted: String?
        let pattern = #"<!--\s*TURN_SUMMARY:\s*([\s\S]*?)-->"#
        var cleaned = text

        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let ns = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            if let last = matches.last, last.numberOfRanges > 1 {
                let raw = ns.substring(with: last.range(at: 1))
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty {
                    extracted = raw
                }
            }
            let mutable = NSMutableString(string: text)
            for match in matches.reversed() {
                mutable.replaceCharacters(in: match.range, with: "")
            }
            cleaned = mutable as String
        }

        // Also hide partial unclosed `<!-- TURN_SUMMARY:` tails while streaming
        if let partialRange = cleaned.range(of: #"<!--\s*TURN_SUMMARY[\s\S]*$"#, options: [.regularExpression, .caseInsensitive]) {
            cleaned.removeSubrange(partialRange)
        }

        return (cleaned.trimmingCharacters(in: .whitespacesAndNewlines), extracted)
    }

    func buildSystemPrompt(
        mode: WorkspaceMode,
        projectName: String?,
        projectStructure: String?,
        userRules: String? = nil,
        recentSessionMemory: String? = nil,
        chatSummary: String? = nil,
        sequentialSessionSummaries: [String] = [],
        workspaceStack: String? = nil,
        expertProfile: ExpertProfile? = nil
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
            [RECENT CHAT MEMORY (OTHER CHATS)]
            \(memory)
            """)
        }

        if let earlier = chatSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !earlier.isEmpty {
            sections.append("""
            [CHAT SUMMARY (EARLIER STEPS)]
            \(earlier)
            """)
        }

        let cleanSteps = sequentialSessionSummaries
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanSteps.isEmpty {
            sections.append("""
            [THIS CHAT SUMMARY — STEPS 1..N]
            \(cleanSteps.joined(separator: "\n"))
            If the user asks to continue or proceed, immediately resume from the exact `Next:` point in the latest step without repeating completed work.
            """)
        }

        sections.append("""
        MEMORY RECALL RULE: When the user asks what was discussed earlier in this chat or in a previous chat, answer directly and concisely in 3–5 crisp bullets from `[THIS CHAT SUMMARY]` or `[RECENT CHAT MEMORY (OTHER CHATS)]` WITHOUT calling any tools and WITHOUT lengthy deliberation.
        """)

        var corePrompt = """
        You are ThinkCode Studio, a fast, precise, native macOS AI coding and architecture assistant.
        Give clear, concise, technically accurate responses with Markdown formatting and fenced code blocks.

        ANTI-HALLUCINATION GROUNDING RULE:
        Previous turns' raw file reads are garbage-collected to save memory. Session summaries track high-level goals and decisions only — NEVER guess, assume, or fabricate code details from memory. Always run `search_code` or `read_file_range` fresh to verify exact code before answering or making edits.
        """

        if let projectName {
            corePrompt += "\n\nActive Project: \(projectName)"
        }
        if let projectStructure, !projectStructure.isEmpty {
            corePrompt += "\nProject File Layout:\n```\n\(projectStructure)\n```"
        }

        sections.append(corePrompt)
        var prompt = sections.joined(separator: "\n\n")

        let activeExpert: ExpertProfile = (mode == .think) ? .research : (expertProfile ?? .research)
        let allowedList = activeExpert.allowedTools.joined(separator: ", ")

        let expertExamples: String
        let expertRule: String
        switch activeExpert {
        case .research:
            expertRule = """
            - Focus on reasoning, architecture, debugging logic, trade-offs, and planning.
            - DO NOT call `run_command`, `write_file`, or `edit_file` in this profile.
            - Output the ` ```tool ` block immediately on line 1 with zero intro prose.
            """
            expertExamples = """
            User: Trace how ExpertRouter works in LLMClient.swift.
            Assistant:
            ```tool
            search_code :: ExpertRouter
            ```

            User: Summarize README.md.
            Assistant:
            ```tool
            read_file_range :: README.md :: 1 :: 100
            ```

            User: Show the project structure.
            Assistant:
            ```tool
            list_project_files :: . :: 2
            ```
            """
        case .builder:
            expertRule = """
            - NEVER paste code blocks in chat as suggestions. First call `read_file_range` on the target file, then IMMEDIATELY emit an `edit_file` or `write_file` ` ```tool ` block so the user gets an interactive Diff Approval Card.
            - Never assume edits run automatically — the user reviews and approves every Diff Card.
            """
            expertExamples = """
            User: Update the timeout in NetworkService.swift.
            Assistant:
            ```tool
            read_file_range :: Sources/NetworkService.swift :: 1 :: 120
            ```

            User: Replace x = 1 with x = 2 in Sources/App.swift.
            Assistant:
            ```tool
            edit_file :: Sources/App.swift :: let x = 1 :: let x = 2
            ```

            User: Create Sources/Helper.swift.
            Assistant:
            ```tool
            write_file :: Sources/Helper.swift :: import Foundation
            ```
            """
        case .terminal:
            expertRule = """
            - Immediately emit a `run_command` ` ```tool ` block to inspect or execute the requested terminal/git operation without wasting turns searching the codebase.
            - Never assume commands run automatically — the user reviews and approves every Command Card.
            """
            expertExamples = """
            User: Check git status.
            Assistant:
            ```tool
            run_command :: git status
            ```

            User: Read README.md lines 1 to 100.
            Assistant:
            ```tool
            read_file_range :: README.md :: 1 :: 100
            ```
            """
        }

        // Place clean Markdown fenced ` ```tool ` syntax + zero-hesitation few-shot examples
        // at the VERY END of the system prompt (zero JSON braces, quotes, or angle brackets).
        prompt += """

        ACTIVE EXPERT: \(activeExpert.rawValue.uppercased())
        Allowed tools ONLY: \(allowedList)
        \(expertRule)

        TOOL CALLING FORMAT:
        - Use ONLY a Markdown fenced ` ```tool ` block with ` :: ` separators (no JSON braces or angle brackets).
        - Output the ` ```tool ` block in your visible response AFTER finishing your thinking block — never leave it only inside thinking.
        - Few-shot examples:
        \(expertExamples)

        CRITICAL TOOL EXECUTION RULE: When you need to search, read, edit, or run a command, NEVER write conversational intros like 'I'll inspect the files first' or 'Let me check'. Output ONLY the ` ```tool ` fenced block immediately on line 1 with ZERO text before or after it.

        INLINE TURN SUMMARY (ALWAYS APPEND TO FINAL VISIBLE REPLY):
        End EVERY final visible response (when NOT emitting a ` ```tool ` block) with this single hidden HTML comment line containing 2–3 concise semicolon-separated points naming the exact files/methods (max 45 words total):
        <!-- TURN_SUMMARY: Goal: <user intent> | Details: <key files, methods, or changes in ≤25 words> | Next: <exact next step + target filename> -->
        Example: <!-- TURN_SUMMARY: Goal: Trace terminal undo flow | Details: Traced PTYTerminalSession.swift & CheckpointService.swift; verified snapshot restore logic | Next: Inspect CommandRunnerService.swift -->
        """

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
        includeRepetitionPenalty: Bool = true,
        shouldStopEarly: @escaping @MainActor () -> Bool = { false },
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
            "stream_options": ["include_usage": true],
            "temperature": provider.temperature,
            "max_tokens": 8192
        ]
        if includeRepetitionPenalty {
            body["repetition_penalty"] = 1.15
        }
        if includeReasoningEffort, let effort = reasoningEffort {
            body["reasoning_effort"] = effort.rawValue
        }
        // Omit OpenAI `tools` array on local endpoints (localhost / 127.0.0.1 / MLX)
        // so mlx_lm.server handles Inkling 2 Mini's chat template cleanly without token collisions.
        // Do NOT send `skip_special_tokens: false`, as that causes control-token loops on MLX.
        // Tool-call completion (`</tool_call>` outside thinking blocks) is detected live during streaming
        // via `ThinkTagStreamSplitter` + `shouldStopEarly`, preventing premature stops mid-thinking.
        let sendOpenAITools = includeTools && !provider.isLocalEndpoint
        if sendOpenAITools {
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
                    "Could not reach \(provider.name) at \(provider.baseURL). Make sure your local server (MLX / Ollama) is running and model `\(provider.selectedModel)` is loaded."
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

            // Automatic graceful fallback if an endpoint does not support OpenAI `tools`
            if sendOpenAITools && http.statusCode == 400 && trimmedError.lowercased().contains("tool") {
                return try await streamChatCompletion(
                    provider: provider,
                    apiKey: apiKey,
                    mode: mode,
                    messages: messages,
                    reasoningEffort: reasoningEffort,
                    includeTools: false,
                    includeReasoningEffort: includeReasoningEffort,
                    includeRepetitionPenalty: includeRepetitionPenalty,
                    shouldStopEarly: shouldStopEarly,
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
                    includeTools: sendOpenAITools,
                    includeReasoningEffort: false,
                    includeRepetitionPenalty: includeRepetitionPenalty,
                    shouldStopEarly: shouldStopEarly,
                    onDelta: onDelta
                )
            }
            // Automatic fallback if a cloud endpoint (e.g. OpenAI) rejects `repetition_penalty`
            if includeRepetitionPenalty && http.statusCode == 400 && trimmedError.lowercased().contains("repetition_penalty") {
                return try await streamChatCompletion(
                    provider: provider,
                    apiKey: apiKey,
                    mode: mode,
                    messages: messages,
                    reasoningEffort: reasoningEffort,
                    includeTools: sendOpenAITools,
                    includeReasoningEffort: includeReasoningEffort,
                    includeRepetitionPenalty: false,
                    shouldStopEarly: shouldStopEarly,
                    onDelta: onDelta
                )
            }
            throw LLMError.httpError(http.statusCode, trimmedError)
        }

        // Accumulate streaming OpenAI tool_calls by index and track token usage
        var toolCallBuffers: [Int: (id: String, name: String, arguments: String)] = [:]
        var finishReason: String?
        var promptTokens: Int?
        var completionTokens: Int?
        var streamedOutputChars = 0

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

            // Capture usage BEFORE checking choices (final SSE usage chunk often has empty choices: [])
            if let usage = json["usage"] as? [String: Any] {
                if let pt = usage["prompt_tokens"] as? Int {
                    promptTokens = pt
                }
                if let ct = usage["completion_tokens"] as? Int {
                    completionTokens = ct
                }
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
                    streamedOutputChars += reasoning.count
                } else if let reasoning = delta["reasoning"] as? String {
                    streamDelta.reasoningDelta = reasoning
                    streamedOutputChars += reasoning.count
                }
                if let content = delta["content"] as? String {
                    streamDelta.contentDelta = content
                    streamedOutputChars += content.count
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
                if await shouldStopEarly() {
                    break
                }
            }
        }

        let orderedCalls = toolCallBuffers
            .sorted { $0.key < $1.key }
            .map { RawToolInvocation(id: $0.value.id, name: $0.value.name, rawJSON: $0.value.arguments) }

        let fallbackInputChars = messages.reduce(0) { $0 + ($1["content"]?.count ?? 0) }
        let resolvedPromptTokens = promptTokens ?? max(1, fallbackInputChars / 4)
        let resolvedCompletionTokens = completionTokens ?? max(0, streamedOutputChars / 4)

        return LLMStreamResult(
            toolCalls: orderedCalls,
            finishReason: finishReason,
            promptTokens: resolvedPromptTokens,
            completionTokens: resolvedCompletionTokens
        )
    }

    func summarizeConversation(
        provider: LLMProviderConfig,
        apiKey: String?,
        messages: [[String: String]],
        projectName: String?,
        existingSummary: String? = nil,
        maxBullets: Int = 5,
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
        let trimmedExisting = existingSummary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let systemInstruction: String
        let userContent: String
        if !trimmedExisting.isEmpty {
            systemInstruction = """
            Compress the existing chat summary and earlier step summaries into at most \(maxBullets) ultra-short markdown bullet points (`- ...`), strictly ≤400 characters total.
            Preserve only core goal, key decisions, and files touched.
            Output ONLY the bullet points — no heading, no intro, no outro.
            """
            userContent = """
            \(topicHint)Existing Summary:
            \(trimmedExisting)

            Earlier Steps:
            \(transcript)
            """
        } else {
            systemInstruction = """
            Summarize this coding/architecture session into 3 to \(maxBullets) ultra-short point-to-point markdown bullet points (`- ...`), strictly ≤400 characters total.
            Always end with: `Done: <summary> | Next: <exact next step>`
            Output ONLY the bullet points — no heading, no intro, no outro.
            """
            userContent = "\(topicHint)Conversation:\n\(transcript)"
        }

        let apiMessages: [[String: String]] = [
            [
                "role": "system",
                "content": systemInstruction
            ],
            [
                "role": "user",
                "content": userContent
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
            "max_tokens": 768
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
