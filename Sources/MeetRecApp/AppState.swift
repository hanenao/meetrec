import AppKit
import Combine
import Foundation
import MeetRecCore
import SwiftUI

@MainActor
public final class AppState: ObservableObject {
    public let store: MeetingStore
    public let modelManager: ModelManager
    public let voiceprintStore: VoiceprintStore
    public let secretStore: KeychainStore
    public let llmClient: OpenAICompatibleClient
    public let pipeline: MeetingPipeline
    public let recorder: DualTrackRecorder
    public let permissions: PermissionManager
    public let hotKeyManager: GlobalHotKeyManager
    public let meetingMonitor: MeetingAutoDetectionMonitor
    public let liveTranscript = LiveTranscriptModel()

    @Published public var settings: AppSettings
    @Published public var meetings: [Meeting] = [] {
        didSet { updateSearchResults() }
    }
    @Published public var selectedMeetingID: UUID?
    @Published public var searchText: String = "" {
        didSet { updateSearchResults() }
    }
    @Published public private(set) var searchResults: [UUID: MeetingSearchResult] = [:]

    // Recording live state
    @Published public private(set) var isRecording: Bool = false
    @Published public private(set) var activeRecordingMeeting: Meeting?
    @Published public private(set) var recordingElapsed: TimeInterval = 0
    @Published public private(set) var meterSnapshot: AudioMeterSnapshot = .silent
    /// Problems with the recording in progress, shown immediately instead of after the meeting.
    @Published public private(set) var recordingIssues: [RecordingIssue] = []
    private var notifiedIssues: Set<RecordingIssue> = []

    // Pipeline live state
    @Published public private(set) var processingMeetingID: UUID?
    @Published public private(set) var pipelineProgress: PipelineProgress?
    /// Jobs waiting for the running one; models are never loaded for two meetings at once.
    @Published public private(set) var pendingJobs: [PipelineJob] = []

    public struct PipelineJob: Equatable, Sendable {
        public let meetingID: UUID
        public let startStage: PipelineStartStage
    }

    // Model & Voiceprint states
    @Published public private(set) var modelStates: [String: ModelInstallState] = [:]
    @Published public private(set) var totalModelBytes: Int64 = 0
    @Published public private(set) var isBatchDownloadingModels: Bool = false
    @Published public private(set) var batchDownloadFraction: Double = 0
    @Published public private(set) var voiceprints: [VoiceprintRecord] = []

    // Phase 2: Auto-detected meeting banner
    @Published public private(set) var detectedMeetingApp: DetectedMeetingApp?

    // UI banners & alerts
    @Published public var statusBannerMessage: String?
    @Published public var errorMessage: String?
    @Published public var showOnboarding: Bool = false
    @Published var settingsTab: SettingsTab = .general

    private var meterTimer: Timer?
    private var monitorCancellable: AnyCancellable?

    public init() {
        let store = try! MeetingStore()
        self.store = store
        self.modelManager = ModelManager(store: store)
        self.voiceprintStore = VoiceprintStore(rootDirectory: store.rootDirectory)
        self.secretStore = KeychainStore()
        self.llmClient = OpenAICompatibleClient()
        self.pipeline = MeetingPipeline(
            store: store,
            modelManager: modelManager,
            voiceprintStore: voiceprintStore,
            secretStore: secretStore,
            llmClient: llmClient
        )
        self.recorder = DualTrackRecorder()
        self.permissions = PermissionManager()
        self.hotKeyManager = GlobalHotKeyManager()
        self.meetingMonitor = MeetingAutoDetectionMonitor()

        let loadedSettings = store.loadSettings()
        self.settings = loadedSettings
        self.showOnboarding = !loadedSettings.hasCompletedOnboarding
        // Recover any meetings left in `.recording` or active processing state after an unexpected quit.
        var recoveredMeetings = store.loadAllMeetings()
        for idx in recoveredMeetings.indices {
            if recoveredMeetings[idx].status == .recording || recoveredMeetings[idx].status.isProcessing {
                recoveredMeetings[idx].status = .recorded
                let micExists = FileManager.default.fileExists(atPath: store.micAudioURL(for: recoveredMeetings[idx]).path)
                let sysExists = FileManager.default.fileExists(atPath: store.systemAudioURL(for: recoveredMeetings[idx]).path)
                recoveredMeetings[idx].hasMicAudio = micExists
                recoveredMeetings[idx].hasSystemAudio = sysExists
                try? store.save(recoveredMeetings[idx])
            }
        }
        self.meetings = recoveredMeetings
        self.selectedMeetingID = meetings.first?.id
        self.voiceprints = voiceprintStore.loadAll()

        refreshModelStates()
        configureRecorderCallbacks()
        configureMeetingAutoDetector()
        hotKeyManager.registerToggleRecordingShortcut { [weak self] in
            self?.toggleRecording()
        }
    }

