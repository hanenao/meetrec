import Foundation
import WhisperKit

/// Runs Whisper large-v3-turbo locally on Apple Silicon CoreML via WhisperKit.
public final class WhisperKitEngine: TranscriptionEngine, @unchecked Sendable {
    public let engineID = STTEngineType.whisperLargeV3Turbo.rawValue

    private let modelVariant: String
    private let modelsDirectory: URL
    private var pipe: WhisperKit?

    public init(
        modelVariant: String = "openai_whisper-large-v3_turbo",
        modelsDirectory: URL
    ) {
        self.modelVariant = modelVariant
        self.modelsDirectory = modelsDirectory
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

        progress?(0.1, "Whisper large-v3-turbo モデルをロード中（CoreML）...")
        try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)

        let config = WhisperKitConfig(
            model: modelVariant,
            downloadBase: modelsDirectory,
            verbose: false,
            logLevel: .error,
            prewarm: false,
            load: true,
            download: true
        )

        let whisper = try await WhisperKit(config)
        self.pipe = whisper

        progress?(0.4, "Whisper large-v3-turbo で \(track == .microphone ? "マイク" : "システム")音声を文字起こし中...")
        let options = DecodingOptions(
            task: .transcribe,
            language: language,
            temperature: 0.0,
            usePrefillPrompt: true,
            skipSpecialTokens: true,
            withoutTimestamps: false,
            wordTimestamps: false
        )

        let results = try await whisper.transcribe(audioPath: audioURL.path, decodeOptions: options)
        let defaultSpeaker = track == .microphone ? SpeakerProfile.selfID : SpeakerProfile.unknownID

        var segments: [TranscriptSegment] = []
        for result in results {
            for seg in result.segments {
                let text = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                segments.append(
                    TranscriptSegment(
                        track: track,
                        startTime: TimeInterval(seg.start),
                        endTime: TimeInterval(seg.end),
                        text: text,
                        speakerID: defaultSpeaker
                    )
                )
            }
        }

        progress?(0.95, "Whisper モデルをメモリから解放中...")
        await unloadModel()
        return segments
    }

    public func unloadModel() async {
        if let pipe {
            await pipe.unloadModels()
        }
        pipe = nil
    }
}
