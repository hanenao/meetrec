import Foundation

public enum ModelCatalog {
    public static let speechCLI = ModelAsset(
        id: "speech-cpp-cli",
        name: "日本語の文字起こしに使うプログラム",
        description: "speech.cpp。日本語のモデルを動かすために必要です。",
        kind: .speechCLI,
        modelIdentifier: "speech",
        estimatedBytes: 18 * 1024 * 1024
    )

    public static let haasJaV15 = ModelAsset(
        id: "haas-ja-v1.5",
        name: "日本語の文字起こし",
        description: "Haas-ja-v1.5。日本語の会議向けです。録音中の速報にも使います。",
        kind: .sttSpeechCpp,
        modelIdentifier: "haas-ja-v1.5",
        estimatedBytes: 680 * 1024 * 1024
    )

    public static let sileroVAD = ModelAsset(
        id: "silero-vad",
        name: "声のある部分の検出",
        description: "Silero VAD。日本語の文字起こしで、無音の部分を飛ばすために必要です。",
        kind: .sttSpeechCpp,
        modelIdentifier: "silero-vad",
        estimatedBytes: 3 * 1024 * 1024
    )

    public static let parakeetTDTv3 = ModelAsset(
        id: "parakeet-tdt-v3",
        name: "英語・欧州の言語の文字起こし",
        description: "Parakeet TDT v3。英語など 25 言語に対応し、処理が速いモデルです。",
        kind: .sttParakeetFluidAudio,
        modelIdentifier: "parakeet-tdt-0.6b-v3-coreml",
        estimatedBytes: 650 * 1024 * 1024
    )

    public static let whisperLargeV3Turbo = ModelAsset(
        id: "whisper-large-v3-turbo",
        name: "多言語の文字起こし",
        description: "Whisper large-v3-turbo。複数の言語が混ざる会議向けです。",
        kind: .sttWhisperKit,
        modelIdentifier: "openai_whisper-large-v3_turbo",
        estimatedBytes: 1_600 * 1024 * 1024
    )

    public static let fluidAudioDiarization = ModelAsset(
        id: "fluidaudio-diarization",
        name: "話者の判別",
        description: "Pyannote と WeSpeaker。相手側の声を人ごとに分けます。",
        kind: .diarizationFluidAudio,
        modelIdentifier: "speaker-diarization-coreml",
        estimatedBytes: 60 * 1024 * 1024
    )

    public static let allAssets: [ModelAsset] = [
        speechCLI,
        haasJaV15,
        sileroVAD,
        fluidAudioDiarization,
        parakeetTDTv3,
        whisperLargeV3Turbo,
    ]

    /// Everything the current settings need to turn a recording into a transcript.
    public static func requiredAssets(for settings: AppSettings) -> [ModelAsset] {
        var required: [ModelAsset]
        switch settings.selectedSTTEngine {
        case .haasJaV15: required = [speechCLI, haasJaV15, sileroVAD]
        case .parakeetTDTv3: required = [parakeetTDTv3]
        case .whisperLargeV3Turbo: required = [whisperLargeV3Turbo]
        }
        if settings.enableDiarization { required.append(fluidAudioDiarization) }
        if settings.enableLiveTranscription { required += LiveTranscriptionSession.requiredAssets }
        return allAssets.filter(required.contains)
    }
}
