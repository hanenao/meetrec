import FluidAudio
import Foundation

/// Runs local CoreML speaker diarization (pyannote community-1 + WeSpeaker + VBx) via FluidAudio.
/// Designed to be loaded only during Phase 2 of the post-recording pipeline and unloaded immediately after.
public final class FluidAudioDiarizer: DiarizationEngine, @unchecked Sendable {
    private let modelsDirectory: URL
    private var manager: OfflineDiarizerManager?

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

        progress?(0.1, "話者分離モデル（Pyannote + WeSpeaker）をロード中...")
        let diarizer = OfflineDiarizerManager()
        self.manager = diarizer

        try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        try await diarizer.prepareModels(directory: modelsDirectory)

        progress?(0.4, "システム音声を話者分離中（CoreML / ANE）...")
        let result = try await diarizer.process(audioURL)

        progress?(0.95, "話者区間を整理中...")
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
