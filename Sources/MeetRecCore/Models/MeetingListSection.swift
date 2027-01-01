import Foundation

/// Meetings of one period in the sidebar, newest first.
public struct MeetingListSection: Identifiable, Equatable, Sendable {
    public let title: String
    public var meetings: [Meeting]
    public var id: String { title }

    public static func sections(
        for meetings: [Meeting],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [MeetingListSection] {
        var sections: [MeetingListSection] = []
        for meeting in meetings.sorted(by: { $0.createdAt > $1.createdAt }) {
            let title = title(for: meeting.createdAt, now: now, calendar: calendar)
            if sections.last?.title == title {
                sections[sections.count - 1].meetings.append(meeting)
            } else {
                sections.append(MeetingListSection(title: title, meetings: [meeting]))
            }
        }
        return sections
    }

    static func title(for date: Date, now: Date, calendar: Calendar) -> String {
        if date >= calendar.startOfDay(for: now) { return "今日" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: yesterday)
        {
            return "昨日"
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) { return "今週" }
        if let lastWeek = calendar.date(byAdding: .weekOfYear, value: -1, to: now),
            calendar.isDate(date, equalTo: lastWeek, toGranularity: .weekOfYear)
        {
            return "先週"
        }
        let month = calendar.component(.month, from: date)
        let year = calendar.component(.year, from: date)
        return year == calendar.component(.year, from: now) ? "\(month)月" : "\(year)年\(month)月"
    }
}
