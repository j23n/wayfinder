import Foundation

/// Which lists' pins the map shows. It's a setting of this device and doesn't sync.
public struct ShownLists: Equatable, Sendable {
    /// Whether the map shows saved places at all.
    public private(set) var isOn: Bool
    /// The lists that stay hidden while it does.
    public private(set) var hidden: Set<String>

    public init(isOn: Bool = true, hidden: Set<String> = []) { (self.isOn, self.hidden) = (isOn, hidden) }

    public func shows(_ list: SavedList) -> Bool { isOn && !hidden.contains(list.id) }

    /// Shows or hides one list. When none is shown, showing one shows only that one.
    public mutating func show(_ list: SavedList, _ shows: Bool, of all: [SavedList]) {
        if shows, !isOn { (isOn, hidden) = (true, Set(all.map(\.id))) }
        if shows { hidden.remove(list.id) } else { hidden.insert(list.id) }
    }

    /// Hides all lists, or shows the ones that were shown before.
    public mutating func showAny(_ shows: Bool, of all: [SavedList]) {
        isOn = shows
        if shows, all.allSatisfy({ hidden.contains($0.id) }) { hidden = [] }
    }

    /// A list was deleted.
    public mutating func forget(_ list: SavedList) { hidden.remove(list.id) }
}
