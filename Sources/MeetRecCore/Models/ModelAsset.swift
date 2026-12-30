import Foundation

public enum MemoryPreset: String, Codable, Sendable {
    case lightweight8GB
    case standard16GBPlus

    public var title: String {
        switch self {
        case .lightweight8GB:
            return "省メモリ構成（8GB Mac 向け）"
        case .standard16GBPlus:
            return "標準・高精度構成（16GB+ Mac 向け）"
        }
    }

    public var recommendationSummary: String {
        switch self {
        case .lightweight8GB:
            return "STT（Haas-ja-v1.5 Q8_0: 約 0.68GB）＋話者分離（CoreML）を逐次ロード＆解放で実行し、議事録整形には外部 LLM API（BYOK）またはプロンプトコピーを推奨します。"
        case .standard16GBPlus:
            return "Haas-ja-v1.5 / Whisper large-v3-turbo、話者分離、Ollama / LM Studio のローカル LLM まで快適に動作します。"
        }
    }
}

public enum SystemMemoryAdvisor {
    public static var physicalMemoryBytes: UInt64 {
        ProcessInfo.processInfo.physicalMemory
    }

    public static var physicalMemoryGB: Int {
        Int((Double(physicalMemoryBytes) / 1_073_741_824.0).rounded())
    }

    public static func recommendedPreset(forBytes bytes: UInt64 = ProcessInfo.processInfo.physicalMemory) -> MemoryPreset {
        let twelveGB: UInt64 = 12 * 1_073_741_824
        return bytes < twelveGB ? .lightweight8GB : .standard16GBPlus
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
    public let recommendedForLightweight: Bool

    public init(
        id: String,
        name: String,
        description: String,
        kind: ModelKind,
        modelIdentifier: String,
        estimatedBytes: Int64,
        recommendedForLightweight: Bool
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.kind = kind
        self.modelIdentifier = modelIdentifier
        self.estimatedBytes = estimatedBytes
        self.recommendedForLightweight = recommendedForLightweight
    }
}

public enum ModelInstallState: Sendable, Equatable {
    case notInstalled
    case downloading(progress: Double, message: String)
    case installed(diskBytes: Int64)
    case failed(String)
}
