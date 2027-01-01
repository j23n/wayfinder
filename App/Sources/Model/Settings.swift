import Foundation
import Observation
import WayfinderKit

/// What the person chose, kept in the defaults.
@MainActor @Observable
final class Settings {
    var mode: TravelMode { didSet { defaults.set(mode.rawValue, forKey: "mode") } }
    var miles: Bool { didSet { defaults.set(miles, forKey: "miles") } }
    var isVoiceOn: Bool { didSet { defaults.set(isVoiceOn, forKey: "voice") } }
    var options: RouteOptions { didSet { defaults.set(try? JSONEncoder().encode(options), forKey: "routeOptions") } }
    var overlays: Set<Overlay> { didSet { defaults.set(overlays.map(\.rawValue).sorted(), forKey: "overlays") } }
    /// Whether the public transport layer also has the buses' lines. There are so many that they cover the map.
    var showsBusLines: Bool { didSet { defaults.set(showsBusLines, forKey: "busLines") } }
    /// Which lists' pins are on the map.
    var shownLists: ShownLists {
        didSet {
            defaults.set(shownLists.isOn, forKey: "showsSaved")
            defaults.set(shownLists.hidden.sorted(), forKey: "hiddenLists")
        }
    }
    /// Whether maps may be downloaded without Wi-Fi.
    var usesMobileData: Bool { didSet { defaults.set(usesMobileData, forKey: "mobileData") } }
    /// Where the person posts reviews, if they have the account for it.
    var reviewsOnMangrove: Bool { didSet { defaults.set(reviewsOnMangrove, forKey: "reviewsOnMangrove") } }
    var reviewsOnCartes: Bool { didSet { defaults.set(reviewsOnCartes, forKey: "reviewsOnCartes") } }
    /// The area the person last looked at.
    var area: String { didSet { defaults.set(area, forKey: "area") } }

    /// The last searches and places. They stay on this device.
    var recents: Recents { didSet { defaults.set(try? JSONEncoder().encode(recents), forKey: "recents") } }

    @ObservationIgnored private let defaults: UserDefaults

    init(_ defaults: UserDefaults, locale: Locale = .current) {
        self.defaults = defaults
        mode = defaults.string(forKey: "mode").flatMap(TravelMode.init) ?? .walk
        miles = defaults.object(forKey: "miles") as? Bool ?? (locale.measurementSystem != .metric)
        isVoiceOn = defaults.object(forKey: "voice") as? Bool ?? true
        options = defaults.data(forKey: "routeOptions").flatMap { try? JSONDecoder().decode(RouteOptions.self, from: $0) } ?? RouteOptions()
        overlays = Set((defaults.stringArray(forKey: "overlays") ?? []).compactMap(Overlay.init))
        showsBusLines = defaults.bool(forKey: "busLines")
        shownLists = ShownLists(isOn: defaults.object(forKey: "showsSaved") as? Bool ?? true, hidden: Set(defaults.stringArray(forKey: "hiddenLists") ?? []))
        usesMobileData = defaults.bool(forKey: "mobileData")
        reviewsOnMangrove = defaults.object(forKey: "reviewsOnMangrove") as? Bool ?? true
        reviewsOnCartes = defaults.object(forKey: "reviewsOnCartes") as? Bool ?? true
        area = defaults.string(forKey: "area") ?? ""
        recents = defaults.data(forKey: "recents").flatMap { try? JSONDecoder().decode(Recents.self, from: $0) } ?? Recents()
    }

    var units: Units { Units(miles: miles) }
}

/// Something extra to see on the map. Its layers are in Resources/Style/style.json, called "overlay-<name>-…".
enum Overlay: String, CaseIterable, Identifiable {
    case hiking, cycling, transit, parking, amenities
    var id: String { rawValue }

    var label: String {
        switch self {
        case .hiking: "Hiking"
        case .cycling: "Cycling"
        case .transit: "Public transport"
        case .parking: "Car parking"
        case .amenities: "Toilets and water"
        }
    }

    var detail: String {
        switch self {
        case .hiking: "Marked trails, how hard they are, contour lines"
        case .cycling: "Marked routes, cycle paths, mountain bike trails"
        case .transit: "Metro, trams, trains, boats and stops"
        case .parking: "Car parks, charging stations"
        case .amenities: "Public toilets, drinking water"
        }
    }

    var color: String {
        switch self {
        case .hiking: "E8590C"
        case .cycling: "7A3FC4"
        case .transit: "4C9A2A"
        case .parking: "1769E0"
        case .amenities: "0B6E8F"
        }
    }

    /// What its lines' colors mean.
    var legend: [(color: String, label: String)] {
        switch self {
        case .hiking: [("B7791F", "Easy path"), ("C92A2A", "Mountain path"), ("1C4FD8", "Alpine")]
        case .cycling: [("7A3FC4", "Route or cycle path"), ("A8326F", "Mountain bike trail")]
        default: []
        }
    }
}