    public var filteredMeetings: [Meeting] {
        searchQuery == nil ? meetings : meetings.filter { searchResults[$0.id] != nil }
    }

    /// The term being searched for, or `nil` while the search field is empty.
    public var searchQuery: String? { TextSearch.query(from: searchText) }

    /// Kept up to date rather than computed by the views, which redraw many times a second during a recording.
    private func updateSearchResults() {
        guard let query = searchQuery else {
            if !searchResults.isEmpty { searchResults = [:] }
            return
        }
        var results: [UUID: MeetingSearchResult] = [:]
        for meeting in meetings {
            results[meeting.id] = MeetingSearchResult(meeting: meeting, query: query)
        }
        searchResults = results
    }

    public var selectedMeeting: Meeting? {
        guard let id = selectedMeetingID else { return nil }
        return meetings.first(where: { $0.id == id })
    }

    // MARK: - Settings

    public func saveSettings() {
        do {
            try store.saveSettings(settings)
            meetingMonitor.setEnabled(settings.enableMeetingAutoDetection)
        } catch {
            errorMessage = "設定の保存に失敗しました: \(error.localizedDescription)"
        }
    }

    public func completeOnboarding() {
        settings.hasCompletedOnboarding = true
        saveSettings()
        showOnboarding = false
    }

    public func apiKey(for profile: LLMProfile) -> String {
        (try? secretStore.loadSecret(account: profile.keychainAccount)) ?? ""
    }

