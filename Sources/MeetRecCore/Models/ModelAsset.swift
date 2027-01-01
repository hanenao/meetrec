import Foundation

public enum SystemMemoryAdvisor {
    public static var physicalMemoryBytes: UInt64 {
        ProcessInfo.processInfo.physicalMemory
    }

    public static var physicalMemoryGB: Int {
        Int((Double(physicalMemoryBytes) / 1_073_741_824.0).rounded())
    }
}

public enum ModelKind: String, Codable, Sendable {
    case speechCLI
    case sttSpeechCpp
    case sttParakeetFluidAudio
    case sttWhisperKit
    case diarizationFluidAudio
}

public struct ModelAsset: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let name: String
    public let description: String
    public let kind: ModelKind
    public let modelIdentifier: String
    public let estimatedBytes: Int64

    public init(
        id: String,
        name: String,
        description: String,
        kind: ModelKind,
        modelIdentifier: String,
        estimatedBytes: Int64
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.kind = kind
        self.modelIdentifier = modelIdentifier
        self.estimatedBytes = estimatedBytes
    }
}

public enum ModelInstallState: Sendable, Equatable {
    case notInstalled
    case downloading(progress: Double, message: String)
    case installed(diskBytes: Int64)
    case failed(String)
}
