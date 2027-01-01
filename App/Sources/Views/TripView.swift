import SwiftUI
import WayfinderKit

/// The ways to go by public transport, each with its lines and when it leaves.
struct WayRows: View {
    @Environment(AppModel.self) private var model
    let trips: [Trip]

    var body: some View {
        ForEach(Trip.ways(of: trips), id: \.self) { way in
            Rectangle().fill(Theme.cardLine).frame(height: 1)
            row(way)
        }
    }

    private func row(_ way: [Int]) -> some View {
        let trip = trips[way[0]]
        return Button { model.open(departure: way[0]) } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(Units.duration(trip.shownSeconds)).font(.headline)
                    Text(Units.times(trip.leave ?? Date(), trip.arrive ?? Date(), in: model.zone).capitalizedFirst).font(.body).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted).frame(width: 44)
                }
                TripChips(chips: trip.chips)
                if let first = leaves(way) { Text(first).font(.subheadline).foregroundStyle(Theme.muted).multilineTextAlignment(.leading).padding(.trailing, 14) }
            }
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .accessibilityHint("Shows the steps")
        .accessibilityIdentifier("way")
    }

    /// "B from Garbatella at 9:30, then 9:34"
    private func leaves(_ way: [Int]) -> String? {
        guard let ride = trips[way[0]].steps.lazy.compactMap(\.ride).first, let stop = ride.stops.first else { return nil }
        let next = ride.later.first ?? way.dropFirst().lazy.compactMap { trips[$0].steps.lazy.compactMap(\.ride).first?.start }.first { $0 > ride.start }
        return "\(ride.line.sign) from \(stop.name) at \(Units.clock(ride.start, in: model.zone))" + (next.map { ", then " + Units.clock($0, in: model.zone) } ?? "")
    }
}

/// The lines of a trip in their order, with the walks that matter.
struct TripChips: View {
    let chips: [Trip.Chip]

    var body: some View {
        Flow(gap: CGSize(width: 5, height: 5)) {
            ForEach(Array(chips.enumerated()), id: \.offset) { i, chip in
                HStack(spacing: 5) {
                    switch chip {
                    case .walk(let seconds):
                        HStack(spacing: 2) {
                            Image(systemName: "figure.walk").font(.system(size: 15, weight: .medium))
                            Text(String(minutes(seconds))).font(.subheadline.weight(.semibold))
                        }
                        .frame(minHeight: 24)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Walk " + Units.duration(seconds))
                    case .ride(let line): RideBadge(line: line)
                    }
                    if i < chips.count - 1 { Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Color(hex: "8A9199")).accessibilityHidden(true) }
                }
            }
        }
        .padding(.trailing, 14)
    }
}

/// Whole minutes, and never none.
func minutes(_ seconds: TimeInterval) -> Int { max(1, Int((seconds / 60).rounded())) }

/// What goes, such as a tram, and its line in the line's color.
struct RideBadge: View {
    let line: Journey.Line
    /// For the banner, which someone reads on the move.
    var isLarge = false
    /// Sets a dark line apart from the banner, which is dark too.
    var isOnDark = false

    var body: some View {
        let hex = Theme.lineHex(line)
        HStack(spacing: isLarge ? 6 : 4) {
            Image(systemName: Sign.symbol(of: line.mode)).font(.system(size: isLarge ? 19 : 11, weight: .semibold))
            Text(line.sign).font(isLarge ? .title2.bold() : .subheadline.bold()).lineLimit(1)
        }
        .foregroundStyle(Theme.inkOn(hex))
        .padding(.horizontal, isLarge ? 10 : 6)
        .frame(minHeight: isLarge ? 44 : 24)
        .background(Color(hex: hex), in: .rect(cornerRadius: isLarge ? 11 : 6))
        .overlay { if isOnDark { RoundedRectangle(cornerRadius: isLarge ? 11 : 6).strokeBorder(.white.opacity(0.55), lineWidth: isLarge ? 1.5 : 1) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.mode.capitalizedFirst + " " + line.sign)
    }
}

/// One trip by public transport: when it leaves, and what to do step by step.
struct TripView: View {
    @Environment(AppModel.self) private var model

    private var trips: [Trip] { if case .found(let trips)? = model.ways[.transit] { trips } else { [] } }

