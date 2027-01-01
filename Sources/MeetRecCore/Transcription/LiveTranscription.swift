import Foundation

/// One finalized utterance of the provisional transcript shown while recording.
public struct LiveTranscriptLine: Sendable, Equatable, Identifiable {
    public let id: String
    public let track: AudioTrack
    /// Seconds from the start of the recording.
    public let startTime: TimeInterval
    public var text: String

    public init(id: String, track: AudioTrack, startTime: TimeInterval, text: String) {
        self.id = id
        self.track = track
        self.startTime = startTime
        self.text = text
    }
}

public enum LiveTranscriptionError: Error, LocalizedError, Equatable {
    case notInstalled([String])
    case tooSlow
    case processExited(code: Int32, detail: String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled(let names):
            return "速報に必要なモデルがありません（\(names.joined(separator: "、"))）。設定の「モデル」からダウンロードしてください。"
        case .tooSlow:
            return "処理が音声に追いつかないため、速報を停止しました。録音は続いています。"
        case .processExited(let code, let detail):
            return "速報が停止しました（code: \(code)）。録音は続いています。\(detail.isEmpty ? "" : "\n\(detail)")"
        }
    }
}

/// Parses the Realtime-style events that `speech asr --vad ... --format json -` writes, one JSON object per line.
public struct LiveEventParser: Sendable {
    // swift-format-ignore: AlwaysUseLowerCamelCase
    private struct Event: Decodable {
        let type: String
        let item_id: String?
        let audio_start_ms: Double?
        let transcript: String?
    }

    private let track: AudioTrack
    private var startTimes: [String: TimeInterval] = [:]

    public init(track: AudioTrack) {
        self.track = track
    }

    public mutating func consume(_ jsonLine: Data) -> LiveTranscriptLine? {
        guard let event = try? JSONDecoder().decode(Event.self, from: jsonLine), let itemID = event.item_id else {
            return nil
        }
        switch event.type {
        case "input_audio_buffer.speech_started":
            startTimes[itemID] = (event.audio_start_ms ?? 0) / 1000
            return nil
        case "conversation.item.input_audio_transcription.completed":
            let start = startTimes.removeValue(forKey: itemID) ?? 0
            let text = (event.transcript ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return LiveTranscriptLine(id: "\(track.rawValue)-\(itemID)", track: track, startTime: start, text: text)
        case "conversation.item.input_audio_transcription.failed":
            startTimes[itemID] = nil
            return nil
        default:
            return nil
        }
    }
}

/// Streams one track's audio to a dedicated `speech` process and reports finalized utterances.
/// `feed` never blocks, so a slow or dead process cannot disturb the recording itself.
final class LiveTranscriptionStream: @unchecked Sendable {
    /// Audio waiting to be written before the stream gives up (60 s of 16 kHz 16-bit mono).
    static let maxPendingBytes = 60 * 16_000 * 2
    /// How long to wait for the rest of the output after the process exits, in case a child keeps the pipes open.
    private static let outputGracePeriod: TimeInterval = 2

    private enum Part { case stdout, stderr, process }

    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let writeQueue: DispatchQueue
    private let onLine: @Sendable (LiveTranscriptLine) -> Void
    private let onFailure: @Sendable (LiveTranscriptionError) -> Void

    private let lock = NSLock()
    private var parser: LiveEventParser
    private var unparsed = Data()
    private var stderrTail = Data()
    private var pendingBytes = 0
    private var isFinished = false
    /// Parts that have not ended yet. The exit is reported after the last one, so no output is lost.
    private var running: Set<Part> = [.stdout, .stderr, .process]

    init(
        track: AudioTrack,
        executableURL: URL,
        arguments: [String],
        environment: [String: String],
        onLine: @escaping @Sendable (LiveTranscriptLine) -> Void,
        onFailure: @escaping @Sendable (LiveTranscriptionError) -> Void
    ) {
        self.parser = LiveEventParser(track: track)
        self.writeQueue = DispatchQueue(label: "com.hanenao.meetrec.live.\(track.rawValue)", qos: .utility)
        self.onLine = onLine
        self.onFailure = onFailure
        process.executableURL = executableURL
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
    }

