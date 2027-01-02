import MeetRecCore
import SwiftUI

enum MeetingDetailTab: String, CaseIterable, Identifiable {
    case summary = "議事録"
    case transcript = "文字起こし"
    var id: String { rawValue }

    /// Coming from a search, the tab in which the term can be seen.
    static func initial(for meeting: Meeting?, match: MeetingSearchResult? = nil) -> MeetingDetailTab {
        if let match, !match.segmentIDs.isEmpty { return .transcript }
        return meeting?.hasSummary == true ? .summary : .transcript
    }
}

struct MeetingDetailView: View {
    @EnvironmentObject private var appState: AppState
    /// Not observed here, so playing does not redraw the whole page several times a second.
    @State private var playback = AudioPlaybackController()

    let meeting: Meeting
    @Binding var tab: MeetingDetailTab
    /// Set while the search matches utterances of this meeting.
    let matches: MatchNavigator?
    let onCreateSummary: () -> Void

    @State private var pendingRerun: PipelineStartStage?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    MeetingTitleField(meeting: meeting)
                    Text(metadataText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                if appState.processingMeetingID == meeting.id, let progress = appState.pipelineProgress {
                    processingBanner(progress)
                } else if let err = meeting.lastError, meeting.status == .failed {
                    errorBanner(err)
                }

                if let matches {
                    MatchBar(matches: matches)
                }
            }
            .readingColumn()
            .padding(.top, 20)
            .padding(.bottom, 12)

            Group {
                switch tab {
                case .transcript:
                    transcriptContent
                case .summary:
                    summaryContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if hasAudio {
                    PlayerBar(playback: playback)
                }
            }
        }
        .toolbar { toolbarContent }
        .focusedSceneValue(\.meetingTab, $tab)
        .focusedSceneValue(\.playback, hasAudio ? playback : nil)
        .focusedSceneValue(\.matchNavigator, matches)
        // Also reloads when the audio is deleted after processing.
        .onChange(of: hasAudio, initial: true) {
            playback.load(audioURLs)
        }
        .onDisappear {
            playback.stop()
        }
        .confirmationDialog(
            "\(pendingRerun?.retryLabel ?? "")しますか？",
            isPresented: Binding(get: { pendingRerun != nil }, set: { if !$0 { pendingRerun = nil } }),
            presenting: pendingRerun
        ) { stage in
            Button("再実行", role: .destructive) {
                appState.runPipeline(for: meeting, startStage: stage)
            }
            Button("キャンセル", role: .cancel) {}
        } message: { _ in
            Text("付けた話者名と話者の統合はリセットされます。")
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("表示", selection: $tab) {
                ForEach(MeetingDetailTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 200)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            shareMenu
            actionMenu
        }
    }

    private var shareMenu: some View {
        Menu {
            Button("議事録をコピー") {
                appState.copySummary(of: meeting)
            }
            .disabled(!meeting.hasSummary)
            Button("プロンプト付きコピー") {
                appState.copyPromptWithTranscript(for: meeting)
            }
            .disabled(meeting.segments.isEmpty)
            Divider()
            Button("Markdown を書き出す...") {
                appState.exportMarkdownWithSavePanel(for: meeting)
            }
            if appState.settings.autoExportDirectoryPath != nil {
                Button("連携フォルダへ書き出す") {
                    appState.exportToConfiguredFolderNow(for: meeting, openInObsidian: false)
                }
                Button("Obsidian に保存して開く") {
                    appState.exportToConfiguredFolderNow(for: meeting, openInObsidian: true)
                }
            }
        } label: {
            Label("共有", systemImage: "square.and.arrow.up")
        }
        .help("コピーと書き出し")
    }

