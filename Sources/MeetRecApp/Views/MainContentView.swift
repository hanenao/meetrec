import MeetRecCore
import SwiftUI

struct MainContentView: View {
    @EnvironmentObject private var appState: AppState
    @State private var meetingPendingDeletion: Meeting?
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var today = Date()
    @State private var tab: MeetingDetailTab = .summary
    @State private var currentMatchID: UUID?
    @AppStorage("showsInspector") private var showsInspector = true

    var body: some View {
        let meetings = appState.filteredMeetings
        NavigationSplitView(columnVisibility: $columnVisibility) {
            VStack(spacing: 0) {
                RecordControl()
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 4)

                List(selection: $appState.selectedMeetingID) {
                    ForEach(MeetingListSection.sections(for: meetings, now: today)) { section in
                        Section(section.title) {
                            ForEach(section.meetings) { meeting in
                                MeetingRowView(meeting: meeting, match: appState.searchResults[meeting.id])
                                    .tag(meeting.id)
                                    .contextMenu { contextMenu(for: meeting) }
                            }
                        }
                    }
                }
                .searchable(text: $appState.searchText, placement: .sidebar, prompt: "会議名や発言を検索")
                .onSubmit(of: .search, openNextMatch)
                .onDeleteCommand { meetingPendingDeletion = appState.selectedMeeting }
                .listStyle(.sidebar)
                .overlay {
                    if meetings.isEmpty {
                        Text(appState.meetings.isEmpty ? "録音した会議がここに並びます" : "見つかりませんでした")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
                    today = Date()
                }
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 360)
        } detail: {
            VStack(spacing: 0) {
                if !appState.isRecording, let detected = appState.detectedMeetingApp {
                    HStack(spacing: 10) {
                        Image(systemName: "video.badge.waveform.fill")
                            .foregroundStyle(.orange)
                        Text("\(detected.appName) の通話を検知しました。録音を開始しますか？")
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

                if appState.isRecording && !appState.recordingIssues.isEmpty {
                    RecordingIssuesView(issues: appState.recordingIssues)
                        .padding(12)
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
                        .accessibilityLabel("お知らせを閉じる")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.blue.opacity(0.1))
                }

                if let meeting = appState.selectedMeeting {
                    if meeting.status == .recording {
                        RecordingView(meeting: meeting)
                            .id(meeting.id)
                    } else {
                        MeetingDetailView(
                            meeting: meeting,
                            tab: $tab,
                            matches: matches(in: meeting),
                            onCreateSummary: { createSummary(for: meeting) }
                        )
                        .id(meeting.id)
                    }
                } else {
                    EmptyMeetingPlaceholderView()
                }
            }
            // Outside of the per-meeting view so that it stays put while switching between meetings.
            .inspector(isPresented: inspectorBinding) {
                Group {
                    if let meeting = inspectedMeeting {
                        MeetingInspector(meeting: meeting) { createSummary(for: meeting) }
                            .id(meeting.id)
                    }
                }
                .inspectorColumnWidth(min: 220, ideal: 240, max: 340)
                .toolbar {
                    if inspectedMeeting != nil {
                        Button {
                            showsInspector.toggle()
                        } label: {
                            Label("詳細", systemImage: "sidebar.right")
                        }
                        .help(showsInspector ? "話者などの詳細を隠す" : "話者などの詳細を表示")
                    }
                }
            }
            .hidingToolbarTitle()
            .onChange(of: appState.selectedMeetingID, initial: true) {
                let match = selectedMatch
                tab = .initial(for: appState.selectedMeeting, match: match)
                currentMatchID = match?.segmentIDs.first
            }
            .onChange(of: selectedMatch?.segmentIDs) { _, ids in
                if let currentMatchID, ids?.contains(currentMatchID) == true { return }
                currentMatchID = ids?.first
            }
            .toolbar {
                // The sidebar holds the record button, so offer it here while the sidebar is hidden.
                if columnVisibility == .detailOnly {
                    ToolbarItem(placement: .navigation) {
                        Button {
                            appState.toggleRecording()
                        } label: {
                            Label(
                                appState.isRecording
                                    ? "停止 \(TimeFormatting.shortTimestamp(appState.recordingElapsed))"
                                    : "録音を開始",
                                systemImage: appState.isRecording ? "stop.circle.fill" : "record.circle"
                            )
                            .labelStyle(.titleAndIcon)
                            .monospacedDigit()
                            .foregroundStyle(.red)
                        }
                        .help(appState.isRecording ? "録音を停止して文字起こし (⌘⇧R)" : "録音を開始 (⌘⇧R)")
                    }
                }
            }
        }
        .focusedSceneValue(\.focusSearch, focusSearch)
        .alert(
            "エラー",
            isPresented: Binding(
                get: { appState.errorMessage != nil },
                set: { if !$0 { appState.errorMessage = nil } }
            )
        ) {
            if ChatGPTClient.isUsageLimitMessage(appState.errorMessage ?? "") {
                Button("使用量を確認") { NSWorkspace.shared.open(ChatGPTClient.usageSettingsURL) }
            }
            Button("OK", role: .cancel) {
                appState.errorMessage = nil
            }
        } message: {
            Text(appState.errorMessage ?? "")
        }
        .confirmationDialog(
            "「\(meetingPendingDeletion?.title ?? "")」を削除しますか？",
            isPresented: Binding(
                get: { meetingPendingDeletion != nil },
                set: { if !$0 { meetingPendingDeletion = nil } }
            ),
            presenting: meetingPendingDeletion
        ) { meeting in
            Button("ゴミ箱に入れる", role: .destructive) {
                appState.deleteMeeting(meeting)
            }
            Button("キャンセル", role: .cancel) {}
        } message: { _ in
            Text("録音・文字起こし・議事録をまとめてゴミ箱に移動します。")
        }
    }

    /// Nothing to inspect until the recording is finished.
    private var inspectedMeeting: Meeting? {
        appState.selectedMeeting.flatMap { $0.status == .recording ? nil : $0 }
    }

    private var inspectorBinding: Binding<Bool> {
        Binding(
            get: { showsInspector && inspectedMeeting != nil },
            set: { if inspectedMeeting != nil { showsInspector = $0 } }
        )
    }

    /// `searchable(isPresented:)` does not bring the focus back to a field that has been used before.
    private func focusSearch() {
        let window = NSApp.keyWindow
        Task {
            if columnVisibility == .detailOnly {
                columnVisibility = .all
                try? await Task.sleep(for: .milliseconds(300))
            }
            if let field = window?.contentView?.firstDescendant(of: NSSearchField.self) {
                window?.makeFirstResponder(field)
            }
        }
    }

    private var selectedMatch: MeetingSearchResult? {
        appState.selectedMeetingID.flatMap { appState.searchResults[$0] }
    }

    private func matches(in meeting: Meeting) -> MatchNavigator? {
        guard let query = appState.searchQuery,
            let ids = appState.searchResults[meeting.id]?.segmentIDs, !ids.isEmpty
        else { return nil }
        return MatchNavigator(query: query, segmentIDs: ids, currentID: $currentMatchID, tab: $tab)
    }

    /// Return in the search field: the next match of the open meeting, or else the first meeting found.
    private func openNextMatch() {
        if let meeting = appState.selectedMeeting, let matches = matches(in: meeting) {
            matches.step(by: 1)
        } else if selectedMatch == nil, let first = appState.filteredMeetings.first {
            appState.selectedMeetingID = first.id
        }
    }

    private func createSummary(for meeting: Meeting) {
        if appState.createSummary(for: meeting) { tab = .summary }
    }

    @ViewBuilder
    private func contextMenu(for meeting: Meeting) -> some View {
        Button("Finder で開く") {
            appState.revealMeetingInFinder(meeting)
        }
        Button("Markdown を書き出す...") {
            appState.exportMarkdownWithSavePanel(for: meeting)
        }
        Divider()
        Button("削除...", role: .destructive) {
            meetingPendingDeletion = meeting
        }
    }
}

private struct MeetingRowView: View {
    let meeting: Meeting
    /// Set while searching.
    let match: MeetingSearchResult?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(meeting.title)
                .font(.body.weight(.medium))
                .lineLimit(1)
            MeetingStatusLine(meeting: meeting)
                .font(.caption)
            if let match, let snippet = match.snippet {
                Text(snippet)
                    .font(.callout)
                    .lineLimit(2)
                    .padding(.top, 1)
                Text(match.segmentIDs.isEmpty ? "議事録に一致" : "\(match.segmentIDs.count) 件の発言")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

/// Date and length of a finished meeting. Anything that is still going on or went wrong is shown instead.
struct MeetingStatusLine: View {
    @EnvironmentObject private var appState: AppState
    let meeting: Meeting
    /// For lists without date sections, where a bare time would look like today.
    var namesYesterday = false

    var body: some View {
        Group {
            if meeting.status == .recording {
                HStack(spacing: 4) {
                    Circle().fill(.red).frame(width: 7, height: 7)
                    Text("録音中")
                }
            } else if appState.processingMeetingID == meeting.id {
                let progress = appState.pipelineProgress
                Text("\((progress?.status ?? meeting.status).displayLabel) \(Int((progress?.fraction ?? 0) * 100))%")
                    .monospacedDigit()
            } else if appState.isQueued(meeting.id) {
                Text("処理待ち")
            } else if meeting.status == .failed {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(meeting.retryStage == .summarizeOnly ? "議事録を作成できませんでした" : "文字起こしできませんでした")
                }
            } else if meeting.status == .recorded {
                Text("\(dateText)・文字起こし前").foregroundStyle(.secondary)
            } else {
                Text("\(dateText)・\(TimeFormatting.displayDuration(meeting.durationSeconds))")
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
    }

    private var dateText: String {
        let calendar = Calendar.current
        let time = meeting.createdAt.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(meeting.createdAt) { return time }
        if calendar.isDateInYesterday(meeting.createdAt) { return namesYesterday ? "昨日 \(time)" : time }
        return meeting.createdAt.formatted(.dateTime.month(.defaultDigits).day())
    }
}

private struct EmptyMeetingPlaceholderView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        if appState.meetings.isEmpty {
            ScrollView {
                VStack(spacing: 28) {
                    VStack(spacing: 14) {
                        Text("最初の会議を録音しましょう")
                            .font(.title.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text("自分の声と相手の声を録音し、終わると自動で文字起こしします。\nほかのアプリを使っているときも ⌘⇧R で開始・停止できます。")
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)

                        Button {
                            Task { await appState.startRecording() }
                        } label: {
                            Label("録音を開始", systemImage: "record.circle")
                        }
                        .buttonStyle(RecordButtonStyle())
                        .frame(width: 200)
                        .padding(.top, 4)
                    }

                    SetupChecklist()
                        .frame(maxWidth: 540)
                }
                .padding(32)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.center)
        } else {
            VStack(spacing: 14) {
                Image(systemName: "waveform.and.mic")
                    .font(.system(size: 44))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("左の一覧から会議を選んでください")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        }
    }
}

private extension NSView {
    func firstDescendant<T: NSView>(of type: T.Type) -> T? {
        for view in subviews {
            if let match = view as? T ?? view.firstDescendant(of: type) { return match }
        }
        return nil
    }
}

private extension View {
    /// The meeting's own title is right below, and the toolbar needs the room.
    @ViewBuilder
    func hidingToolbarTitle() -> some View {
        if #available(macOS 15.0, *) {
            toolbar(removing: .title)
        } else {
            self
        }
    }
}
