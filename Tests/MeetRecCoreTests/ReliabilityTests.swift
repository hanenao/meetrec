import Foundation
@testable import MeetRecCore
import Testing

private final class MockSession: HTTPSessionProtocol, @unchecked Sendable {
    let status: Int
    let onRequest: @Sendable () throws -> Void

    init(status: Int = 200, onRequest: @escaping @Sendable () throws -> Void = {}) {
        self.status = status
        self.onRequest = onRequest
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try onRequest()
        let body = #"{"choices":[{"message":{"content":"議事録"}}]}"#
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }
}

@Suite("Reliability Tests")
struct ReliabilityTests {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("meetrec-reliability-\(UUID().uuidString)", isDirectory: true)

    private func makeTranscribedMeeting(in store: MeetingStore) throws -> Meeting {
        let meeting = try store.createNewMeeting(title: "元の題名", sttEngineID: "x", selfDisplayName: "自分")
        let system = [
            TranscriptSegment(track: .system, startTime: 0, endTime: 5, text: "一人目", speakerID: "UNKNOWN"),
            TranscriptSegment(track: .system, startTime: 10, endTime: 15, text: "二人目", speakerID: "UNKNOWN"),
        ]
        let diarization = [
            DiarizationSegment(speakerID: "S0", startTime: 0, endTime: 5),
            DiarizationSegment(speakerID: "S1", startTime: 10, endTime: 15),
        ]
        try store.saveIntermediate(system, filename: "system_segments.json", for: meeting)
        try store.saveIntermediate(diarization, filename: "diarization_segments.json", for: meeting)
        let aligned = TranscriptAligner.alignAndMerge(micSegments: [], systemSegments: system, diarizationSegments: diarization)
        return try store.update(meeting) {
            $0.segments = aligned.segments
            $0.speakers = aligned.speakers
            $0.status = .completed
        }
    }

    private var llmSettings: AppSettings {
        AppSettings(selectedLLMProfileID: LLMProfile.defaultPresets[0].id)  // Ollama preset: no API key needed
    }

    private func makePipeline(_ store: MeetingStore, _ session: MockSession) -> MeetingPipeline {
        MeetingPipeline(
            store: store,
            modelManager: ModelManager(store: store),
            llmClient: OpenAICompatibleClient(session: session)
        )
    }

    @Test("Edits made while the pipeline runs are kept")
    func keepsConcurrentEdits() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try MeetingStore(rootDirectory: root)
        let meeting = try makeTranscribedMeeting(in: store)
        let pipeline = makePipeline(
            store,
            MockSession {
                try store.update(meeting) {
                    $0.title = "新しい題名"
                    TranscriptAligner.renameSpeaker(speakerID: "SPEAKER_01", newName: "田中", meeting: &$0)
                }
            })

        let result = try await pipeline.process(meeting: meeting, settings: llmSettings, startStage: .summarizeOnly) { _, _ in }

