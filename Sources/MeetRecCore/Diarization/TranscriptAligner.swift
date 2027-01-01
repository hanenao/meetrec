import Foundation

public struct AlignmentResult: Sendable, Equatable {
    public let segments: [TranscriptSegment]
    public let speakers: [SpeakerProfile]
}

/// Aligns system-audio STT segments against diarization intervals, combines them with microphone ("self") segments,
/// merges adjacent micro-segments by the same speaker, and handles one-click speaker merging.
public enum TranscriptAligner {
    public static func alignAndMerge(
        micSegments: [TranscriptSegment],
        systemSegments: [TranscriptSegment],
        diarizationSegments: [DiarizationSegment],
        selfDisplayName: String = "自分",
        voiceprintStore: VoiceprintStore? = nil,
        voiceprintThreshold: Float = 0.72,
        nearestFallbackThreshold: TimeInterval = 1.5,
        consecutiveMergeGap: TimeInterval = 0.8
    ) -> AlignmentResult {
        var speakerEmbeddings: [String: [Float]] = [:]
        for dSeg in diarizationSegments {
            if let emb = dSeg.embedding, speakerEmbeddings[dSeg.speakerID] == nil {
                speakerEmbeddings[dSeg.speakerID] = emb
            }
        }

        // Normalize raw diarization speaker IDs in order of first appearance -> Speaker 1, Speaker 2, ...
        var normalizedIDMap: [String: String] = [:]
        var nextSpeakerIndex = 1
        func canonicalID(for rawID: String) -> String {
            if let existing = normalizedIDMap[rawID] {
                return existing
            }
            let assigned = speakerID(number: nextSpeakerIndex)
            nextSpeakerIndex += 1
            normalizedIDMap[rawID] = assigned
            return assigned
        }

        let alignedSystem: [TranscriptSegment] = systemSegments.map { seg in
            var copy = seg
            if diarizationSegments.isEmpty {
                copy.speakerID = "SPEAKER_01"
                copy.originalSpeakerID = "SPEAKER_01"
                return copy
            }

            if let matched = bestSpeaker(
                for: seg,
                in: diarizationSegments,
                nearestFallbackThreshold: nearestFallbackThreshold
            ) {
                let cid = canonicalID(for: matched)
                copy.speakerID = cid
                copy.originalSpeakerID = cid
            } else {
                copy.speakerID = SpeakerProfile.unknownID
                copy.originalSpeakerID = SpeakerProfile.unknownID
            }
            return copy
        }

        let normalizedMic: [TranscriptSegment] = micSegments.map { seg in
            var copy = seg
            copy.speakerID = SpeakerProfile.selfID
            copy.originalSpeakerID = SpeakerProfile.selfID
            return copy
        }

        let combined = (normalizedMic + alignedSystem).sorted { lhs, rhs in
            if lhs.startTime != rhs.startTime {
                return lhs.startTime < rhs.startTime
            }
            return lhs.endTime < rhs.endTime
        }

        let merged = mergeConsecutiveSegments(combined, maxGap: consecutiveMergeGap)

        // Build speaker profiles
        var speakers: [SpeakerProfile] = [
            SpeakerProfile(id: SpeakerProfile.selfID, displayName: selfDisplayName, isSelf: true)
        ]

        var seenRemoteIDs: [String] = []
        for seg in merged where seg.speakerID != SpeakerProfile.selfID {
            if !seenRemoteIDs.contains(seg.speakerID) {
                seenRemoteIDs.append(seg.speakerID)
            }
        }

        let reverseMap = Dictionary(uniqueKeysWithValues: normalizedIDMap.map { ($1, $0) })
        var remoteDisplayIdx = 1
        var usedVoiceprintNames = Set<String>()

        for id in seenRemoteIDs {
            let rawKey = reverseMap[id]
            let emb = rawKey.flatMap { speakerEmbeddings[$0] }

            var resolvedName: String?
            if id != SpeakerProfile.unknownID,
                let emb,
                let vpStore = voiceprintStore,
                let match = vpStore.match(embedding: emb, threshold: voiceprintThreshold),
                !usedVoiceprintNames.contains(match.record.displayName)
            {
                resolvedName = match.record.displayName
                usedVoiceprintNames.insert(match.record.displayName)
            }

            let name: String
            if let resolvedName {
                name = resolvedName
            } else if id == SpeakerProfile.unknownID {
                name = "不明な話者"
            } else {
                name = "Speaker \(remoteDisplayIdx)"
                remoteDisplayIdx += 1
            }

            speakers.append(
                SpeakerProfile(
                    id: id,
                    displayName: name,
                    isSelf: false,
                    voiceprintEmbedding: emb
                )
            )
        }

        return AlignmentResult(segments: merged, speakers: speakers)
    }

    /// Merges sourceSpeakerID into targetSpeakerID across segments and marks source profile as merged.
    public static func mergeSpeaker(
        sourceID: String,
        into targetID: String,
        meeting: inout Meeting
    ) {
        guard sourceID != targetID, sourceID != SpeakerProfile.selfID else { return }

        for idx in meeting.segments.indices {
            if meeting.segments[idx].speakerID == sourceID {
                meeting.segments[idx].speakerID = targetID
            }
        }

        for idx in meeting.speakers.indices {
            if meeting.speakers[idx].id == sourceID {
                meeting.speakers[idx].mergedIntoID = targetID
            } else if meeting.speakers[idx].mergedIntoID == sourceID {
                meeting.speakers[idx].mergedIntoID = targetID
            }
        }

        meeting.updatedAt = Date()
    }