    private var actionMenu: some View {
        Menu {
            Button(meeting.hasSummary ? "議事録を作り直す" : "議事録を作成", action: onCreateSummary)
                .disabled(!appState.canCreateSummary(for: meeting))
            Button("文字起こしから再実行") {
                requestRerun(.fromSTT)
            }
            .disabled(!canRerun || !hasAudio)
            Button("話者の判別だけ再実行") {
                requestRerun(.fromDiarization)
            }
            .disabled(!canRerun || meeting.segments.isEmpty)
            Divider()
            Button("Finder で開く") {
                appState.revealMeetingInFinder(meeting)
            }
        } label: {
            Label("その他の操作", systemImage: "ellipsis.circle")
        }
        .help("作り直しと再実行")
    }

    // MARK: - State

    private var hasAudio: Bool { meeting.hasMicAudio || meeting.hasSystemAudio }

    private var audioURLs: [AudioTrack: URL] {
        var urls: [AudioTrack: URL] = [:]
        if meeting.hasMicAudio { urls[.microphone] = appState.store.micAudioURL(for: meeting) }
        if meeting.hasSystemAudio { urls[.system] = appState.store.systemAudioURL(for: meeting) }
        return urls
    }

    private var canRerun: Bool { appState.canRunPipeline(for: meeting) }

    private func requestRerun(_ stage: PipelineStartStage) {
        if meeting.segments.isEmpty {
            appState.runPipeline(for: meeting, startStage: stage)
        } else {
            pendingRerun = stage
        }
    }

    private func retryFailedStage() {
        if meeting.retryStage == .summarizeOnly {
            onCreateSummary()
        } else {
            requestRerun(meeting.retryStage)
        }
    }

    private var metadataText: String {
        var parts = [meeting.createdAt.formatted(.dateTime.year().month(.defaultDigits).day().hour().minute())]
        if meeting.durationSeconds > 0 {
            parts.append(TimeFormatting.displayDuration(meeting.durationSeconds))
        }
        if !meeting.segments.isEmpty {
            parts.append("\(meeting.activeSpeakers.count)人")
        }
        return parts.joined(separator: "・")
    }

    // MARK: - Banners

    private func processingBanner(_ progress: PipelineProgress) -> some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(progress.status.displayLabel) — \(progress.message)")
                    .font(.caption.weight(.medium))
                ProgressView(value: progress.fraction)
            }
        }
        .padding(12)
        .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .lineLimit(3)
            Spacer()
            if ChatGPTClient.isUsageLimitMessage(message) {
                Link("使用量を確認", destination: ChatGPTClient.usageSettingsURL)
                    .font(.callout)
            }
            Button(meeting.retryStage.retryLabel) {
                retryFailedStage()
            }
            .disabled(!canRerun)
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(12)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Content

    @ViewBuilder
    private var transcriptContent: some View {
        if !meeting.segments.isEmpty {
            TranscriptView(meeting: meeting, playback: playback, matches: matches)
        } else {
            // The provisional transcript stays readable until the final one is ready.
            let showsLiveTranscript = appState.liveTranscript.meetingID == meeting.id
            VStack(spacing: 12) {
                if showsLiveTranscript {
                    LiveTranscriptView(model: appState.liveTranscript)
                } else {
                    Text("文字起こしはまだありません")
                        .font(.headline)
                }
                if appState.isQueued(meeting.id) {
                    Text("別の会議の処理が終わりしだい、自動で開始します。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if canRerun && hasAudio {
                    Button("文字起こしを実行") {
                        appState.runPipeline(for: meeting, startStage: .fromSTT)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var summaryContent: some View {
        if let summary = meeting.summaryMarkdown, !summary.isEmpty {
            ScrollView {
                MarkdownView(markdown: summary, highlight: appState.searchQuery) { [appState, meetingID = meeting.id] line in
                    appState.toggleSummaryTask(atLine: line, in: meetingID)
                }
                .equatable()
                .readingColumn()
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "doc.text")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("議事録はまだありません")
                    .font(.headline)
                Text("選んだ AI が文字起こしをまとめます。共有ボタンの「プロンプト付きコピー」で、普段お使いの AI チャットに貼り付けることもできます。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
                Button(action: onCreateSummary) {
                    Label("議事録を作成", systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!appState.canCreateSummary(for: meeting))
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
