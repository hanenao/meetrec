import Foundation

public struct SpeechBinaryLocator: Sendable {
    public static func resolveBinaryURL(overridePath: String? = nil, appSupportRoot: URL) -> URL? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let overridePath, !overridePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidates.append((overridePath as NSString).expandingTildeInPath)
        }
        candidates.append(appSupportRoot.appendingPathComponent("bin/speech").path)
        candidates.append((NSHomeDirectory() as NSString).appendingPathComponent(".local/bin/speech"))
        candidates.append("/opt/homebrew/bin/speech")
        candidates.append("/usr/local/bin/speech")

        for path in candidates {
            if fm.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }
}

public protocol TranscriptionEngine: Sendable {
    var engineID: String { get }
    func transcribe(
        audioURL: URL,
        track: AudioTrack,
        language: String?,
        progress: (@Sendable (Double, String) -> Void)?
    ) async throws -> [TranscriptSegment]
    func unloadModel() async
}

public enum TranscriptionError: Error, LocalizedError {
    case binaryNotFound(String)
    case modelNotInstalled(String)
    case processFailed(exitCode: Int32, stderr: String)
    case invalidOutput(String)
    case audioFileMissing(URL)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound(let detail):
            return "文字起こしに使うプログラムが見つかりません。\(detail)"
        case .modelNotInstalled(let name):
            return "文字起こしのモデル（\(name)）がありません。設定の「モデル」からダウンロードしてください。"
        case .processFailed(let code, let stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return "文字起こし処理が失敗しました (code: \(code))。\(trimmed.isEmpty ? "" : "\n\(trimmed)")"
        case .invalidOutput(let detail):
            return "文字起こし結果の解析に失敗しました: \(detail)"
        case .audioFileMissing(let url):
            return "音声ファイルが存在しません: \(url.path)"
        }
    }
}
