import Foundation

public enum PipelineStartStage: Sendable {
    case fromSTT
    case fromDiarization
    case summarizeOnly
}

public struct PipelineProgress: Sendable {
    public let status: MeetingStatus
    public let fraction: Double
    public let message: String

    public init(status: MeetingStatus, fraction: Double, message: String) {
        self.status = status
        self.fraction = max(0, min(1, fraction))
        self.message = message
    }
}

/// Executes the low-memory, sequential load-and-unload post-recording pipeline:
///   1. Load STT -> Transcribe Mic & System tracks -> Unload STT
///   2. Load Diarizer -> Diarize System track only -> Unload Diarizer
///   3. Align timestamps & merge Mic ("self") + System speakers -> Save transcript.json
///   4. (Optional) Call OpenAI-compatible LLM -> Save summary.md & export.md
public final class MeetingPipeline: Sendable {
    private let store: MeetingStore
    private let modelManager: ModelManager
    private let voiceprintStore: VoiceprintStore
    private let secretStore: SecretStore
    private let llmClient: OpenAICompatibleClient

    public init(
        store: MeetingStore,
        modelManager: ModelManager,
        voiceprintStore: VoiceprintStore? = nil,
        secretStore: SecretStore = KeychainStore(),
        llmClient: OpenAICompatibleClient = OpenAICompatibleClient()
    ) {
        self.store = store
        self.modelManager = modelManager
        self.voiceprintStore = voiceprintStore ?? VoiceprintStore(rootDirectory: store.rootDirectory)
        self.secretStore = secretStore
        self.llmClient = llmClient
    }

