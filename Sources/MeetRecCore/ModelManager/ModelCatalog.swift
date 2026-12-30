import Foundation

public enum ModelCatalog {
    public static let speechCLI = ModelAsset(
        id: "speech-cpp-cli",
        name: "speech.cpp ランタイム",
        description: "Haas-ja-v1.5 や Silero VAD を Apple Silicon Metal で高速実行するネイティブバイナリ",
        kind: .speechCLI,
        modelIdentifier: "speech",
        estimatedBytes: 18 * 1024 * 1024,
        recommendedForLightweight: true
    )

    public static let haasJaV15 = ModelAsset(
        id: "haas-ja-v1.5",
        name: "Haas-ja-v1.5 (Q8_0 / 日本語)",
        description: "日本語特化の高精度文字起こしモデル（句読点・逐語/意図表記対応、約 680MB）",
        kind: .sttSpeechCpp,
        modelIdentifier: "haas-ja-v1.5",
        estimatedBytes: 680 * 1024 * 1024,
        recommendedForLightweight: true
    )

    public static let sileroVAD = ModelAsset(
        id: "silero-vad",
        name: "Silero VAD（音声区間検出）",
        description: "長時間会議の無音区間スキップ・精度安定化に必須の軽量モデル（約 3MB）",
        kind: .sttSpeechCpp,
        modelIdentifier: "silero-vad",
        estimatedBytes: 3 * 1024 * 1024,
        recommendedForLightweight: true
    )

    public static let parakeetTDTv3 = ModelAsset(
        id: "parakeet-tdt-v3",
        name: "Parakeet TDT v3 (CoreML / 英語・欧州25言語)",
        description: "NVIDIA Parakeet TDT 0.6B v3。Apple Neural Engine で超高速動作（FluidAudio、約 650MB）",
        kind: .sttParakeetFluidAudio,
        modelIdentifier: "parakeet-tdt-0.6b-v3-coreml",
        estimatedBytes: 650 * 1024 * 1024,
        recommendedForLightweight: false
    )

    public static let whisperLargeV3Turbo = ModelAsset(
        id: "whisper-large-v3-turbo",
        name: "Whisper large-v3-turbo (CoreML / 多言語)",
        description: "英語・多言語会議向け高速 CoreML モデル（WhisperKit、約 1.6GB）",
        kind: .sttWhisperKit,
        modelIdentifier: "openai_whisper-large-v3_turbo",
        estimatedBytes: 1_600 * 1024 * 1024,
        recommendedForLightweight: false
    )

    public static let fluidAudioDiarization = ModelAsset(
        id: "fluidaudio-diarization",
        name: "Pyannote + WeSpeaker 話者分離 (CoreML)",
        description: "システム音声の話者分離（FluidAudio / Apple Neural Engine 最適化、約 60MB）",
        kind: .diarizationFluidAudio,
        modelIdentifier: "speaker-diarization-coreml",
        estimatedBytes: 60 * 1024 * 1024,
        recommendedForLightweight: true
    )

    public static let allAssets: [ModelAsset] = [
        speechCLI,
        haasJaV15,
        sileroVAD,
        fluidAudioDiarization,
        parakeetTDTv3,
        whisperLargeV3Turbo,
    ]

    public static func recommendedAssets(for preset: MemoryPreset) -> [ModelAsset] {
        switch preset {
        case .lightweight8GB:
            return [speechCLI, haasJaV15, sileroVAD, fluidAudioDiarization]
        case .standard16GBPlus:
            return [speechCLI, haasJaV15, sileroVAD, fluidAudioDiarization]
        }
    }
}
