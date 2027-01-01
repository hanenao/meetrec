import AVFoundation
import Foundation
import os

public enum MicrophoneCaptureError: Error, LocalizedError {
    case invalidInputFormat
    case converterCreationFailed

    public var errorDescription: String? {
        switch self {
        case .invalidInputFormat:
            return "マイクの入力オーディオフォーマットが取得できませんでした。"
        case .converterCreationFailed:
            return "マイク音声のリサンプリングコンバータの作成に失敗しました。"
        }
    }
}

/// Captures microphone audio via AVAudioEngine and resamples to 16 kHz mono Float32.
public final class MicrophoneCapture: @unchecked Sendable {
    public typealias SamplesHandler = @Sendable (UnsafeBufferPointer<Float>, TimeInterval) -> Void

    private struct ObserverBox: @unchecked Sendable {
        let value: NSObjectProtocol
    }

    private let engine = AVAudioEngine()
    private let targetFormat: AVAudioFormat
    private let lock = OSAllocatedUnfairLock()
    private var isRunning = false
    private var configObserver: ObserverBox?
    private var onSamples: SamplesHandler?
    private var startUptime: TimeInterval = 0

    public init(targetSampleRate: Double = 16_000) {
        self.targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: 1,
            interleaved: false
        )!
    }

    deinit {
        stop()
    }

    public func start(
        referenceStartUptime: TimeInterval,
        onSamples: @escaping SamplesHandler
    ) throws {
        let shouldStart = lock.withLock { () -> Bool in
            guard !isRunning else { return false }
            self.onSamples = onSamples
            self.startUptime = referenceStartUptime
            self.isRunning = true
            return true
        }
        guard shouldStart else { return }

        do {
            try installTapAndStart(referenceStartUptime: referenceStartUptime, handler: onSamples)
            let observer = ObserverBox(
                value: NotificationCenter.default.addObserver(
                    forName: .AVAudioEngineConfigurationChange,
                    object: engine,
                    queue: nil
                ) { [weak self] _ in
                    self?.handleConfigurationChange()
                })
            lock.withLock {
                self.configObserver = observer
            }
        } catch {
            lock.withLock {
                self.isRunning = false
                self.onSamples = nil
            }
            throw error
        }
    }

    public func stop() {
        let observer: ObserverBox? = lock.withLock {
            guard isRunning else { return nil }
            isRunning = false
            onSamples = nil
            let obs = configObserver
            configObserver = nil
            return obs
        }
        if let observer {
            NotificationCenter.default.removeObserver(observer.value)
        }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    private func installTapAndStart(
        referenceStartUptime: TimeInterval,
        handler: @escaping SamplesHandler
    ) throws {
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw MicrophoneCaptureError.invalidInputFormat
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw MicrophoneCaptureError.converterCreationFailed
        }

        let targetFormat = self.targetFormat

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { buffer, _ in
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = max(0, now - referenceStartUptime)

            let ratio = targetFormat.sampleRate / inputFormat.sampleRate
            let estimatedCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard
                let outBuffer = AVAudioPCMBuffer(
                    pcmFormat: targetFormat,
                    frameCapacity: max(64, estimatedCapacity)
                )
            else { return }

            var error: NSError?
            var consumed = false
            let status = converter.convert(to: outBuffer, error: &error) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }

            guard status != .error, error == nil,
                outBuffer.frameLength > 0,
                let channelData = outBuffer.floatChannelData?[0]
            else {
                return
            }

            let ptr = UnsafeBufferPointer(start: channelData, count: Int(outBuffer.frameLength))
            handler(ptr, elapsed)
        }

        engine.prepare()
        try engine.start()
    }

    private func handleConfigurationChange() {
        let params: (TimeInterval, SamplesHandler)? = lock.withLock {
            guard isRunning, let handler = onSamples else { return nil }
            return (startUptime, handler)
        }
        guard let (uptime, handler) = params else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? installTapAndStart(referenceStartUptime: uptime, handler: handler)
    }
}
