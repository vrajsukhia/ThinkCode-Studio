import Foundation

enum ProviderKind: String, Codable, CaseIterable, Identifiable {
    case ollama
    case openai
    case openrouter
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ollama: return "Local Ollama"
        case .openai: return "OpenAI"
        case .openrouter: return "OpenRouter / Anthropic"
        case .custom: return "Custom OpenAI-Compatible"
        }
    }

    var iconName: String {
        switch self {
        case .ollama: return "desktopcomputer"
        case .openai: return "sparkles"
        case .openrouter: return "network"
        case .custom: return "server.rack"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .ollama: return "http://localhost:11434/v1"
        case .openai: return "https://api.openai.com/v1"
        case .openrouter: return "https://openrouter.ai/api/v1"
        case .custom: return "http://localhost:8080/v1"
        }
    }

    var requiresAPIKey: Bool {
        switch self {
        case .ollama: return false
        case .openai, .openrouter: return true
        case .custom: return false
        }
    }

    var defaultModels: [String] {
        switch self {
        case .ollama:
            return ["inkling-2-mini", "qwen2.5-coder:7b", "deepseek-r1:8b", "llama3.2:latest"]
        case .openai:
            return ["gpt-4.1", "gpt-4.1-mini", "o4-mini"]
        case .openrouter:
            return ["anthropic/claude-sonnet-4", "anthropic/claude-3.5-sonnet", "deepseek/deepseek-r1", "openai/gpt-4.1-mini"]
        case .custom:
            return ["local-model"]
        }
    }
}

struct LLMProviderConfig: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var kind: ProviderKind
    var baseURL: String
    var models: [String]
    var selectedModel: String
    var temperature: Double
    var isOfflineLocal: Bool

    init(
        id: UUID = UUID(),
        name: String,
        kind: ProviderKind,
        baseURL: String,
        models: [String],
        selectedModel: String? = nil,
        temperature: Double = 0.2,
        isOfflineLocal: Bool = false
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.baseURL = baseURL
        let normalized = models.isEmpty ? [kind.defaultModels.first ?? "default"] : models
        self.models = normalized
        self.selectedModel = selectedModel ?? normalized[0]
        self.temperature = temperature
        self.isOfflineLocal = isOfflineLocal
    }

    var keychainAccount: String {
        "provider-apikey-\(id.uuidString)"
    }

    /// True for offline/local servers (`localhost`, `127.0.0.1`, `::1`, or `.local` hosts)
    /// where OpenAI `tools` JSON should be omitted in favor of prompt-based `<tool_call>` XML.
    var isLocalEndpoint: Bool {
        if isOfflineLocal { return true }
        guard let host = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() else {
            return false
        }
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local")
    }

    var chatCompletionsURL: URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.hasSuffix("/chat/completions") {
            return URL(string: trimmed)
        }
        if trimmed.hasSuffix("/v1") {
            return URL(string: trimmed + "/chat/completions")
        }
        return URL(string: trimmed + "/v1/chat/completions")
    }

    var modelsURL: URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.hasSuffix("/chat/completions") {
            trimmed = String(trimmed.dropLast("/chat/completions".count))
        }
        if trimmed.hasSuffix("/models") {
            return URL(string: trimmed)
        }
        if trimmed.hasSuffix("/v1") {
            return URL(string: trimmed + "/models")
        }
        return URL(string: trimmed + "/v1/models")
    }

    static var defaultProviders: [LLMProviderConfig] {
        [
            LLMProviderConfig(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                name: "Local Ollama",
                kind: .ollama,
                baseURL: "http://localhost:11434/v1",
                models: ["inkling-2-mini", "deepseek-r1:8b", "qwen2.5-coder:7b"],
                selectedModel: "inkling-2-mini",
                temperature: 0.2,
                isOfflineLocal: true
            ),
            LLMProviderConfig(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                name: "OpenAI",
                kind: .openai,
                baseURL: "https://api.openai.com/v1",
                models: ["gpt-4.1", "gpt-4.1-mini", "o4-mini"],
                selectedModel: "gpt-4.1-mini",
                temperature: 0.2,
                isOfflineLocal: false
            ),
            LLMProviderConfig(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
                name: "OpenRouter / Anthropic",
                kind: .openrouter,
                baseURL: "https://openrouter.ai/api/v1",
                models: ["anthropic/claude-sonnet-4", "deepseek/deepseek-r1", "openai/gpt-4.1-mini"],
                selectedModel: "anthropic/claude-sonnet-4",
                temperature: 0.2,
                isOfflineLocal: false
            )
        ]
    }
}
