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

struct ParsedActionBlock {
    let kind: ActionKind
    let path: String?
    let explanation: String?
    let content: String?
    let command: String?
}

struct ExtractedResponse {
    let cleanText: String
    let actions: [ParsedActionBlock]
}

final class ThinkTagStreamSplitter {
    private var isInsideThink = false
    private var buffer = ""
    private static let openTag = "<think>"
    private static let closeTag = "</think>"

    func consume(_ chunk: String) -> (content: String, thinking: String, isCurrentlyThinking: Bool) {
        buffer.append(chunk)
        var contentOut = ""
        var thinkingOut = ""

        while !buffer.isEmpty {
            if isInsideThink {
                if let closeRange = buffer.range(of: Self.closeTag, options: .caseInsensitive) {
                    thinkingOut.append(contentsOf: buffer[..<closeRange.lowerBound])
                    buffer.removeSubrange(..<closeRange.upperBound)
                    isInsideThink = false
                    // Trim single leading newline after </think>
                    if buffer.hasPrefix("\n") {
                        buffer.removeFirst()
                    }
                } else {
                    let safeCount = max(0, buffer.count - (Self.closeTag.count - 1))
                    if safeCount > 0 {
                        let splitIndex = buffer.index(buffer.startIndex, offsetBy: safeCount)
                        thinkingOut.append(contentsOf: buffer[..<splitIndex])
                        buffer.removeSubrange(..<splitIndex)
                    }
                    break
                }
            } else {
                if let openRange = buffer.range(of: Self.openTag, options: .caseInsensitive) {
                    contentOut.append(contentsOf: buffer[..<openRange.lowerBound])
                    buffer.removeSubrange(..<openRange.upperBound)
                    isInsideThink = true
                } else {
                    let safeCount = max(0, buffer.count - (Self.openTag.count - 1))
                    if safeCount > 0 {
                        let splitIndex = buffer.index(buffer.startIndex, offsetBy: safeCount)
                        contentOut.append(contentsOf: buffer[..<splitIndex])
                        buffer.removeSubrange(..<splitIndex)
                    }
                    break
                }
            }
        }

        return (contentOut, thinkingOut, isInsideThink)
    }

    func flush() -> (content: String, thinking: String) {
        defer {
            buffer = ""
            isInsideThink = false
        }
        if isInsideThink {
            return ("", buffer)
        } else {
            return (buffer, "")
        }
    }
}

