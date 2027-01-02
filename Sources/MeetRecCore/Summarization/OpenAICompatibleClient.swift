import Foundation

public enum LLMClientError: Error, LocalizedError {
    case invalidBaseURL(String)
    case missingAPIKey(profileName: String)
    case httpError(statusCode: Int, body: String)
    case emptyResponse
    case decodingError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidBaseURL(let raw):
            return "Base URL が不正です: \(raw)"
        case .missingAPIKey(let name):
            return "「\(name)」の API キーが設定されていません。設定の「AI」で入力してください。"
        case .httpError(let code, let body):
            let snippet = String(body.prefix(400))
            return "AI のサービスのエラー (HTTP \(code)): \(snippet)"
        case .emptyResponse:
            return "AI から空の応答が返りました。Qwen3 などを使う場合は、設定の「AI」の「詳しい設定」で「考える過程を省く」をオンにしてください。"
        case .decodingError(let detail):
            return "AI の応答を読み取れませんでした: \(detail)"
        }
    }
}

public protocol HTTPSessionProtocol: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

extension URLSession: HTTPSessionProtocol {}

/// Supports both OpenAI Chat Completions compatible APIs (OpenAI, Gemini, Ollama, LM Studio, OpenRouter, Groq)
/// and Anthropic's native Claude Messages API (`/v1/messages`).
public struct OpenAICompatibleClient: Sendable {
    public static let anthropicAPIVersion = "2023-06-01"

    private let session: HTTPSessionProtocol
    private let antClient: AntCLIClient
    private let chatGPTClient: ChatGPTClient
    private let claudeCodeClient: ClaudeCodeClient

    public init(
        session: HTTPSessionProtocol = URLSession.shared,
        antClient: AntCLIClient = AntCLIClient(),
        chatGPTClient: ChatGPTClient = .shared,
        claudeCodeClient: ClaudeCodeClient = ClaudeCodeClient()
    ) {
        self.session = session
        self.antClient = antClient
        self.chatGPTClient = chatGPTClient
        self.claudeCodeClient = claudeCodeClient
    }

    public func buildChatRequest(
        profile: LLMProfile,
        apiKey: String?,
        systemPrompt: String,
        userPrompt: String,
        maxTokensOverride: Int? = nil
    ) throws -> URLRequest {
        switch profile.providerType {
        case .openAICompatible, .chatGPTPlan:
            return try buildOpenAIRequest(
                profile: profile,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt
            )
        case .anthropic, .anthropicAntCLI, .claudeCode:
            return try buildAnthropicRequest(
                profile: profile,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                maxTokensOverride: maxTokensOverride
            )
        }
    }

    private func buildOpenAIRequest(
        profile: LLMProfile,
        apiKey: String?,
        systemPrompt: String,
        userPrompt: String
    ) throws -> URLRequest {
        let endpoint = try chatCompletionsURL(from: profile.baseURL)

        let trimmedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if profile.requiresAPIKey && trimmedKey.isEmpty {
            throw LLMClientError.missingAPIKey(profileName: profile.name)
        }

        var messages: [[String: String]] = []
        let cleanSystem = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSystem.isEmpty {
            messages.append(["role": "system", "content": cleanSystem])
        }
        messages.append(["role": "user", "content": userPrompt])

        var payload: [String: Any] = [
            "model": profile.model,
            "messages": messages,
            "temperature": profile.temperature,
            "stream": false,
        ]

        // Prevent reasoning models (Qwen3, DeepSeek-R1 style) from exhausting tokens or timing out
        if profile.disableThinking {
            payload["chat_template_kwargs"] = ["enable_thinking": false]
            payload["think"] = false
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = max(15, profile.timeoutSeconds)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !trimmedKey.isEmpty {
            request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])
        return request
    }