    public func saveAPIKey(_ key: String, for profile: LLMProfile) {
        do {
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                try secretStore.deleteSecret(account: profile.keychainAccount)
            } else {
                try secretStore.saveSecret(trimmed, account: profile.keychainAccount)
            }
            // The key itself is not part of the settings, but views show whether there is one.
            objectWillChange.send()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Setup

    /// What still keeps minutes from being written, as far as it can be told without contacting the service.
    enum SummarySetup {
        case notChosen
        case missingAPIKey(LLMProfile)
        case missingCommand(LLMProfile, name: String)
        case notSignedIn(LLMProfile)
        case ready(LLMProfile)
    }

    var summarySetup: SummarySetup {
        guard let profile = settings.activeLLMProfile else { return .notChosen }
        switch profile.providerType {
        case .anthropicAntCLI:
            let isFound = AntBinaryLocator.resolveBinaryURL(overridePath: profile.antBinaryPathOverride) != nil
            return isFound ? .ready(profile) : .missingCommand(profile, name: "ant")
        case .claudeCode:
            let isFound = ClaudeCodeClient.resolveBinaryURL(overridePath: profile.claudeBinaryPathOverride) != nil
            return isFound ? .ready(profile) : .missingCommand(profile, name: "claude")
        case .chatGPTPlan:
            return isSignedInToChatGPT ? .ready(profile) : .notSignedIn(profile)
        case .openAICompatible, .anthropic:
            if profile.requiresAPIKey && !secretStore.hasSecret(account: profile.keychainAccount) {
                return .missingAPIKey(profile)
            }
            return .ready(profile)
        }
    }

    var isSignedInToChatGPT: Bool { secretStore.hasSecret(account: ChatGPTClient.tokensSecretAccount) }

    /// macOS offers no way to ask for this permission's state, so go by what earlier recordings contain.
    var hasHeardSystemAudio: Bool {
        meetings.contains { $0.segments.contains { $0.track == .system } }
    }

    // MARK: - Recording & Auto-Detection

    public func toggleRecording() {
        if isRecording {
            stopRecordingAndProcess()
        } else {
            Task { await startRecording() }
        }
    }

    public func startRecording(suggestedTitle: String? = nil) async {
        guard !isRecording else { return }

        permissions.refresh()
        if permissions.microphoneState == .notDetermined {
            _ = await permissions.requestMicrophonePermission()
        }
        if permissions.microphoneState == .denied {
            errorMessage = "マイク権限が拒否されています。システム設定から MeetRec のマイクアクセスを許可してください。"
            return
        }

        do {
            let meeting = try store.createNewMeeting(
                title: suggestedTitle,
                sttEngineID: settings.selectedSTTEngine.rawValue,
                selfDisplayName: settings.selfDisplayName
            )
            let dir = store.directoryURL(for: meeting)
            // Started first so the live transcript covers the recording from its first sample.
            if settings.enableLiveTranscription {
                liveTranscript.start(
                    meetingID: meeting.id,
                    settings: settings,
                    modelManager: modelManager,
                    recorder: recorder
                )
            } else {
                liveTranscript.reset()
            }
            try recorder.startRecording(in: dir)

            activeRecordingMeeting = meeting
            meetings.insert(meeting, at: 0)
            selectedMeetingID = meeting.id
            isRecording = true
            detectedMeetingApp = nil
            recordingElapsed = 0
            notifiedIssues = []
            startMeterTimer()
            refreshRecordingIssues()
        } catch {
            liveTranscript.reset()
            recorder.setSampleTap(nil)
            errorMessage = "録音の開始に失敗しました: \(error.localizedDescription)"
        }
    }

    public func startRecordingForDetectedMeeting(_ app: DetectedMeetingApp) {
        let df = DateFormatter()
        df.dateFormat = "yyyy/MM/dd HH:mm"
        let title = "\(app.appName) \(df.string(from: Date()))"
        meetingMonitor.dismissCurrentDetection()
        Task { await startRecording(suggestedTitle: title) }
    }

    public func dismissDetectedMeeting() {
        meetingMonitor.dismissCurrentDetection()
    }

    public func stopRecordingAndProcess() {
        guard isRecording, let recorded = activeRecordingMeeting else { return }
        stopMeterTimer()
        // Free the live models before the post-recording pipeline loads its own.
        defer { liveTranscript.stop() }

        do {
            let result = try recorder.stopRecording()
            isRecording = false
            activeRecordingMeeting = nil
            recordingElapsed = 0
            meterSnapshot = .silent
            recordingIssues = []

            // Applied to the stored version so a title typed during the recording is kept.
            let meeting = try store.update(recorded) {
                $0.durationSeconds = result.durationSeconds
                $0.hasMicAudio = result.hasMicAudio
                $0.hasSystemAudio = result.hasSystemAudio
                $0.status = .recorded
            }
            upsertMeeting(meeting)

            if !result.warnings.isEmpty {
                statusBannerMessage = result.warnings.joined(separator: " / ")
            }

            runPipeline(for: meeting, startStage: .fromSTT)
        } catch {
            isRecording = false
            activeRecordingMeeting = nil
            recordingIssues = []
            errorMessage = "録音の停止に失敗しました: \(error.localizedDescription)"
        }
    }

    // MARK: - Pipeline

    public func runPipeline(for meeting: Meeting, startStage: PipelineStartStage) {
        let job = PipelineJob(meetingID: meeting.id, startStage: startStage)
        guard processingMeetingID == nil else {
            if !pendingJobs.contains(job) {
                pendingJobs.append(job)
            }
            statusBannerMessage = "別の会議を処理中です。「\(meeting.title)」は完了後に自動で処理します。"
            return
        }
        start(job)
    }

    public func isQueued(_ meetingID: UUID) -> Bool {
        pendingJobs.contains { $0.meetingID == meetingID }
    }

    /// False while this meeting is being recorded, processed or already waiting in the queue.
    public func canRunPipeline(for meeting: Meeting) -> Bool {
        meeting.status != .recording && processingMeetingID != meeting.id && !isQueued(meeting.id)
    }

    public func canCreateSummary(for meeting: Meeting) -> Bool {
        !meeting.segments.isEmpty && canRunPipeline(for: meeting)
    }

    /// Returns false, with an explanation shown, if no LLM is set up yet.
    public func createSummary(for meeting: Meeting) -> Bool {
        guard settings.activeLLMProfile != nil else {
            errorMessage = "議事録を作る AI が選ばれていません。設定の「AI」で選ぶか、共有ボタンの「プロンプト付きコピー」をご利用ください。"
            return false
        }
        runPipeline(for: meeting, startStage: .summarizeOnly)
        return true
    }

    /// The template chosen for this meeting, or the default one.
    public func template(for meeting: Meeting) -> PromptTemplate {
        settings.templates.first { $0.id == meeting.templateID } ?? settings.activeTemplate
    }

    public func setTemplate(_ templateID: UUID, for meetingID: UUID) {
        edit(meetingID) { $0.templateID = templateID }
    }

    private func startNextPendingJob() {
        while processingMeetingID == nil, !pendingJobs.isEmpty {
            start(pendingJobs.removeFirst())
        }
    }

    private func start(_ job: PipelineJob) {
        // Resolve at start time: the meeting may have been edited or deleted while it was waiting.
        guard let meeting = meetings.first(where: { $0.id == job.meetingID }) else { return }
        processingMeetingID = meeting.id
        let currentSettings = settings
        let template = template(for: meeting)
        let pipeline = self.pipeline

        Task { [weak self] in
            guard let self else { return }
            do {
                let updated = try await pipeline.process(
                    meeting: meeting,
                    settings: currentSettings,
                    startStage: job.startStage,
                    templateOverride: template,
                    onWarning: { [weak self] warning in
                        Task { @MainActor in self?.errorMessage = warning }
                    }
                ) { [weak self] updatedMeeting, progress in
                    Task { @MainActor in
                        guard let self, self.processingMeetingID == updatedMeeting.id else { return }
                        self.refreshFromStore(updatedMeeting)
                        self.pipelineProgress = progress
                    }
                }
                self.refreshFromStore(updated)
                self.statusBannerMessage = "「\(updated.title)」の処理が完了しました。"
            } catch MeetingStoreError.meetingNotFound {
                // Deleted by the user while processing: nothing left to report.
            } catch {
                self.refreshFromStore(meeting)
                self.errorMessage = "「\(meeting.title)」: \(error.localizedDescription)"
            }
            self.processingMeetingID = nil
            self.pipelineProgress = nil
            self.startNextPendingJob()
        }
    }

    // MARK: - Meeting Editing, Voiceprints & Export

    public func updateTitle(_ newTitle: String, for meetingID: UUID) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != meetings.first(where: { $0.id == meetingID })?.title else { return }
        edit(meetingID) { $0.title = trimmed }
    }

