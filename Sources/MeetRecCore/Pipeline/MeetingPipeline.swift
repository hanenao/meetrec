import Foundation

public enum PipelineStartStage: String, Codable, Sendable {
    case fromSTT
    case fromDiarization
    case summarizeOnly

    public var retryLabel: String {
        switch self {
        case .fromSTT: return "文字起こしから再実行"
        case .fromDiarization: return "話者の判別から再実行"
        case .summarizeOnly: return "議事録作成を再実行"
        }
    }
}

public enum PipelineError: Error, LocalizedError, Equatable {
    case audioMissing
    case transcriptMissing

    public var errorDescription: String? {
        switch self {
        case .audioMissing:
            return "文字起こしできる音声データがありません（録音されていないか、削除済みです）。"
        case .transcriptMissing:
            return "文字起こし結果がないため、話者の判別だけを実行できません。文字起こしから実行してください。"
        }
    }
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
        onWarning: (@Sendable (String) -> Void)? = nil,
        onUpdate: @escaping @Sendable (Meeting, PipelineProgress) -> Void
    ) async throws -> Meeting {
        // The pipeline only ever writes the fields it owns, on top of the latest stored version (`store.update`),
        // so titles / speaker names edited while it runs are kept and a deleted meeting is not recreated.
        var meeting = initialMeeting
        var currentStage = startStage
        let isRetryAfterFailure = initialMeeting.status == .failed

        do {
            let storedMic = store.loadIntermediate([TranscriptSegment].self, filename: "mic_segments.json", for: meeting)
            let storedSystem = store.loadIntermediate([TranscriptSegment].self, filename: "system_segments.json", for: meeting)
            var micSegments = storedMic ?? []
            var systemSegments = storedSystem ?? []
            var diarizationSegments: [DiarizationSegment] =
                store.loadIntermediate([DiarizationSegment].self, filename: "diarization_segments.json", for: meeting) ?? []

            // MARK: Step 1 - STT (Load -> Transcribe -> Unload)
            if startStage == .fromSTT {
                let hasAudio =
                    (meeting.hasMicAudio && FileManager.default.fileExists(atPath: store.micAudioURL(for: meeting).path))
                    || (meeting.hasSystemAudio && FileManager.default.fileExists(atPath: store.systemAudioURL(for: meeting).path))
                guard hasAudio else { throw PipelineError.audioMissing }

                meeting = try store.update(meeting) {
                    $0.status = .transcribing
                    $0.lastError = nil
                    $0.failedStage = nil
                    $0.sttEngineID = settings.selectedSTTEngine.rawValue
                }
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
                if startStage == .fromDiarization && storedMic == nil && storedSystem == nil {
                    currentStage = .fromSTT  // a retry must start from transcription
                    throw PipelineError.transcriptMissing
                }
                currentStage = .fromDiarization
                let sysURL = store.systemAudioURL(for: meeting)
                let hasSystemAudioFile = meeting.hasSystemAudio && FileManager.default.fileExists(atPath: sysURL.path)
                if !settings.enableDiarization || systemSegments.isEmpty {
                    diarizationSegments = []
                } else if hasSystemAudioFile {
                    meeting = try store.update(meeting) {
                        $0.status = .diarizing
                        $0.lastError = nil
                        $0.failedStage = nil
                    }
                    onUpdate(meeting, PipelineProgress(status: .diarizing, fraction: 0.62, message: "相手の声を人ごとに分けています..."))

                    let diarizer = FluidAudioDiarizer(modelsDirectory: modelManager.fluidAudioModelsDirectory)
                    let snapshot = meeting
                    diarizationSegments = try await diarizer.diarize(audioURL: sysURL) { p, msg in
                        onUpdate(snapshot, PipelineProgress(status: .diarizing, fraction: 0.62 + p * 0.20, message: msg))
                    }
                    await diarizer.unloadModel()
                    try store.saveIntermediate(diarizationSegments, filename: "diarization_segments.json", for: meeting)
                }
                // Otherwise the audio was already deleted: keep the previously saved diarization result.

                // MARK: Step 3 - Timestamp alignment & chronological merge
                meeting = try store.update(meeting) { $0.status = .aligning }
                onUpdate(meeting, PipelineProgress(status: .aligning, fraction: 0.85, message: "発言と話者を組み合わせています..."))

                let aligned = TranscriptAligner.alignAndMerge(
                    micSegments: micSegments,
                    systemSegments: systemSegments,
                    diarizationSegments: diarizationSegments,
                    selfDisplayName: meeting.speakers.first(where: \.isSelf)?.displayName ?? settings.selfDisplayName,
                    voiceprintStore: settings.enableVoiceprintMemory ? voiceprintStore : nil,
                    voiceprintThreshold: settings.voiceprintMatchThreshold
                )
                meeting = try store.update(meeting) { latest in
                    let selfName = latest.speakers.first(where: \.isSelf)?.displayName
                    latest.segments = aligned.segments
                    latest.speakers = aligned.speakers
                    if let selfName, let idx = latest.speakers.firstIndex(where: \.isSelf) {
                        latest.speakers[idx].displayName = selfName
                    }
                }
            }

            // MARK: Step 4 - LLM Minutes Summarization (Optional / On-demand)
            let shouldSummarize = (startStage == .summarizeOnly) || (settings.autoSummarizeAfterRecording && settings.activeLLMProfile != nil)

            if shouldSummarize, let profile = settings.activeLLMProfile {
                currentStage = .summarizeOnly
                meeting = try store.update(meeting) {
                    $0.status = .summarizing
                    $0.lastError = nil
                    $0.failedStage = nil
                }
                onUpdate(meeting, PipelineProgress(status: .summarizing, fraction: 0.90, message: "\(profile.name) で議事録を作成中..."))

                let template = templateOverride ?? settings.activeTemplate
                let apiKey = try? secretStore.loadSecret(account: profile.keychainAccount)
                let summary = try await llmClient.summarize(
                    meeting: meeting,
                    template: template,
                    profile: profile,
                    apiKey: apiKey
                )
                meeting = try store.update(meeting) {
                    $0.summaryMarkdown = summary
                    $0.templateID = template.id
                }
            }

            meeting = try store.update(meeting) {
                $0.status = .completed
                $0.lastError = nil
                $0.failedStage = nil
            }

            // Phase 2: Obsidian Vault / arbitrary local folder auto-export (per-meeting or Daily Note append)
            if let exportDir = settings.autoExportDirectoryPath,
                !exportDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                do {
                    try AutoExporter.export(
                        meeting: meeting,
                        directoryPath: exportDir,
                        mode: settings.autoExportMode,
                        dailyNoteFilenameFormat: settings.dailyNoteFilenameFormat,
                        obsidianVaultName: settings.obsidianVaultName
                    )
                } catch {
                    onWarning?("「\(meeting.title)」の自動エクスポートに失敗しました: \(error.localizedDescription)")
                }
            }

            if settings.deleteAudioAfterProcessing && (startStage == .fromSTT || isRetryAfterFailure) {
                try? store.deleteAudioFiles(for: &meeting)
            }

            onUpdate(meeting, PipelineProgress(status: .completed, fraction: 1.0, message: "処理が完了しました"))
            return meeting
        } catch {
            // Deleted while processing: nothing to record the failure on, and it must not be recreated.
            guard store.exists(meeting) else { throw MeetingStoreError.meetingNotFound }
            let failedStage = currentStage
            let message = error.localizedDescription
            if let failed = try? store.update(
                meeting,
                {
                    $0.status = .failed
                    $0.lastError = message
                    $0.failedStage = failedStage
                })
            {
                meeting = failed
            }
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
                transcriptMode: settings.haasTranscriptMode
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
