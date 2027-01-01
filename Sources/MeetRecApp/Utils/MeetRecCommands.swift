import SwiftUI

/// Menu bar commands. Those about a meeting act on the one open in the main window.
struct MeetRecCommands: Commands {
    @ObservedObject var appState: AppState
    @AppStorage("showsInspector") private var showsInspector = true
    @FocusedValue(\.meetingTab) private var tab
    @FocusedValue(\.playback) private var playback
    @FocusedValue(\.matchNavigator) private var matches
    @FocusedValue(\.focusSearch) private var focusSearch

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button(appState.isRecording ? "録音を停止" : "録音を開始") {
                appState.toggleRecording()
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button("会議を検索") { focusSearch?() }
                .keyboardShortcut("f")
                .disabled(focusSearch == nil)
            Button("次の一致") { matches?.step(by: 1) }
                .keyboardShortcut("g")
                .disabled(matches == nil)
            Button("前の一致") { matches?.step(by: -1) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(matches == nil)
        }

        CommandGroup(before: .sidebar) {
            Button("議事録") { tab?.wrappedValue = .summary }
                .keyboardShortcut("1")
                .disabled(tab == nil)
            Button("文字起こし") { tab?.wrappedValue = .transcript }
                .keyboardShortcut("2")
                .disabled(tab == nil)
            Divider()
        }
        SidebarCommands()
        // `InspectorCommands` is only partly translated by macOS ("インスペクタをShow").
        CommandGroup(after: .sidebar) {
            Button(showsInspector ? "詳細を非表示" : "詳細を表示") { showsInspector.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .control])
                .disabled(tab == nil)
        }

        CommandMenu("再生") {
            Group {
                // The space bar works too, see `SpaceKeyMonitor`; as a menu shortcut it would get in the way of typing.
                Button("再生／一時停止") { playback?.togglePlayPause() }
                    .keyboardShortcut("p", modifiers: [.command, .option])
                Button("10 秒戻る") { playback?.skip(by: -10) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                Button("10 秒進む") { playback?.skip(by: 10) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            }
            .disabled(playback == nil)
        }
    }
}

extension FocusedValues {
    var meetingTab: Binding<MeetingDetailTab>? {
        get { self[MeetingTabKey.self] }
        set { self[MeetingTabKey.self] = newValue }
    }

    var playback: AudioPlaybackController? {
        get { self[PlaybackKey.self] }
        set { self[PlaybackKey.self] = newValue }
    }

    var matchNavigator: MatchNavigator? {
        get { self[MatchNavigatorKey.self] }
        set { self[MatchNavigatorKey.self] = newValue }
    }

    var focusSearch: (() -> Void)? {
        get { self[FocusSearchKey.self] }
        set { self[FocusSearchKey.self] = newValue }
    }

    private struct MeetingTabKey: FocusedValueKey { typealias Value = Binding<MeetingDetailTab> }
    private struct PlaybackKey: FocusedValueKey { typealias Value = AudioPlaybackController }
    private struct MatchNavigatorKey: FocusedValueKey { typealias Value = MatchNavigator }
    private struct FocusSearchKey: FocusedValueKey { typealias Value = () -> Void }
}
