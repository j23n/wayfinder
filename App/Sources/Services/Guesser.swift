import Foundation
import NaturalLanguage
import WayfinderKit

/// For words that search doesn't know: the kinds of place whose names are close to them in meaning, by the
/// language model that comes with the system.
enum Guesser {
    private static let known: [(word: String, kind: String)] = Kind.all.filter { $0.group != "place" }.flatMap { k in
        ([k.label] + k.words.prefix(6)).flatMap(Words.split).filter { $0.count > 2 }.map { ($0, k.id) }
    }

    @Sendable static func kinds(for text: String) -> [String] {
        guard let model = NLEmbedding.wordEmbedding(for: .english) else { return [] }
        var best: [String: Double] = [:]
        for word in Words.split(text) where word.count > 2 && model.contains(word) {
            for (other, kind) in known {
                let d = model.distance(between: word, and: other)
                if d < best[kind] ?? 0.95 { best[kind] = d }
            }
        }
        return best.sorted { ($0.value, $0.key) < ($1.value, $1.key) }.prefix(3).map(\.key)
    }
}