    /// Changes who said a single utterance.
    public static func assignSpeaker(segmentID: UUID, to speakerID: String, meeting: inout Meeting) {
        guard meeting.activeSpeakers.contains(where: { $0.id == speakerID }),
            let idx = meeting.segments.firstIndex(where: { $0.id == segmentID })
        else { return }
        meeting.segments[idx].speakerID = speakerID
        meeting.updatedAt = Date()
    }

    /// Adds a speaker the diarization did not find and returns it.
    public static func addSpeaker(to meeting: inout Meeting) -> SpeakerProfile {
        // Skip every number already used as an ID or a name, including merged speakers.
        var number = 1
        while meeting.speakers.contains(where: {
            $0.id == speakerID(number: number) || $0.displayName == "Speaker \(number)"
        }) {
            number += 1
        }
        let profile = SpeakerProfile(id: speakerID(number: number), displayName: "Speaker \(number)")
        meeting.speakers.append(profile)
        return profile
    }

    /// The utterances that `alignAndMerge` joined into `segment`, or an empty array if it is a single one.
    /// - Parameter original: the saved transcription result of the segment's track.
    public static func utterances(in segment: TranscriptSegment, original: [TranscriptSegment]) -> [TranscriptSegment] {
        let parts =
            original
            .filter { $0.track == segment.track && $0.startTime >= segment.startTime && $0.endTime <= segment.endTime }
            .sorted { $0.startTime < $1.startTime }
        guard parts.count > 1,
            parts.dropFirst().reduce(parts[0].text, { joinText($0, $1.text) }) == segment.text
        else { return [] }
        return parts
    }

    /// Splits a joined segment back into its utterances so each can be given its own speaker.
    public static func splitSegment(segmentID: UUID, original: [TranscriptSegment], meeting: inout Meeting) {
        guard let idx = meeting.segments.firstIndex(where: { $0.id == segmentID }) else { return }
        let segment = meeting.segments[idx]
        let parts = utterances(in: segment, original: original).map { part in
            var copy = part
            copy.speakerID = segment.speakerID
            copy.originalSpeakerID = segment.originalSpeakerID
            return copy
        }
        guard !parts.isEmpty else { return }
        meeting.segments.replaceSubrange(idx...idx, with: parts)
        meeting.updatedAt = Date()
    }

    private static func speakerID(number: Int) -> String {
        "SPEAKER_\(String(format: "%02d", number))"
    }

    /// Renames a speaker's display name.
    public static func renameSpeaker(
        speakerID: String,
        newName: String,
        meeting: inout Meeting
    ) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let idx = meeting.speakers.firstIndex(where: { $0.id == speakerID }) {
            meeting.speakers[idx].displayName = trimmed
            meeting.updatedAt = Date()
        }
    }

    private static func bestSpeaker(
        for segment: TranscriptSegment,
        in diarization: [DiarizationSegment],
        nearestFallbackThreshold: TimeInterval
    ) -> String? {
        var overlapBySpeaker: [String: TimeInterval] = [:]

        for dSeg in diarization {
            let overlapStart = max(segment.startTime, dSeg.startTime)
            let overlapEnd = min(segment.endTime, dSeg.endTime)
            let overlap = overlapEnd - overlapStart
            if overlap > 0 {
                overlapBySpeaker[dSeg.speakerID, default: 0] += overlap
            }
        }

        if let best = overlapBySpeaker.max(by: { $0.value < $1.value }) {
            return best.key
        }

        // Nearest fallback for short utterances without direct overlap
        let mid = (segment.startTime + segment.endTime) / 2.0
        var nearestSpeaker: String?
        var minDistance = TimeInterval.greatestFiniteMagnitude

        for dSeg in diarization {
            let dist: TimeInterval
            if mid < dSeg.startTime {
                dist = dSeg.startTime - mid
            } else if mid > dSeg.endTime {
                dist = mid - dSeg.endTime
            } else {
                dist = 0
            }
            if dist < minDistance {
                minDistance = dist
                nearestSpeaker = dSeg.speakerID
            }
        }

        return minDistance <= nearestFallbackThreshold ? nearestSpeaker : nil
    }

    private static func mergeConsecutiveSegments(
        _ segments: [TranscriptSegment],
        maxGap: TimeInterval
    ) -> [TranscriptSegment] {
        guard !segments.isEmpty else { return [] }
        var result: [TranscriptSegment] = [segments[0]]

        for seg in segments.dropFirst() {
            if let last = result.last,
                last.speakerID == seg.speakerID,
                last.track == seg.track,
                (seg.startTime - last.endTime) <= maxGap
            {
                let joinedText = joinText(last.text, seg.text)
                result[result.count - 1] = TranscriptSegment(
                    id: last.id,
                    track: last.track,
                    startTime: last.startTime,
                    endTime: max(last.endTime, seg.endTime),
                    text: joinedText,
                    speakerID: last.speakerID,
                    originalSpeakerID: last.originalSpeakerID
                )
            } else {
                result.append(seg)
            }
        }

        return result
    }

    private static func joinText(_ a: String, _ b: String) -> String {
        guard let lastChar = a.last, let firstChar = b.first else {
            return a + b
        }
        // Insert a space between ASCII words, omit space for Japanese/CJK text
        if lastChar.isASCII && firstChar.isASCII && !lastChar.isWhitespace && !firstChar.isWhitespace {
            return "\(a) \(b)"
        }
        return a + b
    }
}
