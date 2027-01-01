import MeetRecCore
import SwiftUI

/// The app's main action, always at the top of the sidebar: starts a recording, then shows its time and stops it.
struct RecordControl: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        if appState.isRecording {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(.red)
                        .frame(width: 8, height: 8)
                    Text("録音中")
                        .font(.callout.weight(.semibold))
                    Spacer()
                    Text(TimeFormatting.shortTimestamp(appState.recordingElapsed))
                        .font(.callout.weight(.medium).monospacedDigit())
                }
                .accessibilityElement(children: .combine)

                Button {
                    appState.stopRecordingAndProcess()
                } label: {
                    Label("停止", systemImage: "stop.fill")
                }
                .buttonStyle(RecordButtonStyle())
                .help("録音を停止して文字起こし (⌘⇧R)")
            }
            .padding(10)
            .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.red.opacity(0.35)))
        } else {
            Button {
                Task { await appState.startRecording() }
            } label: {
                Label("録音を開始", systemImage: "record.circle")
            }
            .buttonStyle(RecordButtonStyle())
            .help("録音を開始 (⌘⇧R)")
        }
    }
}

/// Unlike `.borderedProminent`, stays red while another app (usually the meeting itself) is in front.
struct RecordButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(Self.fill, in: RoundedRectangle(cornerRadius: 8))
            .brightness(configuration.isPressed ? -0.12 : 0)
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }

    /// Slightly darker than the system red so the white label stays readable.
    private static let fill = Color(red: 0.85, green: 0.18, blue: 0.16)
}
