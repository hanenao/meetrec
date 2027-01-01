import AppKit
import MeetRecCore
import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 6) {
                    Image(nsImage: MenuBarIconRenderer.makeIcon(badge: appState.isRecording ? .recording : .none))
                    Text("MeetRec")
                        .font(.headline)
                }
                Spacer()
                Text("⌘⇧R")
                    .accessibilityLabel("ショートカット: コマンド、シフト、R")
                    .help("どのアプリからでも録音を開始・停止できます")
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
                        .accessibilityLabel("お知らせを閉じる")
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
                        Text("録音中")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(TimeFormatting.formatTimestamp(appState.recordingElapsed))
                            .font(.subheadline.monospacedDigit().weight(.medium))
                    }

                    WaveformRow(
                        label: "自分",
                        samples: appState.meterSnapshot.micWaveform,
                        color: AudioTrack.microphone.color
                    )
                    WaveformRow(
                        label: "相手",
                        samples: appState.meterSnapshot.systemWaveform,
                        color: AudioTrack.system.color
                    )

                    if !appState.recordingIssues.isEmpty {
                        RecordingIssuesView(issues: appState.recordingIssues)
                    }

                    LiveTranscriptPreview(model: appState.liveTranscript)

                    Button {
                        appState.stopRecordingAndProcess()
                    } label: {
                        Label("録音を停止して文字起こし", systemImage: "stop.fill")
                    }
                    .buttonStyle(RecordButtonStyle())
                }
            } else {
                Button {
                    Task { await appState.startRecording() }
                } label: {
                    Label("録音を開始", systemImage: "record.circle")
                }
                .buttonStyle(RecordButtonStyle())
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
                    if !appState.pendingJobs.isEmpty {
                        Text("ほか \(appState.pendingJobs.count) 件が処理待ち")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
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
                            VStack(alignment: .leading, spacing: 1) {
                                Text(meeting.title)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                MeetingStatusLine(meeting: meeting, namesYesterday: true)
                                    .font(.caption2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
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

struct RecordingIssuesView: View {
    @EnvironmentObject private var appState: AppState
    let issues: [RecordingIssue]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(issues, id: \.self) { issue in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(issue.message)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("設定を開く") { openSettings(for: issue) }
                        .controlSize(.small)
                }
            }
        }
        .padding(8)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private func openSettings(for issue: RecordingIssue) {
        switch issue {
        case .trackFailedToStart(let track, _), .noSignal(let track), .stalled(let track):
            if track == .microphone {
                appState.permissions.openMicrophoneSettings()
            } else {
                appState.permissions.openAudioCaptureSettings()
            }
        }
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
            LevelBars(samples: samples.suffix(24), color: color, height: 24)
        }
    }
}
