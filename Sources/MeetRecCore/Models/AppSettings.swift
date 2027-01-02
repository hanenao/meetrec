import Foundation

public enum STTEngineType: String, Codable, Sendable, CaseIterable, Identifiable {
    case haasJaV15 = "haas-ja-v1.5"
    case parakeetTDTv3 = "parakeet-tdt-v3"
    case whisperLargeV3Turbo = "whisper-large-v3-turbo"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .haasJaV15:
            return "日本語（Haas-ja-v1.5）"
        case .parakeetTDTv3:
            return "英語・欧州の言語（Parakeet TDT v3）"
        case .whisperLargeV3Turbo:
            return "多言語（Whisper large-v3-turbo）"
        }
    }

    /// Name without the explanation, for places that only state which engine was used.
    public var shortName: String {
        switch self {
        case .haasJaV15: return "Haas-ja-v1.5"
        case .parakeetTDTv3: return "Parakeet TDT v3"
        case .whisperLargeV3Turbo: return "Whisper large-v3-turbo"
        }
    }

    public var defaultLanguage: String? {
        switch self {
        case .haasJaV15: return "ja"
        case .parakeetTDTv3: return "en"
        case .whisperLargeV3Turbo: return nil
        }
    }
}

public enum HaasTranscriptMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case verbatim
    case intended

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .verbatim: return "話したとおりに残す"
        case .intended: return "読みやすく整える（「えー」などを省く）"
        }
    }
}

public struct VocabularyEntry: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public var term: String
    /// Optional pronunciation / reading (used by Haas as `term=reading`, e.g. `MeetRec=ミートレック`).
    public var reading: String
    /// Optional misrecognized forms to normalize in post-processing (comma-separated in UI).
    public var aliases: [String]

    public init(
        id: UUID = UUID(),
        term: String,
        reading: String = "",
        aliases: [String] = []
    ) {
        self.id = id
        self.term = term
        self.reading = reading
        self.aliases = aliases
    }

    /// Reads a list as typed, with either Latin or Japanese commas.
    public static func aliases(from input: String) -> [String] {
        input
            .split { ",、，".contains($0) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Formats the entry for `speech.cpp --keywords` (`term=reading` or `term`).
    public var haasKeywordFormat: String {
        let cleanTerm = term.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanReading = reading.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanReading.isEmpty {
            return cleanTerm
        }
        return "\(cleanTerm)=\(cleanReading)"
    }
}

public enum AutoExportMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case perMeeting
    case dailyNoteAppend

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .perMeeting:
            return "会議ごとに 1 つのファイル"
        case .dailyNoteAppend:
            return "その日のノートに追記"
        }
    }
}

public enum LLMProviderType: String, Codable, Sendable, CaseIterable, Identifiable {
    case openAICompatible
    case anthropic
    case anthropicAntCLI
    /// The user's own ChatGPT plan, through "Sign in with ChatGPT".
    case chatGPTPlan
    /// The `claude` command the user has installed and signed in to.
    case claudeCode

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openAICompatible:
            return "OpenAI 互換 API"
        case .anthropic:
            return "API キー"
        case .anthropicAntCLI:
            return "ant コマンドでログイン（API キー不要）"
        case .chatGPTPlan:
            return "ChatGPT のプラン（API キー不要）"
        case .claudeCode:
            return "claude コマンド（API キー不要）"
        }
    }

    /// Whether the service is called with an API key kept by MeetRec.
    public var canUseAPIKey: Bool {
        switch self {
        case .openAICompatible, .anthropic: return true
        case .anthropicAntCLI, .chatGPTPlan, .claudeCode: return false
        }
    }
}

