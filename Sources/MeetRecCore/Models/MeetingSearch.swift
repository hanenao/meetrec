import Foundation

/// Where a search term occurs in one meeting.
public struct MeetingSearchResult: Sendable, Equatable {
    /// Matching utterances, in the order they were spoken.
    public let segmentIDs: [UUID]
    public let matchesSummary: Bool
    /// Text around the first occurrence, unless only the title matches.
    public let snippet: String?

    /// `nil` when the meeting does not contain the term at all.
    public init?(meeting: Meeting, query: String) {
        let segments = meeting.segments.filter { TextSearch.range(of: query, in: $0.text) != nil }
        let summary = meeting.summaryMarkdown.flatMap { TextSearch.range(of: query, in: $0) == nil ? nil : $0 }
        guard !segments.isEmpty || summary != nil || TextSearch.range(of: query, in: meeting.title) != nil else {
            return nil
        }
        segmentIDs = segments.map(\.id)
        matchesSummary = summary != nil
        snippet = (segments.first?.text ?? summary).flatMap { TextSearch.snippet(of: query, in: $0) }
    }
}

public enum TextSearch {
    /// Also treats full-width and half-width characters as equal, which Japanese text mixes freely.
    public static let options: String.CompareOptions = [.caseInsensitive, .widthInsensitive]

    /// The term to look for, or `nil` while nothing has been entered.
    public static func query(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func range(of query: String, in text: String) -> Range<String.Index>? {
        text.range(of: query, options: options)
    }

    /// The line around the first occurrence, starting close enough to it to be visible in a narrow list.
    public static func snippet(of query: String, in text: String) -> String? {
        guard let match = range(of: query, in: text) else { return nil }
        let line = text.lineRange(for: match)
        let start = text.index(match.lowerBound, offsetBy: -12, limitedBy: line.lowerBound) ?? line.lowerBound
        let end = text.index(match.upperBound, offsetBy: 60, limitedBy: line.upperBound) ?? line.upperBound
        let body = text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        return (start > line.lowerBound ? "…" : "") + body
    }
}
