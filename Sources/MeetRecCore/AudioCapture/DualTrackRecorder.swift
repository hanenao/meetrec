import Foundation
import os

public struct RecordingResult: Sendable {
    public let micURL: URL
    public let systemURL: URL
    public let durationSeconds: TimeInterval
    public let hasMicAudio: Bool
    public let hasSystemAudio: Bool
    public let warnings: [String]
}

public enum DualTrackRecorderError: Error, LocalizedError {
    case alreadyRecording
    case notRecording
    case insufficientDiskSpace(availableMB: Int)
    case unsupportedOS

    public var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            return "すでに録音が進行中です。"
        case .notRecording:
            return "現在録音中ではありません。"
        case .insufficientDiskSpace(let mb):
            return "ディスク空き容量が不足しています（残り約 \(mb) MB）。"
        case .unsupportedOS:
            return "システム音声キャプチャには macOS 14.2 以降が必要です。"
        }
    }
}

/// Coordinates simultaneous 2-track recording: Track 1 (Mic = Self) + Track 2 (System Audio = Remote).
/// Ensures both tracks share a common reference clock `t0` and writes 16 kHz mono WAV files.
/// Audio start/stop APIs are ALWAYS invoked outside `lock` to prevent AB-BA deadlocks with audio IO threads.
public final class DualTrackRecorder: @unchecked Sendable {
    public static let sampleRate: UInt32 = 16_000
    public static let minimumStartSpaceBytes: Int64 = 200 * 1024 * 1024
    public static let warningSpaceBytes: Int64 = 500 * 1024 * 1024
    public static let emergencyStopSpaceBytes: Int64 = 100 * 1024 * 1024

    public let meter = AudioLevelMeter()

    private let lock = OSAllocatedUnfairLock()
    private var isRecordingState = false
    private var startUptime: TimeInterval = 0
    private var micCapture: MicrophoneCapture?
    private var systemCapture: (any Sendable)?
    private var micWriter: WAVFileWriter?
    private var systemWriter: WAVFileWriter?
    private var micAligned = false
    private var systemAligned = false
    private var micURL: URL?
    private var systemURL: URL?
    private var activeWarnings: [String] = []
    private var micHealth = TrackHealth()
    private var systemHealth = TrackHealth()
    private var sampleTap: (@Sendable (AudioTrack, [Float]) -> Void)?
    private var diskMonitorTask: Task<Void, Never>?

    public var onDiskSpaceWarning: (@Sendable (String) -> Void)?
    public var onEmergencyStop: (@Sendable (String) -> Void)?

    public init() {}

    /// Receives exactly the 16 kHz mono samples written to each track's WAV, so timestamps match the files.
    /// Called on audio threads: the handler must not block. Removed automatically when the recording stops.
    public func setSampleTap(_ tap: (@Sendable (AudioTrack, [Float]) -> Void)?) {
        lock.withLock { sampleTap = tap }
    }

    public var isRecording: Bool {
        lock.withLock { isRecordingState }
    }

    public var elapsedSeconds: TimeInterval {
        lock.withLock {
            guard isRecordingState else { return 0 }
            return max(0, ProcessInfo.processInfo.systemUptime - startUptime)
        }
    }

