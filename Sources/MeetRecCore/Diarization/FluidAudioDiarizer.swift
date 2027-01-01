import FluidAudio
import Foundation

/// Runs local CoreML speaker diarization (pyannote community-1 + WeSpeaker + VBx) via FluidAudio.
/// Designed to be loaded only during Phase 2 of the post-recording pipeline and unloaded immediately after.
public final class FluidAudioDiarizer: DiarizationEngine, @unchecked Sendable {
    private let modelsDirectory: URL
    private var manager: OfflineDiarizerManager?

    /// FluidAudio's defaults fold speakers who only take short turns into someone else: a 4-person exchange of
    /// 1-2 s turns came out as one or two speakers. These values keep such turns; conversations with long turns
    /// and single-speaker audio gave the same result as the defaults, at about twice the (short) run time.
    static let config: OfflineDiarizerConfig = {
        var config = OfflineDiarizerConfig()
        config.segmentation.stepRatio = 0.1
        config.embedding.minActiveRatio = 0.05
        config.embedding.minSegmentDurationSeconds = 0.3
        config.zeroVoteReembed.enabled = true
        config.clustering.warmStartFa = 0.2
        return config
    }()

    public init(modelsDirectory: URL) {
        self.modelsDirectory = modelsDirectory
    }

    public func diarize(
        audioURL: URL,
        progress: (@Sendable (Double, String) -> Void)?
    ) async throws -> [DiarizationSegment] {
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            return []
        }

        progress?(0.1, "話者を判別するモデルを読み込んでいます...")
        let diarizer = OfflineDiarizerManager(config: Self.config)
        self.manager = diarizer

        try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        try await diarizer.prepareModels(directory: modelsDirectory)

        progress?(0.4, "相手の声を人ごとに分けています...")
        let result = try await diarizer.process(audioURL)

        progress?(0.95, "発言の区切りを整えています...")
        let mapped = result.segments.map { seg in
            DiarizationSegment(
                speakerID: seg.speakerId,
                startTime: TimeInterval(seg.startTimeSeconds),
                endTime: TimeInterval(seg.endTimeSeconds),
                embedding: seg.embedding
            )
        }

        await unloadModel()
        return mapped
    }

    public func unloadModel() async {
        manager = nil
    }
}
