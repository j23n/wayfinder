import XCTest
@testable import Wayfinder

final class SearchRankingTests: XCTestCase {

    func testCosineIdenticalAndOrthogonal() {
        let a: [Float] = [1, 0, 2]
        XCTAssertEqual(SemanticRanker.cosine(a, a), 1, accuracy: 0.0001)
        XCTAssertEqual(SemanticRanker.cosine(a, [0, 5, 0]), 0, accuracy: 0.0001)
        XCTAssertEqual(SemanticRanker.cosine(a, [-1, 0, -2]), -1, accuracy: 0.0001)
        XCTAssertEqual(SemanticRanker.cosine(a, []), 0)
        XCTAssertEqual(SemanticRanker.cosine([1, 2], [1, 2, 3]), 0, "dimension mismatch must score 0")
    }

    private func hit(_ id: Int64, origin: SearchHit.Origin, score: Double) -> SearchHit {
        SearchHit(place: Place(id: id, osmType: "node", osmID: id, name: "p\(id)",
                              category: "amenity", latitude: 0, longitude: 0,
                              address: nil, semanticHints: nil),
                  origin: origin, score: score)
    }

    func testFusionMergesAndRanks() {
        let keyword = [hit(1, origin: .keyword, score: 10),
                        hit(2, origin: .keyword, score: 8)]
        let semantic = [hit(3, origin: .semantic, score: 0.9),
                        hit(1, origin: .semantic, score: 0.8)]

        let fused = SemanticRanker.fuse(keyword: keyword, semantic: semantic, limit: 10)

        // Place 1 appears in both lists → must rank first.
        XCTAssertEqual(fused.first?.place.id, 1)
        XCTAssertEqual(fused.count, 3, "distinct places only, no duplicates")
        XCTAssertEqual(fused.first?.origin, .fused)
        // Order is descending by fused score.
        let scores = fused.map(\.score)
        XCTAssertEqual(scores, scores.sorted(by: >))
    }

    func testFusionRespectsLimit() {
        let keyword = (0..<30).map { hit(Int64($0), origin: .keyword, score: 1) }
        let fused = SemanticRanker.fuse(keyword: keyword, semantic: [], limit: 5)
        XCTAssertEqual(fused.count, 5)
    }

    func testQueryEmbedderReturnsUnitVector() throws {
        let vector = try XCTUnwrap(QueryEmbedder.embed("quiet place to work with good coffee"))
        XCTAssertFalse(vector.isEmpty)
        let norm = sqrt(vector.reduce(Float(0)) { $0 + $1 * $1 })
        XCTAssertEqual(norm, 1, accuracy: 0.001, "embeddings must be L2-normalized")
        XCTAssertNil(QueryEmbedder.embed("   "), "blank queries have no embedding")
    }
}
