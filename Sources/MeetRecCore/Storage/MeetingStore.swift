import Foundation

public enum MeetingStoreError: Error, LocalizedError, Equatable {
    /// The meeting's directory no longer exists (e.g. deleted by the user while it was being processed).
    case meetingNotFound

    public var errorDescription: String? {
        switch self {
        case .meetingNotFound:
            return "会議データが見つかりません（削除された可能性があります）。"
        }
    }
}

/// Local file-based meeting & settings repository.
/// Layout:
///   <root>/settings.json
///   <root>/models/
///   <root>/bin/
///   <root>/meetings/<yyyy-MM-dd_HHmmss_uuid>/
///       meta.json, mic.wav, system.wav, transcript.json, summary.md, export.md
public final class MeetingStore: Sendable {
    public let rootDirectory: URL
    public let meetingsDirectory: URL
    public let modelsDirectory: URL
    public let binDirectory: URL
    public let settingsURL: URL

    /// Serializes read-modify-write of meeting files between the UI (edits) and the background pipeline.
    private let writeLock = NSLock()

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public init(rootDirectory: URL? = nil) throws {
        let root: URL
        if let rootDirectory {
            root = rootDirectory
        } else {
            let appSupport =
                FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            root = appSupport.appendingPathComponent("MeetRec", isDirectory: true)
        }

        self.rootDirectory = root
        self.meetingsDirectory = root.appendingPathComponent("meetings", isDirectory: true)
        self.modelsDirectory = root.appendingPathComponent("models", isDirectory: true)
        self.binDirectory = root.appendingPathComponent("bin", isDirectory: true)
        self.settingsURL = root.appendingPathComponent("settings.json")

        let fm = FileManager.default
        try fm.createDirectory(at: meetingsDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: binDirectory, withIntermediateDirectories: true)
    }

    // MARK: - Settings

    public func loadSettings() -> AppSettings {
        guard let data = try? Data(contentsOf: settingsURL),
            let decoded = try? decoder.decode(AppSettings.self, from: data)
        else {
            return AppSettings()
        }
        return decoded
    }

    public func saveSettings(_ settings: AppSettings) throws {
        let data = try encoder.encode(settings)
        try data.write(to: settingsURL, options: .atomic)
    }

    // MARK: - Meeting Directories & Paths

    public func createNewMeeting(title: String? = nil, sttEngineID: String, selfDisplayName: String) throws -> Meeting {
        let now = Date()
        let id = UUID()
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd_HHmmss"
        let dirName = "\(df.string(from: now))_\(id.uuidString.prefix(8))"

        let titleDF = DateFormatter()
        titleDF.dateFormat = "yyyy/MM/dd HH:mm"
        let finalTitle = title ?? "会議 \(titleDF.string(from: now))"

        let meeting = Meeting(
            id: id,
            title: finalTitle,
            createdAt: now,
            updatedAt: now,
            status: .recording,
            sttEngineID: sttEngineID,
            directoryName: dirName,
            speakers: [
                SpeakerProfile(id: SpeakerProfile.selfID, displayName: selfDisplayName, isSelf: true)
            ]
        )

        let dir = directoryURL(for: meeting)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try save(meeting)
        return meeting
    }

    public func directoryURL(for meeting: Meeting) -> URL {
        meetingsDirectory.appendingPathComponent(meeting.directoryName, isDirectory: true)
    }

    public func micAudioURL(for meeting: Meeting) -> URL {
        directoryURL(for: meeting).appendingPathComponent("mic.wav")
    }

    public func systemAudioURL(for meeting: Meeting) -> URL {
        directoryURL(for: meeting).appendingPathComponent("system.wav")
    }

    public func exportMarkdownURL(for meeting: Meeting) -> URL {
        directoryURL(for: meeting).appendingPathComponent("export.md")
    }

    public func intermediateURL(for meeting: Meeting, filename: String) -> URL {
        directoryURL(for: meeting).appendingPathComponent(filename)
    }

    // MARK: - CRUD

    /// Writes the whole meeting, creating its directory if needed.
    /// To change an existing meeting use `update(_:_:)`, which neither loses concurrent edits nor revives a deleted one.
    public func save(_ meeting: Meeting) throws {
        try writeLock.withLock {
            let dir = directoryURL(for: meeting)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try writeFiles(for: meeting, in: dir)
        }
    }