    var body: some View {
        ScrollView {
            if let trip = model.trip {
                VStack(alignment: .leading, spacing: 14) {
                    header(trip)
                    departures
                    TripLine(trip: trip)
                    Line()
                    Text("Scheduled times, \(model.settings.units.distance(trip.onFoot)) on foot").font(.footnote).foregroundStyle(Theme.muted)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
            } else {
                VStack { PanelHeader(title: "Directions") { model.back() } }.padding(.horizontal, 20)
            }
        }
        .task(id: model.ways[.transit]) { await model.keepDeparturesNew() }
    }

    private func header(_ trip: Trip) -> some View {
        HStack(spacing: 12) {
            Button { model.back() } label: { Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold)) }.buttonStyle(RoundButton()).accessibilityLabel("Back")
            VStack(alignment: .leading, spacing: 1) {
                Text(Units.duration(trip.shownSeconds)).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Text(Units.times(trip.leave ?? Date(), trip.arrive ?? Date(), in: model.zone).capitalizedFirst).font(.subheadline).foregroundStyle(Theme.muted).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            StartButton()
        }
        .padding(.top, 18)
    }

    /// The same way later.
    @ViewBuilder private var departures: some View {
        let way = Trip.ways(of: trips).first { $0.contains(model.departure) } ?? []
        if way.count > 1, let first = trips[way[0]].leave {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    Text("Leave").font(.subheadline).foregroundStyle(Theme.muted)
                    ForEach(way, id: \.self) { i in
                        let leave = trips[i].leave ?? first
                        Chip(label: Units.day(leave, in: model.zone, now: first).isEmpty ? Units.clock(leave, in: model.zone) : Units.time(leave, in: model.zone), isOn: i == model.departure) { model.choose(departure: i) }
                            .monospacedDigit()
                    }
                }
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, -20)
        }
    }
}

/// Starts the directions, or a preview when the person isn't at their start.
struct StartButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.startGuiding() } label: { Label(model.startsHere ? "Start" : "Preview", systemImage: model.startsHere ? "location.north.fill" : "play.fill") }
            .buttonStyle(BoxButton(fill: Theme.accent, ink: .white, isWide: false))
    }
}

/// A trip by public transport along one line from its start to its end: the walks, where to get on and off, and the stops in
/// between when someone opens them.
struct TripLine: View {
    @Environment(AppModel.self) private var model
    let trip: Trip
    /// The directions on the way. Without them, nothing is behind the person.
    var guide: Guide?
    @State private var open: Set<Int> = []
    @ScaledMetric(relativeTo: .subheadline) private var timeWidth = 44.0

    var body: some View {
        let parts = guide?.expected(at: model.clock) ?? trip.parts, now = guide?.part(at: model.clock)
        VStack(alignment: .leading, spacing: 0) {
            if let first = parts.first, first.ride == nil {
                row(time: trip.leave ?? first.start, up: nil, down: .walk, mark: model.ends.first == .here ? .here : .stop(Theme.ink), isPast: now != nil) { place("", model.ends.first.flatMap(model.place).map(model.title) ?? "Your location") }
            }
            ForEach(parts) { part in
                let up = track(parts, part.id - 1), down = track(parts, part.id + 1), isPast = part.id < now?.id ?? 0, along = now?.id == part.id ? along(part) : nil
                switch part.kind {
                case .walk(_, let turns): walk(part, turns, isPast: isPast, along: along)
                case .change(let ride):
                    row(up: .walk, down: .walk, isPast: isPast, along: along) { walkLabel("Change to the " + ride.line.sign + (part.seconds >= 30 ? ", " + Units.duration(part.seconds) : "")) }
                case .ride(let ride): rides(part, ride, up: up, down: down, isPast: isPast, along: along)
                case .stop(let n, let name):
                    row(time: part.start, isBold: true, up: up, down: down, mark: .number(n), isPast: isPast) { place("", name) }
                }
            }
            row(time: parts.last?.end ?? trip.arrive, isBold: true, up: track(parts, parts.count - 1), down: nil, mark: .pin) { place("", model.destination.map(model.title) ?? trip.steps.last.map { String($0.text.dropFirst("Arrive at ".count)) } ?? "") }
        }
    }

    /// How far someone is along the part that they are on, from 0 to 1. While they wait, 0.
    private func along(_ part: TripPart) -> Double {
        guard let guide else { return 0 }
        if case .wait = guide.moment(at: model.clock) { return 0 }
        return part.meters > 0 ? min(1, max(0, (guide.progress.at - part.at) / part.meters)) : 0
    }