enum ActionBlockParser {
    static func extract(from text: String, mode: WorkspaceMode) -> ExtractedResponse {
        var remaining = text
        var actions: [ParsedActionBlock] = []

        // 1. Self-closing <read_file path="..." />
        remaining = replaceMatches(
            in: remaining,
            pattern: #"<read_file\s+path="([^"]+)"(?:\s+explanation="([^"]*)")?\s*/?>"#,
            options: [.caseInsensitive]
        ) { match, source in
            let path = capture(1, match, in: source)
            let explanation = capture(2, match, in: source)
            if let path, !path.isEmpty {
                actions.append(ParsedActionBlock(
                    kind: .readFile,
                    path: path,
                    explanation: explanation?.isEmpty == false ? explanation : "Read project file for context",
                    content: nil,
                    command: nil
                ))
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
                actions.append(ParsedActionBlock(
                    kind: .readFile,
                    path: path,
                    explanation: explanation?.isEmpty == false ? explanation : "Read project file for context",
                    content: nil,
                    command: nil
                ))
            }
            return ""
        }

        if mode.allowsEditsAndCommands {
            // 2. <propose_edit path="..." explanation="...">...</propose_edit>
            remaining = replaceMatches(
                in: remaining,
                pattern: #"<propose_edit\s+([^>]+)>([\s\S]*?)</propose_edit>"#,
                options: [.caseInsensitive]
            ) { match, source in
                let attrs = capture(1, match, in: source) ?? ""
                let body = trimBoundaryNewlines(capture(2, match, in: source) ?? "")
                if let path = attribute("path", in: attrs) {
                    actions.append(ParsedActionBlock(
                        kind: .editFile,
                        path: path,
                        explanation: attribute("explanation", in: attrs),
                        content: body,
                        command: nil
                    ))
                }
                return ""
            }

            // 3. <create_file path="..." explanation="...">...</create_file>
            remaining = replaceMatches(
                in: remaining,
                pattern: #"<create_file\s+([^>]+)>([\s\S]*?)</create_file>"#,
                options: [.caseInsensitive]
            ) { match, source in
                let attrs = capture(1, match, in: source) ?? ""
                let body = trimBoundaryNewlines(capture(2, match, in: source) ?? "")
                if let path = attribute("path", in: attrs) {
                    actions.append(ParsedActionBlock(
                        kind: .createFile,
                        path: path,
                        explanation: attribute("explanation", in: attrs),
                        content: body,
                        command: nil
                    ))
                }
                return ""
            }

            // 4. <run_command explanation="...">...</run_command>
            remaining = replaceMatches(
                in: remaining,
                pattern: #"<run_command(?:\s+([^>]*))?>([\s\S]*?)</run_command>"#,
                options: [.caseInsensitive]
            ) { match, source in
                let attrs = capture(1, match, in: source) ?? ""
                let cmd = (capture(2, match, in: source) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !cmd.isEmpty {
                    actions.append(ParsedActionBlock(
                        kind: .runCommand,
                        path: nil,
                        explanation: attribute("explanation", in: attrs),
                        content: nil,
                        command: cmd
                    ))
                }
                return ""
            }
        }

        // Collapse excessive blank lines left by removed XML blocks
        let collapsed = remaining
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return ExtractedResponse(cleanText: collapsed, actions: actions)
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

    func buildSystemPrompt(
        mode: WorkspaceMode,
        projectName: String?,
        projectStructure: String?
    ) -> String {
        var prompt = """
        You are ThinkCode Studio, a fast, precise, native macOS AI coding and architecture assistant.
        Give clear, concise, technically accurate responses with Markdown formatting and fenced code blocks.
        """

        if let projectName {
            prompt += "\n\nActive Project: \(projectName)"
        }
        if let projectStructure, !projectStructure.isEmpty {
            prompt += "\nProject File Layout:\n```\n\(projectStructure)\n```"
        }

        switch mode {
        case .think:
            prompt += """

            CURRENT MODE: THINK / ARCHITECT (READ-ONLY)
            - Focus strictly on reasoning, architecture, debugging logic, trade-offs, and planning.
            - DO NOT propose file edits, file creations, or shell commands in this mode.
            - If you need to inspect a project file not already attached in the conversation, emit:
              <read_file path="relative/path/to/file" explanation="Why you need to read it" />
            """
        case .code:
            prompt += """

            CURRENT MODE: CODE / BUILD
            - You may read project files, propose complete file edits/creations, and propose terminal commands.
            - Never assume changes are applied automatically — the user reviews and approves every change.
            - Use these exact tags when you want the IDE to present interactive permission cards:
              1. To request reading a file outside attached context:
                 <read_file path="relative/path/to/file" explanation="Short reason" />
              2. To propose modifying an existing file (provide the FULL updated file content):
                 <propose_edit path="relative/path/to/file" explanation="Summary of change">
                 ...complete file content...
                 </propose_edit>
              3. To propose creating a new file:
                 <create_file path="relative/path/to/newfile" explanation="Purpose of new file">
                 ...complete file content...
                 </create_file>
              4. To propose running a shell command in the integrated terminal:
                 <run_command explanation="Why this command should be run">npm test</run_command>
            - Put clear prose explaining your plan before any tags.
            """
        }

        return prompt
    }

    func streamChatCompletion(
        provider: LLMProviderConfig,
        apiKey: String?,
        messages: [[String: String]],
        onDelta: @escaping @MainActor (LLMStreamDelta) -> Void
    ) async throws {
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

        let body: [String: Any] = [
            "model": provider.selectedModel,
            "messages": messages,
            "stream": true,
            "temperature": provider.temperature
        ]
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
            throw LLMError.httpError(http.statusCode, errorBody.trimmingCharacters(in: .whitespacesAndNewlines))
        }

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
            streamDelta.finishReason = first["finish_reason"] as? String

            if let delta = first["delta"] as? [String: Any] {
                if let reasoning = delta["reasoning_content"] as? String {
                    streamDelta.reasoningDelta = reasoning
                } else if let reasoning = delta["reasoning"] as? String {
                    streamDelta.reasoningDelta = reasoning
                }
                if let content = delta["content"] as? String {
                    streamDelta.contentDelta = content
                }
                // Support streaming tool call JSON chunks displayed gracefully if provider uses function calling
                if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
                    for tc in toolCalls {
                        if let fn = tc["function"] as? [String: Any],
                           let args = fn["arguments"] as? String {
                            streamDelta.reasoningDelta += args
                        }
                    }
                }
            } else if let message = first["message"] as? [String: Any] {
                if let reasoning = message["reasoning_content"] as? String {
                    streamDelta.reasoningDelta = reasoning
                }
                if let content = message["content"] as? String {
                    streamDelta.contentDelta = content
                }
            }

            if !streamDelta.contentDelta.isEmpty || !streamDelta.reasoningDelta.isEmpty || streamDelta.finishReason != nil {
                await onDelta(streamDelta)
            }
        }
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
