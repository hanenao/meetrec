import MeetRecCore
import SwiftUI

/// Floats over the bottom of the meeting while its audio is available.
struct PlayerBar: View {
    @ObservedObject var playback: AudioPlaybackController
    @AppStorage("playbackRate") private var storedRate = 1.0
    /// Position under the finger while dragging; seeking only once keeps the sound from stuttering.
    @State private var scrubTime: TimeInterval?

    var body: some View {
        HStack(spacing: 12) {
            Button {
                playback.togglePlayPause()
            } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 16))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playback.isPlaying ? "一時停止" : "再生")
            .help(playback.isPlaying ? "一時停止（スペースキー）" : "再生（スペースキー）")

            Text(TimeFormatting.shortTimestamp(scrubTime ?? playback.currentTime))
                .foregroundStyle(.secondary)
                .frame(minWidth: 34, alignment: .trailing)

            Slider(
                value: Binding(get: { scrubTime ?? playback.currentTime }, set: { scrubTime = $0 }),
                in: 0...max(1, playback.duration)
            ) { isEditing in
                if !isEditing, let time = scrubTime {
                    playback.seek(to: time)
                    scrubTime = nil
                }
            }
            .controlSize(.small)
            .accessibilityLabel("再生位置")
            .accessibilityValue(TimeFormatting.shortTimestamp(scrubTime ?? playback.currentTime))

            Text(TimeFormatting.shortTimestamp(playback.duration))
                .foregroundStyle(.secondary)

            Menu {
                Picker("再生速度", selection: $storedRate) {
                    ForEach(AudioPlaybackController.rates, id: \.self) { rate in
                        Text(Self.label(for: Double(rate))).tag(Double(rate))
                    }
                }
                .pickerStyle(.inline)
                if playback.tracks.count > 1 {
                    Picker("聞く音声", selection: $playback.soloTrack) {
                        Text("両方").tag(AudioTrack?.none)
                        Text("自分だけ").tag(AudioTrack?.some(.microphone))
                        Text("相手だけ").tag(AudioTrack?.some(.system))
                    }
                    .pickerStyle(.inline)
                }
            } label: {
                Text(Self.label(for: storedRate))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("再生速度と聞く音声")
            .accessibilityLabel("再生速度と聞く音声")
            .accessibilityValue(Self.label(for: storedRate))
        }
        .font(.callout.monospacedDigit())
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .frame(maxWidth: 560)
        .padding(.horizontal, 24)
        .padding(.bottom, 14)
        .onSpaceKey { playback.togglePlayPause() }
        .onChange(of: storedRate, initial: true) { _, rate in
            playback.rate = Float(rate)
        }
    }

    private static func label(for rate: Double) -> String {
        "\(rate.formatted())x"
    }
}
