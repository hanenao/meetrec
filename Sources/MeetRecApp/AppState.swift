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

    @Published public var settings: AppSettings
    @Published public var meetings: [Meeting] = []
    @Published public var selectedMeetingID: UUID?
    @Published public var searchText: String = ""

    // Recording live state
    @Published public private(set) var isRecording: Bool = false
    @Published public private(set) var activeRecordingMeeting: Meeting?
    @Published public private(set) var recordingElapsed: TimeInterval = 0
    @Published public private(set) var meterSnapshot: AudioMeterSnapshot = .silent

    // Pipeline live state
    @Published public private(set) var processingMeetingID: UUID?
    @Published public private(set) var pipelineProgress: PipelineProgress?

    // Model & Voiceprint states
    @Published public private(set) var modelStates: [String: ModelInstallState] = [:]
    @Published public private(set) var totalModelBytes: Int64 = 0
    @Published public private(set) var isBatchDownloadingModels: Bool = false
    @Published public private(set) var batchDownloadStatusText: String?
    @Published public private(set) var batchDownloadFraction: Double = 0
    @Published public private(set) var voiceprints: [VoiceprintRecord] = []

    // Phase 2: Auto-detected meeting banner
    @Published public private(set) var detectedMeetingApp: DetectedMeetingApp?

    // UI banners & alerts
    @Published public var statusBannerMessage: String?
    @Published public var errorMessage: String?
    @Published public var showOnboarding: Bool = false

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
        self.meetings = store.loadAllMeetings()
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
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return meetings }
        let lowered = query.lowercased()
        return meetings.filter { meeting in
            if meeting.title.lowercased().contains(lowered) { return true }
            if let summary = meeting.summaryMarkdown, summary.lowercased().contains(lowered) { return true }
            return meeting.segments.contains { $0.text.lowercased().contains(lowered) }
        }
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
        } catch {
            errorMessage = error.localizedDescription
        }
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
            try recorder.startRecording(in: dir)

            activeRecordingMeeting = meeting
            meetings.insert(meeting, at: 0)
            selectedMeetingID = meeting.id
            isRecording = true
            detectedMeetingApp = nil
            recordingElapsed = 0
            startMeterTimer()
        } catch {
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
        guard isRecording, var meeting = activeRecordingMeeting else { return }
        stopMeterTimer()

        do {
            let result = try recorder.stopRecording()
            isRecording = false
            activeRecordingMeeting = nil
            recordingElapsed = 0
            meterSnapshot = .silent

            meeting.durationSeconds = result.durationSeconds
            meeting.hasMicAudio = result.hasMicAudio
            meeting.hasSystemAudio = result.hasSystemAudio
            meeting.status = .recorded
            meeting.updatedAt = Date()
            try store.save(meeting)
            upsertMeeting(meeting)

            if !result.warnings.isEmpty {
                statusBannerMessage = result.warnings.joined(separator: " / ")
            }

            runPipeline(for: meeting, startStage: .fromSTT)
        } catch {
            isRecording = false
            activeRecordingMeeting = nil
            errorMessage = "録音の停止に失敗しました: \(error.localizedDescription)"
        }
    }

    // MARK: - Pipeline

    public func runPipeline(
        for meeting: Meeting,
        startStage: PipelineStartStage,
        templateOverride: PromptTemplate? = nil
    ) {
        guard processingMeetingID == nil else {
            statusBannerMessage = "別の会議を処理中です。完了後にお試しください。"
            return
        }

        processingMeetingID = meeting.id
        let currentSettings = settings
        let pipeline = self.pipeline

        Task { [weak self] in
            guard let self else { return }
            do {
                let updated = try await pipeline.process(
                    meeting: meeting,
                    settings: currentSettings,
                    startStage: startStage,
                    templateOverride: templateOverride
                ) { [weak self] updatedMeeting, progress in
                    Task { @MainActor in
                        self?.upsertMeeting(updatedMeeting)
                        self?.pipelineProgress = progress
                    }
                }
                self.upsertMeeting(updated)
                self.statusBannerMessage = "「\(updated.title)」の処理が完了しました。"
            } catch {
                self.errorMessage = error.localizedDescription
            }
            self.processingMeetingID = nil
            self.pipelineProgress = nil
        }
    }

    // MARK: - Meeting Editing, Voiceprints & Export

    public func updateTitle(_ newTitle: String, for meetingID: UUID) {
        guard var meeting = meetings.first(where: { $0.id == meetingID }) else { return }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != meeting.title else { return }
        meeting.title = trimmed
        meeting.updatedAt = Date()
        persistAndUpdate(meeting)
    }

    public func renameSpeaker(speakerID: String, newName: String, in meetingID: UUID) {
        guard var meeting = meetings.first(where: { $0.id == meetingID }) else { return }
        TranscriptAligner.renameSpeaker(speakerID: speakerID, newName: newName, meeting: &meeting)
        persistAndUpdate(meeting)

        // Phase 2: Learn voiceprint embedding into local VoiceprintStore when renaming a remote speaker
        if settings.enableVoiceprintMemory,
           let profile = meeting.speakers.first(where: { $0.id == speakerID }),
           !profile.isSelf,
           let embedding = profile.voiceprintEmbedding,
           !embedding.isEmpty {
            do {
                _ = try voiceprintStore.upsert(displayName: profile.displayName, embedding: embedding)
                refreshVoiceprints()
                statusBannerMessage = "「\(profile.displayName)」の声紋をローカル保存しました（次回会議で自動ラベル付けされます）。"
            } catch {
                errorMessage = "声紋の保存に失敗しました: \(error.localizedDescription)"
            }
        }
    }

    public func mergeSpeaker(sourceID: String, into targetID: String, in meetingID: UUID) {
        guard var meeting = meetings.first(where: { $0.id == meetingID }) else { return }
        TranscriptAligner.mergeSpeaker(sourceID: sourceID, into: targetID, meeting: &meeting)
        persistAndUpdate(meeting)
        statusBannerMessage = "話者を統合しました。"
    }

    public func deleteMeeting(_ meeting: Meeting) {
        do {
            try store.delete(meeting)
            meetings.removeAll { $0.id == meeting.id }
            if selectedMeetingID == meeting.id {
                selectedMeetingID = meetings.first?.id
            }
        } catch {
            errorMessage = "会議の削除に失敗しました: \(error.localizedDescription)"
        }
    }

    public func copyPromptWithTranscript(for meeting: Meeting, template: PromptTemplate? = nil) {
        let activeTemplate = template ?? settings.activeTemplate
        let text = PromptTemplates.renderCopyablePromptBundle(template: activeTemplate, meeting: meeting)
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
              !dirPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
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
            errorMessage = "声紋名の変更に失敗しました: \(error.localizedDescription)"
        }
    }

    public func deleteVoiceprint(id: UUID) {
        do {
            try voiceprintStore.delete(id: id)
            refreshVoiceprints()
        } catch {
            errorMessage = "声紋の削除に失敗しました: \(error.localizedDescription)"
        }
    }

    public func clearAllVoiceprints() {
        do {
            try voiceprintStore.clearAll()
            refreshVoiceprints()
            statusBannerMessage = "登録済みの声紋データをすべて削除しました。"
        } catch {
            errorMessage = "声紋のクリアに失敗しました: \(error.localizedDescription)"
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

    public func downloadRecommendedModels() {
        guard !isBatchDownloadingModels else { return }
        let preset = SystemMemoryAdvisor.recommendedPreset()
        let assets = ModelCatalog.recommendedAssets(for: preset)
        let overridePath = settings.speechBinaryPathOverride
        let manager = modelManager

        isBatchDownloadingModels = true
        batchDownloadFraction = 0
        batchDownloadStatusText = "推奨モデルセットを確認中..."

        Task { [weak self] in
            guard let self else { return }
            defer {
                self.isBatchDownloadingModels = false
            }

            let totalCount = max(1, assets.count)
            for (index, asset) in assets.enumerated() {
                if case .installed = manager.inspectState(for: asset, binaryOverridePath: overridePath) {
                    self.batchDownloadFraction = Double(index + 1) / Double(totalCount)
                    continue
                }
                self.batchDownloadStatusText = "推奨セットを導入中 (\(index + 1)/\(totalCount)): \(asset.name)"
                self.modelStates[asset.id] = .downloading(progress: 0.02, message: "ダウンロード準備中...")
                do {
                    try await manager.download(asset: asset, binaryOverridePath: overridePath) { [weak self] p, msg in
                        Task { @MainActor in
                            guard let self else { return }
                            self.modelStates[asset.id] = .downloading(progress: p, message: msg)
                            let overall = (Double(index) + p) / Double(totalCount)
                            self.batchDownloadFraction = max(self.batchDownloadFraction, min(1.0, overall))
                            self.batchDownloadStatusText = "推奨セットを導入中 (\(index + 1)/\(totalCount)): \(asset.name) — \(msg)"
                        }
                    }
                    self.modelStates[asset.id] = manager.inspectState(for: asset, binaryOverridePath: overridePath)
                    self.batchDownloadFraction = Double(index + 1) / Double(totalCount)
                } catch {
                    self.modelStates[asset.id] = .failed(error.localizedDescription)
                    self.batchDownloadStatusText = nil
                    self.errorMessage = error.localizedDescription
                    break
                }
            }
            self.totalModelBytes = manager.totalInstalledBytes(binaryOverridePath: overridePath)
            if self.batchDownloadFraction >= 0.99 {
                self.batchDownloadStatusText = "推奨モデルセットの導入が完了しました。"
            }
        }
    }

    public func deleteModel(_ asset: ModelAsset) {
        guard processingMeetingID == nil else {
            statusBannerMessage = "会議の処理中はモデルを削除できません。"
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
            }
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

    private func persistAndUpdate(_ meeting: Meeting) {
        do {
            try store.save(meeting)
            upsertMeeting(meeting)
        } catch {
            errorMessage = "会議の保存に失敗しました: \(error.localizedDescription)"
        }
    }
}