    private func track(_ parts: [TripPart], _ i: Int) -> Track? {
        guard parts.indices.contains(i) else { return nil }
        return parts[i].ride.map { .ride(Color(hex: Theme.lineHex($0.line))) } ?? .walk
    }

    // MARK: Parts

    private func toggle(_ part: TripPart) { withAnimation(.snappy(duration: 0.25)) { if open.remove(part.id) == nil { open.insert(part.id) } } }

    @ViewBuilder private func walk(_ part: TripPart, _ turns: [Step], isPast: Bool, along: Double?) -> some View {
        let isOpen = open.contains(part.id)
        row(up: .walk, down: .walk, isPast: isPast, along: along) {
            VStack(alignment: .leading, spacing: 0) {
                let label = walkLabel("Walk " + Units.duration(part.seconds), model.settings.units.distance(part.meters), isOpen: turns.isEmpty ? nil : isOpen)
                if turns.isEmpty { label } else { Button { toggle(part) } label: { label.contentShape(.rect) }.buttonStyle(.plain).accessibilityHint(isOpen ? "Hides the turns" : "Shows the turns") }
                if isOpen {
                    ForEach(turns) { turn in
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            Image(systemName: turn.sign.symbol).font(.system(size: 13, weight: .semibold)).frame(width: 20)
                            Text(turn.text).frame(maxWidth: .infinity, alignment: .leading)
                            if turn.meters >= 5 { Text(model.settings.units.distance(turn.meters)).foregroundStyle(Theme.muted) }
                        }
                        .font(.subheadline)
                        .padding(.vertical, 5)
                        .accessibilityElement(children: .combine)
                    }
                    .padding(.bottom, 4)
                }
            }
        }
    }

    private func walkLabel(_ text: String, _ distance: String = "", isOpen: Bool? = nil) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "figure.walk").font(.system(size: 17, weight: .medium)).frame(width: 20)
            Text(text)
            if !distance.isEmpty { Text(distance).font(.subheadline).foregroundStyle(Theme.muted) }
            if let isOpen { chevron(isOpen) }
        }
        .frame(minHeight: 48)
    }

    private func chevron(_ isOpen: Bool) -> some View {
        Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted).rotationEffect(.degrees(isOpen ? 180 : 0)).accessibilityHidden(true)
    }

    @ViewBuilder private func rides(_ part: TripPart, _ ride: Ride, up: Track?, down: Track?, isPast: Bool, along: Double?) -> some View {
        let color = Color(hex: Theme.lineHex(ride.line)), isOpen = open.contains(part.id), meters = along.map { $0 * part.meters }
        // The stop that comes next. Until the ride leaves, it's the first one
        let next = meters.map { m in m <= 0 ? 0 : ride.meters.firstIndex { $0 > m } ?? ride.count }
        row(time: ride.start, isBold: true, up: up, down: .ride(color), mark: .stop(color), isPast: isPast || next ?? 0 > 0, isHere: next == 0) { place("Get on at ", ride.stops.first?.name ?? "") }
        row(up: .ride(color), down: .ride(color), isPast: isPast, along: isOpen || next == 0 ? nil : along) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    RideBadge(line: ride.line)
                    if !ride.headsign.isEmpty { Text("towards " + ride.headsign).lineLimit(2) }
                }
                let later = ride.later.prefix(2).map { Units.clock($0, in: model.zone) }
                if !later.isEmpty { Text("Then " + later.joined(separator: " and ")).font(.subheadline).foregroundStyle(Theme.muted) }
                if ride.line.isOnRequest { Text("Book this ride ahead with its operator.").font(.subheadline).foregroundStyle(Theme.muted) }
                let stops = HStack(spacing: 6) {
                    Text("\(ride.count) \(ride.count == 1 ? "stop" : "stops"), " + Units.duration(part.seconds))
                    if ride.count > 1 { chevron(isOpen) }
                }
                .frame(minHeight: 40)
                if ride.count > 1 { Button { toggle(part) } label: { stops.contentShape(.rect) }.buttonStyle(.plain).accessibilityHint(isOpen ? "Hides the stops" : "Shows the stops") } else { stops }
            }
            .padding(.top, 3)
        }
        if isOpen, ride.count > 1 {
            // The list goes to a part by its number, so the stops have other names
            ForEach((1 ..< ride.count).map { (id: "stop \($0)", i: $0) }, id: \.id) { _, i in
                row(time: ride.stops[i].time, isQuiet: true, up: .ride(color), down: .ride(color), mark: .between, isPast: isPast || next ?? 0 > i, along: next == i ? 0 : nil) {
                    Text(ride.stops[i].name).font(.subheadline).padding(.vertical, 5)
                }
            }
        }
        row(time: ride.end, isBold: true, up: .ride(color), down: down, mark: .stop(color), isPast: isPast, along: isOpen && next == ride.count ? 0 : nil) { place("Get off at ", ride.stops.last?.name ?? "") }
    }

    private func place(_ verb: String, _ name: String) -> some View {
        Text("\(Text(verb).foregroundStyle(Theme.muted))\(Text(name).fontWeight(.semibold))").padding(.vertical, 5)
    }

    // MARK: Rows

    /// What the line next to a row shows above or below its mark.
    fileprivate enum Track: Hashable { case walk, ride(Color) }
    fileprivate enum Mark: Hashable { case none, here, pin, between, stop(Color), number(Int) }

    /// - Parameters:
    ///   - along: where on the row's height the person is.
    ///   - isHere: whether they are right at its mark.
    private func row(time: Date? = nil, isBold: Bool = false, isQuiet: Bool = false, up: Track?, down: Track?, mark: Mark = .none, isPast: Bool = false, along: Double? = nil, isHere: Bool = false,
                     @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(time.map { Units.clock($0, in: model.zone) } ?? "")
                .font(.subheadline.weight(isBold ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(isQuiet ? Theme.muted : Theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: timeWidth, alignment: .trailing)
                .padding(.top, 6)
            Color.clear.frame(width: 26, height: 1)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(alignment: .topLeading) { Rail(up: up, down: down, mark: mark).frame(width: 26).padding(.leading, timeWidth + 6) }
        .opacity(isPast ? 0.45 : 1)
        .overlay(alignment: .topLeading) { if along != nil || isHere { Here(along: isHere ? nil : along).frame(width: 26).padding(.leading, timeWidth + 6) } }
        .accessibilityElement(children: .contain)
    }
}

/// The line next to the steps, in the color of what goes there. It's as high as its row.
private struct Rail: View {
    let up: TripLine.Track?
    let down: TripLine.Track?
    let mark: TripLine.Mark
    @ScaledMetric private var at = 16.0

    var body: some View {
        GeometryReader { g in
            let middle = g.size.width / 2, hasMark = mark != .none
            if let up { track(up, from: 0, to: hasMark ? at : g.size.height, at: middle) }
            if hasMark, let down { track(down, from: at, to: g.size.height, at: middle) }
            picture.position(x: middle, y: at)
        }
        .accessibilityHidden(true)
    }

    private func track(_ track: TripLine.Track, from a: Double, to b: Double, at x: Double) -> some View {
        let path = SwiftUI.Path { $0.move(to: CGPoint(x: x, y: a)); $0.addLine(to: CGPoint(x: x, y: b)) }
        return Group {
            switch track {
            case .walk: path.stroke(Color(hex: "8A9199"), style: StrokeStyle(lineWidth: 4.4, lineCap: .round, dash: [0.1, 9]))
            case .ride(let color): path.stroke(color, lineWidth: 6)
            }
        }
    }

    @ViewBuilder private var picture: some View {
        switch mark {
        case .none: EmptyView()
        case .here: Circle().fill(Theme.location).strokeBorder(.white, lineWidth: 3).frame(width: 17, height: 17).background { Circle().fill(Theme.ink.opacity(0.25)).padding(-1) }
        case .pin: Image(systemName: "mappin.and.ellipse").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.accent).padding(2).background(.white)
        case .between: Circle().fill(.white).frame(width: 6, height: 6)
        case .stop(let color): Circle().fill(.white).strokeBorder(color, lineWidth: 4).frame(width: 18, height: 18)
        case .number(let n): Text("\(n)").font(.footnote.bold()).foregroundStyle(.white).frame(width: 22, height: 22).background(Theme.accent, in: .circle)
        }
    }
}