public struct LLMProfile: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public var name: String
    public var providerType: LLMProviderType
    public var baseURL: String
    public var model: String
    public var requiresAPIKey: Bool
    /// Disable reasoning / thinking output (e.g., Qwen3 `enable_thinking: false`).
    public var disableThinking: Bool
    public var maxTokens: Int
    public var timeoutSeconds: TimeInterval
    public var temperature: Double
    /// Optional `ant --profile <name>` override when `providerType == .anthropicAntCLI`.
    public var antProfileName: String?
    /// Optional explicit path to the `ant` CLI binary.
    public var antBinaryPathOverride: String?
    /// Optional explicit path to the `claude` command.
    public var claudeBinaryPathOverride: String?

    public init(
        id: UUID = UUID(),
        name: String,
        providerType: LLMProviderType = .openAICompatible,
        baseURL: String,
        model: String,
        requiresAPIKey: Bool = true,
        disableThinking: Bool = false,
        maxTokens: Int = 4096,
        timeoutSeconds: TimeInterval = 180,
        temperature: Double = 0.2,
        antProfileName: String? = nil,
        antBinaryPathOverride: String? = nil,
        claudeBinaryPathOverride: String? = nil
    ) {
        self.id = id
        self.name = name
        self.providerType = providerType
        self.baseURL = baseURL
        self.model = model
        self.requiresAPIKey = requiresAPIKey
        self.disableThinking = disableThinking
        self.maxTokens = maxTokens
        self.timeoutSeconds = timeoutSeconds
        self.temperature = temperature
        self.antProfileName = antProfileName
        self.antBinaryPathOverride = antBinaryPathOverride
        self.claudeBinaryPathOverride = claudeBinaryPathOverride
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        let decodedURL = try c.decode(String.self, forKey: .baseURL)
        self.baseURL = decodedURL
        if let decodedType = try c.decodeIfPresent(LLMProviderType.self, forKey: .providerType) {
            self.providerType = decodedType
        } else if decodedURL.lowercased().contains("anthropic.com") {
            self.providerType = .anthropic
        } else {
            self.providerType = .openAICompatible
        }
        self.model = try c.decode(String.self, forKey: .model)
        self.requiresAPIKey = try c.decodeIfPresent(Bool.self, forKey: .requiresAPIKey) ?? self.providerType.canUseAPIKey
        self.disableThinking = try c.decodeIfPresent(Bool.self, forKey: .disableThinking) ?? false
        self.maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens) ?? 4096
        self.timeoutSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .timeoutSeconds) ?? 180
        self.temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0.2
        self.antProfileName = try c.decodeIfPresent(String.self, forKey: .antProfileName)
        self.antBinaryPathOverride = try c.decodeIfPresent(String.self, forKey: .antBinaryPathOverride)
        self.claudeBinaryPathOverride = try c.decodeIfPresent(String.self, forKey: .claudeBinaryPathOverride)
    }

    public var keychainAccount: String {
        "llm-profile-\(id.uuidString)"
    }

    /// Returns only the API / auth modes supported by this LLM provider profile.
    /// Modes that only work with one company's models are only offered for that company's profiles.
    public var supportedProviderTypes: [LLMProviderType] {
        let lowerURL = baseURL.lowercased()
        let lowerName = name.lowercased()
        let isOpenRouter = lowerURL.contains("openrouter.ai") || lowerName.contains("openrouter")
        let isAnthropicNative =
            !isOpenRouter
            && ([.anthropic, .anthropicAntCLI, .claudeCode].contains(providerType) || lowerURL.contains("anthropic.com") || lowerName.contains("claude")
                || lowerName.contains("anthropic"))
        if isAnthropicNative {
            return [.claudeCode, .anthropicAntCLI, .anthropic]
        }
        if providerType == .chatGPTPlan || URL(string: baseURL)?.host()?.lowercased() == "api.openai.com" {
            return [.chatGPTPlan, .openAICompatible]
        }
        return [.openAICompatible]
    }

    /// Whether the transcript stays on this Mac when this service summarizes it.
    public var isLocal: Bool {
        guard providerType == .openAICompatible, let host = URL(string: baseURL)?.host()?.lowercased() else {
            return false
        }
        return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
    }

    /// The model is chosen from the account's own list after signing in.
    public static func chatGPTPlan(id: UUID = UUID()) -> LLMProfile {
        LLMProfile(
            id: id,
            name: "ChatGPT（プラン）",
            providerType: .chatGPTPlan,
            baseURL: "https://api.openai.com/v1",
            model: "",
            requiresAPIKey: false,
            timeoutSeconds: 300
        )
    }

    public static func claudeCode(id: UUID = UUID()) -> LLMProfile {
        LLMProfile(
            id: id,
            name: "Claude（claude コマンド）",
            providerType: .claudeCode,
            baseURL: "https://api.anthropic.com/v1",
            model: "sonnet",
            requiresAPIKey: false,
            timeoutSeconds: 300
        )
    }

    public static let defaultPresets: [LLMProfile] = [
        LLMProfile(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111101")!,
            name: "Ollama",
            baseURL: "http://localhost:11434/v1",
            model: "qwen3:8b",
            requiresAPIKey: false,
            disableThinking: true,
            timeoutSeconds: 240
        ),
        LLMProfile(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111102")!,
            name: "LM Studio",
            baseURL: "http://localhost:1234/v1",
            model: "local-model",
            requiresAPIKey: false,
            disableThinking: true,
            timeoutSeconds: 240
        ),
        chatGPTPlan(id: UUID(uuidString: "11111111-1111-1111-1111-111111111108")!),
        claudeCode(id: UUID(uuidString: "11111111-1111-1111-1111-111111111109")!),
        LLMProfile(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111107")!,
            name: "Claude（ant コマンド）",
            providerType: .anthropicAntCLI,
            baseURL: "https://api.anthropic.com/v1",
            model: "claude-sonnet-5-6",
            requiresAPIKey: false,
            disableThinking: false,
            maxTokens: 4096
        ),
        LLMProfile(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111106")!,
            name: "Claude（API キー）",
            providerType: .anthropic,
            baseURL: "https://api.anthropic.com/v1",
            model: "claude-sonnet-5-6",
            requiresAPIKey: true,
            disableThinking: false,
            maxTokens: 4096
        ),
        LLMProfile(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111103")!,
            name: "OpenAI（API キー）",
            baseURL: "https://api.openai.com/v1",
            model: "gpt-4.1-mini",
            requiresAPIKey: true,
            disableThinking: false
        ),
        LLMProfile(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111104")!,
            name: "Gemini",
            baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
            model: "gemini-2.5-flash",
            requiresAPIKey: true,
            disableThinking: false
        ),
        LLMProfile(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111105")!,
            name: "OpenRouter",
            baseURL: "https://openrouter.ai/api/v1",
            model: "anthropic/claude-sonnet-4",
            requiresAPIKey: true,
            disableThinking: false
        ),
    ]
}

