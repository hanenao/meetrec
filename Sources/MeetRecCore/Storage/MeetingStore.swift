import Foundation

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
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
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
              let decoded = try? decoder.decode(AppSettings.self, from: data) else {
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

    public func save(_ meeting: Meeting) throws {
        let dir = directoryURL(for: meeting)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let metaData = try encoder.encode(meeting)
        try metaData.write(to: dir.appendingPathComponent("meta.json"), options: .atomic)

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
        guard let entries = try? fm.contentsOfDirectory(
            at: meetingsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var loaded: [Meeting] = []
        for dir in entries {
            let metaURL = dir.appendingPathComponent("meta.json")
            guard let data = try? Data(contentsOf: metaURL),
                  let meeting = try? decoder.decode(Meeting.self, from: data) else {
                continue
            }
            loaded.append(meeting)
        }

        return loaded.sorted { $0.createdAt > $1.createdAt }
    }

    public func delete(_ meeting: Meeting) throws {
        let dir = directoryURL(for: meeting)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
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
        meeting.hasMicAudio = false
        meeting.hasSystemAudio = false
        meeting.updatedAt = Date()
        try save(meeting)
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
