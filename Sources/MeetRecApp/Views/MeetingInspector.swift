import MeetRecCore
import SwiftUI

/// Details that are looked up now and then, kept out of the way of the minutes and the transcript.
struct MeetingInspector: View {
    @EnvironmentObject private var appState: AppState
    let meeting: Meeting
    let onCreateSummary: () -> Void

    var body: some View {
        Form {
            if !meeting.segments.isEmpty {
                speakerSection
            }

            Section("議事録") {
                Picker(
                    "テンプレート",
                    selection: Binding(
                        get: { appState.template(for: meeting).id },
                        set: { appState.setTemplate($0, for: meeting.id) }
                    )
                ) {
                    ForEach(appState.settings.templates) { template in
                        Text(template.name).tag(template.id)
                    }
                }
                Button(action: onCreateSummary) {
                    Label(meeting.hasSummary ? "議事録を作り直す" : "議事録を作成", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .disabled(!appState.canCreateSummary(for: meeting))
            }

            Section("情報") {
                LabeledContent("日時") {
                    Text(meeting.createdAt.formatted(.dateTime.month(.defaultDigits).day().hour().minute()))
                }
                LabeledContent("長さ", value: TimeFormatting.displayDuration(meeting.durationSeconds))
                LabeledContent("音声", value: meeting.hasMicAudio || meeting.hasSystemAudio ? "あり" : "なし")
                LabeledContent("エンジン") {
                    Text(STTEngineType(rawValue: meeting.sttEngineID)?.shortName ?? meeting.sttEngineID)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var speakerSection: some View {
        let shares = meeting.speakingShares
        return Section("話者") {
            ForEach(meeting.activeSpeakers) { speaker in
                SpeakerRow(meeting: meeting, speaker: speaker, share: shares[speaker.id] ?? 0)
            }
        }
        // A running transcription or diarization replaces all speakers when it finishes.
        .disabled(meeting.areSpeakersLocked)
    }
}

private struct SpeakerRow: View {
    @EnvironmentObject private var appState: AppState
    let meeting: Meeting
    let speaker: SpeakerProfile
    let share: Double

    @State private var draft: String
    @FocusState private var isFocused: Bool

    init(meeting: Meeting, speaker: SpeakerProfile, share: Double) {
        self.meeting = meeting
        self.speaker = speaker
        self.share = share
        _draft = State(initialValue: speaker.displayName)
    }

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(meeting.color(for: speaker.id))
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)

            TextField("話者名", text: $draft)
                .labelsHidden()
                .textFieldStyle(.plain)
                .multilineTextAlignment(.leading)
                .focused($isFocused)
                .onSubmit(commit)
                .onChange(of: isFocused) { _, focused in
                    if !focused { commit() }
                }
                .onChange(of: speaker.displayName) { _, name in
                    if !isFocused { draft = name }
                }
                .help("クリックして名前を変更")

            if !speaker.isSelf && speaker.voiceprintEmbedding != nil && appState.settings.enableVoiceprintMemory {
                Image(systemName: "waveform")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("名前を付けると声の特徴を覚え、次の会議から自動で名前が付きます")
                    .accessibilityLabel("声を覚えられます")
            }

            Text("\(Int((share * 100).rounded()))%")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .help("話した時間の割合")
                .accessibilityLabel("話した時間の割合 \(Int((share * 100).rounded()))パーセント")

            let mergeTargets = meeting.activeSpeakers.filter { $0.id != speaker.id }
            if !speaker.isSelf && !mergeTargets.isEmpty {
                Menu {
                    Section("同じ人として統合") {
                        ForEach(mergeTargets) { target in
                            Button("「\(target.displayName)」に統合") {
                                appState.mergeSpeaker(sourceID: speaker.id, into: target.id, in: meeting.id)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("\(speaker.displayName) を統合")
                .help("ほかの話者と統合")
            }
        }
    }

    private func commit() {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != speaker.displayName else {
            draft = speaker.displayName
            return
        }
        appState.renameSpeaker(speakerID: speaker.id, newName: name, in: meeting.id)
    }
}

extension Meeting {
    func color(for speakerID: String) -> Color {
        if speakerID == SpeakerProfile.selfID { return SpeakerColor.me }
        let palette = SpeakerColor.others
        // By position, so colors only repeat once there are more speakers than colors.
        let index = speakers.filter { !$0.isSelf }.firstIndex { $0.id == speakerID } ?? 0
        return palette[index % palette.count]
    }

    var areSpeakersLocked: Bool { status.isProcessing && status != .summarizing }
}
