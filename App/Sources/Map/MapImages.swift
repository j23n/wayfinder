import SwiftUI
import UIKit
import WayfinderKit

/// The small pictures on the map. They are drawn when the map first asks for one, from the symbol that the same
/// kind of place has everywhere else in the app.
enum MapImages {
    static func color(_ group: String) -> UIColor {
        UIColor(Theme.group(group))
    }

    @MainActor static func image(named name: String) -> UIImage? {
        if name.hasPrefix("poi-") {
            let kind = Kind.named(String(name.dropFirst(4)))
            return badge(kind.symbol, color(kind.group), size: kind.rank <= 3 ? 20 : 17)
        }
        if name.hasPrefix("saved-") { return savedPin(PinColor(rawValue: String(name.dropFirst(6))) ?? .magenta) }
        if name.hasPrefix("line-#") { return sign(name.dropFirst(5).split(separator: "-", maxSplits: 1).map(String.init)) }
        if name.hasPrefix("stop-") { return station(name.dropFirst(5).split(separator: "/").compactMap { Double($0) }) }
        if name.hasPrefix("pin-") { return numberedPin(String(name.dropFirst(4))) }
        switch name {
        case "target": return target()
        // The style makes a line's smaller when the whole line is on screen
        case "stop", "line-stop": return dot(UIColor.white, UIColor(Theme.ink), size: 13)
        case "between": return dot(UIColor.white, UIColor(Theme.ink), size: 9)
        case "stops": return dot(UIColor.white, UIColor(Color(hex: Theme.busesHex)), size: 9)
        case "entrance": return entrance()
        case "start": return dot(UIColor.white, UIColor(Theme.location), size: 16)
        case "oneway": return symbol("arrow.right", UIColor(Theme.muted), points: 10)
        case "shield-motorway": return shield(UIColor(red: 0.17, green: 0.36, blue: 0.67, alpha: 1), nil)
        case "shield-road": return shield(UIColor(red: 0.99, green: 0.93, blue: 0.70, alpha: 1), UIColor(red: 0.80, green: 0.68, blue: 0.36, alpha: 1))
        default: return nil
        }
    }

