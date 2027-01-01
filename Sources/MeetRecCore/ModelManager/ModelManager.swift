import FluidAudio
import Foundation
import os
import WhisperKit

public enum ModelManagerError: Error, LocalizedError {
    case installFailed(String)
    case missingSpeechCLI

    public var errorDescription: String? {
        switch self {
        case .installFailed(let message):
            return "モデルのインストールに失敗しました: \(message)"
        case .missingSpeechCLI:
            return "先に「日本語の文字起こしに使うプログラム」をダウンロードしてください。"
        }
    }
}

/// Extracts percentage progress from CLI output chunks (curl, speech.cpp, etc.).
public enum DownloadProgressParser {
    /// Returns a normalized fraction in `0.0...1.0` if a percentage token (e.g. `42%`, `42.5%`) is present.
    public static func parsePercentage(from text: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: #"(\d{1,3}(?:\.\d+)?)\s*%"#) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, range: range)
        guard let last = matches.last,
            let numRange = Range(last.range(at: 1), in: text),
            let pct = Double(text[numRange]),
            pct >= 0, pct <= 100
        else {
            return nil
        }
        return pct / 100.0
    }

    /// Computes monotonic download fraction from observed disk growth against an estimated total byte size.
    public static func diskGrowthFraction(deltaBytes: Int64, estimatedBytes: Int64) -> Double {
        guard deltaBytes > 0, estimatedBytes > 0 else { return 0 }
        let raw = Double(deltaBytes) / Double(estimatedBytes)
        return max(0.01, min(0.98, raw))
    }
}

/// Manages local AI runtimes & models (Hugging Face download, disk usage calculation, and one-click deletion).
public final class ModelManager: Sendable {
    public let store: MeetingStore

    public var speechModelsDirectory: URL {
        store.modelsDirectory.appendingPathComponent("speech-cpp", isDirectory: true)
    }

