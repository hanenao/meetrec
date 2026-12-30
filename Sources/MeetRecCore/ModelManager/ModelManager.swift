import FluidAudio
import Foundation
import WhisperKit

public enum ModelManagerError: Error, LocalizedError {
    case installFailed(String)
    case missingSpeechCLI

    public var errorDescription: String? {
        switch self {
        case .installFailed(let message):
            return "モデルのインストールに失敗しました: \(message)"
        case .missingSpeechCLI:
            return "先に「speech.cpp ランタイム」をインストールしてください。"
        }
    }
}

/// Manages local AI runtimes & models (Hugging Face download, disk usage calculation, and one-click deletion).
public final class ModelManager: Sendable {
    public let store: MeetingStore

    public var speechModelsDirectory: URL {
        store.modelsDirectory.appendingPathComponent("speech-cpp", isDirectory: true)
    }

    public var parakeetModelsDirectory: URL {
        store.modelsDirectory.appendingPathComponent("parakeet-tdt-v3", isDirectory: true)
    }

    public var whisperModelsDirectory: URL {
        store.modelsDirectory.appendingPathComponent("whisperkit", isDirectory: true)
    }

    public var fluidAudioModelsDirectory: URL {
        store.modelsDirectory.appendingPathComponent("fluidaudio", isDirectory: true)
    }

    public init(store: MeetingStore) {
        self.store = store
    }

    public func storageDirectory(for asset: ModelAsset) -> URL {
        switch asset.kind {
        case .speechCLI:
            return store.binDirectory
        case .sttSpeechCpp:
            return speechModelsDirectory
        case .sttParakeetFluidAudio:
            return parakeetModelsDirectory
        case .sttWhisperKit:
            return whisperModelsDirectory
        case .diarizationFluidAudio:
            return fluidAudioModelsDirectory
        }
    }

    public func inspectState(for asset: ModelAsset, binaryOverridePath: String? = nil) -> ModelInstallState {
        let fm = FileManager.default
        switch asset.kind {
        case .speechCLI:
            if let bin = SpeechBinaryLocator.resolveBinaryURL(
                overridePath: binaryOverridePath,
                appSupportRoot: store.rootDirectory
            ) {
                let size = Self.fileOrDirectorySize(at: bin)
                return .installed(diskBytes: size)
            }
            return .notInstalled

        case .sttSpeechCpp:
            let bytes = findSpeechModelSize(modelIdentifier: asset.modelIdentifier)
            return bytes > 0 ? .installed(diskBytes: bytes) : .notInstalled

        case .sttParakeetFluidAudio:
            let dir = parakeetModelsDirectory
            guard fm.fileExists(atPath: dir.path) else { return .notInstalled }
            let size = Self.fileOrDirectorySize(at: dir)
            return size > 20_000_000 ? .installed(diskBytes: size) : .notInstalled

        case .sttWhisperKit:
            let dir = whisperModelsDirectory
            guard fm.fileExists(atPath: dir.path) else { return .notInstalled }
            let size = Self.fileOrDirectorySize(at: dir)
            return size > 10_000_000 ? .installed(diskBytes: size) : .notInstalled

        case .diarizationFluidAudio:
            let dir = fluidAudioModelsDirectory
            guard fm.fileExists(atPath: dir.path) else { return .notInstalled }
            let size = Self.fileOrDirectorySize(at: dir)
            return size > 5_000_000 ? .installed(diskBytes: size) : .notInstalled
        }
    }

    public func totalInstalledBytes(binaryOverridePath: String? = nil) -> Int64 {
        var total: Int64 = 0
        total += Self.fileOrDirectorySize(at: store.modelsDirectory)
        if let bin = SpeechBinaryLocator.resolveBinaryURL(
            overridePath: binaryOverridePath,
            appSupportRoot: store.rootDirectory
        ), bin.path.hasPrefix(store.rootDirectory.path) {
            total += Self.fileOrDirectorySize(at: bin)
        }
        return total
    }

