import Foundation

/// Ranking helpers: cosine similarity and reciprocal-rank fusion.
enum SemanticRanker {

    /// Cosine similarity between two equal-length vectors.
    static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in 0..<a.count {
            dot += a[i] * b[i]
            na += a[i] * a[i]
            nb += b[i] * b[i]
        }
        let denom = sqrt(na) * sqrt(nb)
        return denom > 0 ? Double(dot / denom) : 0
    }

    /// Reciprocal-rank fusion of keyword and semantic result lists.
    /// Standard RRF: score = Σ 1 / (k + rank_i), k = 60.
    static func fuse(keyword: [SearchHit], semantic: [SearchHit], limit: Int) -> [SearchHit] {
        let k = 60.0
        var fused: [Int64: (score: Double, hit: SearchHit)] = [:]

        for (rank, hit) in keyword.enumerated() {
            let s = 1.0 / (k + Double(rank + 1))
            fused[hit.place.id, default: (0, hit)].score += s * 1.2   // keyword slightly trusted
        }
        for (rank, hit) in semantic.enumerated() {
            let s = 1.0 / (k + Double(rank + 1))
            fused[hit.place.id, default: (0, hit)].score += s
        }

        return fused.values
            .sorted { $0.score > $1.score }
            .prefix(limit)
            .map { SearchHit(place: $0.hit.place, origin: .fused, score: $0.score) }
    }
}
