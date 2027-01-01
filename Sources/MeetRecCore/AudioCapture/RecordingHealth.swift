import Foundation

/// A problem noticed while recording, worded so the user can act before the meeting is over.
public enum RecordingIssue: Sendable, Equatable, Hashable {
    case trackFailedToStart(AudioTrack, detail: String)
    /// Capture is running but has delivered nothing but digital silence since the start (typically a missing permission).
    case noSignal(AudioTrack)
    /// Samples stopped arriving, e.g. after an input device was unplugged.
    case stalled(AudioTrack)

    public var message: String {
        switch self {
        case .trackFailedToStart(.microphone, let detail):
            return "自分の音声（マイク）を録音できていません。\(detail)"
        case .trackFailedToStart(.system, let detail):
            return "相手の音声（システム音声）を録音できていません。\(detail)"
        case .noSignal(.microphone):
            return "マイクが無音のままです。ミュートや入力デバイス、マイク権限を確認してください。"
        case .noSignal(.system):
            return "相手の音声がまだ検出されていません。会議が始まっている場合は、システム設定の「画面収録とシステムオーディオ録音」で MeetRec を許可してください。"
        case .stalled(.microphone):
            return "マイクの音声が途切れています。入力デバイスの接続を確認してください。"
        case .stalled(.system):
            return "システム音声の取得が途切れています。"
        }
    }
}

/// Per-track signal bookkeeping used to detect recordings that silently miss one side of the conversation.
public struct TrackHealth: Sendable, Equatable {
    /// About -80 dBFS: above digital silence, below the noise floor of a real microphone.
    public static let signalThreshold: Float = 0.0001
    public static let micNoSignalSeconds: TimeInterval = 10
    public static let systemNoSignalSeconds: TimeInterval = 30
    public static let stallSeconds: TimeInterval = 5

    public var startFailure: String?
    public var hasSignal = false
    /// Elapsed recording time at which samples last arrived.
    public var lastSampleAt: TimeInterval = 0

    public init(startFailure: String? = nil, hasSignal: Bool = false, lastSampleAt: TimeInterval = 0) {
        self.startFailure = startFailure
        self.hasSignal = hasSignal
        self.lastSampleAt = lastSampleAt
    }

    public mutating func observe(samples: [Float], elapsed: TimeInterval) {
        lastSampleAt = elapsed
        if !hasSignal {
            hasSignal = samples.contains { abs($0) > Self.signalThreshold }
        }
    }

    public func issue(for track: AudioTrack, elapsed: TimeInterval) -> RecordingIssue? {
        if let startFailure {
            return .trackFailedToStart(track, detail: startFailure)
        }
        // Only the microphone delivers samples continuously by nature; nobody speaking is normal for system audio.
        if track == .microphone && elapsed - lastSampleAt > Self.stallSeconds {
            return .stalled(track)
        }
        let limit = track == .microphone ? Self.micNoSignalSeconds : Self.systemNoSignalSeconds
        if !hasSignal && elapsed > limit {
            return .noSignal(track)
        }
        return nil
    }
}