public struct PromptTemplate: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public var name: String
    public var systemPrompt: String
    public var userPromptTemplate: String
    public var isBuiltIn: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        systemPrompt: String,
        userPromptTemplate: String,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.systemPrompt = systemPrompt
        self.userPromptTemplate = userPromptTemplate
        self.isBuiltIn = isBuiltIn
    }
}

public struct AppSettings: Codable, Sendable, Equatable {
    public var hasCompletedOnboarding: Bool
    public var selfDisplayName: String
    public var selectedSTTEngine: STTEngineType
    public var haasTranscriptMode: HaasTranscriptMode
    public var enableDiarization: Bool
    /// Provisional transcript while recording. Off by default: it keeps models loaded during the meeting.
    public var enableLiveTranscription: Bool
    public var autoSummarizeAfterRecording: Bool
    public var deleteAudioAfterProcessing: Bool
    public var selectedLLMProfileID: UUID?
    public var llmProfiles: [LLMProfile]
    public var selectedTemplateID: UUID
    public var templates: [PromptTemplate]
    public var speechBinaryPathOverride: String?
    /// Legacy raw vocabulary lines (migrated into `vocabularyEntries` when empty).
    public var customVocabulary: [String]
    /// Phase 2: Structured custom vocabulary entries (term, reading, aliases).
    public var vocabularyEntries: [VocabularyEntry]
    /// Phase 2: Voiceprint memory auto-labeling.
    public var enableVoiceprintMemory: Bool
    public var voiceprintMatchThreshold: Float
    /// Phase 2: Auto-detect Zoom / Meet / Teams / Slack Huddle meetings.
    public var enableMeetingAutoDetection: Bool
    /// Phase 2: Obsidian Vault / local folder auto-export.
    public var autoExportDirectoryPath: String?
    public var autoExportMode: AutoExportMode
    public var dailyNoteFilenameFormat: String
    public var obsidianVaultName: String?

