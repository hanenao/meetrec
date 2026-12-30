import MeetRecCore
import SwiftUI

struct MainContentView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                List(selection: $appState.selectedMeetingID) {
                    ForEach(appState.filteredMeetings) { meeting in
                        MeetingRowView(meeting: meeting)
                            .tag(meeting.id)
                            .contextMenu {
                                Button("Finder で開く") {
                                    appState.revealMeetingInFinder(meeting)
                                }
                                Button("Markdown を書き出す...") {
                                    appState.exportMarkdownWithSavePanel(for: meeting)
                                }
                                Divider()
                                Button("削除", role: .destructive) {
                                    appState.deleteMeeting(meeting)
                                }
                            }
                    }
                }
                .searchable(text: $appState.searchText, prompt: "会議タイトル・発言を検索")
                .listStyle(.sidebar)
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 360)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if appState.isRecording {
                        Button {
                            appState.stopRecordingAndProcess()
                        } label: {
                            Label(
                                TimeFormatting.formatTimestamp(appState.recordingElapsed),
                                systemImage: "stop.circle.fill"
                            )
                            .foregroundStyle(.red)
                        }
                        .help("録音を停止 (⌘⇧R)")
                    } else {
                        Button {
                            Task { await appState.startRecording() }
                        } label: {
                            Label("録音開始", systemImage: "record.circle")
                        }
                        .help("2トラック分離録音を開始 (⌘⇧R)")
                    }
                }
            }
        } detail: {
            VStack(spacing: 0) {
                if !appState.isRecording, let detected = appState.detectedMeetingApp {
                    HStack(spacing: 10) {
                        Image(systemName: "video.badge.waveform.fill")
                            .foregroundStyle(.orange)
                        Text("\(detected.appName) の音声通話を検知しました。2トラック分離録音を開始しますか？")
                            .font(.caption.weight(.medium))
                        Spacer()
                        Button("録音を開始") {
                            appState.startRecordingForDetectedMeeting(detected)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        Button("スヌーズ") {
                            appState.dismissDetectedMeeting()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.orange.opacity(0.12))
                }

                if let banner = appState.statusBannerMessage {
                    HStack {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.blue)
                        Text(banner)
                            .font(.caption)
                        Spacer()
                        Button {
                            appState.statusBannerMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.blue.opacity(0.1))
                }

                if let meeting = appState.selectedMeeting {
                    MeetingDetailView(meeting: meeting)
                        .id(meeting.id)
                } else {
                    EmptyMeetingPlaceholderView()
                }
            }
        }
        .alert("エラー", isPresented: Binding(
            get: { appState.errorMessage != nil },
            set: { if !$0 { appState.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {
                appState.errorMessage = nil
            }
        } message: {
            Text(appState.errorMessage ?? "")
        }
    }
}

private struct MeetingRowView: View {
    let meeting: Meeting

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(meeting.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Spacer()
                StatusBadge(status: meeting.status)
            }
            HStack(spacing: 8) {
                Text(meeting.createdAt, style: .date)
                Text("•")
                Text(TimeFormatting.formatDuration(meeting.durationSeconds))
                if !meeting.segments.isEmpty {
                    Text("•")
                    Text("\(meeting.segments.count) 発言")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
}

struct StatusBadge: View {
    let status: MeetingStatus

    var body: some View {
        Text(status.displayLabel)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private var color: Color {
        switch status {
        case .recording: return .red
        case .completed: return .green
        case .failed: return .orange
        case .recorded: return .secondary
        case .transcribing, .diarizing, .aligning, .summarizing: return .blue
        }
    }
}

private struct EmptyMeetingPlaceholderView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "waveform.and.mic")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("会議がまだ選択されていません")
                .font(.title3.weight(.semibold))
            Text("ツールバーの「録音開始」またはメニューバー（⌘⇧R）から、仮想ドライバ不要の 2 トラック分離録音を開始できます。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            HStack(spacing: 12) {
                Button {
                    Task { await appState.startRecording() }
                } label: {
                    Label("録音を開始", systemImage: "record.circle")
                }
                .buttonStyle(.borderedProminent)

                Button("オンボーディングを表示") {
                    appState.showOnboarding = true
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}
