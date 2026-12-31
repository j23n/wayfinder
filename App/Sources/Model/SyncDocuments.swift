import Automerge
import Foundation
import SyncKit
import WayfinderKit

/// How saved places and trails are written for sync (docs/sync.md). Nothing else in the app touches Automerge's documents.
struct SyncDocuments: Sendable {
    static let app = SyncApp(id: "com.j23n.wayfinder")
    static let listKind = "list", placeKind = "place", trailKind = "trail"

    let engine: SyncEngine

    // MARK: Names

    static func list(_ id: String) -> EntityID? { EntityID(kind: listKind, name: name(id)) }
    static func place(_ id: String) -> EntityID? { EntityID(kind: placeKind, name: name(id)) }

    static func trail(_ id: String) -> EntityID? { EntityID(kind: trailKind, name: name(id)) }

    /// SyncKit allows few characters in a name. The others become `_` and their bytes in hexadecimal.
    static func name(_ id: String) -> String {
        id.utf8.map { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."): String(UnicodeScalar(byte))
            default: String(format: "_%02x", byte)
            }
        }.joined()
    }

    // MARK: Reading

    /// Everything there is. What a newer version of the app wrote in a way this one can't read is left out, and stays.
    func read() async throws -> Saved {
        let lists = try await engine.readAll(engine.entities(kind: Self.listKind)) { _, document -> SavedList? in
            guard let id = try document.text("id"), let name = try document.text("name"), let added = try document.date("added") else { return nil }
            return try SavedList(id: id, name: name, added: added, color: document.text("color"))
        }
        let places = try await engine.readAll(engine.entities(kind: Self.placeKind)) { _, document -> SavedPlace? in
            guard let list = try document.text("list"), let added = try document.date("added"), let text = try document.text("place"),
                  let place = try? JSONDecoder().decode(Place.self, from: Data(text.utf8)) else { return nil }
            return try SavedPlace(place: place, list: list, added: added, ownName: document.text("name"))
        }
        let trails = try await engine.readAll(engine.entities(kind: Self.trailKind)) { _, document -> SavedTrail? in
            guard let list = try document.text("list"), let added = try document.date("added"), let text = try document.text("trail"),
                  let trail = try? JSONDecoder().decode(Trail.self, from: Data(text.utf8)) else { return nil }
            return try SavedTrail(trail: trail, list: list, added: added, ownName: document.text("name"))
        }
        return Saved(lists: lists.compactMap { $0 ?? nil }, places: places.compactMap { $0 ?? nil }, trails: trails.compactMap { $0 ?? nil })
    }

    func title(of id: EntityID) async -> String? {
        try? await engine.read(id) { document in
            if let name = try document.text("name"), !name.isEmpty { return name }
            if let trail = try document.text("trail") { return try? JSONDecoder().decode(Trail.self, from: Data(trail.utf8)).title }
            return try document.text("place").flatMap { try? JSONDecoder().decode(Place.self, from: Data($0.utf8)).title }
        } ?? nil
    }

    // MARK: Writing

    func write(_ changes: SavedChanges) async throws {
        for list in changes.lists {
            guard let id = Self.list(list.id) else { continue }
            try await edit(id) { document in
                try document.set("id", .String(list.id))
                try document.set("name", .String(list.name))
                try document.set("added", .F64(list.added.timeIntervalSince1970))
                if let color = list.color { try document.set("color", .String(color)) }
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        for saved in changes.places {
            guard let id = Self.place(saved.id) else { continue }
            let place = String(decoding: try encoder.encode(saved.place), as: UTF8.self)
            try await edit(id) { document in
                try document.set("place", .String(place))
                try document.set("list", .String(saved.list))
                try document.set("added", .F64(saved.added.timeIntervalSince1970))
                if let name = saved.ownName { try document.set("name", .String(name)) }
            }
        }
        for saved in changes.trails {
            guard let id = Self.trail(saved.id) else { continue }
            let trail = String(decoding: try encoder.encode(saved.trail), as: UTF8.self)
            try await edit(id) { document in
                try document.set("trail", .String(trail))
                try document.set("list", .String(saved.list))
                try document.set("added", .F64(saved.added.timeIntervalSince1970))
                if let name = saved.ownName { try document.set("name", .String(name)) }
            }
        }
        for id in changes.removedLists.compactMap(Self.list) + changes.removedPlaces.compactMap(Self.place) + changes.removedTrails.compactMap(Self.trail) { try await engine.delete(id) }
    }

    /// A list that another device deleted stays deleted.
    private func edit(_ id: EntityID, _ change: @Sendable (Document) throws -> Void) async throws {
        do { try await engine.edit(id, change) } catch SyncError.deleted {}
    }
}

private extension Document {
    func text(_ key: String) throws -> String? {
        guard case .Scalar(.String(let text))? = try get(obj: .ROOT, key: key) else { return nil }
        return text
    }

    func date(_ key: String) throws -> Date? {
        guard case .Scalar(.F64(let seconds))? = try get(obj: .ROOT, key: key) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// Only what is different, so that edits of two devices merge.
    func set(_ key: String, _ value: ScalarValue) throws {
        if case .Scalar(let old)? = try get(obj: .ROOT, key: key), old == value { return }
        try put(obj: .ROOT, key: key, value: value)
    }
}
