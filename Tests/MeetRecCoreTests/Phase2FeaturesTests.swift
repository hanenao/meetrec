import FluidAudio
import Foundation
import MeetRecCore
import Testing

@Suite("Phase 2 Feature Tests")
struct Phase2FeaturesTests {
    @Test("VoiceprintStore learns centroid embeddings and auto-labels speakers in TranscriptAligner")
    func voiceprintMemoryAutoLabelsSpeakers() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetrec-vp-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let vpStore = VoiceprintStore(rootDirectory: dir)
        let aliceEmb: [Float] = [1.0, 0.0, 0.0, 0.0]
        let bobEmb: [Float] = [0.0, 1.0, 0.0, 0.0]

        try vpStore.upsert(displayName: "アリス", embedding: aliceEmb)
        try vpStore.upsert(displayName: "アリス", embedding: [0.98, 0.05, 0.0, 0.0])
        let all = vpStore.loadAll()
        #expect(all.count == 1)
        #expect(all[0].sampleCount == 2)

        let systemSegs = [
            TranscriptSegment(track: .system, startTime: 1.0, endTime: 3.0, text: "こんにちは", speakerID: "UNKNOWN"),
            TranscriptSegment(track: .system, startTime: 4.0, endTime: 6.0, text: "よろしく", speakerID: "UNKNOWN"),
        ]
        let diarSegs = [
            DiarizationSegment(speakerID: "raw_0", startTime: 0.5, endTime: 3.5, embedding: [0.99, 0.02, 0.0, 0.0]),
            DiarizationSegment(speakerID: "raw_1", startTime: 3.8, endTime: 6.5, embedding: bobEmb),
        ]

        let aligned = TranscriptAligner.alignAndMerge(
            micSegments: [],
            systemSegments: systemSegs,
            diarizationSegments: diarSegs,
            selfDisplayName: "自分",
            voiceprintStore: vpStore,
            voiceprintThreshold: 0.72
        )

