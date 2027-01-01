import MeetRecCore
import SwiftUI

/// The final transcript. Highlights and follows the utterance being played.
struct TranscriptView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let meeting: Meeting
    /// Deliberately not observed: only a change of the highlighted utterance needs a redraw.
    let playback: AudioPlaybackController
    let matches: MatchNavigator?

    @State private var playingSegmentID: UUID?
    @State private var visibleRows = VisibleRows()
    @State private var originalUtterances: [TranscriptSegment] = []
    @State private var renamingSpeaker: SpeakerProfile?
    @State private var renameDraft = ""

    /// Not observed either; only read when the highlight moves.
    private final class VisibleRows {
        var ids: Set<UUID> = []
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(meeting.segments) { seg in
                        row(for: seg)
                            .onAppear { visibleRows.ids.insert(seg.id) }
                            .onDisappear { visibleRows.ids.remove(seg.id) }
                    }
                }
                .readingColumn()
                .padding(.bottom, 24)
            }
            .onReceive(playback.$currentTime.combineLatest(playback.$isPlaying)) { time, isPlaying in
                let id = isPlaying || time > 0 ? meeting.segmentID(at: time) : nil
                guard id != playingSegmentID else { return }
                // Someone who scrolled away from the highlight is reading something else, so leave them there.
                let follows = playingSegmentID.map(visibleRows.ids.contains) ?? true
                playingSegmentID = id
                if follows, let id {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
            .task(id: matches?.currentID) {
                // A task, because the rows are not laid out yet when the meeting has just been opened.
                if let id = matches?.currentID { proxy.scrollTo(id, anchor: .center) }
            }
        }
        .task(id: meeting.status) {
            originalUtterances = appState.store.loadOriginalUtterances(for: meeting)
        }
        .sheet(item: $renamingSpeaker) { speaker in
            renameSheet(for: speaker)
        }
    }

    private func row(for seg: TranscriptSegment) -> some View {
        let isPlaying = seg.id == playingSegmentID
        return HStack(alignment: .firstTextBaseline, spacing: 14) {
            timestamp(for: seg, isPlaying: isPlaying)
                .frame(width: 48, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) {
                speakerMenu(for: seg)
                Text(AttributedString(seg.text).highlighting(matches?.query, isCurrent: seg.id == matches?.currentID))
                    .font(.system(size: 14))
                    .lineSpacing(5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.trailing, 12)
        .padding(.vertical, 7)
        .background(Color.accentColor.opacity(isPlaying ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityAddTraits(isPlaying ? .isSelected : [])
    }

    @ViewBuilder
    private func timestamp(for seg: TranscriptSegment, isPlaying: Bool) -> some View {
        let label = Text(TimeFormatting.shortTimestamp(seg.startTime))
            .font(.caption.monospacedDigit())
            .foregroundStyle(isPlaying ? Color.accentColor : .secondary)
        if meeting.hasAudio(for: seg.track) {
            Button {
                if playback.soloTrack != nil { playback.soloTrack = nil }
                playback.play(from: seg.startTime)
            } label: {
                label.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("この発言から再生")
            .accessibilityLabel("\(TimeFormatting.shortTimestamp(seg.startTime)) から再生")
        } else {
            label
        }
    }

    private func speakerMenu(for seg: TranscriptSegment) -> some View {
        Menu {
            Section("この発言の話者") {
                ForEach(meeting.activeSpeakers) { speaker in
                    Button {
                        appState.assignSpeaker(segmentID: seg.id, to: speaker.id, in: meeting.id)
                    } label: {
                        if speaker.id == seg.speakerID {
                            Label(speaker.displayName, systemImage: "checkmark")
                        } else {
                            Text(speaker.displayName)
                        }
                    }
                }
                Button("新しい話者...") {
                    if let speaker = appState.assignNewSpeaker(segmentID: seg.id, in: meeting.id) {
                        renameDraft = speaker.displayName
                        renamingSpeaker = speaker
                    }
                }
            }
            let parts = TranscriptAligner.utterances(in: seg, original: originalUtterances)
            if !parts.isEmpty {
                Button("発言を \(parts.count) つに分ける") {
                    appState.splitSegment(segmentID: seg.id, original: originalUtterances, in: meeting.id)
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(meeting.displayName(for: seg.speakerID))
                    .font(.caption.weight(.semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .semibold))
                    .opacity(0.6)
            }
            .foregroundStyle(meeting.color(for: seg.speakerID))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        // A running transcription or diarization replaces all speakers when it finishes.
        .disabled(meeting.areSpeakersLocked)
        .help("この発言の話者を変更")
        .accessibilityLabel("話者: \(meeting.displayName(for: seg.speakerID))")
        .accessibilityHint("この発言の話者を変更します")
    }

    private func renameSheet(for speaker: SpeakerProfile) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新しい話者の名前")
                .font(.headline)
            TextField("話者名", text: $renameDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit { commitRename(of: speaker) }
            HStack {
                Spacer()
                Button("キャンセル", role: .cancel) { renamingSpeaker = nil }
                    .keyboardShortcut(.cancelAction)
                Button("保存") { commitRename(of: speaker) }
                    .buttonStyle(.borderedProminent)
                    .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func commitRename(of speaker: SpeakerProfile) {
        appState.renameSpeaker(speakerID: speaker.id, newName: renameDraft, in: meeting.id)
        renamingSpeaker = nil
    }
}
