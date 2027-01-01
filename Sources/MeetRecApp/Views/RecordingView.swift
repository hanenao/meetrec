import MeetRecCore
import SwiftUI

/// Shown in place of the meeting while it is being recorded: are both sides heard, and what is being said.
struct RecordingView: View {
    @EnvironmentObject private var appState: AppState
    let meeting: Meeting

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    MeetingTitleField(meeting: meeting)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(.red)
                            .frame(width: 8, height: 8)
                        Text("録音中・\(TimeFormatting.shortTimestamp(appState.recordingElapsed))")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    .accessibilityElement(children: .combine)
                }

                HStack(spacing: 12) {
                    levelCard("自分", samples: appState.meterSnapshot.micWaveform, color: AudioTrack.microphone.color)
                    levelCard("相手", samples: appState.meterSnapshot.systemWaveform, color: AudioTrack.system.color)
                }
            }
            .readingColumn()
            .padding(.top, 20)
            .padding(.bottom, 12)

            if appState.liveTranscript.meetingID == meeting.id {
                LiveTranscriptView(model: appState.liveTranscript)
            } else {
                Text("録音を停止すると、自動で文字起こしします。")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func levelCard(_ label: String, samples: [Float], color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(.callout.weight(.medium))
            LevelBars(samples: samples, color: color, height: 48)
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Recent input levels, oldest first, spread over the available width.
struct LevelBars: View {
    let samples: [Float]
    let color: Color
    let height: CGFloat

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(samples.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(color.opacity(0.35 + Double(level) * 0.65))
                    .frame(maxWidth: .infinity)
                    .frame(height: max(3, CGFloat(level) * height))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
