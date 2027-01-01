import Foundation
import os

public enum WAVFileWriterError: Error, LocalizedError {
    case failedToCreateFile(URL)
    case writerClosed

    public var errorDescription: String? {
        switch self {
        case .failedToCreateFile(let url):
            return "WAV ファイルの作成に失敗しました: \(url.path)"
        case .writerClosed:
            return "WAV ライターはすでにクローズされています。"
        }
    }
}

/// Streams Float32 mono audio samples into a standard 16-bit PCM mono WAV file (default 16 kHz).
/// Periodically updates the RIFF header so recordings remain readable even after an unexpected crash.
public final class WAVFileWriter: @unchecked Sendable {
    public let url: URL
    public let sampleRate: UInt32
    public let channels: UInt16 = 1
    public let bitsPerSample: UInt16 = 16

    private let lock = OSAllocatedUnfairLock()
    private var fileHandle: FileHandle?
    private var dataByteCount: UInt64 = 0
    private var bytesSinceLastHeaderSync: UInt64 = 0
    private let headerSyncThresholdBytes: UInt64

    public init(url: URL, sampleRate: UInt32 = 16_000) throws {
        self.url = url
        self.sampleRate = sampleRate
        // Sync RIFF header roughly every 2 seconds of audio
        self.headerSyncThresholdBytes = UInt64(sampleRate) * 2 * 2

        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        guard fm.createFile(atPath: url.path, contents: nil) else {
            throw WAVFileWriterError.failedToCreateFile(url)
        }

        let handle = try FileHandle(forWritingTo: url)
        self.fileHandle = handle

        let header = Self.makeHeader(
            sampleRate: sampleRate,
            channels: channels,
            bitsPerSample: bitsPerSample,
            dataByteCount: 0
        )
        try handle.write(contentsOf: header)
    }

    deinit {
        try? close()
    }

    public var totalFramesWritten: UInt64 {
        lock.withLock {
            dataByteCount / UInt64(bytesPerFrame)
        }
    }

    public var durationSeconds: TimeInterval {
        Double(totalFramesWritten) / Double(sampleRate)
    }

    private var bytesPerFrame: UInt16 {
        channels * (bitsPerSample / 8)
    }

    public func append(floatSamples: UnsafeBufferPointer<Float>) throws {
        guard !floatSamples.isEmpty else { return }

        var pcmBuffer = Data(capacity: floatSamples.count * MemoryLayout<Int16>.size)
        for sample in floatSamples {
            let clamped = max(-1.0, min(1.0, sample))
            let scaled = clamped >= 1.0 ? Int16.max : Int16(clamped * 32767.0)
            var little = scaled.littleEndian
            withUnsafeBytes(of: &little) { pcmBuffer.append(contentsOf: $0) }
        }

        let bytesToWrite = pcmBuffer
        try lock.withLock {
            guard let handle = fileHandle else {
                throw WAVFileWriterError.writerClosed
            }
            try handle.write(contentsOf: bytesToWrite)
            let written = UInt64(bytesToWrite.count)
            dataByteCount += written
            bytesSinceLastHeaderSync += written

            if bytesSinceLastHeaderSync >= headerSyncThresholdBytes {
                try updateHeaderLocked(handle: handle)
                bytesSinceLastHeaderSync = 0
            }
        }
    }

    public func append(samples: [Float]) throws {
        try samples.withUnsafeBufferPointer { ptr in
            try append(floatSamples: ptr)
        }
    }

    public func appendSilence(frameCount: Int) throws {
        guard frameCount > 0 else { return }
        let zeros = Data(count: frameCount * Int(bytesPerFrame))
        try lock.withLock {
            guard let handle = fileHandle else {
                throw WAVFileWriterError.writerClosed
            }
            try handle.write(contentsOf: zeros)
            dataByteCount += UInt64(zeros.count)
        }
    }

    public func close() throws {
        try lock.withLock {
            guard let handle = fileHandle else { return }
            defer {
                try? handle.close()
                fileHandle = nil
            }
            try updateHeaderLocked(handle: handle)
            try handle.synchronize()
        }
    }

    private func updateHeaderLocked(handle: FileHandle) throws {
        let clampedDataBytes = UInt32(min(dataByteCount, UInt64(UInt32.max - 36)))
        let header = Self.makeHeader(
            sampleRate: sampleRate,
            channels: channels,
            bitsPerSample: bitsPerSample,
            dataByteCount: clampedDataBytes
        )
        let currentOffset = try handle.offset()
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: header)
        try handle.seek(toOffset: currentOffset)
    }

    public static func makeHeader(
        sampleRate: UInt32,
        channels: UInt16,
        bitsPerSample: UInt16,
        dataByteCount: UInt32
    ) -> Data {
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let riffChunkSize = UInt32(36) &+ dataByteCount

        var data = Data(capacity: 44)
        data.append(contentsOf: "RIFF".utf8)
        appendLE(&data, riffChunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE(&data, UInt32(16))  // PCM subchunk size
        appendLE(&data, UInt16(1))  // PCM audio format
        appendLE(&data, channels)
        appendLE(&data, sampleRate)
        appendLE(&data, byteRate)
        appendLE(&data, blockAlign)
        appendLE(&data, bitsPerSample)
        data.append(contentsOf: "data".utf8)
        appendLE(&data, dataByteCount)
        return data
    }

    private static func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
