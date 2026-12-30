import Foundation
import GRDB
import CoreLocation

/// Hybrid on-device search over the region's `search.sqlite`.
///
/// The index (built by scripts/search/build_search_index.py) contains:
///   place(id, osm_type, osm_id, name, category, lat, lon, address, semantic_hints)
///   place_fts — FTS5(name, category, address, semantic_hints) with trigram tokenizer
///   embedding(place_id INTEGER PRIMARY KEY, dim INTEGER, vec BLOB)  — float16, optional
///
/// Query flow: keyword (FTS5) + semantic (cosine over embeddings) → reciprocal-rank fusion.
public final class SearchService {
    private let db: DatabaseQueue

    public init(region: InstalledRegion) throws {
        let path = region.directoryURL.appendingPathComponent("search.sqlite").path
        db = try DatabaseQueue(path: path, readOnly: true)
    }

    public func search(_ query: String, limit: Int = 20) -> [SearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let keywords = keywordHits(trimmed, limit: limit)
        let semantic = semanticHits(trimmed, limit: limit)
        return SemanticRanker.fuse(keyword: keywords, semantic: semantic, limit: limit)
    }

    // MARK: - Keyword (FTS5, typo-tolerant via trigram)

    private func keywordHits(_ query: String, limit: Int) -> [SearchHit] {
        // Escape FTS5 syntax; fall back to a LIKE scan when trigram minimums aren't met.
        let ftsQuery = query
            .replacingOccurrences(of: "\"", with: "\"\"")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { $0.count >= 3 }
            .map { "\"\($0)\"*" }
            .joined(separator: " OR ")

        var hits: [SearchHit] = []
        if !ftsQuery.isEmpty {
            hits = (try? ftsRows(matching: ftsQuery, limit: limit)) ?? []
        }
        if hits.isEmpty {
            hits = (try? likeRows(matching: query, limit: limit)) ?? []
        }
        return hits
    }

    private func ftsRows(matching ftsQuery: String, limit: Int) throws -> [SearchHit] {
        let sql = """
        SELECT p.id, p.osm_type, p.osm_id, p.name, p.category, p.lat, p.lon,
               p.address, p.semantic_hints, bm25(place_fts) AS rank
        FROM place_fts f
        JOIN place p ON p.id = f.rowid
        WHERE place_fts MATCH ?
        ORDER BY rank
        LIMIT ?
        """
        return try db.read { db in
            try Row.fetchAll(db, sql: sql, arguments: [ftsQuery, limit]).map { row in
                SearchHit(place: place(row: row), origin: .keyword, score: -row["rank"])
            }
        }
    }

    private func likeRows(matching query: String, limit: Int) throws -> [SearchHit] {
        let pattern = "%\(query)%"
        return try db.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT * FROM place WHERE name LIKE ? OR semantic_hints LIKE ? LIMIT ?",
                arguments: [pattern, pattern, limit]
            ).map { row in
                SearchHit(place: place(row: row), origin: .keyword, score: 0)
            }
        }
    }

    // MARK: - Semantic (embedding cosine)

    private func semanticHits(_ query: String, limit: Int) -> [SearchHit] {
        guard let queryVec = QueryEmbedder.embed(query) else { return [] }
        return (try? cosineRows(queryVec: queryVec, limit: limit)) ?? []
    }

    private func cosineRows(queryVec: [Float], limit: Int) throws -> [SearchHit] {
        try db.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT p.*, e.dim, e.vec FROM embedding e JOIN place p ON p.id = e.place_id"
            )
            var scored: [(SearchHit, Double)] = []
            for row in rows {
                guard let vec = row["vec"] as? Data else { continue }
                let candidate = vec.toFloat16Array(dim: row["dim"])
                let sim = SemanticRanker.cosine(queryVec, candidate)
                scored.append((SearchHit(place: place(row: row), origin: .semantic, score: sim), sim))
            }
            return scored.sorted { $0.1 > $1.1 }.prefix(limit).map { $0.0 }
        }
    }

    // MARK: - Reverse geocoding (nearest place)

    public func nearestPlace(to coord: CLLocationCoordinate2D, maxMeters: Double = 250) -> Place? {
        // Rough bounding box prefilter, then haversine refine.
        let dLat = maxMeters / 111_000
        let dLon = maxMeters / (111_000 * max(abs(cos(coord.latitude * .pi / 180)), 0.01))
        return try? db.read { db in
            try Row.fetchOne(
                db,
                sql: """
                SELECT * FROM place
                WHERE lat BETWEEN ? AND ? AND lon BETWEEN ? AND ?
                ORDER BY (lat - ?) * (lat - ?) + (lon - ?) * (lon - ?)
                LIMIT 1
                """,
                arguments: [coord.latitude - dLat, coord.latitude + dLat,
                            coord.longitude - dLon, coord.longitude + dLon,
                            coord.latitude, coord.latitude, coord.longitude, coord.longitude]
            ).map { place(row: $0) }
        } ?? nil
    }

    private func place(row: Row) -> Place {
        Place(id: row["id"], osmType: row["osm_type"], osmID: row["osm_id"],
              name: row["name"], category: row["category"],
              latitude: row["lat"], longitude: row["lon"],
              address: row["address"], semanticHints: row["semantic_hints"])
    }
}

// MARK: - Query embedding

/// Produces an embedding vector for the user's query, fully on-device.
///
/// TODO(integration): two options, in order of preference:
/// 1. Apple NaturalLanguage: `NLContextualEmbedding` (multilingual, on-device, no model
///    to ship) — https://developer.apple.com/documentation/naturallanguage/nlcontextualembedding
///    Use the SAME embedding space as the index builder, or re-run the builder with the
///    matching model.
/// 2. A quantized Core ML MiniLM converted with coremltools, matching
///    scripts/search/build_search_index.py's `sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2`.
/// The index builder must embed POIs with the identical model.
enum QueryEmbedder {
    static func embed(_ text: String) -> [Float]? {
        // Stub: deterministic hash embedding so the pipeline is testable end-to-end.
        // Replace with a real model before shipping; see TODO(integration) above.
        var vec = [Float](repeating: 0, count: 384)
        for token in text.lowercased().split(separator: " ") {
            var hash = UInt64(5381)
            for byte in token.utf8 { hash = (hash << 5) &+ hash &+ UInt64(byte) }
            vec[Int(hash % 384)] += 1
        }
        let norm = sqrt(vec.reduce(0) { $0 + $1 * $1 })
        return norm > 0 ? vec.map { $0 / norm } : nil
    }
}

extension Data {
    /// Decodes a float16 little-endian blob of dimension `dim`.
    func toFloat16Array(dim: Int) -> [Float] {
        var out = [Float](repeating: 0, count: dim)
        let scalars = withUnsafeBytes { raw -> [UInt16] in
            Array(raw.bindMemory(to: UInt16.self).prefix(dim))
        }
        for (i, h) in scalars.enumerated() { out[i] = Float(half: h) }
        return out
    }
}

extension Float {
    init(half: UInt16) {
        // IEEE 754 half → float
        let sign: Float = (half & 0x8000) != 0 ? -1 : 1
        let exponent = Int((half >> 10) & 0x1F) - 15
        let mantissa = Float(half & 0x3FF)
        if exponent == -15 { self = sign * mantissa * pow(2, -24) } // subnormal
        else if exponent == 16 { self = (mantissa == 0) ? sign * .infinity : .nan }
        else { self = sign * (1 + mantissa / 1024) * pow(2, Float(exponent)) }
    }
}