    /// Checks or unchecks a TODO of the minutes, given the line it is on.
    public func toggleSummaryTask(atLine line: Int, in meetingID: UUID) {
        edit(meetingID) { meeting in
            if let summary = meeting.summaryMarkdown,
                let updated = MarkdownDocument.togglingTask(atLine: line, in: summary)
            {
                meeting.summaryMarkdown = updated
            }
        }
    }

    public func renameSpeaker(speakerID: String, newName: String, in meetingID: UUID) {
        guard
            let meeting = edit(
                meetingID,
                {
                    TranscriptAligner.renameSpeaker(speakerID: speakerID, newName: newName, meeting: &$0)
                })
        else { return }

        // Phase 2: Learn voiceprint embedding into local VoiceprintStore when renaming a remote speaker
        if settings.enableVoiceprintMemory,
            let profile = meeting.speakers.first(where: { $0.id == speakerID }),
            !profile.isSelf,
            let embedding = profile.voiceprintEmbedding,
            !embedding.isEmpty
        {
            do {
                _ = try voiceprintStore.upsert(displayName: profile.displayName, embedding: embedding)
                refreshVoiceprints()
                statusBannerMessage = "「\(profile.displayName)」の声を覚えました。次の会議から自動で名前が付きます。"
            } catch {
                errorMessage = "声を保存できませんでした: \(error.localizedDescription)"
            }
        }
    }

