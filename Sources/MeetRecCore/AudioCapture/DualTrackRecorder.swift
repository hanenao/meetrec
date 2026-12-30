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
    private var systemCapture: AnyObject?
    private var micWriter: WAVFileWriter?
    private var systemWriter: WAVFileWriter?
    private var micAligned = false
    private var systemAligned = false
    private var micURL: URL?
    private var systemURL: URL?
    private var activeWarnings: [String] = []
    private var diskMonitorTask: Task<Void, Never>?

    public var onDiskSpaceWarning: (@Sendable (String) -> Void)?
    public var onEmergencyStop: (@Sendable (String) -> Void)?

    public init() {}

    public var isRecording: Bool {
        lock.withLock { isRecordingState }
    }

    public var elapsedSeconds: TimeInterval {
        lock.withLock {
            guard isRecordingState else { return 0 }
            return max(0, ProcessInfo.processInfo.systemUptime - startUptime)
        }
    }

    public func startRecording(in directory: URL) throws {
        let available = Self.availableDiskBytes(at: directory)
        if let available, available < Self.minimumStartSpaceBytes {
            throw DualTrackRecorderError.insufficientDiskSpace(availableMB: Int(available / (1024 * 1024)))
        }

        let micFile = directory.appendingPathComponent("mic.wav")
        let systemFile = directory.appendingPathComponent("system.wav")

        try lock.withLock {
            guard !isRecordingState else { throw DualTrackRecorderError.alreadyRecording }

            let mWriter = try WAVFileWriter(url: micFile, sampleRate: Self.sampleRate)
            let sWriter = try WAVFileWriter(url: systemFile, sampleRate: Self.sampleRate)

            let refUptime = ProcessInfo.processInfo.systemUptime
            self.startUptime = refUptime
            self.micWriter = mWriter
            self.systemWriter = sWriter
            self.micURL = micFile
            self.systemURL = systemFile
            self.micAligned = false
            self.systemAligned = false
            self.activeWarnings = []
            self.meter.reset()

            let mic = MicrophoneCapture(targetSampleRate: Double(Self.sampleRate))
            do {
                try mic.start(referenceStartUptime: refUptime) { [weak self] samples, elapsed in
                    self?.handleSamples(track: .microphone, samples: samples, elapsed: elapsed)
                }
                self.micCapture = mic
            } catch {
                self.activeWarnings.append("マイク録音の開始に失敗しました: \(error.localizedDescription)")
            }

            if #available(macOS 14.2, *) {
                let tap = SystemAudioTapCapture(targetSampleRate: Double(Self.sampleRate))
                do {
                    try tap.start(referenceStartUptime: refUptime) { [weak self] samples, elapsed in
                        self?.handleSamples(track: .system, samples: samples, elapsed: elapsed)
                    }
                    self.systemCapture = tap
                } catch {
                    self.activeWarnings.append("システム音声キャプチャの開始に失敗しました: \(error.localizedDescription)")
                }
            } else {
                try? mWriter.close()
                try? sWriter.close()
                mic.stop()
                throw DualTrackRecorderError.unsupportedOS
            }

            if self.micCapture == nil && self.systemCapture == nil {
                try? mWriter.close()
                try? sWriter.close()
                throw SystemAudioTapError.processTapCreationFailed(-1)
            }

            self.isRecordingState = true
        }

        startDiskSpaceMonitor(directory: directory)
    }

    public func stopRecording() throws -> RecordingResult {
        diskMonitorTask?.cancel()
        diskMonitorTask = nil

        return try lock.withLock {
            guard isRecordingState, let micURL, let systemURL else {
                throw DualTrackRecorderError.notRecording
            }

            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - startUptime)

            micCapture?.stop()
            micCapture = nil

            if #available(macOS 14.2, *), let tap = systemCapture as? SystemAudioTapCapture {
                tap.stop()
            }
            systemCapture = nil

            let hasMic = (micWriter?.totalFramesWritten ?? 0) > 0
            let hasSystem = (systemWriter?.totalFramesWritten ?? 0) > 0

            try micWriter?.close()
            try systemWriter?.close()
            micWriter = nil
            systemWriter = nil

            let warnings = activeWarnings
            activeWarnings = []
            isRecordingState = false
            meter.reset()

            return RecordingResult(
                micURL: micURL,
                systemURL: systemURL,
                durationSeconds: elapsed,
                hasMicAudio: hasMic,
                hasSystemAudio: hasSystem,
                warnings: warnings
            )
        }
    }

    private func handleSamples(track: AudioTrack, samples: UnsafeBufferPointer<Float>, elapsed: TimeInterval) {
        meter.update(track: track, samples: samples)
        let copiedSamples = Array(samples)

        lock.withLock {
            guard isRecordingState else { return }
            let writer: WAVFileWriter?
            let alreadyAligned: Bool

            switch track {
            case .microphone:
                writer = micWriter
                alreadyAligned = micAligned
            case .system:
                writer = systemWriter
                alreadyAligned = systemAligned
            }

            guard let writer else { return }

            // Align initial arrival offset against reference clock t0 if > 50ms
            if !alreadyAligned {
                let sampleDuration = Double(copiedSamples.count) / Double(Self.sampleRate)
                let leadingGap = max(0, elapsed - sampleDuration)
                if leadingGap > 0.05 && leadingGap < 10.0 {
                    let padFrames = Int(leadingGap * Double(Self.sampleRate))
                    try? writer.appendSilence(frameCount: padFrames)
                }
                switch track {
                case .microphone: micAligned = true
                case .system: systemAligned = true
                }
            }

            try? writer.append(samples: copiedSamples)
        }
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