    private func buildAnthropicRequest(
        profile: LLMProfile,
        apiKey: String?,
        systemPrompt: String,
        userPrompt: String,
        maxTokensOverride: Int? = nil
    ) throws -> URLRequest {
        let endpoint = try anthropicMessagesURL(from: profile.baseURL)

        let trimmedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if profile.requiresAPIKey && trimmedKey.isEmpty {
            throw LLMClientError.missingAPIKey(profileName: profile.name)
        }

        var payload: [String: Any] = [
            "model": profile.model,
            "max_tokens": max(64, maxTokensOverride ?? profile.maxTokens),
            "messages": [
                ["role": "user", "content": userPrompt]
            ],
        ]

        let cleanSystem = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSystem.isEmpty {
            payload["system"] = cleanSystem
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = max(15, profile.timeoutSeconds)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.anthropicAPIVersion, forHTTPHeaderField: "anthropic-version")
        if !trimmedKey.isEmpty {
            request.setValue(trimmedKey, forHTTPHeaderField: "x-api-key")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])
        return request
    }

    public func summarize(
        meeting: Meeting,
        template: PromptTemplate,
        profile: LLMProfile,
        apiKey: String?
    ) async throws -> String {
        let text = try await reply(
            profile: profile,
            apiKey: apiKey,
            systemPrompt: template.systemPrompt,
            userPrompt: PromptTemplates.renderUserPrompt(template: template, meeting: meeting)
        )
        guard !text.isEmpty else {
            throw LLMClientError.emptyResponse
        }
        return text
    }

    public func testConnection(profile: LLMProfile, apiKey: String?) async throws -> String {
        try await reply(
            profile: profile,
            apiKey: apiKey,
            systemPrompt: "You are a connectivity check helper.",
            userPrompt: "Reply with OK only.",
            maxTokensOverride: 64
        )
    }

    private func reply(
        profile: LLMProfile,
        apiKey: String?,
        systemPrompt: String,
        userPrompt: String,
        maxTokensOverride: Int? = nil
    ) async throws -> String {
        let content: String
        switch profile.providerType {
        case .chatGPTPlan:
            content = try await chatGPTClient.createMessage(
                model: profile.model,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                timeoutSeconds: profile.timeoutSeconds
            )
        case .claudeCode:
            content = try await claudeCodeClient.createMessage(
                profile: profile,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt
            )
        case .anthropicAntCLI:
            content = try await antClient.createMessage(
                profile: profile,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                maxTokensOverride: maxTokensOverride
            )
        case .openAICompatible, .anthropic:
            let request = try buildChatRequest(
                profile: profile,
                apiKey: apiKey,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                maxTokensOverride: maxTokensOverride
            )
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw LLMClientError.decodingError("HTTP レスポンスではありません。")
            }
            guard (200...299).contains(http.statusCode) else {
                let body = String(data: data, encoding: .utf8) ?? ""
                throw LLMClientError.httpError(statusCode: http.statusCode, body: body)
            }
            content = try Self.extractContent(from: data, providerType: profile.providerType)
        }
        return Self.stripThinkTags(content).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func chatCompletionsURL(from rawBaseURL: String) throws -> URL {
        let trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var url = URL(string: trimmed), url.scheme != nil, url.host != nil else {
            throw LLMClientError.invalidBaseURL(rawBaseURL)
        }
        if url.path.hasSuffix("/chat/completions") {
            return url
        }
        url.appendPathComponent("chat")
        url.appendPathComponent("completions")
        return url
    }

    public func anthropicMessagesURL(from rawBaseURL: String) throws -> URL {
        let trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var url = URL(string: trimmed), url.scheme != nil, url.host != nil else {
            throw LLMClientError.invalidBaseURL(rawBaseURL)
        }
        if url.path.hasSuffix("/messages") {
            return url
        }
        if !url.path.hasSuffix("/v1") {
            url.appendPathComponent("v1")
        }
        url.appendPathComponent("messages")
        return url
    }

    private struct ChatCompletionResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String?
            }
            let message: Message?
            let text: String?
        }
        let choices: [Choice]?
    }

    private struct AnthropicMessagesResponse: Decodable {
        struct ContentBlock: Decodable {
            let type: String
            let text: String?
        }
        let content: [ContentBlock]?
    }

    public static func extractContent(
        from data: Data,
        providerType: LLMProviderType = .openAICompatible
    ) throws -> String {
        switch providerType {
        case .openAICompatible, .chatGPTPlan:
            let decoded: ChatCompletionResponse
            do {
                decoded = try JSONDecoder().decode(ChatCompletionResponse.self, from: data)
            } catch {
                throw LLMClientError.decodingError(error.localizedDescription)
            }
            guard let first = decoded.choices?.first else {
                throw LLMClientError.emptyResponse
            }
            let text = first.message?.content ?? first.text ?? ""
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw LLMClientError.emptyResponse
            }
            return text

        case .anthropic, .anthropicAntCLI, .claudeCode:
            let decoded: AnthropicMessagesResponse
            do {
                decoded = try JSONDecoder().decode(AnthropicMessagesResponse.self, from: data)
            } catch {
                throw LLMClientError.decodingError(error.localizedDescription)
            }
            let textParts = (decoded.content ?? [])
                .filter { $0.type == "text" }
                .compactMap(\.text)
            let joined = textParts.joined(separator: "\n")
            if joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw LLMClientError.emptyResponse
            }
            return joined
        }
    }

    /// Strips `<think>...</think>` blocks if a reasoning model emits them despite `enable_thinking: false`.
    public static func stripThinkTags(_ input: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "<think>[\\s\\S]*?</think>", options: [.caseInsensitive]) else {
            return input
        }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "")
    }
}
