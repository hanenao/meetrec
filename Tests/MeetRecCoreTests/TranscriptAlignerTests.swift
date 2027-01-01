import Foundation
import MeetRecCore
import Testing

@Suite("TranscriptAligner Tests")
struct TranscriptAlignerTests {
    @Test("Aligns system segments with diarization and merges chronologically with mic track")
    func alignsAndMergesTracks() {
        let mic = [
            TranscriptSegment(track: .microphone, startTime: 0.5, endTime: 2.0, text: "おはようございます。", speakerID: "self"),
            TranscriptSegment(track: .microphone, startTime: 8.0, endTime: 10.0, text: "承知しました。", speakerID: "self"),
        ]

        let system = [
            TranscriptSegment(track: .system, startTime: 2.5, endTime: 5.0, text: "進捗を共有します。", speakerID: "UNKNOWN"),
            TranscriptSegment(track: .system, startTime: 5.4, endTime: 7.0, text: "API 実装は完了しました。", speakerID: "UNKNOWN"),
            TranscriptSegment(track: .system, startTime: 11.0, endTime: 14.0, text: "レビューお願いします。", speakerID: "UNKNOWN"),
        ]

        let diarization = [
            DiarizationSegment(speakerID: "raw_A", startTime: 2.0, endTime: 7.5),
            DiarizationSegment(speakerID: "raw_B", startTime: 10.5, endTime: 14.5),
        ]

        let result = TranscriptAligner.alignAndMerge(
            micSegments: mic,
            systemSegments: system,
            diarizationSegments: diarization,
            selfDisplayName: "自分"
        )

        // Adjacent segments by raw_A within 0.8s gap should be merged
        #expect(result.segments.count == 4)
        #expect(result.segments[0].speakerID == "self")
        #expect(result.segments[1].speakerID == "SPEAKER_01")
        #expect(result.segments[1].text == "進捗を共有します。API 実装は完了しました。")
        #expect(result.segments[2].speakerID == "self")
        #expect(result.segments[3].speakerID == "SPEAKER_02")
        #expect(result.speakers.count == 3)
    }

    @Test("Renames and merges over-segmented speakers in one click")
    func renameAndMergeSpeakers() {
        var meeting = Meeting(
            title: "テスト会議",
            directoryName: "test",
            speakers: [
                SpeakerProfile(id: "self", displayName: "自分", isSelf: true),
                SpeakerProfile(id: "SPEAKER_01", displayName: "Speaker 1"),
                SpeakerProfile(id: "SPEAKER_02", displayName: "Speaker 2"),
            ],
            segments: [
                TranscriptSegment(track: .system, startTime: 1, endTime: 3, text: "最初の発言", speakerID: "SPEAKER_01"),
                TranscriptSegment(track: .system, startTime: 4, endTime: 6, text: "同じ人の発言", speakerID: "SPEAKER_02"),
            ]
        )

        TranscriptAligner.renameSpeaker(speakerID: "SPEAKER_01", newName: "田中", meeting: &meeting)
        TranscriptAligner.mergeSpeaker(sourceID: "SPEAKER_02", into: "SPEAKER_01", meeting: &meeting)

        #expect(meeting.activeSpeakers.count == 2)
        #expect(meeting.segments.allSatisfy { $0.speakerID == "SPEAKER_01" })
        #expect(meeting.displayName(for: "SPEAKER_01") == "田中")
        #expect(meeting.displayName(for: "SPEAKER_02") == "田中")
    }

    /// Three utterances that a single-speaker diarization joined into one segment.
    private func makeCollapsedMeeting() -> (meeting: Meeting, original: [TranscriptSegment]) {
        let original = [
            TranscriptSegment(track: .system, startTime: 0, endTime: 1, text: "開始します。", speakerID: "UNKNOWN"),
            TranscriptSegment(track: .system, startTime: 1.2, endTime: 2, text: "資料は?", speakerID: "UNKNOWN"),
            TranscriptSegment(track: .system, startTime: 2.1, endTime: 3, text: "OK", speakerID: "UNKNOWN"),
            TranscriptSegment(track: .system, startTime: 10, endTime: 11, text: "別の発言", speakerID: "UNKNOWN"),
        ]
        let aligned = TranscriptAligner.alignAndMerge(
            micSegments: [],
            systemSegments: original,
            diarizationSegments: [DiarizationSegment(speakerID: "S1", startTime: 0, endTime: 11)]
        )
        return (Meeting(title: "t", directoryName: "d", speakers: aligned.speakers, segments: aligned.segments), original)
    }

    @Test("A joined segment can be split back and its utterances given to other speakers")
    func splitsAndReassigns() throws {
        var (meeting, original) = makeCollapsedMeeting()
        #expect(meeting.segments.count == 2)
        #expect(TranscriptAligner.utterances(in: meeting.segments[1], original: original).isEmpty)

        TranscriptAligner.splitSegment(segmentID: meeting.segments[0].id, original: original, meeting: &meeting)
        #expect(meeting.segments.map(\.text) == ["開始します。", "資料は?", "OK", "別の発言"])
        #expect(meeting.segments.allSatisfy { $0.speakerID == "SPEAKER_01" })

        let added = TranscriptAligner.addSpeaker(to: &meeting)
        #expect(added.id == "SPEAKER_02")
        #expect(added.displayName == "Speaker 2")
        TranscriptAligner.assignSpeaker(segmentID: meeting.segments[1].id, to: added.id, meeting: &meeting)
        TranscriptAligner.assignSpeaker(segmentID: meeting.segments[2].id, to: "no-such-speaker", meeting: &meeting)
        #expect(meeting.segments.map(\.speakerID) == ["SPEAKER_01", "SPEAKER_02", "SPEAKER_01", "SPEAKER_01"])
        #expect(meeting.segments[1].originalSpeakerID == "SPEAKER_01")
    }

    @Test("A segment is not split when the saved utterances no longer match its text")
    func doesNotSplitMismatchedText() {
        var (meeting, original) = makeCollapsedMeeting()
        meeting.segments[0].text = "別の文字起こし"
        let before = meeting.segments
        TranscriptAligner.splitSegment(segmentID: before[0].id, original: original, meeting: &meeting)
        #expect(meeting.segments == before)
    }

    @Test("New speakers never reuse the number of a merged or renamed speaker")
    func newSpeakerNumberIsUnique() {
        var meeting = Meeting(
            title: "t", directoryName: "d",
            speakers: [
                SpeakerProfile(id: "self", displayName: "自分", isSelf: true),
                SpeakerProfile(id: "SPEAKER_01", displayName: "田中"),
                SpeakerProfile(id: "SPEAKER_02", displayName: "Speaker 2", mergedIntoID: "SPEAKER_01"),
                SpeakerProfile(id: "UNKNOWN", displayName: "Speaker 3"),
            ])
        #expect(TranscriptAligner.addSpeaker(to: &meeting).id == "SPEAKER_04")
        #expect(TranscriptAligner.addSpeaker(to: &meeting).id == "SPEAKER_05")
    }
}
