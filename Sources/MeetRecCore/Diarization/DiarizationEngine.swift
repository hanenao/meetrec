import Foundation

public struct DiarizationSegment: Codable, Sendable, Equatable {
    public let speakerID: String
    public let startTime: TimeInterval
    public let endTime: TimeInterval
    public let embedding: [Float]?

    public init(
        speakerID: String,
        startTime: TimeInterval,
        endTime: TimeInterval,
        embedding: [Float]? = nil
    ) {
        self.speakerID = speakerID
        self.startTime = max(0, startTime)
        self.endTime = max(self.startTime, endTime)
        self.embedding = embedding
    }
}

public protocol DiarizationEngine: Sendable {
    func diarize(
        audioURL: URL,
        progress: (@Sendable (Double, String) -> Void)?
    ) async throws -> [DiarizationSegment]
    func unloadModel() async
}