    /// Atomically applies `mutate` to the latest on-disk version of the meeting and returns the result.
    /// Throws `MeetingStoreError.meetingNotFound` if the meeting has been deleted.
    @discardableResult
    public func update(_ meeting: Meeting, _ mutate: (inout Meeting) throws -> Void) throws -> Meeting {
        try writeLock.withLock {
            var latest = try readMeeting(in: directoryURL(for: meeting))
            try mutate(&latest)
            latest.updatedAt = Date()
            try writeFiles(for: latest, in: directoryURL(for: meeting))
            return latest
        }
    }

    /// Loads the latest on-disk version, or `nil` if the meeting has been deleted.
    public func reload(_ meeting: Meeting) -> Meeting? {
        writeLock.withLock { try? readMeeting(in: directoryURL(for: meeting)) }
    }

    /// Utterances of both tracks as transcribed, before neighbouring ones by the same speaker were joined.
    public func loadOriginalUtterances(for meeting: Meeting) -> [TranscriptSegment] {
        ["mic_segments.json", "system_segments.json"].flatMap {
            loadIntermediate([TranscriptSegment].self, filename: $0, for: meeting) ?? []
        }
    }

    public func exists(_ meeting: Meeting) -> Bool {
        FileManager.default.fileExists(atPath: metaURL(in: directoryURL(for: meeting)).path)
    }

    private func metaURL(in dir: URL) -> URL {
        dir.appendingPathComponent("meta.json")
    }

    private func readMeeting(in dir: URL) throws -> Meeting {
        let url = metaURL(in: dir)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MeetingStoreError.meetingNotFound
        }
        return try decoder.decode(Meeting.self, from: Data(contentsOf: url))
    }

    private func writeFiles(for meeting: Meeting, in dir: URL) throws {
        let metaData = try encoder.encode(meeting)
        try metaData.write(to: metaURL(in: dir), options: .atomic)

        let transcriptData = try encoder.encode(meeting.segments)
        try transcriptData.write(to: dir.appendingPathComponent("transcript.json"), options: .atomic)

        if let summary = meeting.summaryMarkdown {
            try summary.write(to: dir.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
        }

        if !meeting.segments.isEmpty || meeting.summaryMarkdown != nil {
            try MarkdownExporter.write(meeting: meeting, to: exportMarkdownURL(for: meeting))
        }
    }

    public func loadAllMeetings() -> [Meeting] {
        let fm = FileManager.default
        guard
            let entries = try? fm.contentsOfDirectory(
                at: meetingsDirectory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return []
        }

        var loaded: [Meeting] = []
        for dir in entries {
            let metaURL = dir.appendingPathComponent("meta.json")
            guard let data = try? Data(contentsOf: metaURL),
                let meeting = try? decoder.decode(Meeting.self, from: data)
            else {
                continue
            }
            loaded.append(meeting)
        }

        return loaded.sorted { $0.createdAt > $1.createdAt }
    }

    /// Moves the meeting's directory to the Trash so an accidental deletion can be undone from Finder.
    public func moveToTrash(_ meeting: Meeting) throws {
        try writeLock.withLock {
            let dir = directoryURL(for: meeting)
            if FileManager.default.fileExists(atPath: dir.path) {
                try FileManager.default.trashItem(at: dir, resultingItemURL: nil)
            }
        }
    }

    public func deleteAudioFiles(for meeting: inout Meeting) throws {
        let fm = FileManager.default
        let mic = micAudioURL(for: meeting)
        let sys = systemAudioURL(for: meeting)
        if fm.fileExists(atPath: mic.path) {
            try fm.removeItem(at: mic)
        }
        if fm.fileExists(atPath: sys.path) {
            try fm.removeItem(at: sys)
        }
        meeting = try update(meeting) {
            $0.hasMicAudio = false
            $0.hasSystemAudio = false
        }
    }

    public func saveIntermediate<T: Encodable>(_ value: T, filename: String, for meeting: Meeting) throws {
        let url = intermediateURL(for: meeting, filename: filename)
        let data = try encoder.encode(value)
        try data.write(to: url, options: .atomic)
    }

    public func loadIntermediate<T: Decodable>(_ type: T.Type, filename: String, for meeting: Meeting) -> T? {
        let url = intermediateURL(for: meeting, filename: filename)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(T.self, from: data)
    }
}
