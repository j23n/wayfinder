import SwiftUI
import WayfinderKit

/// Wayfinder's colors.
enum Theme {
    static let ink = Color(red: 0x14 / 255, green: 0x20 / 255, blue: 0x2b / 255)
    static let muted = Color(red: 0x5c / 255, green: 0x66 / 255, blue: 0x70 / 255)
    static let line = Color(red: 0xe4 / 255, green: 0xe2 / 255, blue: 0xdc / 255)
    static let soft = Color(red: 0xf1 / 255, green: 0xf0 / 255, blue: 0xec / 255)
    /// Between the rows of a soft card.
    static let cardLine = Color(red: 0xdc / 255, green: 0xd9 / 255, blue: 0xd0 / 255)
    static let accent = Color(red: 0xb3 / 255, green: 0x12 / 255, blue: 0x6b / 255)
    static let transit = Color(red: 0x2b / 255, green: 0x55 / 255, blue: 0xa3 / 255)
    static let location = Color(red: 0x17 / 255, green: 0x69 / 255, blue: 0xe0 / 255)
    static let red = Color(red: 0xa3 / 255, green: 0x34 / 255, blue: 0x1f / 255)
    static let green = Color(red: 0x1f / 255, green: 0x7a / 255, blue: 0x4d / 255)
    static let road = Color(red: 0xb4 / 255, green: 0x53 / 255, blue: 0x09 / 255)

    static let star = Color(red: 0xe0 / 255, green: 0xa1 / 255, blue: 0x00 / 255)

    static let accentHex = "B3126B"
    static let inkHex = "14202B"

    /// A kind of trail. The same as its layer in Resources/Style/style.json.
    static func trailHex(_ kind: Trail.Kind) -> String {
        switch kind {
        case .hiking: "D9540B"
        case .biking: "7A3FC4"
        case .mountainBiking: "A8326F"
        }
    }

    /// The ways and surfaces of a trail.
    static func trailWayHex(_ way: String) -> String {
        switch way {
        case "path": "B7791F"
        case "mountain": "C92A2A"
        case "alpine": "1C4FD8"
        case "track": "6F7F3A"
        case "cycleway", "paved": "1F7A4D"
        case "quiet": "8FA0AD"
        case "road": "5C6670"
        case "unpaved": "C98A3A"
        default: "C9C6BE"
        }
    }

    static func pin(_ color: PinColor) -> Color { Color(hex: color.hex) }

    /// What a stretch of a bike route is like.
    static func wayHex(_ way: WayKind) -> String {
        switch way {
        case .path: "1F7A4D"
        case .quiet: "2B55A3"
        case .road: "B45309"
        }
    }

    /// All buses at a stop. They have no colors of their own in most cities.
    static let busesHex = "48637A"

    /// A line's own color, unless it's too light to see.
    static func lineHex(_ line: Journey.Line) -> String {
        guard let v = UInt32(line.color, radix: 16), line.color.count == 6 else { return "2B55A3" }
        return light(v) > 225 ? "2B55A3" : line.color
    }

    /// What can be read on a line's color.
    static func inkOn(_ hex: String) -> Color { light(UInt32(hex, radix: 16) ?? 0) > 150 ? ink : .white }

    private static func light(_ v: UInt32) -> Double { 0.3 * Double(v >> 16 & 255) + 0.59 * Double(v >> 8 & 255) + 0.11 * Double(v & 255) }

    /// A kind's group on the map and in lists. The same as in Resources/Style/style.json.
    static func group(_ name: String) -> Color {
        switch name {
        case "food": Color(hex: "C2621F")
        case "shop": Color(hex: "7A55BD")
        case "sight": Color(hex: "A06A14")
        case "culture": Color(hex: "A33380")
        case "nature": Color(hex: "3A7D3C")
        case "transport": Color(hex: "456A83")
        case "transit": transit
        case "lodging": Color(hex: "247A8A")
        case "health": Color(hex: "C22F45")
        default: Color(hex: "66717B")
        }
    }
}

extension Color {
    /// From six hex digits, or gray when they aren't.
    init(hex: String) {
        let v = UInt32(hex, radix: 16) ?? 0x808080
        self.init(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
}
