import Foundation
import Testing
@testable import MeetRecCore

@Suite("会議の表示")
struct MeetingPresentationTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        calendar.firstWeekday = 1
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    @Test("一覧を日付の近さで区切る")
    func sections() {
        // 2026-12-31 is a Thursday.
        let dates = [
            date(2025, 12, 30), date(2026, 12, 31, 0), date(2026, 12, 30, 23), date(2026, 12, 28),
            date(2026, 12, 26), date(2026, 12, 18), date(2026, 12, 31, 9), date(2026, 11, 2),
        ]
        let meetings = dates.map { Meeting(title: "m", createdAt: $0, directoryName: "d") }
        let sections = MeetingListSection.sections(for: meetings, now: date(2026, 12, 31), calendar: calendar)
        #expect(sections.map(\.title) == ["今日", "昨日", "今週", "先週", "12月", "11月", "2025年12月"])
        #expect(sections.map(\.meetings.count) == [2, 1, 1, 1, 1, 1, 1])
    }

    @Test("年をまたいでも昨日と今週を判定する")
    func sectionsAcrossYears() {
        let now = date(2027, 1, 1)
        #expect(MeetingListSection.title(for: date(2026, 12, 31), now: now, calendar: calendar) == "昨日")
        #expect(MeetingListSection.title(for: date(2026, 12, 29), now: now, calendar: calendar) == "今週")
    }

    @Test("時間を短く表示する")
    func times() {
        #expect(TimeFormatting.shortTimestamp(2) == "0:02")
        #expect(TimeFormatting.shortTimestamp(3800) == "1:03:20")
        #expect(TimeFormatting.displayDuration(33.9) == "33秒")
        #expect(TimeFormatting.displayDuration(2200) == "36分")
        #expect(TimeFormatting.displayDuration(3800) == "1時間3分")
        #expect(TimeFormatting.displayDuration(7200) == "2時間")
    }

    @Test("議事録の Markdown を見出し・箇条書き・TODO・表に分ける")
    func blocks() {
        let markdown = """
            ### 1. 概要
            一行目
            二行目

            - 親
              - 子
                続き
            - [ ] 予約する
            - [x] 確認する
            1. 最初
            ---
            | 担当 | 期限 |
            |---|:--:|
            | 佐藤 | 金曜 |
            | 田中 |
            > 引用
            ```
            # code
            ```
            """
        #expect(
            MarkdownDocument.blocks(in: markdown).map(\.kind) == [
                .heading(level: 3, text: "1. 概要"),
                .paragraph("一行目\n二行目"),
                .item(marker: .bullet, level: 0, text: "親"),
                .item(marker: .bullet, level: 1, text: "子\n続き"),
                .item(marker: .task(isDone: false), level: 0, text: "予約する"),
                .item(marker: .task(isDone: true), level: 0, text: "確認する"),
                .item(marker: .number(1), level: 0, text: "最初"),
                .rule,
                .table(header: ["担当", "期限"], rows: [["佐藤", "金曜"], ["田中", ""]]),
                .quote("引用"),
                .code("# code"),
            ])
    }

    @Test("全体が markdown フェンスで囲まれた回答も中身を表示する")
    func markdownFence() {
        let blocks = MarkdownDocument.blocks(in: "```markdown\r\n## 決定事項\r\n- A\r\n```")
        #expect(
            blocks.map(\.kind) == [
                .heading(level: 2, text: "決定事項"), .item(marker: .bullet, level: 0, text: "A"),
            ])
    }

    @Test("TODO のチェックは対象の行だけを書き換える")
    func toggleTask() {
        let markdown = "# T\n- [ ] A [ ]\n  - [x] B"
        #expect(MarkdownDocument.togglingTask(atLine: 1, in: markdown) == "# T\n- [x] A [ ]\n  - [x] B")
        #expect(MarkdownDocument.togglingTask(atLine: 2, in: markdown) == "# T\n- [ ] A [ ]\n  - [ ] B")
        #expect(MarkdownDocument.togglingTask(atLine: 0, in: markdown) == nil)
        #expect(MarkdownDocument.togglingTask(atLine: 9, in: markdown) == nil)
    }

    @Test("日本語に隣接した太字も記号を残さない")
    func inlineBold() {
        let text = MarkdownDocument.inline("担当は**「佐藤」**です。**期限**は `a**b**` と**「金曜」**。")
        #expect(String(text.characters) == "担当は「佐藤」です。期限は a**b** と「金曜」。")
        let bold = text.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
            .map { String(text[$0.range].characters) }
        #expect(bold == ["「佐藤」", "期限", "「金曜」"])
        #expect(String(MarkdownDocument.inline("2 ** 3 は未完").characters) == "2 ** 3 は未完")
    }

    private func segment(_ start: TimeInterval, _ end: TimeInterval, _ speaker: String) -> TranscriptSegment {
        TranscriptSegment(track: .system, startTime: start, endTime: end, text: "", speakerID: speaker)
    }

    @Test("再生位置の発言は、相づちが終われば元の発言に戻る")
    func playingSegment() {
        let long = segment(2, 30, "A"), interjection = segment(5, 6, "B"), next = segment(40, 50, "B")
        let meeting = Meeting(title: "m", directoryName: "d", segments: [long, interjection, next])
        #expect(meeting.segmentID(at: 0) == nil)
        #expect(meeting.segmentID(at: 5.5) == interjection.id)
        #expect(meeting.segmentID(at: 10) == long.id)
        #expect(meeting.segmentID(at: 35) == long.id)
        #expect(meeting.segmentID(at: 45) == next.id)
        #expect(meeting.segmentID(at: 60) == next.id)
    }

    @Test("話した時間の割合を話者ごとに求める")
    func speakingShares() {
        let meeting = Meeting(title: "m", directoryName: "d", segments: [segment(0, 30, "A"), segment(30, 40, "B")])
        #expect(meeting.speakingShares == ["A": 0.75, "B": 0.25])
        #expect(Meeting(title: "m", directoryName: "d").speakingShares.isEmpty)
    }

    @Test("検索した語を含む発言と、その前後の文を見つける")
    func search() throws {
        func spoken(_ text: String) -> TranscriptSegment {
            TranscriptSegment(track: .system, startTime: 0, endTime: 1, text: text, speakerID: "A")
        }
        let segments = [
            spoken("おはようございます。"),
            spoken("まず先週のリリースの進捗から報告しますが、ＡＰＩ の移行は終わりました。"),
            spoken("api の監視はこれからです。"),
        ]
        let meeting = Meeting(title: "週次定例", directoryName: "d", segments: segments, summaryMarkdown: "# 概要\n採用計画を確認した。")

        let api = try #require(MeetingSearchResult(meeting: meeting, query: "API"))
        #expect(api.segmentIDs == [segments[1].id, segments[2].id])
        #expect(!api.matchesSummary)
        #expect(api.snippet == "…の進捗から報告しますが、ＡＰＩ の移行は終わりました。")

        let summary = try #require(MeetingSearchResult(meeting: meeting, query: "採用"))
        #expect(summary.segmentIDs.isEmpty && summary.matchesSummary)
        #expect(summary.snippet == "採用計画を確認した。")

        #expect(try #require(MeetingSearchResult(meeting: meeting, query: "定例")).snippet == nil)
        #expect(MeetingSearchResult(meeting: meeting, query: "予算") == nil)
        #expect(TextSearch.query(from: " 　\n") == nil)
    }

    @Test("今の設定に必要なモデルだけを求める")
    func requiredModels() {
        var settings = AppSettings()
        #expect(
            ModelCatalog.requiredAssets(for: settings).map(\.id)
                == ["speech-cpp-cli", "haas-ja-v1.5", "silero-vad", "fluidaudio-diarization"])
        settings.selectedSTTEngine = .whisperLargeV3Turbo
        settings.enableDiarization = false
        #expect(ModelCatalog.requiredAssets(for: settings).map(\.id) == ["whisper-large-v3-turbo"])
        settings.enableLiveTranscription = true
        #expect(ModelCatalog.requiredAssets(for: settings).count == 4)
    }

    @Test("間違いやすい表記は日本語の読点でも区切れる")
    func vocabularyAliases() {
        #expect(VocabularyEntry.aliases(from: "ミートレク、 meet rec,みーとれく，") == ["ミートレク", "meet rec", "みーとれく"])
        #expect(VocabularyEntry.aliases(from: " 、").isEmpty)
    }

    @Test("文字起こしが Mac の外に出ない AI を見分ける")
    func localServices() {
        #expect(LLMProfile.defaultPresets.filter(\.isLocal).map(\.name) == ["Ollama", "LM Studio"])
        #expect(LLMProfile(name: "a", baseURL: "http://[::1]:1234/v1", model: "m").isLocal)
        #expect(!LLMProfile(name: "a", baseURL: "https://localhost.example.com/v1", model: "m").isLocal)
    }
}
