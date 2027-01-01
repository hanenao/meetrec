import Foundation

public struct VoiceprintRecord: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public var displayName: String
    /// L2-normalized centroid WeSpeaker embedding.
    public var centroidEmbedding: [Float]
    public var sampleCount: Int
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        displayName: String,
        centroidEmbedding: [Float],
        sampleCount: Int = 1,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.displayName = displayName
        self.centroidEmbedding = VoiceprintMath.l2Normalize(centroidEmbedding)
        self.sampleCount = max(1, sampleCount)
        self.updatedAt = updatedAt
    }
}

public struct VoiceprintMatch: Sendable, Equatable {
    public let record: VoiceprintRecord
    public let similarity: Float
}

public enum VoiceprintMath {
    public static func l2Normalize(_ v: [Float]) -> [Float] {
        guard !v.isEmpty else { return [] }
        var sumSq: Float = 0
        for x in v { sumSq += x * x }
        let norm = sqrt(sumSq)
        guard norm > 1e-8 else { return v }
        return v.map { $0 / norm }
    }

    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        var normA: Float = 0
        var normB: Float = 0
        for i in 0..<a.count {
            dot += a[i] * b[i]
            normA += a[i] * a[i]
            normB += b[i] * b[i]
        }
        let denom = sqrt(normA) * sqrt(normB)
        guard denom > 1e-8 else { return 0 }
        return dot / denom
    }

    public static func runningCentroid(existing: [Float], existingCount: Int, newSample: [Float]) -> [Float] {
        let normNew = l2Normalize(newSample)
        guard existing.count == normNew.count, existingCount > 0 else {
            return normNew
        }
        let weight = Float(existingCount)
        let combined = zip(existing, normNew).map { ($0 * weight + $1) / (weight + 1.0) }
        return l2Normalize(combined)
    }
}

/// Persists locally learned speaker voiceprints (WeSpeaker embeddings) for automatic speaker labeling in future meetings.
public final class VoiceprintStore: Sendable {
    public let fileURL: URL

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

    public init(rootDirectory: URL) {
        self.fileURL = rootDirectory.appendingPathComponent("voiceprints.json")
    }

    public func loadAll() -> [VoiceprintRecord] {
        guard let data = try? Data(contentsOf: fileURL),
            let records = try? decoder.decode([VoiceprintRecord].self, from: data)
        else {
            return []
        }
        return records.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func saveAll(_ records: [VoiceprintRecord]) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try encoder.encode(records)
        try data.write(to: fileURL, options: .atomic)
    }

    /// Registers or updates a voiceprint by speaker display name using a running L2-normalized centroid.
    @discardableResult
    public func upsert(displayName: String, embedding: [Float]) throws -> VoiceprintRecord {
        let cleanName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !embedding.isEmpty else {
            return VoiceprintRecord(displayName: cleanName, centroidEmbedding: embedding)
        }

        var records = loadAll()
        if let idx = records.firstIndex(where: { $0.displayName.caseInsensitiveCompare(cleanName) == .orderedSame }) {
            let existing = records[idx]
            let updatedCentroid = VoiceprintMath.runningCentroid(
                existing: existing.centroidEmbedding,
                existingCount: existing.sampleCount,
                newSample: embedding
            )
            let updated = VoiceprintRecord(
                id: existing.id,
                displayName: cleanName,
                centroidEmbedding: updatedCentroid,
                sampleCount: existing.sampleCount + 1,
                updatedAt: Date()
            )
            records[idx] = updated
            try saveAll(records)
            return updated
        } else {
            let created = VoiceprintRecord(
                displayName: cleanName,
                centroidEmbedding: embedding
            )
            records.insert(created, at: 0)
            try saveAll(records)
            return created
        }
    }

    public func match(embedding: [Float], threshold: Float = 0.72) -> VoiceprintMatch? {
        guard !embedding.isEmpty else { return nil }
        let normalized = VoiceprintMath.l2Normalize(embedding)
        let records = loadAll()
        var best: VoiceprintMatch?
        for record in records {
            let sim = VoiceprintMath.cosineSimilarity(normalized, record.centroidEmbedding)
            if sim >= threshold {
                if best == nil || sim > best!.similarity {
                    best = VoiceprintMatch(record: record, similarity: sim)
                }
            }
        }
        return best
    }

    public func rename(id: UUID, newName: String) throws {
        let cleanName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }
        var records = loadAll()
        if let idx = records.firstIndex(where: { $0.id == id }) {
            records[idx].displayName = cleanName
            records[idx].updatedAt = Date()
            try saveAll(records)
        }
    }

    public func delete(id: UUID) throws {
        var records = loadAll()
        records.removeAll { $0.id == id }
        try saveAll(records)
    }

    public func clearAll() throws {
        try saveAll([])
    }
}
