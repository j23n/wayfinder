#!/usr/bin/env swift
//
// embed_places.swift — macOS build-time helper for the semantic search channel.
//
// Embeds every row of search.sqlite's `place` table with Apple's
// NLContextualEmbedding and writes float16 vectors into the `embedding`
// table — the SAME model and mean-pooling the app's QueryEmbedder uses
// (App/Sources/Search/SearchService.swift), so query and place vectors
// live in one embedding space.
//
// Run it INSTEAD of build_search_index.py's --embeddings flag (which uses
// sentence-transformers/MiniLM — a different space):
//
//   python3 build_search_index.py --pbf region.osm.pbf --out search.sqlite
//   swift scripts/search/embed_places.swift --db search.sqlite --language en
//
// Requires macOS 13+ on Apple Silicon (Float16). One model per index:
// pass the region's dominant language; queries in other languages fall
// back to keyword search in the app.
//

import Foundation
import NaturalLanguage
import SQLite3

/// The SQLITE_TRANSIENT macro does not import into Swift.
let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

// MARK: - Options

struct Options {
    var dbPath: String
    var language: NLLanguage

    init(arguments: [String]) {
        var dbPath: String?
        var language = NLLanguage.english
        var i = 1
        while i < arguments.count {
            switch arguments[i] {
            case "--db":
                i += 1; dbPath = i < arguments.count ? arguments[i] : nil
            case "--language":
                i += 1
                if i < arguments.count { language = NLLanguage(rawValue: arguments[i]) }
            default:
                break
            }
            i += 1
        }
        guard let dbPath else {
            FileHandle.standardError.write("usage: embed_places.swift --db search.sqlite [--language en]\n".data(using: .utf8)!)
            exit(64)
        }
        self.dbPath = dbPath
        self.language = language
    }
}

// MARK: - Embedding (mirrors QueryEmbedder in SearchService.swift)

func loadModel(language: NLLanguage) -> NLContextualEmbedding? {
    NLContextualEmbedding(language: language) ?? NLContextualEmbedding(language: .english)
}

/// Mean-pooled token vectors over the string, L2-normalized — identical to
/// the app's QueryEmbedder.naturalLanguageEmbed(_:).
func embed(_ text: String, model: NLContextualEmbedding) -> [Float]? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let result: NLContextualEmbeddingResult
    do {
        result = try model.embeddingResult(for: trimmed, language: nil)
    } catch {
        return nil
    }
    var acc = [Double](repeating: 0, count: model.dimension)
    var count = 0
    result.enumerateTokenVectors(in: trimmed.startIndex..<trimmed.endIndex) { vector, _ in
        for (i, v) in vector.enumerated() where i < acc.count { acc[i] += v }
        count += 1
        return count <= 512
    }
    guard count > 0 else { return nil }
    var mean = acc.map { Float($0 / Double(count)) }
    let norm = sqrt(mean.reduce(0) { $0 + $1 * $1 })
    guard norm > 0 else { return nil }
    for i in mean.indices { mean[i] /= norm }
    return mean
}

func float16Blob(_ vector: [Float]) -> Data {
    let halves = vector.map { Float16($0) }
    return halves.withUnsafeBufferPointer { Data(buffer: $0) }
}

// MARK: - Main

let options = Options(arguments: CommandLine.arguments)

guard let model = loadModel(language: options.language), model.hasAvailableAssets else {
    FileHandle.standardError.write("error: NLContextualEmbedding unavailable for \(options.language.rawValue)\n".data(using: .utf8)!)
    exit(1)
}
try model.load()
print("model: \(model.modelIdentifier) dim=\(model.dimension) language=\(options.language.rawValue)")

var db: OpaquePointer?
guard sqlite3_open(options.dbPath, &db) == SQLITE_OK, let db else {
    FileHandle.standardError.write("error: cannot open \(options.dbPath)\n".data(using: .utf8)!)
    exit(1)
}
defer { sqlite3_close(db) }

// Read places
var select: OpaquePointer?
guard sqlite3_prepare_v2(db, "SELECT id, name, category, address, semantic_hints FROM place",
                         -1, &select, nil) == SQLITE_OK else {
    FileHandle.standardError.write("error: cannot prepare select\n".data(using: .utf8)!)
    exit(1)
}
defer { sqlite3_finalize(select) }

var insert: OpaquePointer?
guard sqlite3_prepare_v2(db,
        "INSERT OR REPLACE INTO embedding (place_id, dim, vec) VALUES (?, ?, ?)",
        -1, &insert, nil) == SQLITE_OK else {
    FileHandle.standardError.write("error: cannot prepare insert (run build_search_index.py first — it creates the embedding table)\n".data(using: .utf8)!)
    exit(1)
}
defer { sqlite3_finalize(insert) }

var embedded = 0, skipped = 0
let start = Date()

sqlite3_exec(db, "BEGIN", nil, nil, nil)
while sqlite3_step(select) == SQLITE_ROW {
    let id = sqlite3_column_int64(select, 0)
    let name = String(cString: sqlite3_column_text(select, 1))
    let category = String(cString: sqlite3_column_text(select, 2))
    let address = sqlite3_column_text(select, 3).map { String(cString: $0) }
    let hints = sqlite3_column_text(select, 4).map { String(cString: $0) }

    // Same text format as build_search_index.py's sentence-transformers path.
    let text = "\(name) (\(category)). \(hints ?? "") \(address ?? "")"
    guard let vector = embed(text, model: model) else {
        skipped += 1
        continue
    }
    let blob = float16Blob(vector)
    sqlite3_reset(insert)
    sqlite3_bind_int64(insert, 1, id)
    sqlite3_bind_int(insert, 2, Int32(vector.count))
    blob.withUnsafeBytes { raw in
        _ = sqlite3_bind_blob(insert, 3, raw.baseAddress, Int32(blob.count), SQLITE_TRANSIENT)
    }
    guard sqlite3_step(insert) == SQLITE_DONE else {
        FileHandle.standardError.write("error: insert failed for place \(id)\n".data(using: .utf8)!)
        sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
        exit(1)
    }
    embedded += 1
    if embedded % 10_000 == 0 {
        sqlite3_exec(db, "COMMIT", nil, nil, nil)
        sqlite3_exec(db, "BEGIN", nil, nil, nil)
        print("  \(embedded) places…")
    }
}
sqlite3_exec(db, "COMMIT", nil, nil, nil)

let seconds = Date().timeIntervalSince(start)
print("✓ embedded \(embedded) places (\(skipped) skipped) in \(String(format: "%.0f", seconds))s")
