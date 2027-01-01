import MeetRecCore
import SwiftUI

/// Provisional transcript shown in the main window from the start of the recording until the final one replaces it.
struct LiveTranscriptView: View {
    @ObservedObject var model: LiveTranscriptModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("速報")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.blue.opacity(0.18), in: Capsule())
                Text("録音の終了後に作り直す正式な文字起こしに置き換わります。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .readingColumn()
            .padding(.vertical, 8)

            if let failure = model.failureMessage {
                LiveTranscriptFailureLabel(message: failure)
                    .readingColumn()
                    .padding(.bottom, 8)
            }

            if model.lines.isEmpty {
                Text(model.isRunning ? "発話を待っています..." : "速報はありません。")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(model.lines) { line in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(TimeFormatting.shortTimestamp(line.startTime))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 48, alignment: .trailing)
                                Text(line.track.liveLabel)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(line.track.color)
                                    .frame(width: 32, alignment: .leading)
                                Text(line.text)
                                    .font(.system(size: 14))
                                    .lineSpacing(4)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .readingColumn()
                    .padding(.bottom, 16)
                }
                // Follows new lines, unless the user has scrolled up to read earlier ones.
                .defaultScrollAnchor(.bottom)
            }
        }
    }
}

/// The latest few lines, for the menu bar popover.
struct LiveTranscriptPreview: View {
    @ObservedObject var model: LiveTranscriptModel

    var body: some View {
        if model.isRunning || model.failureMessage != nil {
            VStack(alignment: .leading, spacing: 6) {
                Text("速報")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let failure = model.failureMessage {
                    LiveTranscriptFailureLabel(message: failure)
                } else if model.lines.isEmpty {
                    Text("発話を待っています...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(model.lines.suffix(3)) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(line.track.liveLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(line.track.color)
                        Text(line.text)
                            .font(.caption)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct LiveTranscriptFailureLabel: View {
    let message: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

private extension AudioTrack {
    var liveLabel: String { self == .microphone ? "自分" : "相手" }
}