    public func download(
        asset: ModelAsset,
        binaryOverridePath: String? = nil,
        progress: (@Sendable (Double, String) -> Void)?
    ) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: storageDirectory(for: asset), withIntermediateDirectories: true)

        switch asset.kind {
        case .speechCLI:
            try await installSpeechCLI(progress: progress)

        case .sttSpeechCpp:
            guard let binary = SpeechBinaryLocator.resolveBinaryURL(
                overridePath: binaryOverridePath,
                appSupportRoot: store.rootDirectory
            ) else {
                throw ModelManagerError.missingSpeechCLI
            }
            progress?(0.15, "Hugging Face から \(asset.name) をダウンロード中...")
            let output = try await SpeechCppEngine.runProcess(
                executableURL: binary,
                arguments: ["pull", asset.modelIdentifier],
                environment: ["SPEECH_MODEL_DIR": speechModelsDirectory.path]
            )
            guard output.exitCode == 0 else {
                throw ModelManagerError.installFailed(output.stderr.isEmpty ? output.stdout : output.stderr)
            }
            progress?(1.0, "ダウンロード完了")

        case .sttParakeetFluidAudio:
            progress?(0.1, "Hugging Face から Parakeet TDT v3 (CoreML / ANE) を取得中...")
            _ = try await AsrModels.download(to: parakeetModelsDirectory, version: .v3)
            progress?(1.0, "ダウンロード完了")

        case .sttWhisperKit:
            progress?(0.1, "Hugging Face から Whisper large-v3-turbo (CoreML) を取得中...")
            let config = WhisperKitConfig(
                model: asset.modelIdentifier,
                downloadBase: whisperModelsDirectory,
                verbose: false,
                logLevel: .error,
                prewarm: false,
                load: false,
                download: true
            )
            let kit = try await WhisperKit(config)
            await kit.unloadModels()
            progress?(1.0, "ダウンロード完了")

        case .diarizationFluidAudio:
            progress?(0.1, "Hugging Face から話者分離 CoreML モデルを取得中...")
            let diarizer = OfflineDiarizerManager()
            try await diarizer.prepareModels(directory: fluidAudioModelsDirectory)
            progress?(1.0, "ダウンロード完了")
        }
    }

    public func delete(asset: ModelAsset, binaryOverridePath: String? = nil) throws {
        let fm = FileManager.default
        switch asset.kind {
        case .speechCLI:
            let managed = store.binDirectory.appendingPathComponent("speech")
            if fm.fileExists(atPath: managed.path) {
                try fm.removeItem(at: managed)
            }

        case .sttSpeechCpp:
            if let binary = SpeechBinaryLocator.resolveBinaryURL(
                overridePath: binaryOverridePath,
                appSupportRoot: store.rootDirectory
            ) {
                let proc = Process()
                proc.executableURL = binary
                proc.arguments = ["rm", asset.modelIdentifier]
                var env = ProcessInfo.processInfo.environment
                env["SPEECH_MODEL_DIR"] = speechModelsDirectory.path
                proc.environment = env
                try? proc.run()
                proc.waitUntilExit()
            }
            // Fallback cleanup by matching directory name
            for url in matchingSpeechModelDirectories(modelIdentifier: asset.modelIdentifier) {
                try? fm.removeItem(at: url)
            }

        case .sttParakeetFluidAudio:
            if fm.fileExists(atPath: parakeetModelsDirectory.path) {
                try fm.removeItem(at: parakeetModelsDirectory)
            }

        case .sttWhisperKit:
            if fm.fileExists(atPath: whisperModelsDirectory.path) {
                try fm.removeItem(at: whisperModelsDirectory)
            }

        case .diarizationFluidAudio:
            if fm.fileExists(atPath: fluidAudioModelsDirectory.path) {
                try fm.removeItem(at: fluidAudioModelsDirectory)
            }
        }
    }

    private func installSpeechCLI(progress: (@Sendable (Double, String) -> Void)?) async throws {
        progress?(0.1, "speech.cpp インストーラを取得・実行中...")
        let script = """
        set -euo pipefail
        curl -fsSL https://raw.githubusercontent.com/nyosegawa/speech.cpp/main/install.sh | sh -s -- --no-modify-path
        """
        let result = try await SpeechCppEngine.runProcess(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", script]
        )
        guard result.exitCode == 0 else {
            throw ModelManagerError.installFailed(result.stderr.isEmpty ? result.stdout : result.stderr)
        }

        // Symlink ~/.local/bin/speech into MeetRec's managed bin directory for reliable lookup
        let localBin = URL(fileURLWithPath: (NSHomeDirectory() as NSString).appendingPathComponent(".local/bin/speech"))
        let managedBin = store.binDirectory.appendingPathComponent("speech")
        let fm = FileManager.default
        if fm.isExecutableFile(atPath: localBin.path) {
            if fm.fileExists(atPath: managedBin.path) {
                try? fm.removeItem(at: managedBin)
            }
            try? fm.createSymbolicLink(at: managedBin, withDestinationURL: localBin)
        }
        progress?(1.0, "speech.cpp ランタイムの導入完了")
    }

    private func findSpeechModelSize(modelIdentifier: String) -> Int64 {
        let matches = matchingSpeechModelDirectories(modelIdentifier: modelIdentifier)
        return matches.reduce(0) { $0 + Self.fileOrDirectorySize(at: $1) }
    }

    private func matchingSpeechModelDirectories(modelIdentifier: String) -> [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: speechModelsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let needle: String
        switch modelIdentifier {
        case "haas-ja-v1.5":
            needle = "haas-ja-v1.5"
        case "silero-vad":
            needle = "silero"
        default:
            needle = modelIdentifier.lowercased()
        }

        return items.filter { url in
            let lower = url.lastPathComponent.lowercased()
            if lower.contains(needle) { return true }
            // Also inspect filenames inside subdirectory (speech.cpp stores <owner>--<repo>/<sha>/<file>.gguf)
            if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: nil) {
                for case let child as URL in enumerator {
                    if child.lastPathComponent.lowercased().contains(needle) {
                        return true
                    }
                }
            }
            return false
        }
    }

    public static func fileOrDirectorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        let resolved = url.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: resolved.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let attrs = try? fm.attributesOfItem(atPath: resolved.path)
            return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }
        var total: Int64 = 0
        if let enumerator = fm.enumerator(
            at: resolved,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: []
        ) {
            for case let fileURL as URL in enumerator {
                let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                if values?.isRegularFile == true {
                    total += Int64(values?.fileSize ?? 0)
                }
            }
        }
        return total
    }

    public static func formatByteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
