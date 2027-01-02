import Foundation
import MeetRecCore
import Testing

@Suite("SpeechCpp & Summarization & Export Tests")
struct CorePipelineHelpersTests {
    @Test("Parses speech.cpp JSON output with segments")
    func parsesSpeechCppJSON() throws {
        let json = """
            {"file":"mic.wav","text":"テストです。よろしくお願いします。","stop":"complete","segments":[{"start":0.12,"end":1.45,"text":"テストです。"},{"start":1.8,"end":3.2,"text":"よろしくお願いします。"}]}
            """
        let segments = try SpeechCppOutputParser.parse(
            stdout: json,
            track: .microphone,
            defaultSpeakerID: SpeakerProfile.selfID
        )
        #expect(segments.count == 2)
        #expect(segments[0].startTime == 0.12)
        #expect(segments[0].text == "テストです。")
        #expect(segments[1].speakerID == "self")
    }

    @Test("Builds OpenAI-compatible request with disableThinking options")
    func buildsOpenAIRequestWithDisableThinking() throws {
        let client = OpenAICompatibleClient()
        let profile = LLMProfile(
            name: "Ollama Qwen3",
            baseURL: "http://localhost:11434/v1",
            model: "qwen3:8b",
            requiresAPIKey: false,
            disableThinking: true
        )
        let req = try client.buildChatRequest(
            profile: profile,
            apiKey: nil,
            systemPrompt: "sys",
            userPrompt: "usr"
        )
        #expect(req.url?.absoluteString == "http://localhost:11434/v1/chat/completions")
        #expect(req.value(forHTTPHeaderField: "Authorization") == nil)

        let body = try #require(req.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let kwargs = try #require(json["chat_template_kwargs"] as? [String: Bool])
        #expect(kwargs["enable_thinking"] == false)
        #expect(json["think"] as? Bool == false)
    }

    @Test("Builds Anthropic Claude Messages API request and extracts text blocks")
    func buildsAnthropicClaudeRequestAndDecodesResponse() throws {
        let client = OpenAICompatibleClient()
        let profile = LLMProfile(
            name: "Claude (Anthropic 公式 / BYOK)",
            providerType: .anthropic,
            baseURL: "https://api.anthropic.com/v1",
            model: "claude-sonnet-5-6",
            requiresAPIKey: true,
            maxTokens: 4096
        )

        let req = try client.buildChatRequest(
            profile: profile,
            apiKey: "sk-ant-test-key",
            systemPrompt: "議事録を作成してください",
            userPrompt: "会議ログです"
        )

        #expect(req.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(req.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test-key")
        #expect(req.value(forHTTPHeaderField: "anthropic-version") == OpenAICompatibleClient.anthropicAPIVersion)
        #expect(req.value(forHTTPHeaderField: "Authorization") == nil)

        let body = try #require(req.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] as? String == "claude-sonnet-5-6")
        #expect(json["max_tokens"] as? Int == 4096)
        #expect(json["system"] as? String == "議事録を作成してください")
        #expect(json["temperature"] == nil)

        let responseJSON = """
            {"id":"msg_123","type":"message","role":"assistant","content":[{"type":"thinking","thinking":"step by step"},{"type":"text","text":"### 決定事項\\n- Claude 直接連携を有効化"}]}
            """
        let extracted = try OpenAICompatibleClient.extractContent(
            from: Data(responseJSON.utf8),
            providerType: .anthropic
        )
        #expect(extracted == "### 決定事項\n- Claude 直接連携を有効化")
    }

    @Test("Builds ant CLI arguments and stdin JSON payload cleanly")
    func buildsAntCLIArgsAndPayload() throws {
        let profile = LLMProfile(
            name: "Claude (ant CLI)",
            providerType: .anthropicAntCLI,
            baseURL: "https://api.anthropic.com/v1",
            model: "claude-sonnet-5-6",
            requiresAPIKey: false,
            maxTokens: 2048,
            antProfileName: "work"
        )

        let args = AntCLIClient.buildArguments(profile: profile)
        #expect(args == ["--format", "json", "--no-color", "--profile", "work", "messages", "create"])

        let payloadData = try AntCLIClient.buildStdinPayload(
            profile: profile,
            systemPrompt: "sys prompt",
            userPrompt: "user prompt"
        )
        let json = try #require(try JSONSerialization.jsonObject(with: payloadData) as? [String: Any])
        #expect(json["model"] as? String == "claude-sonnet-5-6")
        #expect(json["max_tokens"] as? Int == 2048)
        #expect(json["system"] as? String == "sys prompt")
        let messages = try #require(json["messages"] as? [[String: String]])
        #expect(messages.count == 1)
        #expect(messages[0]["role"] == "user")
        #expect(messages[0]["content"] == "user prompt")
    }

