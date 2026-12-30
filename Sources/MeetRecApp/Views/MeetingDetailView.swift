import MeetRecCore
import SwiftUI

struct MeetingDetailView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var playback = AudioPlaybackController()

    let meeting: Meeting

    @State private var editableTitle: String = ""
    @State private var selectedTab: DetailTab = .transcript
    @State private var selectedTemplateID: UUID = PromptTemplates.regularMeeting.id
    @State private var renamingSpeaker: SpeakerProfile?
    @State private var renameDraft: String = ""

    enum DetailTab: String, CaseIterable, Identifiable {
        case transcript = "文字起こし"
        case summary = "議事録・要約"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection
            Divider()

            if appState.processingMeetingID == meeting.id, let progress = appState.pipelineProgress {
                processingBanner(progress)
                Divider()
            } else if let err = meeting.lastError, meeting.status == .failed {
                errorBanner(err)
                Divider()
            }

            if meeting.hasMicAudio || meeting.hasSystemAudio {
                audioPlayerBar
                Divider()
            }

            if !meeting.activeSpeakers.isEmpty {
                speakerStrip
                Divider()
            }

            Picker("", selection: $selectedTab) {
                ForEach(DetailTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Group {
                switch selectedTab {
                case .transcript:
                    transcriptListView
                case .summary:
                    summaryView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            editableTitle = meeting.title
            selectedTemplateID = meeting.templateID ?? appState.settings.selectedTemplateID
            if meeting.summaryMarkdown != nil && meeting.segments.isEmpty {
                selectedTab = .summary
            }
            playback.selectedTrack = meeting.hasSystemAudio ? .system : .microphone
            playback.load(url: currentAudioURL)
        }
        .onDisappear {
            playback.stop()
        }
        .sheet(item: $renamingSpeaker) { speaker in
            VStack(alignment: .leading, spacing: 14) {
                Text("話者名の変更")
                    .font(.headline)
                TextField("新しい話者名", text: $renameDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitRename() }
                HStack {
                    Spacer()
                    Button("キャンセル") { renamingSpeaker = nil }
                    Button("保存") { commitRename() }
                        .buttonStyle(.borderedProminent)
                        .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 340)
        }
    }

    private var currentAudioURL: URL? {
        switch playback.selectedTrack {
        case .microphone:
            return meeting.hasMicAudio ? appState.store.micAudioURL(for: meeting) : nil
        case .system:
            return meeting.hasSystemAudio ? appState.store.systemAudioURL(for: meeting) : nil
        }
    }

    private var selectedTemplate: PromptTemplate {
        appState.settings.templates.first(where: { $0.id == selectedTemplateID })
            ?? appState.settings.activeTemplate
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                TextField("会議タイトル", text: $editableTitle)
                    .font(.title2.weight(.bold))
                    .textFieldStyle(.plain)
                    .onSubmit {
                        appState.updateTitle(editableTitle, for: meeting.id)
                    }

                StatusBadge(status: meeting.status)
            }

            HStack(spacing: 12) {
                Label(meeting.createdAt.formatted(date: .abbreviated, time: .shortened), systemImage: "calendar")
                Label(TimeFormatting.formatDuration(meeting.durationSeconds), systemImage: "clock")
                Label(meeting.sttEngineID, systemImage: "cpu")

                Spacer()

                Picker("テンプレート", selection: $selectedTemplateID) {
                    ForEach(appState.settings.templates) { tpl in
                        Text(tpl.name).tag(tpl.id)
                    }
                }
                .labelsHidden()
                .frame(width: 150)

                Button {
                    appState.copyPromptWithTranscript(for: meeting, template: selectedTemplate)
                } label: {
                    Label("プロンプト付きコピー", systemImage: "doc.on.doc")
                }
                .disabled(meeting.segments.isEmpty)

                Button {
                    if appState.settings.activeLLMProfile == nil {
                        appState.errorMessage = "LLM プロファイルが未設定です。設定の「LLM 連携」から Ollama や BYOK API を設定するか、「プロンプト付きコピー」をご利用ください。"
                    } else {
                        appState.runPipeline(for: meeting, startStage: .summarizeOnly, templateOverride: selectedTemplate)
                        selectedTab = .summary
                    }
                } label: {
                    Label("議事録作成", systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
                .disabled(meeting.segments.isEmpty || appState.processingMeetingID != nil)

                Menu {
                    Button("Markdown 書き出し...") {
                        appState.exportMarkdownWithSavePanel(for: meeting)
                    }
                    if appState.settings.autoExportDirectoryPath != nil {
                        Button("連携フォルダへ今すぐエクスポート") {
                            appState.exportToConfiguredFolderNow(for: meeting, openInObsidian: false)
                        }
                        Button("Obsidian へ保存して開く") {
                            appState.exportToConfiguredFolderNow(for: meeting, openInObsidian: true)
                        }
                    }
                    Button("Finder で会議フォルダを開く") {
                        appState.revealMeetingInFinder(meeting)
                    }
                    Divider()
                    Button("文字起こしから再実行") {
                        appState.runPipeline(for: meeting, startStage: .fromSTT)
                    }
                    Button("話者分離・突合のみ再実行") {
                        appState.runPipeline(for: meeting, startStage: .fromDiarization)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .frame(width: 28)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(16)
    }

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
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.blue.opacity(0.08))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .lineLimit(3)
            Spacer()
            Button("再実行") {
                appState.runPipeline(for: meeting, startStage: .fromSTT)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.orange.opacity(0.1))
    }

    private var audioPlayerBar: some View {
        HStack(spacing: 12) {
            Button {
                playback.togglePlayPause(url: currentAudioURL)
            } label: {
                Image(systemName: playback.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.title2)
            }
            .buttonStyle(.plain)

            Picker("トラック", selection: $playback.selectedTrack) {
                if meeting.hasSystemAudio {
                    Text("システム音声（相手）").tag(AudioTrack.system)
                }
                if meeting.hasMicAudio {
                    Text("マイク（自分）").tag(AudioTrack.microphone)
                }
            }
            .labelsHidden()
            .frame(width: 170)
            .onChange(of: playback.selectedTrack) { _, _ in
                playback.load(url: currentAudioURL)
            }

            Text(TimeFormatting.formatTimestamp(playback.currentTime))
                .font(.caption.monospacedDigit())
                .frame(width: 60, alignment: .trailing)

            Slider(
                value: Binding(
                    get: { playback.currentTime },
                    set: { playback.seek(to: $0, url: currentAudioURL, autoPlay: playback.isPlaying) }
                ),
                in: 0...max(1, playback.duration)
            )

            Text(TimeFormatting.formatTimestamp(playback.duration))
                .font(.caption.monospacedDigit())
                .frame(width: 60, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.25))
    }

    private var speakerStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Text("話者:")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                ForEach(meeting.activeSpeakers) { speaker in
                    HStack(spacing: 4) {
                        Circle()
                            .fill(speakerColor(for: speaker.id))
                            .frame(width: 8, height: 8)
                        Text(speaker.displayName)
                            .font(.caption.weight(.medium))

                        if !speaker.isSelf && speaker.voiceprintEmbedding != nil {
                            Image(systemName: "waveform.and.person.filled")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .help("声紋特徴量あり（リネームすると声紋メモリに保存されます）")
                        }

                        Button {
                            renameDraft = speaker.displayName
                            renamingSpeaker = speaker
                        } label: {
                            Image(systemName: "pencil")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                        .help("話者名をリネーム")

                        let mergeTargets = meeting.activeSpeakers.filter { $0.id != speaker.id }
                        if !speaker.isSelf && !mergeTargets.isEmpty {
                            Menu {
                                ForEach(mergeTargets) { target in
                                    Button("「\(target.displayName)」に統合") {
                                        appState.mergeSpeaker(sourceID: speaker.id, into: target.id, in: meeting.id)
                                    }
                                }
                            } label: {
                                Image(systemName: "arrow.triangle.merge")
                                    .font(.caption2)
                            }
                            .menuStyle(.borderlessButton)
                            .frame(width: 18)
                            .help("ワンクリック話者マージ")
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(speakerColor(for: speaker.id).opacity(0.12), in: Capsule())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private var transcriptListView: some View {
        Group {
            if meeting.segments.isEmpty {
                VStack(spacing: 12) {
                    Text(meeting.status == .recording ? "録音中です。終了後に自動で文字起こし＆話者分離を実行します。" : "文字起こし結果がまだありません。")
                        .foregroundStyle(.secondary)
                    if meeting.status != .recording && appState.processingMeetingID == nil {
                        Button("文字起こしを実行") {
                            appState.runPipeline(for: meeting, startStage: .fromSTT)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(meeting.segments) { seg in
                            HStack(alignment: .top, spacing: 12) {
                                Button {
                                    playback.selectedTrack = seg.track
                                    playback.seek(to: seg.startTime, url: currentAudioURL, autoPlay: true)
                                } label: {
                                    Text(TimeFormatting.formatTimestamp(seg.startTime))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
                                }
                                .buttonStyle(.plain)
                                .help("この発言の時刻から再生")

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(meeting.displayName(for: seg.speakerID))
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(speakerColor(for: seg.speakerID))
                                        Text(seg.track == .microphone ? "Mic" : "System")
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                    Text(seg.text)
                                        .font(.body)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(10)
                            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private var summaryView: some View {
        Group {
            if let summary = meeting.summaryMarkdown, !summary.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(summary, forType: .string)
                                appState.statusBannerMessage = "議事録 Markdown をクリップボードにコピーしました。"
                            } label: {
                                Label("議事録をコピー", systemImage: "doc.on.doc")
                            }
                            .buttonStyle(.bordered)
                        }
                        Text(summary)
                            .font(.body)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(16)
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text("まだ議事録が生成されていません")
                        .font(.headline)
                    Text("右上の「議事録作成」から Ollama / BYOK API で自動整形するか、「プロンプト付きコピー」で普段お使いの AI チャットへ貼り付けられます。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func commitRename() {
        guard let speaker = renamingSpeaker else { return }
        appState.renameSpeaker(speakerID: speaker.id, newName: renameDraft, in: meeting.id)
        renamingSpeaker = nil
    }

    private func speakerColor(for id: String) -> Color {
        if id == SpeakerProfile.selfID { return .blue }
        let palette: [Color] = [.green, .purple, .orange, .pink, .teal, .indigo]
        let hash = abs(id.hashValue)
        return palette[hash % palette.count]
    }
}