        #expect(aligned.speakers.contains(where: { $0.displayName == "アリス" }))
        #expect(aligned.speakers.contains(where: { $0.displayName == "Speaker 1" }))
    }

    @Test("ParakeetEngine groups token timings into sentence and pause segments")
    func parakeetTokenGrouping() {
        let timings = [
            TokenTiming(token: "▁Hello", tokenId: 1, startTime: 0.0, endTime: 0.3, confidence: 0.99),
            TokenTiming(token: "▁world.", tokenId: 2, startTime: 0.3, endTime: 0.7, confidence: 0.99),
            TokenTiming(token: "▁Next", tokenId: 3, startTime: 2.0, endTime: 2.3, confidence: 0.95),
            TokenTiming(token: "▁topic", tokenId: 4, startTime: 2.3, endTime: 2.7, confidence: 0.95),
        ]

        let segments = ParakeetEngine.buildSegments(
            from: timings,
            fallbackText: "",
            fallbackDuration: 3.0,
            track: .system,
            defaultSpeakerID: "SPEAKER_01"
        )

        #expect(segments.count == 2)
        #expect(segments[0].text == "Hello world.")
        #expect(segments[0].startTime == 0.0)
        #expect(segments[1].text == "Next topic")
        #expect(segments[1].startTime == 2.0)
    }

    @Test("VocabularyPostProcessor normalizes aliases and formats Haas keywords")
    func customVocabularyProcessing() {
        let entry = VocabularyEntry(
            term: "MeetRec",
            reading: "ミートレック",
            aliases: ["ミートレック", "meet rec"]
        )
        #expect(entry.haasKeywordFormat == "MeetRec=ミートレック")

        let segs = [
            TranscriptSegment(
                track: .microphone,
                startTime: 0,
                endTime: 2,
                text: "今日はミートレックと meet rec の仕様を確認します。",
                speakerID: "self"
            )
        ]
        let processed = VocabularyPostProcessor.apply(entries: [entry], to: segs)
        #expect(processed[0].text == "今日はMeetRecと MeetRec の仕様を確認します。")
    }

    @Test("AutoExporter writes per-meeting files and appends cleanly to Obsidian Daily Notes")
    func autoExporterModes() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetrec-export-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let date = Date(timeIntervalSince1970: 1_767_056_400)  // fixed date
        let meeting1 = Meeting(
            title: "朝会",
            createdAt: date,
            durationSeconds: 300,
            directoryName: "m1",
            segments: [
                TranscriptSegment(track: .microphone, startTime: 1, endTime: 4, text: "進捗順調です", speakerID: "self")
            ],
            summaryMarkdown: "- 順調"
        )
        let meeting2 = Meeting(
            title: "設計レビュー",
            createdAt: date.addingTimeInterval(3600),
            durationSeconds: 600,
            directoryName: "m2",
            segments: [
                TranscriptSegment(track: .microphone, startTime: 2, endTime: 5, text: "アーキテクチャ確定", speakerID: "self")
            ],
            summaryMarkdown: "- 方針決定"
        )

        // Mode 1: per-meeting
        let perResult = try AutoExporter.export(
            meeting: meeting1,
            directoryPath: dir.path,
            mode: .perMeeting,
            obsidianVaultName: "WorkVault"
        )
        #expect(FileManager.default.fileExists(atPath: perResult.destinationURL.path))
        #expect(perResult.obsidianOpenURL?.absoluteString.contains("obsidian://open") == true)
        #expect(perResult.obsidianOpenURL?.absoluteString.contains("vault=WorkVault") == true)

        // Mode 2: Daily Note append (2 meetings appended to same day file)
        let daily1 = try AutoExporter.export(
            meeting: meeting1,
            directoryPath: dir.path,
            mode: .dailyNoteAppend,
            dailyNoteFilenameFormat: "yyyy-MM-dd.md"
        )
        let daily2 = try AutoExporter.export(
            meeting: meeting2,
            directoryPath: dir.path,
            mode: .dailyNoteAppend,
            dailyNoteFilenameFormat: "yyyy-MM-dd.md"
        )
        #expect(daily1.destinationURL == daily2.destinationURL)
        let content = try String(contentsOf: daily2.destinationURL, encoding: .utf8)
        #expect(content.contains("朝会"))
        #expect(content.contains("設計レビュー"))
        #expect(content.contains("進捗順調です"))
        #expect(content.contains("アーキテクチャ確定"))
    }

    @Test("MonitoredMeetingAppCatalog identifies conferencing apps and browsers")
    func meetingAppCatalogMatching() {
        let zoom = MonitoredMeetingAppCatalog.match(bundleID: "us.zoom.xos")
        #expect(zoom != nil)
        #expect(zoom?.isBrowser == false)

        let chrome = MonitoredMeetingAppCatalog.match(bundleID: "com.google.Chrome")
        #expect(chrome != nil)
        #expect(chrome?.isBrowser == true)

        #expect(MonitoredMeetingAppCatalog.match(bundleID: "com.apple.TextEdit") == nil)
    }

    @Test("DownloadProgressParser extracts CLI percentages and computes disk growth fraction")
    func downloadProgressParsing() {
        #expect(DownloadProgressParser.parsePercentage(from: "Downloading 42% ...") == 0.42)
        #expect(DownloadProgressParser.parsePercentage(from: "  12.5%   68.4% done") == 0.684)
        #expect(DownloadProgressParser.parsePercentage(from: "no percent here") == nil)

        #expect(DownloadProgressParser.diskGrowthFraction(deltaBytes: 0, estimatedBytes: 1000) == 0)
        #expect(DownloadProgressParser.diskGrowthFraction(deltaBytes: 500, estimatedBytes: 1000) == 0.5)
        #expect(DownloadProgressParser.diskGrowthFraction(deltaBytes: 2000, estimatedBytes: 1000) == 0.98)
    }

    @Test("ModelManager resolves FluidAudio Parakeet folder name and detects incomplete downloads")
    func modelManagerParakeetPathAndIncompleteCheck() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetrec-mm-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try MeetingStore(rootDirectory: root)
        let manager = ModelManager(store: store)
        #expect(manager.parakeetModelsDirectory.lastPathComponent == "parakeet-tdt-0.6b-v3")

        let dummyDir = manager.whisperModelsDirectory
        try FileManager.default.createDirectory(at: dummyDir, withIntermediateDirectories: true)
        let incompleteFile = dummyDir.appendingPathComponent("weight.bin.incomplete")
        try Data("partial".utf8).write(to: incompleteFile)
        #expect(ModelManager.containsIncompleteDownload(in: dummyDir) == true)

        try FileManager.default.removeItem(at: incompleteFile)
        #expect(ModelManager.containsIncompleteDownload(in: dummyDir) == false)
    }
}