    public var parakeetModelsDirectory: URL {
        // FluidAudio's AsrModels resolves `<parent>/<repo.folderName>` = `parakeet-tdt-0.6b-v3`.
        store.modelsDirectory.appendingPathComponent("parakeet-tdt-0.6b-v3", isDirectory: true)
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
            guard AsrModels.modelsExist(at: dir, version: .v3) || Self.fileOrDirectorySize(at: dir) > 100_000_000 else {
                return .notInstalled
            }
            let size = Self.fileOrDirectorySize(at: dir)
            return size > 20_000_000 ? .installed(diskBytes: size) : .notInstalled

        case .sttWhisperKit:
            let dir = whisperModelsDirectory
            guard fm.fileExists(atPath: dir.path) else { return .notInstalled }
            if Self.containsIncompleteDownload(in: dir) {
                return .notInstalled
            }
            let size = Self.fileOrDirectorySize(at: dir)
            return size > 100_000_000 ? .installed(diskBytes: size) : .notInstalled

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
            try await installSpeechCLI(asset: asset, progress: progress)

        case .sttSpeechCpp:
            try await downloadSpeechCppModel(asset: asset, binaryOverridePath: binaryOverridePath, progress: progress)

        case .sttParakeetFluidAudio:
            progress?(0.02, "接続しています...")
            let maxSeen = OSAllocatedUnfairLock(initialState: 0.02)
            _ = try await AsrModels.download(to: parakeetModelsDirectory, version: .v3) { dp in
                let raw = max(0.02, min(0.99, dp.fractionCompleted))
                let reported = maxSeen.withLock { current -> Double in
                    if raw > current { current = raw }
                    return current
                }
                let pct = Int((reported * 100).rounded())
                progress?(reported, "ダウンロード中... (\(pct)%)")
            }
            progress?(1.0, "ダウンロード完了")

        case .sttWhisperKit:
            progress?(0.02, "接続しています...")
            let maxSeen = OSAllocatedUnfairLock(initialState: 0.02)
            _ = try await WhisperKit.download(
                variant: asset.modelIdentifier,
                downloadBase: whisperModelsDirectory
            ) { p in
                let raw = max(0.02, min(0.99, p.fractionCompleted))
                let reported = maxSeen.withLock { current -> Double in
                    if raw > current { current = raw }
                    return current
                }
                let pct = Int((reported * 100).rounded())
                progress?(reported, "ダウンロード中... (\(pct)%)")
            }
            progress?(1.0, "ダウンロード完了")

        case .diarizationFluidAudio:
            progress?(0.02, "接続しています...")
            let maxSeen = OSAllocatedUnfairLock(initialState: 0.02)
            _ = try await OfflineDiarizerModels.load(from: fluidAudioModelsDirectory) { dp in
                let raw = max(0.02, min(0.99, dp.fractionCompleted))
                let reported = maxSeen.withLock { current -> Double in
                    if raw > current { current = raw }
                    return current
                }
                let pct = Int((reported * 100).rounded())
                progress?(reported, "ダウンロード中... (\(pct)%)")
            }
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
            for url in matchingSpeechModelDirectories(modelIdentifier: asset.modelIdentifier) {
                try? fm.removeItem(at: url)
            }

        case .sttParakeetFluidAudio:
            if fm.fileExists(atPath: parakeetModelsDirectory.path) {
                try fm.removeItem(at: parakeetModelsDirectory)
            }
            let legacyDir = store.modelsDirectory.appendingPathComponent("parakeet-tdt-v3", isDirectory: true)
            if fm.fileExists(atPath: legacyDir.path) {
                try? fm.removeItem(at: legacyDir)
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

    // MARK: - speech.cpp Model & CLI Download with Real-time Progress

    private func downloadSpeechCppModel(
        asset: ModelAsset,
        binaryOverridePath: String?,
        progress: (@Sendable (Double, String) -> Void)?
    ) async throws {
        guard
            let binary = SpeechBinaryLocator.resolveBinaryURL(
                overridePath: binaryOverridePath,
                appSupportRoot: store.rootDirectory
            )
        else {
            throw ModelManagerError.missingSpeechCLI
        }

        let targetDir = speechModelsDirectory
        let baselineBytes = Self.fileOrDirectorySize(at: targetDir)
        let estimatedBytes = max(1, asset.estimatedBytes)
        let progressState = OSAllocatedUnfairLock(initialState: 0.03)

        progress?(0.03, "接続しています...")

        // Monitor real byte growth in SPEECH_MODEL_DIR so progress updates smoothly even when CLI output is non-TTY.
        let watcher = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(350))
                if Task.isCancelled { break }
                let currentBytes = Self.fileOrDirectorySize(at: targetDir)
                let delta = max(0, currentBytes - baselineBytes)
                if delta > 0 {
                    let frac = DownloadProgressParser.diskGrowthFraction(
                        deltaBytes: delta,
                        estimatedBytes: estimatedBytes
                    )
                    let reported = progressState.withLock { current -> Double in
                        if frac > current { current = frac }
                        return current
                    }
                    let dlStr = Self.formatByteCount(delta)
                    let estStr = Self.formatByteCount(estimatedBytes)
                    let pct = Int((reported * 100).rounded())
                    progress?(reported, "ダウンロード中: \(dlStr) / 約 \(estStr) (\(pct)%)")
                }
            }
        }
        defer { watcher.cancel() }

        let output = try await SpeechCppEngine.runProcess(
            executableURL: binary,
            arguments: ["pull", asset.modelIdentifier],
            environment: ["SPEECH_MODEL_DIR": targetDir.path]
        ) { chunk in
            if let parsed = DownloadProgressParser.parsePercentage(from: chunk) {
                let clamped = max(0.03, min(0.99, parsed))
                let reported = progressState.withLock { current -> Double in
                    if clamped > current { current = clamped }
                    return current
                }
                let pct = Int((reported * 100).rounded())
                progress?(reported, "ダウンロード中... (\(pct)%)")
            }
        }

