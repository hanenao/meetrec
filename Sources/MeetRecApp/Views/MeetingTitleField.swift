import MeetRecCore
import SwiftUI

/// Saves on Return, when focus moves away, and when the view goes away (e.g. a recording is stopped mid-typing).
struct MeetingTitleField: View {
    @EnvironmentObject private var appState: AppState
    let meeting: Meeting

    @State private var draft: String
    @FocusState private var isFocused: Bool

    init(meeting: Meeting) {
        self.meeting = meeting
        _draft = State(initialValue: meeting.title)
    }

    var body: some View {
        TextField("会議タイトル", text: $draft)
            .font(.title.weight(.bold))
            .textFieldStyle(.plain)
            .accessibilityLabel("会議タイトル")
            .focused($isFocused)
            .onSubmit(commit)
            .onChange(of: isFocused) { _, focused in
                if !focused { commit() }
            }
            .onChange(of: meeting.title) { _, title in
                if !isFocused { draft = title }
            }
            .onDisappear(perform: commit)
    }

    private func commit() {
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft = meeting.title
        } else {
            appState.updateTitle(draft, for: meeting.id)
        }
    }
}
