import MeetRecCore
import SwiftUI

/// Steps through the utterances that match the search in the open meeting.
struct MatchNavigator {
    let query: String
    let segmentIDs: [UUID]
    @Binding var currentID: UUID?
    @Binding var tab: MeetingDetailTab

    var position: Int? { currentID.flatMap(segmentIDs.firstIndex) }

    /// From the minutes, goes to the current match first instead of skipping it.
    func step(by offset: Int) {
        guard tab == .transcript, let position else {
            tab = .transcript
            if position == nil { currentID = segmentIDs.first }
            return
        }
        currentID = segmentIDs[(position + offset + segmentIDs.count) % segmentIDs.count]
    }
}

struct MatchBar: View {
    let matches: MatchNavigator

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("「\(matches.query)」")
                .fontWeight(.medium)
                .lineLimit(1)
            Text(countText)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize()
            Spacer(minLength: 8)
            if matches.tab == .transcript {
                ControlGroup {
                    Button {
                        matches.step(by: -1)
                    } label: {
                        Label("前の一致", systemImage: "chevron.up")
                    }
                    .help("前の一致 (⇧⌘G)")
                    Button {
                        matches.step(by: 1)
                    } label: {
                        Label("次の一致", systemImage: "chevron.down")
                    }
                    .help("次の一致 (⌘G)")
                }
                .labelStyle(.iconOnly)
                .fixedSize()
                .disabled(matches.segmentIDs.count < 2)
            } else {
                Button("発言を表示") { matches.step(by: 1) }
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
    }

    private var countText: String {
        guard matches.tab == .transcript, let position = matches.position else {
            return "に一致する発言が \(matches.segmentIDs.count) 件"
        }
        return "\(matches.segmentIDs.count) 件中 \(position + 1) 件目"
    }
}

extension AttributedString {
    /// Marks every occurrence, like the system's find bar does.
    func highlighting(_ query: String?, isCurrent: Bool = false) -> AttributedString {
        guard let query else { return self }
        var result = self
        var start = result.startIndex
        while start < result.endIndex,
            let match = result[start...].range(of: query, options: TextSearch.options)
        {
            // Dark text on yellow reads equally well in light and dark mode.
            result[match].backgroundColor = isCurrent ? .orange : .yellow
            result[match].foregroundColor = .black
            start = match.upperBound
        }
        return result
    }
}
