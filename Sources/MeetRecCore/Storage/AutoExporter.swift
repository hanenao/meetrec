import Foundation

public struct AutoExportResult: Sendable, Equatable {
    public let destinationURL: URL
    public let mode: AutoExportMode
    public let obsidianOpenURL: URL?
}

/// Handles Phase 2 Obsidian Vault / arbitrary local folder auto-export,
/// supporting both per-meeting `.md` generation and appending to Daily Notes.
public enum AutoExporter {
    @discardableResult
    public static func export(
        meeting: Meeting,
        directoryPath: String,
        mode: AutoExportMode,
        dailyNoteFilenameFormat: String = "yyyy-MM-dd.md",
        obsidianVaultName: String? = nil
    ) throws -> AutoExportResult {
        let expanded = (directoryPath as NSString).expandingTildeInPath
        let targetDir = URL(fileURLWithPath: expanded, isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let destinationURL: URL
        switch mode {
        case .perMeeting:
            let filename = MarkdownExporter.suggestedFilename(for: meeting)
            destinationURL = targetDir.appendingPathComponent(filename)
            try MarkdownExporter.write(meeting: meeting, to: destinationURL)

        case .dailyNoteAppend:
            let filename = formatDailyNoteFilename(date: meeting.createdAt, format: dailyNoteFilenameFormat)
            destinationURL = targetDir.appendingPathComponent(filename)
            let section = renderDailyNoteSection(for: meeting)
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                let existing = (try? String(contentsOf: destinationURL, encoding: .utf8)) ?? ""
                let separator = existing.hasSuffix("\n\n") ? "" : (existing.hasSuffix("\n") ? "\n" : "\n\n")
                let combined = existing + separator + section
                try combined.write(to: destinationURL, atomically: true, encoding: .utf8)
            } else {
                let dateHeader = formatDateHeading(date: meeting.createdAt)
                let content = "# \(dateHeader)\n\n\(section)"
                try content.write(to: destinationURL, atomically: true, encoding: .utf8)
            }
        }

        let obsidianURL = makeObsidianOpenURL(
            fileURL: destinationURL,
            vaultName: obsidianVaultName
        )

        return AutoExportResult(
            destinationURL: destinationURL,
            mode: mode,
            obsidianOpenURL: obsidianURL
        )
    }

    public static func renderDailyNoteSection(for meeting: Meeting) -> String {
        let timeDF = DateFormatter()
        timeDF.dateFormat = "HH:mm"
        let timeStr = timeDF.string(from: meeting.createdAt)
        let participants = meeting.activeSpeakers.map(\.displayName).joined(separator: ", ")

        var lines: [String] = [
            "## \(timeStr) \(meeting.title)",
            "",
            "- **時間**: \(TimeFormatting.formatDuration(meeting.durationSeconds))",
            "- **参加者**: \(participants.isEmpty ? "自分" : participants)",
            "- **STT**: `\(meeting.sttEngineID)`",
            "",
        ]

        if let summary = meeting.summaryMarkdown?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty {
            lines.append("### 要約・議事録")
            lines.append("")
            lines.append(summary)
            lines.append("")
        }

        if !meeting.segments.isEmpty {
            lines.append("<details>")
            lines.append("<summary>文字起こし全文（\(meeting.segments.count) 発言）</summary>")
            lines.append("")
            for seg in meeting.segments {
                let ts = TimeFormatting.formatTimestamp(seg.startTime)
                let speaker = meeting.displayName(for: seg.speakerID)
                lines.append("- **[\(ts)] \(speaker)**: \(seg.text)")
            }
            lines.append("")
            lines.append("</details>")
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }

    public static func formatDailyNoteFilename(date: Date, format: String) -> String {
        let trimmed = format.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = trimmed.isEmpty ? "yyyy-MM-dd.md" : trimmed
        let hasExt = effective.lowercased().hasSuffix(".md")
        let datePattern = hasExt ? String(effective.dropLast(3)) : effective

        let df = DateFormatter()
        df.dateFormat = datePattern
        let base = df.string(from: date)
        return base.hasSuffix(".md") ? base : "\(base).md"
    }

    public static func makeObsidianOpenURL(fileURL: URL, vaultName: String?) -> URL? {
        var components = URLComponents()
        components.scheme = "obsidian"
        components.host = "open"
        if let vault = vaultName?.trimmingCharacters(in: .whitespacesAndNewlines), !vault.isEmpty {
            components.queryItems = [
                URLQueryItem(name: "vault", value: vault),
                URLQueryItem(name: "file", value: fileURL.deletingPathExtension().lastPathComponent),
            ]
        } else {
            components.queryItems = [
                URLQueryItem(name: "path", value: fileURL.path),
            ]
        }
        return components.url
    }

    private static func formatDateHeading(date: Date) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: date)
    }
}
