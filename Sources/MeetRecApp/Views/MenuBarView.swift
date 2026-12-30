import AppKit
import MeetRecCore
import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("MeetRec", systemImage: "waveform.circle.fill")
                    .font(.headline)
                Spacer()
                Text("⌘⇧R")
                    .font(.caption.monospaced())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            }

            Divider()

            if !appState.isRecording, let detected = appState.detectedMeetingApp {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "bell.badge.fill")
                            .foregroundStyle(.orange)
                        Text("\(detected.appName) を検知")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Spacer()
                        Button {
                            appState.dismissDetectedMeeting()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        appState.startRecordingForDetectedMeeting(detected)
                    } label: {
                        Label("この会議を録音開始", systemImage: "record.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(8)
                .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            if appState.isRecording {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Circle()
                            .fill(.red)
                            .frame(width: 8, height: 8)
                        Text("録音中（2トラック分離）")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(TimeFormatting.formatTimestamp(appState.recordingElapsed))
                            .font(.subheadline.monospacedDigit().weight(.medium))
                    }

                    WaveformRow(
                        label: "マイク（自分）",
                        samples: appState.meterSnapshot.micWaveform,
                        color: .blue
                    )
                    WaveformRow(
                        label: "システム音声（相手）",
                        samples: appState.meterSnapshot.systemWaveform,
                        color: .green
                    )

                    Button(role: .destructive) {
                        appState.stopRecordingAndProcess()
                    } label: {
                        Label("録音を停止して文字起こし", systemImage: "stop.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
            } else {
                Button {
                    Task { await appState.startRecording() }
                } label: {
                    Label("録音を開始", systemImage: "record.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }

            if let progress = appState.pipelineProgress {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(progress.status.displayLabel)
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Text("\(Int(progress.fraction * 100))%")
                            .font(.caption.monospacedDigit())
                    }
                    ProgressView(value: progress.fraction)
                    Text(progress.message)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(8)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }

            if !appState.meetings.isEmpty {
                Divider()
                Text("最近の会議")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(appState.meetings.prefix(4)) { meeting in
                        Button {
                            appState.selectedMeetingID = meeting.id
                            openMainWindow()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(meeting.title)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                    Text(meeting.status.displayLabel)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(TimeFormatting.formatDuration(meeting.durationSeconds))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            HStack {
                Button("メイン画面を開く") {
                    openMainWindow()
                }
                .buttonStyle(.link)

                Spacer()

                Button("終了") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.link)
                .foregroundStyle(.secondary)
            }
            .font(.caption)
        }
        .padding(14)
        .frame(width: 310)
    }

    private func openMainWindow() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }
}

struct WaveformRow: View {
    let label: String
    let samples: [Float]
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack(alignment: .center, spacing: 2) {
                ForEach(Array(samples.enumerated()), id: \.offset) { _, level in
                    Capsule()
                        .fill(color.opacity(0.35 + Double(level) * 0.65))
                        .frame(width: 8, height: max(3, CGFloat(level) * 22))
                }
            }
            .frame(height: 24)
        }
    }
}
