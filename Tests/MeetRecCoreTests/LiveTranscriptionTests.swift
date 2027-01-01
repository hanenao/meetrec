import Foundation
@testable import MeetRecCore
import os
import Testing

@Suite("Live Transcription Tests")
struct LiveTranscriptionTests {
    private final class Recorder: Sendable {
        let lines = OSAllocatedUnfairLock(initialState: [LiveTranscriptLine]())
        let errors = OSAllocatedUnfairLock(initialState: [LiveTranscriptionError]())
    }

    /// Runs a shell script in place of `speech`.
    private func makeStream(_ script: String, _ recorder: Recorder) -> LiveTranscriptionStream {
        LiveTranscriptionStream(
            track: .system,
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", script],
            environment: [:],
            onLine: { line in recorder.lines.withLock { $0.append(line) } },
            onFailure: { error in recorder.errors.withLock { $0.append(error) } }
        )
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(condition())
    }

    private static let started = #"{"type":"input_audio_buffer.speech_started","audio_start_ms":8756,"item_id":"a"}"#
    private static let completed =
        #"{"type":"conversation.item.input_audio_transcription.completed","item_id":"a","transcript":" 完了しました。 "}"#

    @Test("Parser combines the start time and the text of an utterance")
    func parsesEvents() {
        var parser = LiveEventParser(track: .microphone)
        #expect(parser.consume(Data(Self.started.utf8)) == nil)
        #expect(parser.consume(Data("not json".utf8)) == nil)
        #expect(parser.consume(Data(#"{"type":"input_audio_buffer.committed","item_id":"a"}"#.utf8)) == nil)
        let line = parser.consume(Data(Self.completed.utf8))
        #expect(line == LiveTranscriptLine(id: "microphone-a", track: .microphone, startTime: 8.756, text: "完了しました。"))

        let empty = #"{"type":"conversation.item.input_audio_transcription.completed","item_id":"b","transcript":" "}"#
        #expect(parser.consume(Data(empty.utf8)) == nil)
    }

    @Test("Audio is delivered as 16-bit PCM and output split across reads is reassembled")
    func streamsAudioAndLines() async throws {
        let recorder = Recorder()
        let half = Self.completed.count / 2
        let first = Self.completed.prefix(half), second = Self.completed.dropFirst(half)
        // Reads exactly the 8 bytes fed below before answering, and reports them as hex on stderr when it exits.
        let stream = makeStream(
            """
            bytes=$(head -c 8 | od -An -tx1 | tr -d ' \\n')
            printf '%s\\n%s' '\(Self.started)' '\(first)'; sleep 0.2; printf '%s\\n' '\(second)'
            echo "Loaded model" >&2; echo "speech: $bytes" >&2; exit 3
            """,
            recorder
        )
        try stream.start()
        stream.feed([0, 1])
        stream.feed([-1, 2])  // Out-of-range samples are clamped.

        try await wait { !recorder.errors.withLock { $0.isEmpty } }
        #expect(recorder.lines.withLock { $0.map(\.text) } == ["完了しました。"])
        #expect(recorder.errors.withLock { $0 } == [.processExited(code: 3, detail: "speech: 0000ff7f0180ff7f")])
        stream.feed([0])  // Harmless after the process is gone.
    }

    @Test("Output that arrives after the process exits is read before the failure is reported")
    func readsOutputAfterExit() async throws {
        let recorder = Recorder()
        // The background child keeps both pipes open and writes to them once the shell itself is gone.
        let stream = makeStream(
            """
            (sleep 0.3; printf '%s\\n' '\(Self.completed)'; echo "speech: late" >&2) &
            exit 3
            """,
            recorder
        )
        try stream.start()

        try await wait { !recorder.errors.withLock { $0.isEmpty } }
        #expect(recorder.lines.withLock { $0.map(\.text) } == ["完了しました。"])
        #expect(recorder.errors.withLock { $0 } == [.processExited(code: 3, detail: "speech: late")])
    }

    @Test("A failure is reported even if something else keeps the output open")
    func reportsExitWhileOutputStaysOpen() async throws {
        let recorder = Recorder()
        let stream = makeStream("echo 'speech: broken' >&2; sleep 8 & exit 3", recorder)
        let clock = ContinuousClock()
        let started = clock.now
        try stream.start()

        try await wait { !recorder.errors.withLock { $0.isEmpty } }
        #expect(clock.now - started < .seconds(6))
        #expect(recorder.errors.withLock { $0 } == [.processExited(code: 3, detail: "speech: broken")])
    }

    @Test("A process that cannot keep up is stopped without blocking the caller")
    func stopsWhenTooSlow() async throws {
        let recorder = Recorder()
        let stream = makeStream("exec sleep 60", recorder)
        try stream.start()
        let second = [Float](repeating: 0, count: 16_000)
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for _ in 0..<70 { stream.feed(second) }
        }
        #expect(elapsed < .seconds(5))
        try await wait { !recorder.errors.withLock { $0.isEmpty } }
        #expect(recorder.errors.withLock { $0 } == [.tooSlow])
    }

    @Test("Stopping on purpose is not reported as a failure")
    func stopIsSilent() async throws {
        let recorder = Recorder()
        let stream = makeStream("cat >/dev/null", recorder)
        try stream.start()
        stream.feed([0, 0])
        stream.stop()
        try await Task.sleep(for: .milliseconds(300))
        #expect(recorder.errors.withLock { $0 }.isEmpty)
    }

    @Test("Missing models are reported instead of being downloaded during the meeting")
    func reportsMissingModels() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetrec-live-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = ModelManager(store: try MeetingStore(rootDirectory: root))

        do {
            _ = try LiveTranscriptionSession(settings: AppSettings(), modelManager: manager, onLine: { _ in }, onFailure: { _ in })
            Issue.record("expected notInstalled")
        } catch let error as LiveTranscriptionError {
            guard case .notInstalled(let names) = error else {
                Issue.record("unexpected \(error)")
                return
            }
            #expect(names.contains(ModelCatalog.haasJaV15.name))
            #expect(names.contains(ModelCatalog.sileroVAD.name))
        }
    }

    @Test("Live transcription is off by default, also for settings saved by older versions")
    func offByDefault() throws {
        #expect(AppSettings().enableLiveTranscription == false)
        #expect(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).enableLiveTranscription == false)
        let on = try JSONEncoder().encode(AppSettings(enableLiveTranscription: true))
        #expect(try JSONDecoder().decode(AppSettings.self, from: on).enableLiveTranscription)
    }

    @Test("CLI arguments limit CPU threads, pass keywords and read from stdin")
    func arguments() {
        var settings = AppSettings()
        settings.vocabularyEntries = [VocabularyEntry(term: "MeetRec", reading: "ミートレック")]
        let args = LiveTranscriptionSession.arguments(settings: settings)
        #expect(args.contains("--threads"))
        #expect(args.contains { $0.contains("MeetRec=ミートレック") })
        #expect(args.last == "-")
    }
}