    public func process(
        meeting initialMeeting: Meeting,
        settings: AppSettings,
        startStage: PipelineStartStage = .fromSTT,
        templateOverride: PromptTemplate? = nil,
        onUpdate: @escaping @Sendable (Meeting, PipelineProgress) -> Void
    ) async throws -> Meeting {
        var meeting = initialMeeting
        meeting.lastError = nil

        do {
            var micSegments: [TranscriptSegment] =
                store.loadIntermediate([TranscriptSegment].self, filename: "mic_segments.json", for: meeting) ?? []
            var systemSegments: [TranscriptSegment] =
                store.loadIntermediate([TranscriptSegment].self, filename: "system_segments.json", for: meeting) ?? []
            var diarizationSegments: [DiarizationSegment] =
                store.loadIntermediate([DiarizationSegment].self, filename: "diarization_segments.json", for: meeting) ?? []

            // MARK: Step 1 - STT (Load -> Transcribe -> Unload)
            if startStage == .fromSTT {
                meeting.status = .transcribing
                meeting.sttEngineID = settings.selectedSTTEngine.rawValue
                meeting.updatedAt = Date()
                try store.save(meeting)
                onUpdate(meeting, PipelineProgress(status: .transcribing, fraction: 0.05, message: "文字起こしを開始します..."))

                let engine = makeTranscriptionEngine(settings: settings)
                let micURL = store.micAudioURL(for: meeting)
                let sysURL = store.systemAudioURL(for: meeting)

                if meeting.hasMicAudio && FileManager.default.fileExists(atPath: micURL.path) {
                    let snapshot = meeting
                    micSegments = try await engine.transcribe(
                        audioURL: micURL,
                        track: .microphone,
                        language: settings.selectedSTTEngine.defaultLanguage
                    ) { p, msg in
                        onUpdate(snapshot, PipelineProgress(status: .transcribing, fraction: 0.05 + p * 0.25, message: msg))
                    }
                    micSegments = VocabularyPostProcessor.apply(entries: settings.vocabularyEntries, to: micSegments)
                    try store.saveIntermediate(micSegments, filename: "mic_segments.json", for: meeting)
                }

                if meeting.hasSystemAudio && FileManager.default.fileExists(atPath: sysURL.path) {
                    let snapshot = meeting
                    systemSegments = try await engine.transcribe(
                        audioURL: sysURL,
                        track: .system,
                        language: settings.selectedSTTEngine.defaultLanguage
                    ) { p, msg in
                        onUpdate(snapshot, PipelineProgress(status: .transcribing, fraction: 0.30 + p * 0.30, message: msg))
                    }
                    systemSegments = VocabularyPostProcessor.apply(entries: settings.vocabularyEntries, to: systemSegments)
                    try store.saveIntermediate(systemSegments, filename: "system_segments.json", for: meeting)
                }

                await engine.unloadModel()
            }

            // MARK: Step 2 - Diarization (System track only: Load -> Diarize -> Unload)
            if startStage == .fromSTT || startStage == .fromDiarization {
                let sysURL = store.systemAudioURL(for: meeting)
                if settings.enableDiarization && meeting.hasSystemAudio && !systemSegments.isEmpty &&
                    FileManager.default.fileExists(atPath: sysURL.path) {
                    meeting.status = .diarizing
                    meeting.updatedAt = Date()
                    try store.save(meeting)
                    onUpdate(meeting, PipelineProgress(status: .diarizing, fraction: 0.62, message: "システム音声の話者分離を実行中..."))

                    let diarizer = FluidAudioDiarizer(modelsDirectory: modelManager.fluidAudioModelsDirectory)
                    let snapshot = meeting
                    diarizationSegments = try await diarizer.diarize(audioURL: sysURL) { p, msg in
                        onUpdate(snapshot, PipelineProgress(status: .diarizing, fraction: 0.62 + p * 0.20, message: msg))
                    }
                    await diarizer.unloadModel()
                    try store.saveIntermediate(diarizationSegments, filename: "diarization_segments.json", for: meeting)
                } else {
                    diarizationSegments = []
                }

                // MARK: Step 3 - Timestamp alignment & chronological merge
                meeting.status = .aligning
                onUpdate(meeting, PipelineProgress(status: .aligning, fraction: 0.85, message: "話者とタイムスタンプを突合中..."))

                let aligned = TranscriptAligner.alignAndMerge(
                    micSegments: micSegments,
                    systemSegments: systemSegments,
                    diarizationSegments: diarizationSegments,
                    selfDisplayName: settings.selfDisplayName,
                    voiceprintStore: settings.enableVoiceprintMemory ? voiceprintStore : nil,
                    voiceprintThreshold: settings.voiceprintMatchThreshold
                )
                meeting.segments = aligned.segments
                meeting.speakers = aligned.speakers
                meeting.updatedAt = Date()
                try store.save(meeting)
            }

            // MARK: Step 4 - LLM Minutes Summarization (Optional / On-demand)
            let shouldSummarize = (startStage == .summarizeOnly) ||
                (settings.autoSummarizeAfterRecording && settings.activeLLMProfile != nil)

            if shouldSummarize, let profile = settings.activeLLMProfile {
                meeting.status = .summarizing
                meeting.updatedAt = Date()
                try store.save(meeting)
                onUpdate(meeting, PipelineProgress(status: .summarizing, fraction: 0.90, message: "\(profile.name) で議事録を作成中..."))

                let template = templateOverride ?? settings.activeTemplate
                let apiKey = try? secretStore.loadSecret(account: profile.keychainAccount)
                let summary = try await llmClient.summarize(
                    meeting: meeting,
                    template: template,
                    profile: profile,
                    apiKey: apiKey
                )
                meeting.summaryMarkdown = summary
                meeting.templateID = template.id
            }

            meeting.status = .completed
            meeting.lastError = nil
            meeting.updatedAt = Date()
            try store.save(meeting)

            // Phase 2: Obsidian Vault / arbitrary local folder auto-export (per-meeting or Daily Note append)
            if let exportDir = settings.autoExportDirectoryPath,
               !exportDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                _ = try? AutoExporter.export(
                    meeting: meeting,
                    directoryPath: exportDir,
                    mode: settings.autoExportMode,
                    dailyNoteFilenameFormat: settings.dailyNoteFilenameFormat,
                    obsidianVaultName: settings.obsidianVaultName
                )
            }

            if settings.deleteAudioAfterProcessing && startStage == .fromSTT {
                try? store.deleteAudioFiles(for: &meeting)
            }

            onUpdate(meeting, PipelineProgress(status: .completed, fraction: 1.0, message: "処理が完了しました"))
            return meeting
        } catch {
            meeting.status = .failed
            meeting.lastError = error.localizedDescription
            meeting.updatedAt = Date()
            try? store.save(meeting)
            onUpdate(meeting, PipelineProgress(status: .failed, fraction: 0, message: error.localizedDescription))
            throw error
        }
    }

    private func makeTranscriptionEngine(settings: AppSettings) -> any TranscriptionEngine {
        switch settings.selectedSTTEngine {
        case .haasJaV15:
            return SpeechCppEngine(
                modelName: "haas-ja-v1.5",
                modelsDirectory: modelManager.speechModelsDirectory,
                appSupportRoot: store.rootDirectory,
                binaryOverridePath: settings.speechBinaryPathOverride,
                transcriptMode: settings.haasTranscriptMode,
                customVocabulary: settings.effectiveHaasKeywords
            )
        case .parakeetTDTv3:
            return ParakeetEngine(
                modelsDirectory: modelManager.parakeetModelsDirectory,
                vocabularyEntries: settings.vocabularyEntries
            )
        case .whisperLargeV3Turbo:
            return WhisperKitEngine(
                modelVariant: ModelCatalog.whisperLargeV3Turbo.modelIdentifier,
                modelsDirectory: modelManager.whisperModelsDirectory
            )
        }
    }
}
