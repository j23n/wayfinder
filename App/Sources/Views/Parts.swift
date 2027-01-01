import SwiftUI
import WayfinderKit

/// A round icon in the color of what kind of place it is, as on the map.
struct KindIcon: View {
    let kind: Kind
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: kind.symbol)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Theme.group(kind.group), in: .circle)
            .accessibilityHidden(true)
    }
}

/// The top of a screen in the panel.
struct PanelHeader: View {
    let title: String
    var subtitle = ""
    /// The color of the list that it shows.
    var pin: PinColor?
    var closes = false
    let back: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if !closes { button }
            if let pin { ListPin(color: pin) }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.title3.bold()).lineLimit(2).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
                if !subtitle.isEmpty { Text(subtitle).font(.subheadline).foregroundStyle(Theme.muted) }
            }
            Spacer(minLength: 0)
            if closes { button }
        }
        .padding(.top, 18)
        .padding(.bottom, 10)
    }

    private var button: some View {
        Button(action: back) { Image(systemName: closes ? "xmark" : "chevron.left").font(.system(size: 14, weight: .semibold)) }
            .buttonStyle(RoundButton())
            .accessibilityLabel(closes ? "Close" : "Back")
    }
}

struct RoundButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Theme.ink)
            .frame(width: 36, height: 36)
            .background(Theme.soft, in: .circle)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(.circle.inset(by: -4))
    }
}

/// The app's buttons: the one thing to do is filled, the others are quiet.
struct BoxButton: ButtonStyle {
    var fill = Theme.soft
    var ink = Theme.ink
    var isWide = true
    @Environment(\.isEnabled) private var isEnabled

    static var main: BoxButton { BoxButton(fill: Theme.accent, ink: .white) }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(ink)
            .padding(.horizontal, isWide ? 8 : 14)
            .frame(maxWidth: isWide ? .infinity : nil, minHeight: 46)
            .background(fill, in: .rect(cornerRadius: 12))
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
    }
}

/// A choice that is on or off, or starts a search.
struct Chip: View {
    let label: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(isOn ? .white : Theme.ink)
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(isOn ? Theme.ink : .white, in: .capsule)
                .overlay { Capsule().strokeBorder(isOn ? .clear : Theme.line) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// What people often look for.
struct Category: Identifiable {
    let emoji: String
    /// The app also searches for it.
    let label: String
    var id: String { label }

    static let all = [Category(emoji: "🛒", label: "Groceries"), Category(emoji: "☕️", label: "Cafés"), Category(emoji: "🍽️", label: "Restaurants"), Category(emoji: "🥐", label: "Bakeries"),
                      Category(emoji: "🍺", label: "Bars"), Category(emoji: "💊", label: "Pharmacies"), Category(emoji: "🚻", label: "Toilets"), Category(emoji: "🏧", label: "Cash")]
}

struct Line: View {
    var body: some View { Rectangle().fill(Theme.line).frame(height: 1) }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.subheadline.bold()).foregroundStyle(Theme.ink).padding(.top, 20).padding(.bottom, 8).accessibilityAddTraits(.isHeader)
    }
}

/// Buttons over the map.
struct MapButton: View {
    let symbol: String
    let label: String
    var ink = Theme.ink
    var fill = Color.white
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(ink)
                .frame(width: 44, height: 44)
                .background(fill, in: .rect(cornerRadius: 12))
                .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

extension TravelMode {
    var symbol: String {
        switch self {
        case .walk: "figure.walk"
        case .bike: "bicycle"
        case .car: "car.fill"
        case .transit: "bus.fill"
        }
    }
}

extension Sign {
    var symbol: String {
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

    static func symbol(of mode: String) -> String {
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
    var symbol: String {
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

/// A bus or train line's number in its color.
struct LineBadge: View {
    let line: Journey.Line
    var isLarge = false

    var body: some View {
        let hex = Theme.lineHex(line)
        Text(line.ref.isEmpty ? line.name : line.ref)
            .font(isLarge ? .headline : .footnote.bold())
            .lineLimit(1)
            .foregroundStyle(Theme.inkOn(hex))
            .padding(.horizontal, isLarge ? 10 : 7)
            .frame(minWidth: isLarge ? 38 : 30, minHeight: isLarge ? 32 : 24)
            .background(Color(hex: hex), in: .rect(cornerRadius: isLarge ? 8 : 6))
    }
}

extension String {
    /// "tomorrow 9:05" as the start of a line: "Tomorrow 9:05"
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