    private static func draw(_ size: CGSize, _ body: (CGContext, CGRect) -> Void) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { body($0.cgContext, CGRect(origin: .zero, size: size)) }
    }

    private static func symbol(_ name: String, _ color: UIColor, points: CGFloat) -> UIImage? {
        let glyph = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: points, weight: .semibold))?.withTintColor(color, renderingMode: .alwaysOriginal)
        guard let glyph else { return nil }
        return draw(glyph.size) { _, r in glyph.draw(in: r) }
    }

    private static func badge(_ name: String, _ color: UIColor, size: CGFloat) -> UIImage {
        draw(CGSize(width: size + 2, height: size + 2)) { c, r in
            let circle = r.insetBy(dx: 1, dy: 1)
            c.setFillColor(color.cgColor)
            c.fillEllipse(in: circle)
            c.setStrokeColor(UIColor.white.cgColor)
            c.setLineWidth(1.5)
            c.strokeEllipse(in: circle)
            let glyph = symbol(name, .white, points: size * 0.46) ?? symbol("mappin", .white, points: size * 0.46)
            guard let glyph else { return }
            let k = min(1, size * 0.62 / max(glyph.size.width, glyph.size.height))
            let s = CGSize(width: glyph.size.width * k, height: glyph.size.height * k)
            glyph.draw(in: CGRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height))
        }
    }

    private static func dot(_ fill: UIColor, _ edge: UIColor, size: CGFloat) -> UIImage {
        draw(CGSize(width: size, height: size)) { c, r in
            c.setFillColor(fill.cgColor)
            c.setStrokeColor(edge.cgColor)
            c.setLineWidth(3)
            c.fillEllipse(in: r.insetBy(dx: 1.5, dy: 1.5))
            c.strokeEllipse(in: r.insetBy(dx: 1.5, dy: 1.5))
        }
    }

    /// A line's sign, from its color such as #F68B1F and its name.
    private static func sign(_ parts: [String]) -> UIImage? {
        guard parts.count == 2 else { return nil }
        let hex = String(parts[0].dropFirst())
        let text = NSAttributedString(string: parts[1], attributes: [.font: UIFont.systemFont(ofSize: 11.5, weight: .bold), .foregroundColor: UIColor(Theme.inkOn(hex))])
        let size = text.size()
        return draw(CGSize(width: max(18, ceil(size.width) + 11), height: 19)) { _, r in
            UIColor.white.setFill()
            UIBezierPath(roundedRect: r, cornerRadius: 5.5).fill()
            UIColor(Color(hex: hex)).setFill()
            UIBezierPath(roundedRect: r.insetBy(dx: 1.2, dy: 1.2), cornerRadius: 4.5).fill()
            text.draw(at: CGPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2))
        }
    }

    /// A station's mark across its lines, which are 10 points apart: from the first one's place to the last one's, with 0 in the
    /// middle of the picture. The style makes it as large as the lines are.
    private static func station(_ slots: [Double]) -> UIImage? {
        guard slots.count == 2 else { return nil }
        let across = 17.0, far = max(abs(slots[0]), abs(slots[1])) * 10
        return draw(CGSize(width: 2 * far + across + 2, height: across + 2)) { c, r in
            let mark = CGRect(x: r.midX + slots[0] * 10 - across / 2, y: 1, width: (slots[1] - slots[0]) * 10 + across, height: across).insetBy(dx: 1.7, dy: 1.7)
            let path = UIBezierPath(roundedRect: mark, cornerRadius: mark.height / 2)
            UIColor.white.setFill()
            path.fill()
            UIColor(Theme.ink).setStroke()
            path.lineWidth = 3.4
            path.stroke()
        }
    }

    /// Stairs down to the trains.
    private static func entrance() -> UIImage {
        draw(CGSize(width: 18, height: 18)) { _, r in
            UIColor.white.setFill()
            UIBezierPath(roundedRect: r, cornerRadius: 5.5).fill()
            UIColor(Theme.ink).setFill()
            UIBezierPath(roundedRect: r.insetBy(dx: 1.2, dy: 1.2), cornerRadius: 4.5).fill()
            guard let glyph = symbol("stairs", .white, points: 9) else { return }
            glyph.draw(at: CGPoint(x: r.midX - glyph.size.width / 2, y: r.midY - glyph.size.height / 2))
        }
    }

    /// A pin whose tip is at the bottom middle.
    private static func pin(_ size: CGFloat, _ color: UIColor, _ content: (CGRect) -> Void) -> UIImage {
        draw(CGSize(width: size + 4, height: size * 1.28 + 4)) { c, r in
            let circle = CGRect(x: 2, y: 2, width: size, height: size)
            let path = UIBezierPath()
            path.addArc(withCenter: CGPoint(x: circle.midX, y: circle.midY), radius: size / 2, startAngle: .pi * 0.75, endAngle: .pi * 0.25, clockwise: true)
            path.addQuadCurve(to: CGPoint(x: r.midX, y: r.maxY - 2), controlPoint: CGPoint(x: circle.midX + size * 0.12, y: circle.maxY))
            path.addQuadCurve(to: path.bounds.isEmpty ? .zero : CGPoint(x: circle.midX - size / 2 * cos(.pi / 4), y: circle.midY + size / 2 * sin(.pi / 4)), controlPoint: CGPoint(x: circle.midX - size * 0.12, y: circle.maxY))
            path.close()
            c.setShadow(offset: CGSize(width: 0, height: 1), blur: 2, color: UIColor.black.withAlphaComponent(0.25).cgColor)
            color.setFill()
            path.fill()
            c.setShadow(offset: .zero, blur: 0, color: nil)
            UIColor.white.setStroke()
            path.lineWidth = 1.5
            path.stroke()
            content(circle)
        }
    }

    private static func numberedPin(_ text: String) -> UIImage {
        pin(26, UIColor(Theme.accent)) { circle in
            let s = NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: text.count > 1 ? 12 : 14, weight: .bold), .foregroundColor: UIColor.white])
            let size = s.size()
            s.draw(at: CGPoint(x: circle.midX - size.width / 2, y: circle.midY - size.height / 2))
        }
    }

    static func savedPin(_ color: PinColor) -> UIImage {
        pin(24, UIColor(Theme.pin(color))) { circle in
            guard let glyph = symbol("bookmark.fill", .white, points: 11) else { return }
            glyph.draw(at: CGPoint(x: circle.midX - glyph.size.width / 2, y: circle.midY - glyph.size.height / 2))
        }
    }

    private static func target() -> UIImage {
        pin(32, UIColor(Theme.accent)) { circle in
            UIColor.white.setFill()
            UIBezierPath(ovalIn: circle.insetBy(dx: 10.5, dy: 10.5)).fill()
        }
    }

    private static func shield(_ fill: UIColor, _ edge: UIColor?) -> UIImage {
        // About as large as with a number. The map stretches it to fit; with cap insets, it draws it far too large.
        draw(CGSize(width: 30, height: 15)) { _, r in
            let p = UIBezierPath(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 3)
            fill.setFill()
            p.fill()
            if let edge { edge.setStroke(); p.lineWidth = 1; p.stroke() }
        }
    }
}
