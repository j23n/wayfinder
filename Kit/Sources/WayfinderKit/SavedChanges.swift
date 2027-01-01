import Foundation

/// What is different between two versions of the saved places and trails, for sync between a person's devices.
public struct SavedChanges: Equatable, Sendable {
    public var lists: [SavedList] = []
    public var places: [SavedPlace] = []
    public var trails: [SavedTrail] = []
    public var removedLists: [String] = []
    public var removedPlaces: [String] = []
    public var removedTrails: [String] = []

    public var isEmpty: Bool { lists.isEmpty && places.isEmpty && trails.isEmpty && removedLists.isEmpty && removedPlaces.isEmpty && removedTrails.isEmpty }
}

extension Saved {
    /// Exactly these, as another device wrote them. It may have no list at all: see ``completed``.
    public init(lists: [SavedList], places: [SavedPlace], trails: [SavedTrail] = []) {
        self.init()
        self.lists = lists.sorted { ($0.added, $0.id) < ($1.added, $1.id) }
        for place in places { put(back: place) }
        for trail in trails { put(back: trail) }
    }

    /// The same with at least one list, which the app always shows. Two devices can each delete a different one.
    public var completed: Saved {
        var out = self
        if lists.isEmpty { out.lists = [Self.first] }
        return out
    }

    /// What was changed since `old`. A device on which nobody saved anything has nothing to tell.
    public func changes(since old: Saved) -> SavedChanges {
        var out = SavedChanges()
        if self == Saved(), old.lists.isEmpty, old.isEmpty { return out }
        let before = Dictionary(old.lists.map { ($0.id, $0) }) { a, _ in a }, now = Set(lists.map(\.id))
        out.lists = lists.filter { before[$0.id] != $0 }
        out.removedLists = old.lists.map(\.id).filter { !now.contains($0) }
        out.places = places.values.filter { old.places[$0.id] != $0 }.sorted { $0.id < $1.id }
        out.removedPlaces = old.places.keys.filter { places[$0] == nil }.sorted()
        out.trails = trails.values.filter { old.trails[$0.id] != $0 }.sorted { $0.id < $1.id }
        out.removedTrails = old.trails.keys.filter { trails[$0] == nil }.sorted()
        return out
    }

    /// These places with `changes` made to them, such as what the person did while another device's changes arrived.
    public func applying(_ changes: SavedChanges) -> Saved {
        var lists = Dictionary(self.lists.map { ($0.id, $0) }) { a, _ in a }, places = self.places, trails = self.trails
        for list in changes.lists { lists[list.id] = list }
        for id in changes.removedLists { lists[id] = nil }
        for place in changes.places { places[place.id] = place }
        for id in changes.removedPlaces { places[id] = nil }
        for trail in changes.trails { trails[trail.id] = trail }
        for id in changes.removedTrails { trails[id] = nil }
        return Saved(lists: Array(lists.values), places: Array(places.values), trails: Array(trails.values))
    }
}