    public init(
        hasCompletedOnboarding: Bool = false,
        selfDisplayName: String = "自分",
        selectedSTTEngine: STTEngineType = .haasJaV15,
        haasTranscriptMode: HaasTranscriptMode = .intended,
        enableDiarization: Bool = true,
        enableLiveTranscription: Bool = false,
        autoSummarizeAfterRecording: Bool = false,
        deleteAudioAfterProcessing: Bool = false,
        selectedLLMProfileID: UUID? = nil,
        llmProfiles: [LLMProfile] = LLMProfile.defaultPresets,
        selectedTemplateID: UUID = PromptTemplates.regularMeeting.id,
        templates: [PromptTemplate] = PromptTemplates.builtInTemplates,
        speechBinaryPathOverride: String? = nil,
        customVocabulary: [String] = [],
        vocabularyEntries: [VocabularyEntry] = [],
        enableVoiceprintMemory: Bool = true,
        voiceprintMatchThreshold: Float = 0.72,
        enableMeetingAutoDetection: Bool = true,
        autoExportDirectoryPath: String? = nil,
        autoExportMode: AutoExportMode = .perMeeting,
        dailyNoteFilenameFormat: String = "yyyy-MM-dd.md",
        obsidianVaultName: String? = nil
    ) {
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.selfDisplayName = selfDisplayName
        self.selectedSTTEngine = selectedSTTEngine
        self.haasTranscriptMode = haasTranscriptMode
        self.enableDiarization = enableDiarization
        self.enableLiveTranscription = enableLiveTranscription
        self.autoSummarizeAfterRecording = autoSummarizeAfterRecording
        self.deleteAudioAfterProcessing = deleteAudioAfterProcessing
        self.selectedLLMProfileID = selectedLLMProfileID
        self.llmProfiles = llmProfiles
        self.selectedTemplateID = selectedTemplateID
        self.templates = templates
        self.speechBinaryPathOverride = speechBinaryPathOverride
        self.customVocabulary = customVocabulary
        self.vocabularyEntries = vocabularyEntries
        self.enableVoiceprintMemory = enableVoiceprintMemory
        self.voiceprintMatchThreshold = voiceprintMatchThreshold
        self.enableMeetingAutoDetection = enableMeetingAutoDetection
        self.autoExportDirectoryPath = autoExportDirectoryPath
        self.autoExportMode = autoExportMode
        self.dailyNoteFilenameFormat = dailyNoteFilenameFormat
        self.obsidianVaultName = obsidianVaultName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.hasCompletedOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? false
        self.selfDisplayName = try c.decodeIfPresent(String.self, forKey: .selfDisplayName) ?? "自分"
        self.selectedSTTEngine = try c.decodeIfPresent(STTEngineType.self, forKey: .selectedSTTEngine) ?? .haasJaV15
        self.haasTranscriptMode = try c.decodeIfPresent(HaasTranscriptMode.self, forKey: .haasTranscriptMode) ?? .intended
        self.enableDiarization = try c.decodeIfPresent(Bool.self, forKey: .enableDiarization) ?? true
        self.enableLiveTranscription = try c.decodeIfPresent(Bool.self, forKey: .enableLiveTranscription) ?? false
        self.autoSummarizeAfterRecording = try c.decodeIfPresent(Bool.self, forKey: .autoSummarizeAfterRecording) ?? false
        self.deleteAudioAfterProcessing = try c.decodeIfPresent(Bool.self, forKey: .deleteAudioAfterProcessing) ?? false
        self.selectedLLMProfileID = try c.decodeIfPresent(UUID.self, forKey: .selectedLLMProfileID)
        self.llmProfiles = try c.decodeIfPresent([LLMProfile].self, forKey: .llmProfiles) ?? LLMProfile.defaultPresets
        self.selectedTemplateID = try c.decodeIfPresent(UUID.self, forKey: .selectedTemplateID) ?? PromptTemplates.regularMeeting.id
        self.templates = try c.decodeIfPresent([PromptTemplate].self, forKey: .templates) ?? PromptTemplates.builtInTemplates
        self.speechBinaryPathOverride = try c.decodeIfPresent(String.self, forKey: .speechBinaryPathOverride)
        let legacyVocab = try c.decodeIfPresent([String].self, forKey: .customVocabulary) ?? []
        self.customVocabulary = legacyVocab
        let decodedEntries = try c.decodeIfPresent([VocabularyEntry].self, forKey: .vocabularyEntries) ?? []
        if decodedEntries.isEmpty && !legacyVocab.isEmpty {
            self.vocabularyEntries = legacyVocab.map { line in
                let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
                return VocabularyEntry(
                    term: parts[0].trimmingCharacters(in: .whitespaces),
                    reading: parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
                )
            }
        } else {
            self.vocabularyEntries = decodedEntries
        }
        self.enableVoiceprintMemory = try c.decodeIfPresent(Bool.self, forKey: .enableVoiceprintMemory) ?? true
        self.voiceprintMatchThreshold = try c.decodeIfPresent(Float.self, forKey: .voiceprintMatchThreshold) ?? 0.72
        self.enableMeetingAutoDetection = try c.decodeIfPresent(Bool.self, forKey: .enableMeetingAutoDetection) ?? true
        self.autoExportDirectoryPath = try c.decodeIfPresent(String.self, forKey: .autoExportDirectoryPath)
        self.autoExportMode = try c.decodeIfPresent(AutoExportMode.self, forKey: .autoExportMode) ?? .perMeeting
        self.dailyNoteFilenameFormat = try c.decodeIfPresent(String.self, forKey: .dailyNoteFilenameFormat) ?? "yyyy-MM-dd.md"
        self.obsidianVaultName = try c.decodeIfPresent(String.self, forKey: .obsidianVaultName)
    }

    public var effectiveHaasKeywords: [String] {
        let fromEntries =
            vocabularyEntries
            .map(\.haasKeywordFormat)
            .filter { !$0.isEmpty }
        if !fromEntries.isEmpty {
            return fromEntries
        }
        return customVocabulary
    }

    public var activeLLMProfile: LLMProfile? {
        guard let id = selectedLLMProfileID else { return nil }
        return llmProfiles.first(where: { $0.id == id })
    }

    public var activeTemplate: PromptTemplate {
        templates.first(where: { $0.id == selectedTemplateID })
            ?? templates.first
            ?? PromptTemplates.regularMeeting
    }
}