/// The person on that line.
private struct Here: View {
    /// From 0 at the top of the row to 1 at its bottom, or nil at its mark.
    let along: Double?
    @ScaledMetric private var at = 16.0

    var body: some View {
        GeometryReader { g in HereDot().position(x: g.size.width / 2, y: along.map { g.size.height * (0.14 + 0.72 * $0) } ?? at) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Where the person is along a trip.
struct HereDot: View {
    var body: some View {
        Circle().fill(Theme.location).strokeBorder(.white, lineWidth: 4).frame(width: 20, height: 20).shadow(color: Theme.ink.opacity(0.45), radius: 2.5, y: 1)
    }
}

/// A trip as one strip, each part about as long as it takes, with the person on it.
struct TripStrip: View {
    @Environment(AppModel.self) private var model
    /// How wide a digit of a line's name is.
    @ScaledMetric(relativeTo: .footnote) private var letter = 9.0
    let guide: Guide

    private struct Piece: Identifiable {
        let id: Int
        let ride: Ride?
        let share: Double
        let along: Double?
        let isPast: Bool
    }

    private var pieces: [Piece] {
        let now = guide.part(at: model.clock)?.id ?? 0
        return guide.parts.filter { $0.meters > 0 }.map { part in
            let along = part.id == now ? min(1, max(0, (guide.progress.at - part.at) / part.meters)) : nil
            return Piece(id: part.id, ride: part.ride, share: max(1, part.seconds / 60), along: along, isPast: part.id < now)
        }
    }

    /// About as wide as a line's name.
    private func name(_ ride: Ride) -> Double { letter * Double(min(8, ride.line.sign.count)) + 12 }

    var body: some View {
        let pieces = pieces, gap = 4.0
        GeometryReader { g in
            // The shortest walks need room for a dot, and a ride for its name next to it
            let widths = Trip.widths(pieces.map(\.share), least: pieces.map { $0.ride.map { name($0) + 24 } ?? 14 }, in: max(0, g.size.width - gap * Double(max(0, pieces.count - 1))))
            HStack(spacing: gap) {
                ForEach(Array(zip(pieces, widths)), id: \.0.id) { piece, width in
                    Group {
                        if let ride = piece.ride { bar(ride, piece.along, in: width) } else { Dots().stroke(Color(hex: "8A9199"), style: StrokeStyle(lineWidth: 4.4, lineCap: .round, dash: [0.1, 9])) }
                    }
                    .frame(width: width, height: 22)
                    .opacity(piece.isPast ? 0.55 : 1)
                }
            }
            .overlay(alignment: .leading) {
                let n = pieces.firstIndex { $0.along != nil } ?? 0, before = widths.prefix(n).reduce(0) { $0 + $1 + gap }
                let x = pieces.indices.contains(n) ? before + dot(pieces[n], in: widths[n]) : 0
                HereDot().offset(x: min(g.size.width - 20, max(0, x - 10)))
            }
        }
        .frame(height: 24)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(guide.parts.compactMap { part in
            switch part.kind {
            case .ride(let ride): "\(ride.line.sign), \(ride.count) \(ride.count == 1 ? "stop" : "stops")"
            case .walk: "walk " + Units.duration(part.seconds)
            case .change, .stop: nil
            }
        }.joined(separator: ", "))
    }

    /// Whether the dot has room on both sides of a ride's name.
    private func isWide(_ ride: Ride, _ width: Double) -> Bool { width / 2 - 10 >= name(ride) }

    /// Where the dot is on a part. On a short ride, it only goes up to the name.
    private func dot(_ piece: Piece, in width: Double) -> Double {
        let along = piece.along ?? 0
        guard let ride = piece.ride, !isWide(ride, width) else { return width * along }
        return max(0, width - name(ride) - 10) * along
    }

    /// The name leaves room for the dot.
    private func bar(_ ride: Ride, _ along: Double?, in width: Double) -> some View {
        let hex = Theme.lineHex(ride.line), side: Alignment = along.map { $0 > 0.5 && isWide(ride, width) ? .leading : .trailing } ?? .center
        return ZStack(alignment: side) {
            RoundedRectangle(cornerRadius: 6).fill(Color(hex: hex))
            Text(ride.line.sign).font(.footnote.bold()).lineLimit(1).minimumScaleFactor(0.6).foregroundStyle(Theme.inkOn(hex))
                .padding(.horizontal, along == nil ? 2 : 6)
                .frame(maxWidth: along == nil ? width : name(ride), alignment: side)
        }
    }
}

private struct Dots: Shape {
    func path(in r: CGRect) -> SwiftUI.Path { SwiftUI.Path { $0.move(to: CGPoint(x: r.minX + 3, y: r.midY)); $0.addLine(to: CGPoint(x: r.maxX - 2, y: r.midY)) } }
}
