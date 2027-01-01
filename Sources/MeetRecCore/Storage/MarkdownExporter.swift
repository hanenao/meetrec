import Foundation

public enum MarkdownExporter {
    public static func render(meeting: Meeting) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        let participants = meeting.activeSpeakers.map(\.displayName)
        let participantsYAML =
            participants.isEmpty
            ? "  - 自分"
            : participants.map { "  - \(escapeYAML($0))" }.joined(separator: "\n")

        var lines: [String] = [
            "---",
            "title: \"\(escapeYAML(meeting.title))\"",
            "date: \(iso.string(from: meeting.createdAt))",
            "duration: \"\(TimeFormatting.formatDuration(meeting.durationSeconds))\"",
            "participants:",
            participantsYAML,
            "stt_engine: \"\(escapeYAML(meeting.sttEngineID))\"",
            "---",
            "",
            "# \(meeting.title)",
            "",
        ]

        if let summary = meeting.summaryMarkdown?.trimmingCharacters(in: .whitespacesAndNewlines),
            !summary.isEmpty
        {
            lines.append("## 要約・議事録")
            lines.append("")
            lines.append(summary)
            lines.append("")
            lines.append("---")
            lines.append("")
        }

        lines.append("## 文字起こし全文")
        lines.append("")

        if meeting.segments.isEmpty {
            lines.append("_（文字起こし結果がありません）_")
        } else {
            for seg in meeting.segments {
                let ts = TimeFormatting.formatTimestamp(seg.startTime)
                let speaker = meeting.displayName(for: seg.speakerID)
                lines.append("- **[\(ts)] \(speaker)**: \(seg.text)")
            }
        }

        lines.append("")
        return lines.joined(separator: "\n")
    }

    @discardableResult
    public static func write(meeting: Meeting, to destinationURL: URL) throws -> URL {
        let content = render(meeting: meeting)
        let dir = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try content.write(to: destinationURL, atomically: true, encoding: .utf8)
        return destinationURL
    }

    public static func suggestedFilename(for meeting: Meeting) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd_HHmm"
        let prefix = df.string(from: meeting.createdAt)
        let sanitizedTitle = meeting.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = sanitizedTitle.isEmpty ? "meeting" : sanitizedTitle
        return "\(prefix)_\(base).md"
    }

    private static func escapeYAML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