        let stored = try #require(store.reload(meeting))
        for value in [result, stored] {
            #expect(value.title == "新しい題名")
            #expect(value.displayName(for: "SPEAKER_01") == "田中")
            #expect(value.summaryMarkdown == "議事録")
            #expect(value.status == .completed)
        }
    }

    @Test("A meeting deleted while processing is not recreated", arguments: [200, 500])
    func doesNotReviveDeletedMeeting(httpStatus: Int) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try MeetingStore(rootDirectory: root)
        let meeting = try makeTranscribedMeeting(in: store)
        let pipeline = makePipeline(
            store,
            MockSession(status: httpStatus) {
                try FileManager.default.removeItem(at: store.directoryURL(for: meeting))
            })

        await #expect(throws: MeetingStoreError.meetingNotFound) {
            try await pipeline.process(meeting: meeting, settings: llmSettings, startStage: .summarizeOnly) { _, _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: store.directoryURL(for: meeting).path))
    }

    @Test("A failed summary is retried from the summary stage and keeps speaker names")
    func retriesFromFailedStage() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try MeetingStore(rootDirectory: root)
        var meeting = try makeTranscribedMeeting(in: store)
        meeting = try store.update(meeting) {
            TranscriptAligner.renameSpeaker(speakerID: "SPEAKER_01", newName: "田中", meeting: &$0)
        }

        await #expect(throws: LLMClientError.self) {
            try await makePipeline(store, MockSession(status: 401))
                .process(meeting: meeting, settings: llmSettings, startStage: .summarizeOnly) { _, _ in }
        }
        let failed = try #require(store.reload(meeting))
        #expect(failed.status == .failed)
        #expect(failed.retryStage == .summarizeOnly)

        let retried = try await makePipeline(store, MockSession())
            .process(meeting: failed, settings: llmSettings, startStage: failed.retryStage) { _, _ in }
        #expect(retried.status == .completed)
        #expect(retried.failedStage == nil)
        #expect(retried.displayName(for: "SPEAKER_01") == "田中")
    }

    @Test("Re-aligning after the audio was deleted keeps the saved diarization")
    func keepsDiarizationWithoutAudio() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try MeetingStore(rootDirectory: root)
        var meeting = try makeTranscribedMeeting(in: store)
        try store.deleteAudioFiles(for: &meeting)

        let result = try await makePipeline(store, MockSession())
            .process(meeting: meeting, settings: AppSettings(), startStage: .fromDiarization) { _, _ in }
        #expect(result.speakers.map(\.id) == ["self", "SPEAKER_01", "SPEAKER_02"])
    }

    @Test("Transcribing without any audio fails and leaves the transcript untouched")
    func missingAudioKeepsTranscript() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try MeetingStore(rootDirectory: root)
        let meeting = try makeTranscribedMeeting(in: store)

        await #expect(throws: PipelineError.audioMissing) {
            try await makePipeline(store, MockSession())
                .process(meeting: meeting, settings: AppSettings(), startStage: .fromSTT) { _, _ in }
        }
        #expect(store.reload(meeting)?.segments == meeting.segments)
    }

    @Test("Haas transcription works with registered vocabulary and applies its aliases")
    func transcribesWithVocabulary() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try MeetingStore(rootDirectory: root)
        // Stands in for `speech`, which rejects --timestamps together with --keywords.
        let script = root.appendingPathComponent("speech")
        try """
        #!/bin/sh
        case "$*" in *--keywords*) echo "speech: invalid_argument (timestamps)" >&2; exit 1;; esac
        case "$*" in *--timestamps*) ;; *) exit 2;; esac
        echo '{"text":"x","segments":[{"start":1.5,"end":3,"text":"ミートレックの監視"}]}'
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        var meeting = try store.createNewMeeting(title: "t", sttEngineID: "x", selfDisplayName: "自分")
        try Data("wav".utf8).write(to: store.micAudioURL(for: meeting))
        meeting = try store.update(meeting) { $0.hasMicAudio = true }
        var settings = AppSettings(speechBinaryPathOverride: script.path)
        settings.vocabularyEntries = [VocabularyEntry(term: "MeetRec", reading: "ミートレック", aliases: ["ミートレック"])]

        let result = try await makePipeline(store, MockSession())
            .process(meeting: meeting, settings: settings, startStage: .fromSTT) { _, _ in }
        #expect(result.segments.map(\.text) == ["MeetRecの監視"])
        #expect(result.segments.first?.startTime == 1.5)
    }

    @Test("Meetings saved before failedStage existed still load")
    func decodesMeetingWithoutFailedStage() throws {
        let data = try JSONEncoder().encode(Meeting(title: "旧", status: .failed, directoryName: "d"))
        #expect(!String(decoding: data, as: UTF8.self).contains("failedStage"))
        #expect(try JSONDecoder().decode(Meeting.self, from: data).retryStage == .fromSTT)
    }

    @Test("Daily note holds one section per meeting and respects user edits")
    func dailyNoteUpsert() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var meeting = Meeting(title: "定例", directoryName: "d")
        func export() throws -> String {
            let result = try AutoExporter.export(meeting: meeting, directoryPath: root.path, mode: .dailyNoteAppend)
            return try String(contentsOf: result.destinationURL, encoding: .utf8)
        }
        func sections(_ note: String) -> Int { note.components(separatedBy: "\n## ").count - 1 }

        let first = try export()
        let url = root.appendingPathComponent(AutoExporter.formatDailyNoteFilename(date: meeting.createdAt, format: ""))
        try ("自分のメモ\n\n" + first + "\n後ろのメモ\n").write(to: url, atomically: true, encoding: .utf8)

        meeting.summaryMarkdown = "- [ ] 監視の設定"
        let second = try export()
        #expect(sections(second) == 1)
        #expect(second.contains("監視の設定"))
        #expect(second.hasPrefix("自分のメモ"))
        #expect(second.hasSuffix("後ろのメモ\n"))
        #expect(try export() == second)

        // The user ticks a checkbox: that section must survive the next export.
        try second.replacingOccurrences(of: "- [ ]", with: "- [x]").write(to: url, atomically: true, encoding: .utf8)
        let third = try export()
        #expect(third.contains("- [x] 監視の設定"))
        #expect(sections(third) == 2)
        #expect(sections(try export()) == 2)
    }

    @Test("A daily note that is not UTF-8 is never overwritten")
    func unreadableDailyNoteIsPreserved() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let meeting = Meeting(title: "定例", directoryName: "d")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let name = AutoExporter.formatDailyNoteFilename(date: meeting.createdAt, format: "")
        let original = try #require("大切な既存ノート".data(using: .shiftJIS))
        try original.write(to: root.appendingPathComponent(name))

        #expect(throws: AutoExportError.unreadableDailyNote(name)) {
            try AutoExporter.export(meeting: meeting, directoryPath: root.path, mode: .dailyNoteAppend)
        }
        #expect(try Data(contentsOf: root.appendingPathComponent(name)) == original)
    }

    @Test("A CLI that exits without reading stdin reports its exit code instead of killing the app")
    func cliEarlyExitDoesNotRaiseSIGPIPE() async throws {
        let output = try await AntCLIClient.runCLI(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "echo 'not logged in' >&2; exit 4"],
            stdinData: Data(count: 1_000_000),
            timeoutSeconds: 15
        )
        #expect(output.exitCode == 4)
        #expect(output.stderr.contains("not logged in"))
    }

    @Test("A large stdin payload reaches the CLI completely")
    func cliReceivesLargeStdin() async throws {
        let output = try await AntCLIClient.runCLI(
            executableURL: URL(fileURLWithPath: "/usr/bin/wc"),
            arguments: ["-c"],
            stdinData: Data(count: 1_000_000),
            timeoutSeconds: 15
        )
        #expect(output.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "1000000")
    }

    @Test("Everything a subprocess writes is returned, also what arrives after it exits")
    func subprocessOutputIsComplete() async throws {
        let shell = URL(fileURLWithPath: "/bin/sh")
        let arguments = ["-c", "head -c 300000 /dev/zero | tr '\\0' a; (sleep 0.2; printf end; printf late >&2) & exit 3"]
        let expected = String(repeating: "a", count: 300_000) + "end"

        let speech = try await SpeechCppEngine.runProcess(executableURL: shell, arguments: arguments)
        #expect(speech.exitCode == 3)
        #expect(speech.stdout == expected)
        #expect(speech.stderr == "late")

        let ant = try await AntCLIClient.runCLI(
            executableURL: shell, arguments: arguments, stdinData: nil, timeoutSeconds: 15)
        #expect(ant.exitCode == 3)
        #expect(ant.stdout == expected)
        #expect(ant.stderr == "late")
    }

    @Test("A subprocess that cannot be launched throws")
    func subprocessLaunchFailureThrows() async {
        let missing = URL(fileURLWithPath: "/nonexistent/tool")
        await #expect(throws: (any Error).self) {
            try await SpeechCppEngine.runProcess(executableURL: missing, arguments: [])
        }
        await #expect(throws: (any Error).self) {
            try await AntCLIClient.runCLI(executableURL: missing, arguments: [], stdinData: nil, timeoutSeconds: 15)
        }
    }

    @Test("TrackHealth reports start failures, silence and stalls")
    func trackHealth() {
        var mic = TrackHealth()
        mic.observe(samples: [0, 0, 0], elapsed: 9)
        #expect(mic.issue(for: .microphone, elapsed: 9) == nil)
        mic.observe(samples: [0, 0, 0], elapsed: 11)
        #expect(mic.issue(for: .microphone, elapsed: 11) == .noSignal(.microphone))
        mic.observe(samples: [0, 0.01], elapsed: 12)
        #expect(mic.issue(for: .microphone, elapsed: 12) == nil)
        #expect(mic.issue(for: .microphone, elapsed: 20) == .stalled(.microphone))

        var system = TrackHealth()
        #expect(system.issue(for: .system, elapsed: 29) == nil)
        #expect(system.issue(for: .system, elapsed: 31) == .noSignal(.system))
        system.observe(samples: [0.2], elapsed: 32)
        #expect(system.issue(for: .system, elapsed: 600) == nil)

        #expect(TrackHealth(startFailure: "理由").issue(for: .system, elapsed: 0) == .trackFailedToStart(.system, detail: "理由"))
    }
}
