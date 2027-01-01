import Foundation
import os

public struct AudioMeterSnapshot: Sendable, Equatable {
    public let micLevel: Float
    public let systemLevel: Float
    public let micWaveform: [Float]
    public let systemWaveform: [Float]

    public static let defaultHistoryCount = 48

    public static let silent = AudioMeterSnapshot(
        micLevel: 0,
        systemLevel: 0,
        micWaveform: Array(repeating: 0, count: defaultHistoryCount),
        systemWaveform: Array(repeating: 0, count: defaultHistoryCount)
    )
}

public final class AudioLevelMeter: Sendable {
    private struct State {
        var micLevel: Float = 0
        var systemLevel: Float = 0
        var micHistory: [Float]
        var systemHistory: [Float]
    }

    private let historyCount: Int
    private let state: OSAllocatedUnfairLock<State>

    public init(historyCount: Int = AudioMeterSnapshot.defaultHistoryCount) {
        self.historyCount = max(8, historyCount)
        self.state = OSAllocatedUnfairLock(
            initialState: State(
                micHistory: Array(repeating: 0, count: max(8, historyCount)),
                systemHistory: Array(repeating: 0, count: max(8, historyCount))
            )
        )
    }

    public func update(track: AudioTrack, samples: UnsafeBufferPointer<Float>) {
        guard !samples.isEmpty else { return }
        var sumSquares: Float = 0
        for sample in samples {
            sumSquares += sample * sample
        }
        let rms = sqrt(sumSquares / Float(samples.count))
        let normalized = Self.normalizeRMS(rms)

        state.withLock { s in
            switch track {
            case .microphone:
                s.micLevel = normalized
                s.micHistory.removeFirst()
                s.micHistory.append(normalized)
            case .system:
                s.systemLevel = normalized
                s.systemHistory.removeFirst()
                s.systemHistory.append(normalized)
            }
        }
    }

    public func snapshot() -> AudioMeterSnapshot {
        state.withLock { s in
            AudioMeterSnapshot(
                micLevel: s.micLevel,
                systemLevel: s.systemLevel,
                micWaveform: s.micHistory,
                systemWaveform: s.systemHistory
            )
        }
    }

    public func reset() {
        state.withLock { s in
            s.micLevel = 0
            s.systemLevel = 0
            s.micHistory = Array(repeating: 0, count: historyCount)
            s.systemHistory = Array(repeating: 0, count: historyCount)
        }
    }

    /// Converts linear RMS into a perceptually balanced 0...1 level meter value (-55 dBFS .. 0 dBFS).
    public static func normalizeRMS(_ rms: Float) -> Float {
        guard rms > 0.00001 else { return 0 }
        let db = 20.0 * log10(rms)
        let minDb: Float = -55.0
        let clamped = max(minDb, min(0, db))
        return (clamped - minDb) / -minDb
    }
}
