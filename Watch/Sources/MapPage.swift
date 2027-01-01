import SwiftUI

/// The streets around the person and the way through them, with what comes next on top.
struct MapPage: View {
    let going: WatchModel.Going
    @Environment(WatchModel.self) private var model
    /// The wrist is down, and the screen shows less to save power.
    @Environment(\.isLuminanceReduced) private var isDim

    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { context in
            let glance = going.guide.glance(to: going.spot.name, units: model.units, zone: going.zone, now: context.date)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: glance.symbol).font(.system(size: 22, weight: .bold)).frame(minWidth: 26)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(glance.main).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                        Text(glance.title).font(.footnote).lineLimit(2).minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Theme.card.opacity(0.92), in: .rect(cornerRadius: 16))
                Spacer(minLength: 0)
                if model.lacksStreets { Text("Streets need your iPhone").font(.caption2).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.8) }
            }
            .foregroundStyle(isDim ? Color.white.opacity(0.75) : .white)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Map. \(glance.main), \(glance.title)")
        }
        .padding(.leading, 4)
        // The dots of the pages are there
        .padding(.trailing, 12)
        .containerBackground(for: .tabView) { WristMap(going: going, streets: model.streets, off: off, isDim: isDim).ignoresSafeArea() }
    }

    /// Where the person is when they aren't on the way, which way they look, and the closest point on the way.
    private var off: (here: Coordinate, heading: Double, back: Coordinate)? {
        guard going.guide.progress.isOff, let here = model.position.coordinate, let back = model.back else { return nil }
        return (here, model.position.direction, back)
    }
}

/// Our own drawing: MapLibre has no build for the watch, and Apple's map would tell Apple where the person is.
private struct WristMap: View {
    let going: WatchModel.Going
    let streets: [Sketch.Shape]
    let off: (here: Coordinate, heading: Double, back: Coordinate)?
    let isDim: Bool