    func start() throws {
        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty, let self else {
                handle.readabilityHandler = nil
                self?.end(.stdout)
                return
            }
            self.receive(chunk)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty, let self else {
                handle.readabilityHandler = nil
                self?.end(.stderr)
                return
            }
            self.lock.withLock { self.stderrTail = (self.stderrTail + chunk).suffix(400) }
        }
        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.end(.process)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.outputGracePeriod) {
                self.reportExit()
            }
        }
        // Writing to a process that already exited must fail with EPIPE, not kill the app with SIGPIPE.
        _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            throw error
        }
    }

    func feed(_ samples: [Float]) {
        let byteCount = samples.count * MemoryLayout<Int16>.size
        let accepted: Bool? = lock.withLock {
            guard !isFinished else { return nil }
            guard pendingBytes + byteCount <= Self.maxPendingBytes else { return false }
            pendingBytes += byteCount
            return true
        }
        guard let accepted else { return }
        guard accepted else {
            finish(reporting: .tooSlow)
            return
        }
        writeQueue.async { [self] in
            defer { lock.withLock { pendingBytes -= byteCount } }
            guard !lock.withLock({ isFinished }) else { return }
            let pcm = samples.map { Int16(max(-1, min(1, $0)) * 32767).littleEndian }
            // Failures surface through the termination handler with the process' own message.
            try? stdinPipe.fileHandleForWriting.write(contentsOf: pcm.withUnsafeBytes { Data($0) })
        }
    }

    func stop() {
        finish(reporting: nil)
    }

    private func end(_ part: Part) {
        let isLast = lock.withLock { running.remove(part) != nil && running.isEmpty }
        if isLast {
            reportExit()
        }
    }

    /// Call only after the process has exited.
    private func reportExit() {
        let detail = lock.withLock { String(decoding: stderrTail, as: UTF8.self) }
        // Errors are prefixed with "speech:"; the rest is progress output of no use to the user.
        let errors = detail.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("speech:") }
        finish(reporting: .processExited(code: process.terminationStatus, detail: errors.joined(separator: "\n")))
    }

    private func finish(reporting error: LiveTranscriptionError?) {
        let isFirst = lock.withLock {
            defer { isFinished = true }
            return !isFinished
        }
        guard isFirst else { return }
        if process.isRunning {
            process.terminate()  // Also unblocks a pending write.
        }
        if let error {
            onFailure(error)
        }
    }

    private func receive(_ chunk: Data) {
        let lines: [LiveTranscriptLine] = lock.withLock {
            guard !isFinished else { return [] }
            unparsed.append(chunk)
            var parsed: [LiveTranscriptLine] = []
            while let newline = unparsed.firstIndex(of: UInt8(ascii: "\n")) {
                if let line = parser.consume(Data(unparsed[unparsed.startIndex..<newline])) {
                    parsed.append(line)
                }
                unparsed = Data(unparsed[unparsed.index(after: newline)...])
            }
            return parsed
        }
        lines.forEach(onLine)
    }
}

/// Provisional Japanese transcription of both tracks while recording, one `speech` process per track.
/// The final transcript is still produced by `MeetingPipeline` after the recording ends.
public final class LiveTranscriptionSession: Sendable {
    public static let requiredAssets = [ModelCatalog.speechCLI, ModelCatalog.haasJaV15, ModelCatalog.sileroVAD]

    private let streams: [AudioTrack: LiveTranscriptionStream]

    /// Starts both processes. Throws without leaving anything running if something is missing.
    public init(
        settings: AppSettings,
        modelManager: ModelManager,
        onLine: @escaping @Sendable (LiveTranscriptLine) -> Void,
        onFailure: @escaping @Sendable (LiveTranscriptionError) -> Void
    ) throws {
        // Check explicitly: `speech` would otherwise download a missing model in the middle of a meeting.
        let missing = Self.requiredAssets.filter {
            if case .installed = modelManager.inspectState(for: $0, binaryOverridePath: settings.speechBinaryPathOverride) {
                return false
            }
            return true
        }
        guard missing.isEmpty,
            let binary = SpeechBinaryLocator.resolveBinaryURL(
                overridePath: settings.speechBinaryPathOverride,
                appSupportRoot: modelManager.store.rootDirectory
            )
        else {
            throw LiveTranscriptionError.notInstalled(missing.map(\.name))
        }

        let vocabulary = settings.vocabularyEntries
        var streams: [AudioTrack: LiveTranscriptionStream] = [:]
        do {
            for track in AudioTrack.allCases {
                let stream = LiveTranscriptionStream(
                    track: track,
                    executableURL: binary,
                    arguments: Self.arguments(settings: settings),
                    environment: ["SPEECH_MODEL_DIR": modelManager.speechModelsDirectory.path],
                    onLine: { line in
                        var line = line
                        line.text = VocabularyPostProcessor.apply(entries: vocabulary, to: line.text)
                        onLine(line)
                    },
                    onFailure: onFailure
                )
                try stream.start()
                streams[track] = stream
            }
        } catch {
            streams.values.forEach { $0.stop() }
            throw error
        }
        self.streams = streams
    }

    deinit {
        stop()
    }

    public func feed(track: AudioTrack, samples: [Float]) {
        streams[track]?.feed(samples)
    }

    public func stop() {
        streams.values.forEach { $0.stop() }
    }

    private static func keywordArguments(_ vocabulary: [String]) -> [String] {
        let clean =
            vocabulary
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return clean.isEmpty ? [] : ["--keywords", clean.joined(separator: "\n")]
    }

    static func arguments(settings: AppSettings) -> [String] {
        [
            "asr", ModelCatalog.haasJaV15.modelIdentifier,
            "--vad", ModelCatalog.sileroVAD.modelIdentifier,
            "--format", "json",
            "--transcript-mode", settings.haasTranscriptMode.rawValue,
            // Recognition runs on the GPU. With the default thread count the two processes' idle CPU threads
            // compete and burn about 2.7 cores; one thread each needs about 0.2 with the same latency.
            "--threads", "1",
        ] + keywordArguments(settings.effectiveHaasKeywords) + ["-"]
    }
}
