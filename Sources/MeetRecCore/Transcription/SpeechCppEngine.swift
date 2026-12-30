import Foundation
import os

public struct SpeechCppJSONOutput: Decodable, Sendable {
    public struct Segment: Decodable, Sendable {
        public let start: Double?
        public let end: Double?
        public let text: String
    }

    public let file: String?
    public let text: String?
    public let stop: String?
    public let segments: [Segment]?
}

public enum SpeechCppOutputParser {
    /// Parses stdout from `speech asr ... --timestamps --format json`.
    /// Supports both single-JSON output and NDJSON lines (picks lines containing `segments` or `text`).
    public static func parse(
        stdout: String,
        track: AudioTrack,
        defaultSpeakerID: String
    ) throws -> [TranscriptSegment] {
        let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let decoder = JSONDecoder()
        let lines = trimmed
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("{") && $0.hasSuffix("}") }

        var decodedObjects: [SpeechCppJSONOutput] = []
        for line in lines {
            if let data = line.data(using: .utf8),
               let obj = try? decoder.decode(SpeechCppJSONOutput.self, from: data) {
                decodedObjects.append(obj)
            }
        }

        if decodedObjects.isEmpty,
           let data = trimmed.data(using: .utf8),
           let single = try? decoder.decode(SpeechCppJSONOutput.self, from: data) {
            decodedObjects.append(single)
        }

        guard !decodedObjects.isEmpty else {
            throw TranscriptionError.invalidOutput("JSON 出力を解釈できませんでした。")
        }

        var result: [TranscriptSegment] = []
        for obj in decodedObjects {
            if let segments = obj.segments, !segments.isEmpty {
                for seg in segments {
                    let cleanText = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleanText.isEmpty else { continue }
                    let start = seg.start ?? 0
                    let end = max(start, seg.end ?? start)
                    result.append(
                        TranscriptSegment(
                            track: track,
                            startTime: start,
                            endTime: end,
                            text: cleanText,
                            speakerID: defaultSpeakerID
                        )
                    )
                }
            } else if let text = obj.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                result.append(
                    TranscriptSegment(
                        track: track,
                        startTime: 0,
                        endTime: 0,
                        text: text,
                        speakerID: defaultSpeakerID
                    )
                )
            }
        }
        return result
    }
}

/// Runs Haas-ja-v1.5 via `speech.cpp` as a dedicated subprocess.
/// Subprocess execution ensures Metal GPU memory is 100% reclaimed by the OS immediately after STT completes.
public final class SpeechCppEngine: TranscriptionEngine, @unchecked Sendable {
    public let engineID = STTEngineType.haasJaV15.rawValue

    private let modelName: String
    private let modelsDirectory: URL
    private let appSupportRoot: URL
    private let binaryOverridePath: String?
    private let transcriptMode: HaasTranscriptMode
    private let customVocabulary: [String]

    public init(
        modelName: String = "haas-ja-v1.5",
        modelsDirectory: URL,
        appSupportRoot: URL,
        binaryOverridePath: String? = nil,
        transcriptMode: HaasTranscriptMode = .intended,
        customVocabulary: [String] = []
    ) {
        self.modelName = modelName
        self.modelsDirectory = modelsDirectory
        self.appSupportRoot = appSupportRoot
        self.binaryOverridePath = binaryOverridePath
        self.transcriptMode = transcriptMode
        self.customVocabulary = customVocabulary
    }

    public func transcribe(
        audioURL: URL,
        track: AudioTrack,
        language: String?,
        progress: (@Sendable (Double, String) -> Void)?
    ) async throws -> [TranscriptSegment] {
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            throw TranscriptionError.audioFileMissing(audioURL)
        }

        guard let binaryURL = SpeechBinaryLocator.resolveBinaryURL(
            overridePath: binaryOverridePath,
            appSupportRoot: appSupportRoot
        ) else {
            throw TranscriptionError.binaryNotFound(
                "speech.cpp がインストールされていません。オンボーディングまたは設定のモデル管理から導入してください。"
            )
        }

        progress?(0.1, "Haas-ja-v1.5 で \(track == .microphone ? "マイク" : "システム")音声を文字起こし中...")

        var arguments: [String] = [
            "asr",
            modelName,
            "--vad", "silero-vad",
            "--timestamps",
            "--format", "json",
            "--transcript-mode", transcriptMode.rawValue,
        ]

        let cleanKeywords = customVocabulary
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanKeywords.isEmpty {
            arguments.append(contentsOf: ["--keywords", cleanKeywords.joined(separator: "\n")])
        }

        arguments.append(audioURL.path)

        let output = try await Self.runProcess(
            executableURL: binaryURL,
            arguments: arguments,
            environment: [
                "SPEECH_MODEL_DIR": modelsDirectory.path,
            ]
        )

        guard output.exitCode == 0 || output.exitCode == 3 else {
            throw TranscriptionError.processFailed(exitCode: output.exitCode, stderr: output.stderr)
        }

        progress?(0.95, "文字起こし結果を解析中...")
        let defaultSpeaker = track == .microphone ? SpeakerProfile.selfID : SpeakerProfile.unknownID
        return try SpeechCppOutputParser.parse(
            stdout: output.stdout,
            track: track,
            defaultSpeakerID: defaultSpeaker
        )
    }

    public func unloadModel() async {
        // Subprocess terminates on completion, releasing all Metal/CPU buffers back to macOS.
    }

    public struct ProcessOutput: Sendable {
        public let exitCode: Int32
        public let stdout: String
        public let stderr: String
    }

    public static func runProcess(
        executableURL: URL,
        arguments: [String],
        environment: [String: String] = [:],
        onOutputChunk: (@Sendable (String) -> Void)? = nil
    ) async throws -> ProcessOutput {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments

            var env = ProcessInfo.processInfo.environment
            for (k, v) in environment {
                env[k] = v
            }
            process.environment = env

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let stdoutLock = OSAllocatedUnfairLock(initialState: Data())
            let stderrLock = OSAllocatedUnfairLock(initialState: Data())

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if !chunk.isEmpty {
                    stdoutLock.withLock { $0.append(chunk) }
                    if let text = String(data: chunk, encoding: .utf8) {
                        onOutputChunk?(text)
                    }
                }
            }
            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if !chunk.isEmpty {
                    stderrLock.withLock { $0.append(chunk) }
                    if let text = String(data: chunk, encoding: .utf8) {
                        onOutputChunk?(text)
                    }
                }
            }

            process.terminationHandler = { proc in
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil

                let remOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let remErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let finalOut = stdoutLock.withLock { buf -> Data in
                    buf.append(remOut)
                    return buf
                }
                let finalErr = stderrLock.withLock { buf -> Data in
                    buf.append(remErr)
                    return buf
                }

                let outStr = String(data: finalOut, encoding: .utf8) ?? ""
                let errStr = String(data: finalErr, encoding: .utf8) ?? ""

                continuation.resume(returning: ProcessOutput(
                    exitCode: proc.terminationStatus,
                    stdout: outStr,
                    stderr: errStr
                ))
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}
