import FluidAudio
import Foundation

/// Runs NVIDIA Parakeet TDT v3 (0.6B, 25 European languages) locally on Apple Neural Engine via FluidAudio.
/// Uses disk-backed streaming for long recordings to keep memory footprint flat (~1.2MB audio buffer).
public final class ParakeetEngine: TranscriptionEngine, @unchecked Sendable {
    public let engineID = STTEngineType.parakeetTDTv3.rawValue

    private let modelsDirectory: URL
    private let vocabularyEntries: [VocabularyEntry]
    private var manager: AsrManager?

    public init(
        modelsDirectory: URL,
        vocabularyEntries: [VocabularyEntry] = []
    ) {
        self.modelsDirectory = modelsDirectory
        self.vocabularyEntries = vocabularyEntries
    }

    public func transcribe(
        audioURL: URL,
        track: AudioTrack,
        language: String?,
        progress: (@Sendable (Double, String) -> Void)?
    ) async throws -> [TranscriptSegment] {
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            throw TranscriptionError.audioFileMissing(audioURL)
        }

        progress?(0.1, "Parakeet TDT v3 モデルをロード中（CoreML / ANE）...")
        try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)

        let models = try await AsrModels.downloadAndLoad(
            to: modelsDirectory,
            version: .v3
        )
        let asr = AsrManager(config: .default, models: models)
        self.manager = asr

        progress?(0.4, "Parakeet TDT v3 で \(track == .microphone ? "マイク" : "システム")音声を文字起こし中...")
        var decoderState = TdtDecoderState.make()
        let result = try await asr.transcribe(audioURL, decoderState: &decoderState)

        let defaultSpeaker = track == .microphone ? SpeakerProfile.selfID : SpeakerProfile.unknownID
        var segments = Self.buildSegments(
            from: result.tokenTimings ?? [],
            fallbackText: result.text,
            fallbackDuration: result.duration,
            track: track,
            defaultSpeakerID: defaultSpeaker
        )

        if !vocabularyEntries.isEmpty {
            segments = VocabularyPostProcessor.apply(entries: vocabularyEntries, to: segments)
        }

        progress?(0.95, "Parakeet TDT v3 モデルをメモリから解放中...")
        await unloadModel()
        return segments
    }

    public func unloadModel() async {
        await manager?.cleanup()
        manager = nil
    }

    /// Groups token-level timings from Parakeet TDT into natural utterance segments
    /// by splitting on sentence-ending punctuation or pauses longer than `pauseThreshold`.
    public static func buildSegments(
        from timings: [TokenTiming],
        fallbackText: String,
        fallbackDuration: TimeInterval,
        track: AudioTrack,
        defaultSpeakerID: String,
        pauseThreshold: TimeInterval = 0.85,
        maxSegmentDuration: TimeInterval = 18.0
    ) -> [TranscriptSegment] {
        guard !timings.isEmpty else {
            let trimmed = fallbackText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return [] }
            return [
                TranscriptSegment(
                    track: track,
                    startTime: 0,
                    endTime: max(0, fallbackDuration),
                    text: trimmed,
                    speakerID: defaultSpeakerID
                )
            ]
        }

        var segments: [TranscriptSegment] = []
        var bufferText = ""
        var segStart = timings[0].startTime
        var segEnd = timings[0].endTime

        func flush() {
            let cleaned = bufferText
                .replacingOccurrences(of: "▁", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                segments.append(
                    TranscriptSegment(
                        track: track,
                        startTime: segStart,
                        endTime: max(segStart, segEnd),
                        text: cleaned,
                        speakerID: defaultSpeakerID
                    )
                )
            }
            bufferText = ""
        }

        for token in timings {
            if bufferText.isEmpty {
                segStart = token.startTime
            } else {
                let gap = token.startTime - segEnd
                let span = token.endTime - segStart
                if gap > pauseThreshold || span > maxSegmentDuration {
                    flush()
                    segStart = token.startTime
                }
            }

            bufferText.append(token.token)
            segEnd = max(segEnd, token.endTime)

            let trimmedToken = token.token.trimmingCharacters(in: .whitespaces)
            if let last = trimmedToken.last, ".?!。？！".contains(last) {
                flush()
            }
        }
        flush()

        return segments
    }
}

/// Normalizes known aliases / misrecognitions using user-defined custom vocabulary entries.
public enum VocabularyPostProcessor {
    public static func apply(entries: [VocabularyEntry], to segments: [TranscriptSegment]) -> [TranscriptSegment] {
        let activeEntries = entries.filter {
            !$0.term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.aliases.isEmpty
        }
        guard !activeEntries.isEmpty else { return segments }

        return segments.map { seg in
            var copy = seg
            var text = seg.text
            for entry in activeEntries {
                let replacement = entry.term.trimmingCharacters(in: .whitespacesAndNewlines)
                for alias in entry.aliases {
                    let cleanAlias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleanAlias.isEmpty, cleanAlias != replacement else { continue }
                    text = text.replacingOccurrences(
                        of: cleanAlias,
                        with: replacement,
                        options: [.caseInsensitive]
                    )
                }
            }
            copy.text = text
            return copy
        }
    }
}
