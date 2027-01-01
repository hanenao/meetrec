import Foundation

public enum AudioTrack: String, Codable, Sendable, CaseIterable {
    case microphone
    case system
}

public enum MeetingStatus: String, Codable, Sendable {
    case recording
    case recorded
    case transcribing
    case diarizing
    case aligning
    case summarizing
    case completed
    case failed

    public var displayLabel: String {
        switch self {
        case .recording: return "録音中"
        case .recorded: return "処理待ち"
        case .transcribing: return "文字起こし中"
        case .diarizing: return "話者を判別中"
        case .aligning: return "仕上げ中"
        case .summarizing: return "議事録作成中"
        case .completed: return "完了"
        case .failed: return "エラー"
        }
    }

    public var isProcessing: Bool {
        switch self {
        case .transcribing, .diarizing, .aligning, .summarizing:
            return true
        default:
            return false
        }
    }
}

public struct TranscriptSegment: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let track: AudioTrack
    public let startTime: TimeInterval
    public let endTime: TimeInterval
    public var text: String
    public var speakerID: String
    public var originalSpeakerID: String?

    public init(
        id: UUID = UUID(),
        track: AudioTrack,
        startTime: TimeInterval,
        endTime: TimeInterval,
        text: String,
        speakerID: String,
        originalSpeakerID: String? = nil
    ) {
        self.id = id
        self.track = track
        self.startTime = max(0, startTime)
        self.endTime = max(self.startTime, endTime)
        self.text = text
        self.speakerID = speakerID
        self.originalSpeakerID = originalSpeakerID ?? speakerID
    }
}

public struct SpeakerProfile: Codable, Sendable, Identifiable, Equatable {
    public static let selfID = "self"
    public static let unknownID = "UNKNOWN"

    public let id: String
    public var displayName: String
    public let isSelf: Bool
    public var mergedIntoID: String?
    /// Phase 2 hook: optional WeSpeaker embedding for voiceprint memory.
    public var voiceprintEmbedding: [Float]?

    public init(
        id: String,
        displayName: String,
        isSelf: Bool = false,
        mergedIntoID: String? = nil,
        voiceprintEmbedding: [Float]? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.isSelf = isSelf
        self.mergedIntoID = mergedIntoID
        self.voiceprintEmbedding = voiceprintEmbedding
    }
}

public struct Meeting: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public var title: String
    public let createdAt: Date
    public var updatedAt: Date
    public var durationSeconds: TimeInterval
    public var status: MeetingStatus
    public var lastError: String?
    /// Pipeline stage that failed last, so a retry resumes there instead of redoing finished work.
    public var failedStage: PipelineStartStage?
    public var sttEngineID: String
    public var directoryName: String
    public var hasMicAudio: Bool
    public var hasSystemAudio: Bool
    public var speakers: [SpeakerProfile]
    public var segments: [TranscriptSegment]
    public var summaryMarkdown: String?
    public var templateID: UUID?

    public init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        durationSeconds: TimeInterval = 0,
        status: MeetingStatus = .recorded,
        lastError: String? = nil,
        failedStage: PipelineStartStage? = nil,
        sttEngineID: String = STTEngineType.haasJaV15.rawValue,
        directoryName: String,
        hasMicAudio: Bool = true,
        hasSystemAudio: Bool = true,
        speakers: [SpeakerProfile] = [
            SpeakerProfile(id: SpeakerProfile.selfID, displayName: "自分", isSelf: true)
        ],
        segments: [TranscriptSegment] = [],
        summaryMarkdown: String? = nil,
        templateID: UUID? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.durationSeconds = durationSeconds
        self.status = status
        self.lastError = lastError
        self.failedStage = failedStage
        self.sttEngineID = sttEngineID
        self.directoryName = directoryName
        self.hasMicAudio = hasMicAudio
        self.hasSystemAudio = hasSystemAudio
        self.speakers = speakers
        self.segments = segments
        self.summaryMarkdown = summaryMarkdown
        self.templateID = templateID
    }

    public func displayName(for speakerID: String) -> String {
        if let profile = speakers.first(where: { $0.id == speakerID }) {
            if let merged = profile.mergedIntoID,
                let target = speakers.first(where: { $0.id == merged })
            {
                return target.displayName
            }
            return profile.displayName
        }
        if speakerID == SpeakerProfile.selfID {
            return "自分"
        }
        return speakerID
    }

    /// Stage a retry should resume from. Meetings that failed before `failedStage` existed fall back to
    /// summarization when a transcript is already present, so speaker names are never discarded.
    public var retryStage: PipelineStartStage {
        failedStage ?? (segments.isEmpty ? .fromSTT : .summarizeOnly)
    }

    public var activeSpeakers: [SpeakerProfile] {
        speakers.filter { $0.mergedIntoID == nil }
    }

    public var hasSummary: Bool { summaryMarkdown?.isEmpty == false }

    public func hasAudio(for track: AudioTrack) -> Bool {
        track == .microphone ? hasMicAudio : hasSystemAudio
    }

    /// Each speaker's part (0...1) of the total speaking time, by speaker ID.
    public var speakingShares: [String: Double] {
        let seconds = segments.reduce(into: [String: Double]()) { $0[$1.speakerID, default: 0] += $1.endTime - $1.startTime }
        let total = seconds.values.reduce(0, +)
        return total > 0 ? seconds.mapValues { $0 / total } : [:]
    }

    /// The utterance to highlight at a playback position: the latest one still being spoken, so that a short
    /// interjection does not hide the longer utterance around it. During silence it is the one spoken last.
    public func segmentID(at time: TimeInterval) -> UUID? {
        let started = segments.filter { $0.startTime <= time }
        let spoken = started.filter { time < $0.endTime }
        return (spoken.max { $0.startTime < $1.startTime } ?? started.max { $0.endTime < $1.endTime })?.id
    }
}

public enum TimeFormatting {
    public static func formatTimestamp(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }

    public static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return "\(h)h \(m)m \(s)s"
        } else if m > 0 {
            return "\(m)m \(s)s"
        } else {
            return "\(s)s"
        }
    }

    /// Compact position within a recording for the UI: `0:02`, `1:03:20`.
    public static func shortTimestamp(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// Rounded-down length for the UI: `33秒`, `36分`, `1時間3分`.
    public static func displayDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let (h, m) = (total / 3600, (total % 3600) / 60)
        if h > 0 { return m > 0 ? "\(h)時間\(m)分" : "\(h)時間" }
        return m > 0 ? "\(m)分" : "\(total)秒"
    }
}
