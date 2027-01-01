// What the iPhone and the watch both show: the names of SF Symbols, and colors as six hex digits.

extension TravelMode {
    public var symbol: String {
        switch self {
        case .walk: "figure.walk"
        case .bike: "bicycle"
        case .car: "car.fill"
        case .transit: "bus.fill"
        }
    }
}

extension Sign {
    /// What to do there, for a place with little room: "Turn left".
    public var label: String {
        switch self {
        case .straight, .start, .ride, .stop: "Go straight"
        case .slightLeft: "Bear left"
        case .left: "Turn left"
        case .sharpLeft: "Turn sharp left"
        case .slightRight: "Bear right"
        case .right: "Turn right"
        case .sharpRight: "Turn sharp right"
        case .uTurn: "Turn around"
        case .merge: "Merge"
        case .ferry: "Take the ferry"
        case .arrive: "Arrive"
        case .roundabout(let exit): "Take exit \(exit)"
        }
    }

    public var side: Side? {
        switch self {
        case .slightLeft, .left, .sharpLeft: .left
        case .slightRight, .right, .sharpRight: .right
        default: nil
        }
    }

    /// Which way a turn goes. Each feels different on the wrist.
    public enum Side: Sendable { case left, right }

    public var symbol: String {
        switch self {
        case .straight, .start: "arrow.up"
        case .slightLeft: "arrow.up.left"
        case .left, .sharpLeft: "arrow.turn.up.left"
        case .slightRight: "arrow.up.right"
        case .right, .sharpRight: "arrow.turn.up.right"
        case .uTurn: "arrow.uturn.down"
        case .merge: "arrow.trianglehead.merge"
        case .ferry: "ferry"
        case .arrive: "flag.fill"
        case .roundabout: "arrow.trianglehead.counterclockwise"
        case .ride(let mode): Self.symbol(of: mode)
        case .stop(let n): "\(n).circle.fill"
        }
    }

    public static func symbol(of mode: String) -> String {
        switch mode {
        case "tram": "tram.fill"
        case "train", "subway": "train.side.front.car"
        case "ferry": "ferry.fill"
        case "cable", "funicular": "cablecar.fill"
        default: "bus.fill"
        }
    }
}

extension Lane.Arrow {
    public var symbol: String {
        switch self {
        case .through: "arrow.up"
        case .left, .sharpLeft: "arrow.turn.up.left"
        case .slightLeft: "arrow.up.left"
        case .right, .sharpRight: "arrow.turn.up.right"
        case .slightRight: "arrow.up.right"
        case .uTurn: "arrow.uturn.down"
        }
    }
}

/// The colors of bus and train lines.
public enum LineColor {
    /// A line's own color, unless it's too light to see.
    public static func hex(_ line: Journey.Line) -> String {
        line.color.count == 6 && UInt32(line.color, radix: 16) != nil && light(line.color) <= 225 ? line.color : "2B55A3"
    }

    /// Whether dark letters are easier to read on a color than white ones.
    public static func isLight(_ hex: String) -> Bool { light(hex) > 150 }

    private static func light(_ hex: String) -> Double {
        let v = UInt32(hex, radix: 16) ?? 0
        return 0.3 * Double(v >> 16 & 255) + 0.59 * Double(v >> 8 & 255) + 0.11 * Double(v & 255)
    }
}

/// The colors of the kinds' groups. The same as in App/Resources/Style/style.json.
public enum GroupColor {
    public static func hex(_ group: String) -> String {
        switch group {
        case "food": "C2621F"
        case "shop": "7A55BD"
        case "sight": "A06A14"
        case "culture": "A33380"
        case "nature": "3A7D3C"
        case "transport": "456A83"
        case "transit": "2B55A3"
        case "lodging": "247A8A"
        case "health": "C22F45"
        default: "66717B"
        }
    }
}