    var body: some View {
        Canvas { context, size in
            let guide = going.guide, trip = guide.trip, at = guide.progress.at, isRiding = off == nil && guide.current?.ride != nil
            // On a bus or train, nobody steers, and what's around matters more than what's ahead
            let heading = off?.heading ?? (isRiding ? 0 : trip.path.bearing(at: at, over: trip.mode == .car ? 25 : 12))
            let scale = Self.scale(trip.mode, isRiding: isRiding)
            let view = Projection(center: off?.here ?? guide.progress.place, heading: heading, scale: scale, origin: CGPoint(x: size.width / 2, y: size.height * 0.72))
            let radius = hypot(size.width, size.height) * scale, box = Box(west: view.center.lon, south: view.center.lat, east: view.center.lon, north: view.center.lat).grown(byMeters: radius)

            draw(streets.filter { $0.box.overlaps(box) }, in: context, view, isCar: trip.mode == .car, isFar: isRiding)

            // The way: behind the person, and then each part in its color
            let round = { (width: CGFloat) in StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }
            if at > 0 { context.stroke(view.path(trip.path.slice(from: max(0, at - radius), to: at)), with: .color(Color(hex: "8D979F")), style: round(6)) }
            let end = min(trip.path.length, at + radius * 3), way = view.path(trip.path.slice(from: at, to: end))
            context.stroke(way, with: .color(.black), style: round(12))
            if !isDim || trip.rides.isEmpty { context.stroke(way, with: .color(isDim ? Theme.pink.opacity(0.7) : Theme.pink), style: round(7.5)) }
            for ride in trip.rides where ride.to > at && ride.from < end {
                let line = view.path(trip.path.slice(from: max(at, ride.from), to: min(end, ride.to)))
                context.stroke(line, with: .color(.white), style: round(10))
                context.stroke(line, with: .color(Color(hex: LineColor.hex(ride.value))), style: round(7))
            }
            for stop in trip.steps.compactMap(\.ride).flatMap(\.stops) where box.contains(stop.coordinate) { dot(view.point(stop.coordinate), 4, .black, in: context) }
            if let last = trip.path.points.last, box.contains(last) { dot(view.point(last), 7, Theme.accent, in: context) }

            if let off {
                var line = SwiftUI.Path()
                line.addLines([view.point(off.here), view.point(off.back)])
                context.stroke(line, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [1, 7]))
            }
            arrow(at: view.point(view.center), turned: isRiding ? guide.progress.heading : 0, in: context)
        }
        .background(.black)
        .accessibilityHidden(true)
    }

    /// Meters in a point.
    private static func scale(_ mode: TravelMode, isRiding: Bool) -> Double {
        switch mode {
        case .walk, .transit: isRiding ? 8 : 1.4
        case .bike: 2
        case .car: 3.5
        }
    }

    /// - Parameter isFar: the map shows so much that streets at their usual width would run into each other.
    private func draw(_ shapes: [Sketch.Shape], in context: GraphicsContext, _ view: Projection, isCar: Bool, isFar: Bool) {
        var context = context
        if isDim { context.opacity = 0.5 }
        for kind in Sketch.Kind.allCases {
            let all = shapes.filter { $0.kind == kind }
            guard !all.isEmpty, !isFar || kind != .path else { continue }
            if kind.isArea {
                // One after another, because the holes of one may have another one in them
                for shape in all { context.fill(shape.lines.reduce(into: SwiftUI.Path()) { $0.addPath(view.path($1)) }, with: .color(color(kind)), style: FillStyle(eoFill: true)) }
                continue
            }
            let width: CGFloat = switch kind { case .road: isCar ? 7 : 9; case .street: isCar ? 4 : 6; case .stream: 3; case .path, .rail, .green, .water: 1.5 }
            context.stroke(all.flatMap(\.lines).reduce(into: SwiftUI.Path()) { $0.addPath(view.path($1)) }, with: .color(color(kind)), style: StrokeStyle(lineWidth: isFar ? max(1, width / 5) : width, lineCap: .round, lineJoin: .round))
        }
    }

    private func color(_ kind: Sketch.Kind) -> Color {
        switch kind {
        case .green: Color(hex: "1B3A2C")
        case .water, .stream: Color(hex: "1D4A6E")
        case .path: Color(hex: "4A545D")
        case .rail: Color(hex: "3A4249")
        case .street: Color(hex: "4A545D")
        case .road: Color(hex: "857A5A")
        }
    }

    private func dot(_ p: CGPoint, _ radius: CGFloat, _ color: Color, in context: GraphicsContext) {
        let circle = SwiftUI.Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
        context.fill(circle, with: .color(.white))
        context.fill(SwiftUI.Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2).insetBy(dx: radius * 0.35, dy: radius * 0.35)), with: .color(color))
    }

    /// Where the person is, and which way they go.
    private func arrow(at p: CGPoint, turned degrees: Double, in context: GraphicsContext) {
        var context = context
        context.translateBy(x: p.x, y: p.y)
        context.rotate(by: .degrees(degrees))
        var arrow = SwiftUI.Path()
        arrow.addLines([CGPoint(x: 0, y: -15), CGPoint(x: 12, y: 13), CGPoint(x: 0, y: 7), CGPoint(x: -12, y: 13)])
        arrow.closeSubpath()
        context.fill(arrow, with: .color(Color(hex: "3D8BFF")))
        context.stroke(arrow, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineJoin: .round))
    }
}

/// From places to points on the screen, with the direction of travel at the top.
private struct Projection {
    let center: Coordinate
    /// Meters in a point.
    let scale: Double
    /// Where the center is on the screen.
    let origin: CGPoint
    private let east: Double, north: Double, sine: Double, cosine: Double

    init(center: Coordinate, heading: Double, scale: Double, origin: CGPoint) {
        (self.center, self.scale, self.origin) = (center, scale, origin)
        north = 111_195 / scale
        east = north * cos(center.lat * .pi / 180)
        sine = sin(heading * .pi / 180)
        cosine = cos(heading * .pi / 180)
    }

    func point(_ c: Coordinate) -> CGPoint {
        let x = (c.lon - center.lon) * east, y = (c.lat - center.lat) * north
        return CGPoint(x: origin.x + x * cosine - y * sine, y: origin.y - x * sine - y * cosine)
    }

    func path(_ points: [Coordinate]) -> SwiftUI.Path {
        var path = SwiftUI.Path()
        path.addLines(points.map(point))
        return path
    }
}
