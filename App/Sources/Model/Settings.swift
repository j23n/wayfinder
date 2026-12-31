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
    var showsSaved: Bool { didSet { defaults.set(showsSaved, forKey: "showsSaved") } }
    /// Whether maps may be downloaded without Wi-Fi.
    var usesMobileData: Bool { didSet { defaults.set(usesMobileData, forKey: "mobileData") } }
    /// The area the person last looked at.
    var area: String { didSet { defaults.set(area, forKey: "area") } }

    @ObservationIgnored private let defaults: UserDefaults

    init(_ defaults: UserDefaults, locale: Locale = .current) {
        self.defaults = defaults
        mode = defaults.string(forKey: "mode").flatMap(TravelMode.init) ?? .walk
        miles = defaults.object(forKey: "miles") as? Bool ?? (locale.measurementSystem != .metric)
        isVoiceOn = defaults.object(forKey: "voice") as? Bool ?? true
        options = defaults.data(forKey: "routeOptions").flatMap { try? JSONDecoder().decode(RouteOptions.self, from: $0) } ?? RouteOptions()
        overlays = Set((defaults.stringArray(forKey: "overlays") ?? []).compactMap(Overlay.init))
        showsSaved = defaults.object(forKey: "showsSaved") as? Bool ?? true
        usesMobileData = defaults.bool(forKey: "mobileData")
        area = defaults.string(forKey: "area") ?? ""
    }

    var units: Units { Units(miles: miles) }
}

/// Something extra to see on the map. Its layers are in Resources/Style/style.json, called "overlay-<name>-…".
enum Overlay: String, CaseIterable, Identifiable {
    case cycling, transit, parking, amenities
    var id: String { rawValue }

    var label: String {
        switch self {
        case .cycling: "Cycling"
        case .transit: "Public transport"
        case .parking: "Car parking"
        case .amenities: "Toilets and drinking water"
        }
    }

    var detail: String {
        switch self {
        case .cycling: "Cycle paths, bike parking, bike hire"
        case .transit: "Lines, stations, bus stops"
        case .parking, .amenities: ""
        }
    }

    var color: String {
        switch self {
        case .cycling: "7A3FC4"
        case .transit: "4C9A2A"
        case .parking: "1769E0"
        case .amenities: "0B6E8F"
        }
    }
}