        watcher.cancel()
        guard output.exitCode == 0 else {
            throw ModelManagerError.installFailed(output.stderr.isEmpty ? output.stdout : output.stderr)
        }
        progress?(1.0, "ダウンロード完了")
    }

    private func installSpeechCLI(
        asset: ModelAsset,
        progress: (@Sendable (Double, String) -> Void)?
    ) async throws {
        progress?(0.05, "接続しています...")

        let shareDir = URL(fileURLWithPath: (NSHomeDirectory() as NSString).appendingPathComponent(".local/share/speech.cpp"))
        let baselineBytes = Self.fileOrDirectorySize(at: shareDir)
        let progressState = OSAllocatedUnfairLock(initialState: 0.05)

        let watcher = Task {
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                if Task.isCancelled { break }
                tick += 1
                let currentBytes = Self.fileOrDirectorySize(at: shareDir)
                let delta = max(0, currentBytes - baselineBytes)
                let diskFrac =
                    delta > 0
                    ? DownloadProgressParser.diskGrowthFraction(deltaBytes: delta, estimatedBytes: max(1, asset.estimatedBytes))
                    : min(0.85, 0.08 + Double(tick) * 0.04)

                let reported = progressState.withLock { current -> Double in
                    if diskFrac > current { current = diskFrac }
                    return current
                }
                let pct = Int((reported * 100).rounded())
                let msg =
                    delta > 0
                    ? "展開して確認しています... (\(pct)%)"
                    : "ダウンロード中... (\(pct)%)"
                progress?(reported, msg)
            }
        }
        defer { watcher.cancel() }

        let script = """
            set -euo pipefail
            curl -fsSL https://raw.githubusercontent.com/nyosegawa/speech.cpp/main/install.sh | sh -s -- --no-modify-path
            """
        let result = try await SpeechCppEngine.runProcess(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", script]
        ) { chunk in
            if let parsed = DownloadProgressParser.parsePercentage(from: chunk) {
                let clamped = max(0.08, min(0.95, parsed))
                let reported = progressState.withLock { current -> Double in
                    if clamped > current { current = clamped }
                    return current
                }
                let pct = Int((reported * 100).rounded())
                progress?(reported, "ダウンロード中... (\(pct)%)")
            } else {
                let clean = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    let current = progressState.withLock { $0 }
                    let lastLine = clean.split(whereSeparator: \.isNewline).last.map(String.init) ?? clean
                    progress?(current, String(lastLine.prefix(80)))
                }
            }
        }

        watcher.cancel()
        guard result.exitCode == 0 else {
            throw ModelManagerError.installFailed(result.stderr.isEmpty ? result.stdout : result.stderr)
        }

        let localBin = URL(fileURLWithPath: (NSHomeDirectory() as NSString).appendingPathComponent(".local/bin/speech"))
        let managedBin = store.binDirectory.appendingPathComponent("speech")
        let fm = FileManager.default
        if fm.isExecutableFile(atPath: localBin.path) {
            if fm.fileExists(atPath: managedBin.path) {
                try? fm.removeItem(at: managedBin)
            }
            try? fm.createSymbolicLink(at: managedBin, withDestinationURL: localBin)
        }
        progress?(1.0, "ダウンロード完了")
    }

    private func findSpeechModelSize(modelIdentifier: String) -> Int64 {
        let matches = matchingSpeechModelDirectories(modelIdentifier: modelIdentifier)
        return matches.reduce(0) { $0 + Self.fileOrDirectorySize(at: $1) }
    }

    private func matchingSpeechModelDirectories(modelIdentifier: String) -> [URL] {
        let fm = FileManager.default
        guard
            let items = try? fm.contentsOfDirectory(
                at: speechModelsDirectory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        else {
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

    public static func containsIncompleteDownload(in url: URL) -> Bool {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: nil) else {
            return false
        }
        for case let fileURL as URL in enumerator {
            if fileURL.lastPathComponent.hasSuffix(".incomplete") || fileURL.lastPathComponent.hasSuffix(".part") {
                return true
            }
        }
        return false
    }

    public static func formatByteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