    /// Problems with the recording in progress (empty while both tracks are healthy or nothing is recorded).
    public var currentIssues: [RecordingIssue] {
        lock.withLock {
            guard isRecordingState else { return [] }
            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - startUptime)
            return [
                micHealth.issue(for: .microphone, elapsed: elapsed),
                systemHealth.issue(for: .system, elapsed: elapsed),
            ].compactMap { $0 }
        }
    }

    public func startRecording(in directory: URL) throws {
        guard #available(macOS 14.2, *) else {
            throw DualTrackRecorderError.unsupportedOS
        }

        let available = Self.availableDiskBytes(at: directory)
        if let available, available < Self.minimumStartSpaceBytes {
            throw DualTrackRecorderError.insufficientDiskSpace(availableMB: Int(available / (1024 * 1024)))
        }

        let micFile = directory.appendingPathComponent("mic.wav")
        let systemFile = directory.appendingPathComponent("system.wav")
        let mWriter = try WAVFileWriter(url: micFile, sampleRate: Self.sampleRate)
        let sWriter = try WAVFileWriter(url: systemFile, sampleRate: Self.sampleRate)
        let refUptime = ProcessInfo.processInfo.systemUptime

        // Reserve recording state & writers BEFORE starting audio callbacks (never hold lock during start/stop).
        do {
            try lock.withLock {
                guard !isRecordingState else { throw DualTrackRecorderError.alreadyRecording }
                self.isRecordingState = true
                self.startUptime = refUptime
                self.micWriter = mWriter
                self.systemWriter = sWriter
                self.micURL = micFile
                self.systemURL = systemFile
                self.micAligned = false
                self.systemAligned = false
                self.activeWarnings = []
                self.micHealth = TrackHealth()
                self.systemHealth = TrackHealth()
            }
        } catch {
            try? mWriter.close()
            try? sWriter.close()
            throw error
        }

        meter.reset()

        var startedMic: MicrophoneCapture?
        var startedTap: SystemAudioTapCapture?
        var warnings: [String] = []
        var micFailure: String?
        var systemFailure: String?

        let mic = MicrophoneCapture(targetSampleRate: Double(Self.sampleRate))
        do {
            try mic.start(referenceStartUptime: refUptime) { [weak self] samples, elapsed in
                self?.handleSamples(track: .microphone, samples: samples, elapsed: elapsed)
            }
            startedMic = mic
        } catch {
            micFailure = error.localizedDescription
            warnings.append("マイク録音の開始に失敗しました: \(error.localizedDescription)")
        }

        let tap = SystemAudioTapCapture(targetSampleRate: Double(Self.sampleRate))
        do {
            try tap.start(referenceStartUptime: refUptime) { [weak self] samples, elapsed in
                self?.handleSamples(track: .system, samples: samples, elapsed: elapsed)
            }
            startedTap = tap
        } catch {
            systemFailure = error.localizedDescription
            warnings.append("システム音声キャプチャの開始に失敗しました: \(error.localizedDescription)")
        }

        if startedMic == nil && startedTap == nil {
            lock.withLock {
                self.isRecordingState = false
                self.micWriter = nil
                self.systemWriter = nil
                self.micURL = nil
                self.systemURL = nil
            }
            try? mWriter.close()
            try? sWriter.close()
            throw SystemAudioTapError.processTapCreationFailed(-1)
        }

        let finalMic = startedMic
        let finalTap = startedTap
        let finalWarnings = warnings
        let finalMicFailure = micFailure
        let finalSystemFailure = systemFailure
        lock.withLock {
            self.micCapture = finalMic
            self.systemCapture = finalTap
            self.activeWarnings = finalWarnings
            self.micHealth.startFailure = finalMicFailure
            self.systemHealth.startFailure = finalSystemFailure
        }

        startDiskSpaceMonitor(directory: directory)
    }

    public func stopRecording() throws -> RecordingResult {
        diskMonitorTask?.cancel()
        diskMonitorTask = nil

        // Step 1: Flip isRecordingState = false and detach captures/writers UNDER lock, then release lock immediately.
        // This guarantees any in-flight audio callback calling handleSamples() exits immediately without blocking.
        let snapshot:
            (
                micCapture: MicrophoneCapture?,
                systemCapture: (any Sendable)?,
                micWriter: WAVFileWriter?,
                systemWriter: WAVFileWriter?,
                micURL: URL,
                systemURL: URL,
                elapsed: TimeInterval,
                warnings: [String]
            ) = try lock.withLock {
                guard isRecordingState, let micURL, let systemURL else {
                    throw DualTrackRecorderError.notRecording
                }

                let elapsed = max(0, ProcessInfo.processInfo.systemUptime - startUptime)
                let result = (
                    micCapture: micCapture,
                    systemCapture: systemCapture,
                    micWriter: micWriter,
                    systemWriter: systemWriter,
                    micURL: micURL,
                    systemURL: systemURL,
                    elapsed: elapsed,
                    warnings: activeWarnings
                )

                self.isRecordingState = false
                self.micCapture = nil
                self.systemCapture = nil
                self.micWriter = nil
                self.systemWriter = nil
                self.micURL = nil
                self.systemURL = nil
                self.activeWarnings = []
                self.sampleTap = nil
                return result
            }

        // Step 2: Stop audio hardware OUTSIDE lock so AudioDeviceStop / AVAudioEngine.stop can drain IO threads cleanly.
        snapshot.micCapture?.stop()
        if #available(macOS 14.2, *), let tap = snapshot.systemCapture as? SystemAudioTapCapture {
            tap.stop()
        }

        // Step 3: Close WAV writers after all audio threads have stopped.
        let hasMic = (snapshot.micWriter?.totalFramesWritten ?? 0) > 0
        let hasSystem = (snapshot.systemWriter?.totalFramesWritten ?? 0) > 0

        try snapshot.micWriter?.close()
        try snapshot.systemWriter?.close()
        meter.reset()

        return RecordingResult(
            micURL: snapshot.micURL,
            systemURL: snapshot.systemURL,
            durationSeconds: snapshot.elapsed,
            hasMicAudio: hasMic,
            hasSystemAudio: hasSystem,
            warnings: snapshot.warnings
        )
    }

    private func handleSamples(track: AudioTrack, samples: UnsafeBufferPointer<Float>, elapsed: TimeInterval) {
        meter.update(track: track, samples: samples)
        let copiedSamples = Array(samples)

        // Acquire lock only long enough to fetch the active writer & alignment state; perform file I/O under WAVFileWriter's own lock.
        let writeAction: (writer: WAVFileWriter, padFrames: Int, tap: (@Sendable (AudioTrack, [Float]) -> Void)?)? = lock.withLock {
            guard isRecordingState else { return nil }
            let writer: WAVFileWriter?
            let alreadyAligned: Bool

            switch track {
            case .microphone:
                micHealth.observe(samples: copiedSamples, elapsed: elapsed)
                writer = micWriter
                alreadyAligned = micAligned
            case .system:
                systemHealth.observe(samples: copiedSamples, elapsed: elapsed)
                writer = systemWriter
                alreadyAligned = systemAligned
            }

            guard let writer else { return nil }

            var padFrames = 0
            if !alreadyAligned {
                let sampleDuration = Double(copiedSamples.count) / Double(Self.sampleRate)
                let leadingGap = max(0, elapsed - sampleDuration)
                if leadingGap > 0.05 && leadingGap < 10.0 {
                    padFrames = Int(leadingGap * Double(Self.sampleRate))
                }
                switch track {
                case .microphone: micAligned = true
                case .system: systemAligned = true
                }
            }

            return (writer, padFrames, sampleTap)
        }

        guard let writeAction else { return }
        if writeAction.padFrames > 0 {
            try? writeAction.writer.appendSilence(frameCount: writeAction.padFrames)
            writeAction.tap?(track, Array(repeating: 0, count: writeAction.padFrames))
        }
        try? writeAction.writer.append(samples: copiedSamples)
        writeAction.tap?(track, copiedSamples)
    }

    private func startDiskSpaceMonitor(directory: URL) {
        diskMonitorTask?.cancel()
        diskMonitorTask = Task { [weak self] in
            var warned = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, self.isRecording else { break }
                guard let available = Self.availableDiskBytes(at: directory) else { continue }
                if available < Self.emergencyStopSpaceBytes {
                    self.onEmergencyStop?("ディスク空き容量が 100MB 未満になったため録音を安全停止しました。")
                    break
                } else if !warned && available < Self.warningSpaceBytes {
                    warned = true
                    self.onDiskSpaceWarning?("ディスク空き容量が 500MB 未満です。空き容量を確認してください。")
                }
            }
        }
    }

    public static func availableDiskBytes(at url: URL) -> Int64? {
        let target = FileManager.default.fileExists(atPath: url.path) ? url : url.deletingLastPathComponent()
        let values = try? target.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}