    public func mergeSpeaker(sourceID: String, into targetID: String, in meetingID: UUID) {
        guard
            edit(
                meetingID,
                {
                    TranscriptAligner.mergeSpeaker(sourceID: sourceID, into: targetID, meeting: &$0)
                }) != nil
        else { return }
        statusBannerMessage = "話者を統合しました。"
    }

    public func assignSpeaker(segmentID: UUID, to speakerID: String, in meetingID: UUID) {
        edit(meetingID) { TranscriptAligner.assignSpeaker(segmentID: segmentID, to: speakerID, meeting: &$0) }
    }

    /// Creates a speaker, gives them the utterance, and returns the new speaker for naming.
    public func assignNewSpeaker(segmentID: UUID, in meetingID: UUID) -> SpeakerProfile? {
        var added: SpeakerProfile?
        let updated = edit(meetingID) {
            let profile = TranscriptAligner.addSpeaker(to: &$0)
            TranscriptAligner.assignSpeaker(segmentID: segmentID, to: profile.id, meeting: &$0)
            added = profile
        }
        return updated == nil ? nil : added
    }

    public func splitSegment(segmentID: UUID, original: [TranscriptSegment], in meetingID: UUID) {
        edit(meetingID) { TranscriptAligner.splitSegment(segmentID: segmentID, original: original, meeting: &$0) }
    }

    public func deleteMeeting(_ meeting: Meeting) {
        guard activeRecordingMeeting?.id != meeting.id else {
            errorMessage = "録音中の会議は削除できません。録音を停止してから削除してください。"
            return
        }
        do {
            try store.moveToTrash(meeting)
            pendingJobs.removeAll { $0.meetingID == meeting.id }
            meetings.removeAll { $0.id == meeting.id }
            if selectedMeetingID == meeting.id {
                selectedMeetingID = meetings.first?.id
            }
        } catch {
            errorMessage = "会議の削除に失敗しました: \(error.localizedDescription)"
        }
    }

    public func copySummary(of meeting: Meeting) {
        guard let summary = meeting.summaryMarkdown else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(summary, forType: .string)
        statusBannerMessage = "議事録をクリップボードにコピーしました。"
    }

    public func copyPromptWithTranscript(for meeting: Meeting) {
        let text = PromptTemplates.renderCopyablePromptBundle(template: template(for: meeting), meeting: meeting)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        statusBannerMessage = "文字起こし全文＋議事録プロンプトをクリップボードにコピーしました。"
    }

    public func exportMarkdownWithSavePanel(for meeting: Meeting) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = MarkdownExporter.suggestedFilename(for: meeting)
        panel.canCreateDirectories = true

