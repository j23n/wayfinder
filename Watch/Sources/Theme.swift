import SwiftUI

/// The app's colors on the watch, where everything is on black.
enum Theme {
    static let accent = Color(hex: "B3126B")
    /// The accent for text and lines.
    static let pink = Color(hex: "FF6FB8")
    static let muted = Color(hex: "AAB3BB")
    static let card = Color(hex: "212629")
    static let button = Color(hex: "2B3136")
    static let red = Color(hex: "A3341F")

    static func mode(_ mode: TravelMode) -> Color {
        switch mode {
        case .walk: accent
        case .bike: Color(hex: "1F7A4D")
        case .car: Color(hex: "B45309")
        case .transit: Color(hex: "2B55A3")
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