    @Test("LLMProfile.supportedProviderTypes restricts ant CLI and Anthropic API to Claude profiles only")
    func supportedProviderTypesFiltering() {
        let claude = LLMProfile(
            name: "Claude (Anthropic 公式)",
            providerType: .anthropic,
            baseURL: "https://api.anthropic.com/v1",
            model: "claude-sonnet-5-6"
        )
        #expect(claude.supportedProviderTypes == [.claudeCode, .anthropicAntCLI, .anthropic])

        let gemini = LLMProfile(
            name: "Gemini (OpenAI互換 / BYOK)",
            providerType: .openAICompatible,
            baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
            model: "gemini-2.5-flash"
        )
        #expect(gemini.supportedProviderTypes == [.openAICompatible])

        let openRouter = LLMProfile(
            name: "OpenRouter (Claude 経由)",
            providerType: .openAICompatible,
            baseURL: "https://openrouter.ai/api/v1",
            model: "anthropic/claude-sonnet-4"
        )
        #expect(openRouter.supportedProviderTypes == [.openAICompatible])

        let ollama = LLMProfile(
            name: "Ollama (ローカル)",
            providerType: .openAICompatible,
            baseURL: "http://localhost:11434/v1",
            model: "qwen3:8b",
            requiresAPIKey: false
        )
        #expect(ollama.supportedProviderTypes == [.openAICompatible])
    }

    @Test("Strips <think> tags from reasoning model responses")
    func stripsThinkTags() {
        let raw = "<think>internal reasoning\nline2</think>\n### 1. 概要\n決定しました。"
        let cleaned = OpenAICompatibleClient.stripThinkTags(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(cleaned == "### 1. 概要\n決定しました。")
    }

    @Test("Renders prompt bundle and Markdown export cleanly")
    func rendersPromptAndMarkdown() {
        let meeting = Meeting(
            title: "週次定例",
            durationSeconds: 125,
            sttEngineID: "haas-ja-v1.5",
            directoryName: "2026-12-30_test",
            speakers: [
                SpeakerProfile(id: "self", displayName: "自分", isSelf: true),
                SpeakerProfile(id: "SPEAKER_01", displayName: "佐藤"),
            ],
            segments: [
                TranscriptSegment(track: .microphone, startTime: 5, endTime: 10, text: "開始します。", speakerID: "self"),
                TranscriptSegment(track: .system, startTime: 12, endTime: 20, text: "了解です。", speakerID: "SPEAKER_01"),
            ],
            summaryMarkdown: "### 決定事項\n- リリース日は来週月曜"
        )

        let copyBundle = PromptTemplates.renderCopyablePromptBundle(
            template: PromptTemplates.regularMeeting,
            meeting: meeting
        )
        #expect(copyBundle.contains("週次定例"))
        #expect(copyBundle.contains("[00:00:05] 自分: 開始します。"))
        #expect(copyBundle.contains("[00:00:12] 佐藤: 了解です。"))

        let md = MarkdownExporter.render(meeting: meeting)
        #expect(md.contains("title: \"週次定例\""))
        #expect(md.contains("## 要約・議事録"))
        #expect(md.contains("リリース日は来週月曜"))
        #expect(md.contains("- **[00:00:12] 佐藤**: 了解です。"))
    }

    @Test("Persists and reloads meetings and settings via MeetingStore")
    func persistsMeetingStore() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetrec-store-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try MeetingStore(rootDirectory: root)
        var settings = store.loadSettings()
        settings.selfDisplayName = "山田"
        try store.saveSettings(settings)
        #expect(store.loadSettings().selfDisplayName == "山田")

        var meeting = try store.createNewMeeting(
            title: "設計レビュー",
            sttEngineID: STTEngineType.haasJaV15.rawValue,
            selfDisplayName: "山田"
        )
        meeting.segments = [
            TranscriptSegment(track: .microphone, startTime: 1, endTime: 3, text: "テスト発言", speakerID: "self")
        ]
        try store.save(meeting)

        let loaded = store.loadAllMeetings()
        #expect(loaded.count == 1)
        #expect(loaded[0].title == "設計レビュー")
        #expect(loaded[0].segments.count == 1)
        #expect(FileManager.default.fileExists(atPath: store.exportMarkdownURL(for: meeting).path))
    }
}