        if panel.runModal() == .OK, let url = panel.url {
            do {
                try MarkdownExporter.write(meeting: meeting, to: url)
                statusBannerMessage = "Markdown を保存しました: \(url.lastPathComponent)"
            } catch {
                errorMessage = "Markdown の保存に失敗しました: \(error.localizedDescription)"
            }
        }
    }

    public func exportToConfiguredFolderNow(for meeting: Meeting, openInObsidian: Bool = false) {
        guard let dirPath = settings.autoExportDirectoryPath,
            !dirPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            errorMessage = "自動エクスポート先フォルダが未設定です。設定 → 一般 から Obsidian Vault や保存先フォルダを指定してください。"
            return
        }
        do {
            let result = try AutoExporter.export(
                meeting: meeting,
                directoryPath: dirPath,
                mode: settings.autoExportMode,
                dailyNoteFilenameFormat: settings.dailyNoteFilenameFormat,
                obsidianVaultName: settings.obsidianVaultName
            )
            statusBannerMessage = "エクスポート完了: \(result.destinationURL.lastPathComponent)"
            if openInObsidian, let obsidianURL = result.obsidianOpenURL {
                NSWorkspace.shared.open(obsidianURL)
            }
        } catch {
            errorMessage = "エクスポートに失敗しました: \(error.localizedDescription)"
        }
    }

    public func revealMeetingInFinder(_ meeting: Meeting) {
        NSWorkspace.shared.activateFileViewerSelecting([store.directoryURL(for: meeting)])
    }

    // MARK: - Voiceprint Management

    public func refreshVoiceprints() {
        voiceprints = voiceprintStore.loadAll()
    }

    public func renameVoiceprint(id: UUID, newName: String) {
        do {
            try voiceprintStore.rename(id: id, newName: newName)
            refreshVoiceprints()
        } catch {
            errorMessage = "名前を変更できませんでした: \(error.localizedDescription)"
        }
    }

    public func deleteVoiceprint(id: UUID) {
        do {
            try voiceprintStore.delete(id: id)
            refreshVoiceprints()
        } catch {
            errorMessage = "声を削除できませんでした: \(error.localizedDescription)"
        }
    }

    public func clearAllVoiceprints() {
        do {
            try voiceprintStore.clearAll()
            refreshVoiceprints()
            statusBannerMessage = "覚えた声をすべて削除しました。"
        } catch {
            errorMessage = "声を削除できませんでした: \(error.localizedDescription)"
        }
    }

    // MARK: - Model Management

    public func refreshModelStates() {
        var states: [String: ModelInstallState] = [:]
        for asset in ModelCatalog.allAssets {
            if case .downloading = modelStates[asset.id] {
                states[asset.id] = modelStates[asset.id]
            } else {
                states[asset.id] = modelManager.inspectState(
                    for: asset,
                    binaryOverridePath: settings.speechBinaryPathOverride
                )
            }
        }
        modelStates = states
        totalModelBytes = modelManager.totalInstalledBytes(binaryOverridePath: settings.speechBinaryPathOverride)
    }

    public func downloadModel(_ asset: ModelAsset) {
        modelStates[asset.id] = .downloading(progress: 0.05, message: "準備中...")
        let overridePath = settings.speechBinaryPathOverride
        let manager = modelManager

        Task { [weak self] in
            guard let self else { return }
            do {
                try await manager.download(asset: asset, binaryOverridePath: overridePath) { [weak self] progress, message in
                    Task { @MainActor in
                        self?.modelStates[asset.id] = .downloading(progress: progress, message: message)
                    }
                }
                self.modelStates[asset.id] = manager.inspectState(for: asset, binaryOverridePath: overridePath)
                self.totalModelBytes = manager.totalInstalledBytes(binaryOverridePath: overridePath)
            } catch {
                self.modelStates[asset.id] = .failed(error.localizedDescription)
                self.errorMessage = error.localizedDescription
            }
        }
    }

    /// Models the current settings need but that are not installed yet.
    public var missingRequiredAssets: [ModelAsset] {
        ModelCatalog.requiredAssets(for: settings).filter { !isInstalled($0) }
    }

    public func downloadRequiredModels() {
        guard !isBatchDownloadingModels else { return }
        let assets = missingRequiredAssets.filter {
            if case .downloading = modelStates[$0.id] { return false }
            return true
        }
        guard !assets.isEmpty else { return }
        let overridePath = settings.speechBinaryPathOverride
        let manager = modelManager
        // Weighted by size: the largest model takes nearly all of the time.
        let totalBytes = Double(assets.map(\.estimatedBytes).reduce(0, +))

        isBatchDownloadingModels = true
        batchDownloadFraction = 0

        Task { [weak self] in
            guard let self else { return }
            defer {
                self.isBatchDownloadingModels = false
                self.totalModelBytes = manager.totalInstalledBytes(binaryOverridePath: overridePath)
            }

            var finishedBytes = 0.0
            for asset in assets {
                self.modelStates[asset.id] = .downloading(progress: 0.02, message: "準備中...")
                let start = finishedBytes / totalBytes
                let share = Double(asset.estimatedBytes) / totalBytes
                do {
                    try await manager.download(asset: asset, binaryOverridePath: overridePath) { [weak self] p, msg in
                        Task { @MainActor in
                            guard let self, self.isBatchDownloadingModels else { return }
                            self.modelStates[asset.id] = .downloading(progress: p, message: msg)
                            self.batchDownloadFraction = max(self.batchDownloadFraction, min(1, start + share * p))
                        }
                    }
                    self.modelStates[asset.id] = manager.inspectState(for: asset, binaryOverridePath: overridePath)
                    finishedBytes += Double(asset.estimatedBytes)
                    self.batchDownloadFraction = finishedBytes / totalBytes
                } catch {
                    self.modelStates[asset.id] = .failed(error.localizedDescription)
                    self.errorMessage = error.localizedDescription
                    break
                }
            }
        }
    }

    public func deleteModel(_ asset: ModelAsset) {
        guard processingMeetingID == nil else {
            statusBannerMessage = "会議の処理中はモデルを削除できません。"
            return
        }
        guard !liveTranscript.isRunning else {
            statusBannerMessage = "録音中の速報で使用しているため、モデルを削除できません。"
            return
        }
        do {
            try modelManager.delete(asset: asset, binaryOverridePath: settings.speechBinaryPathOverride)
            refreshModelStates()
            statusBannerMessage = "\(asset.name) を削除しました。"
        } catch {
            errorMessage = "モデルの削除に失敗しました: \(error.localizedDescription)"
        }
    }

    private func isInstalled(_ asset: ModelAsset) -> Bool {
        if case .installed = modelStates[asset.id] { return true }
        return false
    }

    public func revealModelsFolderInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([store.modelsDirectory])
    }

    // MARK: - Private Helpers

    private func configureRecorderCallbacks() {
        recorder.onDiskSpaceWarning = { [weak self] msg in
            Task { @MainActor in
                self?.statusBannerMessage = msg
            }
        }
        recorder.onEmergencyStop = { [weak self] msg in
            Task { @MainActor in
                self?.errorMessage = msg
                self?.stopRecordingAndProcess()
            }
        }
    }

    private func configureMeetingAutoDetector() {
        monitorCancellable = meetingMonitor.$detectedApp
            .receive(on: RunLoop.main)
            .sink { [weak self] app in
                self?.detectedMeetingApp = app
            }

        meetingMonitor.configure(
            enabled: settings.enableMeetingAutoDetection,
            isRecording: { [weak self] in self?.isRecording ?? false },
            onStartRecording: { [weak self] app in
                self?.startRecordingForDetectedMeeting(app)
            }
        )
    }

    private func startMeterTimer() {
        stopMeterTimer()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                self.recordingElapsed = self.recorder.elapsedSeconds
                self.meterSnapshot = self.recorder.meter.snapshot()
                self.refreshRecordingIssues()
            }
        }
    }

    private func refreshRecordingIssues() {
        let issues = recorder.currentIssues
        guard issues != recordingIssues else { return }
        recordingIssues = issues
        // The popover is usually closed during a meeting, so also notify (once per issue and recording).
        for issue in issues where notifiedIssues.insert(issue).inserted {
            meetingMonitor.postNotice(title: "録音に問題があります", body: issue.message)
        }
    }

    private func stopMeterTimer() {
        meterTimer?.invalidate()
        meterTimer = nil
    }

    private func upsertMeeting(_ meeting: Meeting) {
        if let idx = meetings.firstIndex(where: { $0.id == meeting.id }) {
            meetings[idx] = meeting
        } else {
            meetings.insert(meeting, at: 0)
        }
    }

    /// Mirrors the stored version, which already combines pipeline results and user edits. Ignores deleted meetings.
    private func refreshFromStore(_ meeting: Meeting) {
        guard meetings.contains(where: { $0.id == meeting.id }), let latest = store.reload(meeting) else { return }
        upsertMeeting(latest)
    }

    @discardableResult
    private func edit(_ meetingID: UUID, _ mutate: (inout Meeting) -> Void) -> Meeting? {
        guard let meeting = meetings.first(where: { $0.id == meetingID }) else { return nil }
        do {
            let updated = try store.update(meeting, mutate)
            upsertMeeting(updated)
            return updated
        } catch {
            errorMessage = "会議の保存に失敗しました: \(error.localizedDescription)"
            return nil
        }
    }
}
