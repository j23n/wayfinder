import SwiftUI
import WayfinderKit

/// The panel on the way: how long it still takes, and when pulled up, the steps and the options.
struct GuidanceView: View {
    @Environment(AppModel.self) private var model
    /// Whether the panel only has room for the time and the options.
    @State private var isLow = true

    var body: some View {
        if let guide = model.guide {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    if guide.progress.hasArrived { arrived } else if let stop = guide.progress.stop { atStop(stop, guide) } else {
                        HStack(spacing: 8) {
                            figures(guide)
                            Spacer(minLength: 0)
                            if !guide.trip.isTrail {
                                Button { model.skipStep() } label: { Image(systemName: "forward.end").font(.system(size: 15, weight: .semibold)) }
                                    .buttonStyle(BoxButton(isWide: false))
                                    .accessibilityLabel("Skip to the next step")
                            }
                            Button("End") { model.endGuiding() }.buttonStyle(BoxButton(ink: Theme.red, isWide: false))
                        }
                        if guide.trip.mode == .transit { TripStrip(guide: guide) } else if !guide.trip.ways.isEmpty { WayBar(trip: guide.trip, at: guide.progress.at) } else { bar(guide) }
                        if !guide.trip.isTrail, guide.trip.mode != .transit { OptionsRow() }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 12)
                if !guide.progress.hasArrived {
                    if !isLow { Line() }
                    steps(guide).opacity(isLow ? 0 : 1).accessibilityHidden(isLow)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .onGeometryChange(for: Bool.self) { $0.size.height < 220 } action: { isLow = $0 }
        }
    }

    /// Everything that comes, and what is behind the person. It opens where they are.
    private func steps(_ guide: Guide) -> some View {
        let now = guide.trip.mode == .transit ? guide.part(at: model.clock)?.id ?? 0 : guide.progress.step
        return ScrollViewReader { scroll in
            ScrollView {
                Group {
                    if guide.trip.isTrail { along(guide) } else if guide.trip.mode == .transit { TripLine(trip: guide.trip, guide: guide).padding(.top, 8) } else { StepList(trip: guide.trip, current: guide.progress.step) }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
            }
            .scrollDisabled(isLow)
            .onChange(of: isLow) { if !guide.trip.isTrail, now > 0 { scroll.scrollTo(now, anchor: .center) } }
            .onChange(of: now) { if !guide.trip.isTrail { withAnimation { scroll.scrollTo(now, anchor: .center) } } }
        }
    }

    /// When the person gets there, and how long and how far it still is.
    private func figures(_ guide: Guide) -> some View {
        let left = left(guide), day = Units.day(arrival(guide), in: model.zone), isLong = left >= 3570
        let time = isLong ? String(format: "%d:%02d", minutes(left) / 60, minutes(left) % 60) : String(minutes(left))
        let distance = model.settings.units.distance(guide.progress.left), parts = distance.split(separator: " ").map(String.init)
        return HStack(alignment: .top, spacing: 18) {
            figure(Units.clock(arrival(guide), in: model.zone), day.isEmpty ? "arrive" : "arrive " + day)
            figure(time, isLong ? "h" : "min")
            if guide.trip.mode != .transit, parts.count == 2 { figure(parts[0], parts[1]) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Units.duration(left)), \(distance) left, arrive \(Units.time(arrival(guide), in: model.zone))")
        .accessibilityAddTraits(.isStaticText)
    }

    private func figure(_ value: String, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.title2.bold()).monospacedDigit()
            Text(name).font(.subheadline).foregroundStyle(Theme.muted)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    /// With a timetable, waiting for the next bus takes time too.
    private func left(_ guide: Guide) -> TimeInterval {
        guide.arrival(at: model.clock).map { Units.seconds(from: model.clock, to: $0) } ?? guide.progress.secondsLeft
    }

    private func arrival(_ guide: Guide) -> Date { guide.arrival(at: model.clock) ?? Date().addingTimeInterval(guide.progress.secondsLeft) }

    private func bar(_ guide: Guide) -> some View {
        GeometryReader { g in
            Capsule().fill(Theme.line).overlay(alignment: .leading) {
                Capsule().fill(Theme.accent).frame(width: max(7, g.size.width * guide.progress.at / max(1, guide.trip.meters)))
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }

    /// Waits until the person goes on, by the button or by leaving along the route.
    @ViewBuilder private func atStop(_ number: Int, _ guide: Guide) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(guide.next?.text ?? "").font(.title3.bold()).lineLimit(2)
                Text("\(model.settings.units.distance(guide.progress.left)) to go after this stop").font(.subheadline).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            Button("End") { model.endGuiding() }.buttonStyle(BoxButton(isWide: false))
            Button("Go on") { model.goOn() }.buttonStyle(BoxButton(fill: Theme.accent, ink: .white, isWide: false))
        }
    }

    /// How the trail goes on: up or down, and what is still to come.
    @ViewBuilder private func along(_ guide: Guide) -> some View {
        if let heights = guide.trip.heights, heights.count > 1 {
            HeightProfile(heights: heights, meters: guide.trip.meters, color: Theme.accent, at: guide.progress.at).padding(.top, 6)
        }
        VStack(spacing: 0) {
            ForEach(model.alongTrail.filter { $0.at > guide.progress.at }.prefix(20), id: \.place.id) { next in
                Line()
                HStack(spacing: 12) {
                    KindIcon(kind: next.place.kind)
                    Text(next.place.title).font(.subheadline.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text("in " + model.settings.units.distance(next.at - guide.progress.at)).font(.subheadline).foregroundStyle(Theme.muted)
                }
                .frame(minHeight: 48)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var arrived: some View {
        let isTrail = model.guide?.trip.isTrail == true, place = isTrail ? nil : model.destination
        return HStack {
            Text(isTrail ? "The end of the trail" : place.map(model.title) ?? "").font(.title3.bold()).lineLimit(2)
            Spacer()
            if let place, place.isOnOpenStreetMap, place.kind.group != "place" { Button("Review") { model.goHome(); model.open(place); model.review(place) }.buttonStyle(BoxButton(isWide: false)) }
            Button("Done") { if isTrail { model.endGuiding() } else { model.goHome() } }.buttonStyle(BoxButton(fill: Theme.ink, ink: .white, isWide: false))
        }
    }
}

/// What to do next, at the top of the map.
struct Banner: View {
    @Environment(AppModel.self) private var model
    let guide: Guide

    var body: some View {
        if let moment = guide.moment(at: model.clock) { TransitBanner(moment: moment, rides: guide.coming(at: model.clock).compactMap(\.ride)) } else { banner }
    }

    private var banner: some View {
        let p = guide.progress, isCar = guide.trip.mode == .car
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.system(size: isCar ? 40 : 30, weight: .semibold)).frame(width: isCar ? 58 : 44)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(isCar ? .largeTitle.bold() : .title.bold()).lineLimit(1).minimumScaleFactor(0.6)
                    Text(text).font(isCar ? .title3 : .body).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            if !p.hasArrived, !p.isOff, p.stop == nil { more }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Theme.ink, in: .rect(cornerRadius: 18))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
    }

    private var symbol: String {
        if guide.progress.hasArrived { return "flag.fill" }
        if guide.progress.isOff { return guide.trip.isTrail ? "arrow.uturn.backward" : "arrow.triangle.2.circlepath" }
        if guide.trip.isTrail { return model.nextOnTrail?.place.kind.symbol ?? (guide.trip.mode == .bike ? "bicycle" : "figure.hiking") }
        return guide.next?.sign.symbol ?? "arrow.up"
    }

    private var title: String {
        let p = guide.progress
        if p.hasArrived { return "You have arrived" }
        if let stop = p.stop { return "You’re at stop \(stop)" }
        if p.isOff { return guide.trip.isTrail ? "Off the trail" : guide.trip.mode == .transit ? "Off the route" : "New route" }
        if guide.trip.isTrail { return model.settings.units.distance(model.nextOnTrail?.meters ?? p.left) }
        return model.settings.units.distance(p.toNext)
    }

    private var text: String {
        let p = guide.progress
        if p.hasArrived { return guide.trip.steps.last.map { String($0.text.dropFirst("Arrive at ".count)) } ?? "" }
        if p.isOff, guide.trip.isTrail {
            guard let back = p.back, let c = model.location.coordinate else { return "Go back to the line on the map" }
            return "It’s \(model.settings.units.distance(c.distance(to: back))) to the \(c.compass(to: back))"
        }
        if guide.trip.isTrail { return model.nextOnTrail.map { "to " + ($0.place.name.isEmpty ? "the " + $0.place.kind.label.lowercased() : $0.place.name) } ?? "to the end of the trail" }
        if p.isOff { return guide.trip.mode == .transit ? "Go back to the line on the map" : "Looking for another way" }
        if case .stop(let n) = guide.next?.sign { return (p.stop == nil ? "Stop \(n): " : "") + (guide.next?.text ?? "") }
        return guide.next?.text ?? ""
    }

    @ViewBuilder private var more: some View {
        let p = guide.progress
        switch guide.trip.mode {
        case .car:
            if let lanes = guide.next?.lanes, !lanes.isEmpty, p.toNext < 250 {
                divider
                HStack(spacing: 6) {
                    ForEach(Array(lanes.enumerated()), id: \.offset) { _, lane in
                        HStack(spacing: 0) { ForEach(lane.arrows, id: \.self) { Image(systemName: $0.symbol) } }
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(lane.isGood ? Theme.ink : Color(hex: "8FA0AD"))
                            .frame(minWidth: 38, minHeight: 34)
                            .background(lane.isGood ? .white : .clear, in: .rect(cornerRadius: 7))
                            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Color(hex: "8FA0AD").opacity(lane.isGood ? 0 : 0.5)) }
                    }
                }
                .accessibilityLabel("Lanes")
            } else { then(within: 400) }
        case .bike:
            if let way = p.way {
                divider
                HStack(spacing: 8) {
                    Capsule().fill(Color(hex: Theme.wayHex(way))).strokeBorder(.white, lineWidth: 1.5).frame(width: 22, height: 10)
                    Text("\(way.label) for \(model.settings.units.distance(p.wayLeft))" + (p.nextWay.map { ", then " + $0.label.lowercased() } ?? "")).lineLimit(1).minimumScaleFactor(0.8)
                }
                .font(.subheadline)
            }
        case .walk: if !guide.trip.isTrail { then(within: 130) }
        case .transit: EmptyView()
        }
    }

    /// The turn after the next one, when it comes soon after it.
    @ViewBuilder private func then(within meters: Double) -> some View {
        if let then = guide.afterNext, let next = guide.next, next.meters < meters {
            divider
            HStack(spacing: 8) {
                Text("Then")
                Image(systemName: then.sign.symbol).fontWeight(.semibold)
                Text(then.text).lineLimit(1)
            }
            .font(.subheadline)
        }
    }

    private var divider: some View { Rectangle().fill(.white.opacity(0.18)).frame(height: 1) }
}

/// What to do next by public transport: where to walk, what to take, how many stops are left and where to get off.
private struct TransitBanner: View {
    @Environment(AppModel.self) private var model
    let moment: TransitMoment
    /// The rides from now on, with the times to expect. They aren't the planned ones after a missed train.
    let rides: [Ride]

    /// What is below the line.
    private enum More {
        case line(Ride, text: String)
        case text(String, time: String = "")
    }

    var body: some View {
        let isLast = if case .getOff = moment { true } else { false }, units = model.settings.units
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                switch moment {
                case .walk(let to, let turn, let meters, _): head(symbol: turn?.sign.symbol ?? "figure.walk", units.distance(meters), turn?.text ?? "Walk to " + to)
                case .change(let ride, let seconds): head(symbol: "figure.walk", "Walk \(Units.duration(seconds)) to the \(ride.line.sign)", "Change at " + (ride.stops.first?.name ?? ""))
                case .wait(let ride):
                    RideBadge(line: ride.line, isLarge: true, isOnDark: true)
                    texts(leaves(ride), ride.headsign.isEmpty ? "" : "towards " + ride.headsign)
                case .ride(let ride, let stops, _):
                    RideBadge(line: ride.line, isLarge: true, isOnDark: true)
                    texts("Ride \(stops) \(stops == 1 ? "stop" : "stops")", "Get off at " + (ride.stops.last?.name ?? ""))
                // What to do counts more here than how far it is
                case .getOff(let ride, _): head(symbol: "figure.walk.departure", "Get off at the next stop", (ride.stops.last?.name ?? "") + ", " + clock((rides.first ?? ride).end), isLast: true)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            if let more {
                Rectangle().fill(.white.opacity(isLast ? 0.4 : 0.18)).frame(height: 1)
                HStack(spacing: 8) {
                    switch more {
                    case .line(let ride, let text):
                        RideBadge(line: ride.line, isOnDark: true)
                        Text(text).lineLimit(1).minimumScaleFactor(0.75)
                        Spacer(minLength: 0)
                        Text(clock(ride.departures(from: model.clock).first ?? ride.start)).monospacedDigit()
                    case .text(let text, let time):
                        Text(text).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(time).monospacedDigit().fixedSize()
                    }
                }
                .font(.callout)
                .accessibilityElement(children: .combine)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(isLast ? Theme.accent : Theme.ink, in: .rect(cornerRadius: 18))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
    }

    @ViewBuilder private func head(symbol: String, _ title: String, _ text: String, isLast: Bool = false) -> some View {
        Image(systemName: symbol).font(.system(size: 30, weight: .semibold)).frame(width: 44)
        texts(title, text, isLast: isLast)
    }

    private func texts(_ title: String, _ text: String, isLast: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(isLast ? .title3.bold() : .title2.bold()).lineLimit(1).minimumScaleFactor(0.7)
            if !text.isEmpty { Text(text).font(isLast ? .title3 : .body).lineLimit(2) }
        }
    }

    private func clock(_ time: Date) -> String { Units.clock(time, in: model.zone) }

    private func leaves(_ ride: Ride) -> String {
        let now = model.clock
        // One that is late may still come, and nobody knows when
        guard let next = ride.departures(from: now).first else { return "Was due at " + clock(ride.start) }
        let seconds = next.timeIntervalSince(now)
        // Hours ahead, the time says more
        return seconds < 30 ? "Leaves now" : seconds < 5400 ? "Leaves in " + Units.duration(seconds) : "Leaves at " + clock(next)
    }

    private var more: More? {
        func to(_ ride: Ride) -> String { ride.headsign.isEmpty ? "from " + (ride.stops.first?.name ?? "") : "towards " + ride.headsign }
        switch moment {
        case .walk(_, _, _, let then): return then.map { .line(rides.first ?? $0, text: to($0)) }
        case .change(let ride, _): return .line(rides.first ?? ride, text: to(ride))
        case .wait(let ride): return .text(ride.stops.first?.name ?? "", time: ride.departures(from: model.clock).prefix(3).map(clock).joined(separator: ", "))
        case .ride(let ride, _, let next): return .text("Next: " + next.name, time: clock(ride.stops.firstIndex(of: next).flatMap { rides.first?.stops[$0].time } ?? next.time))
        case .getOff(_, let then):
            switch then?.kind {
            case .change(let ride): return .line(rides.dropFirst().first ?? ride, text: "Then change to the " + ride.line.sign)
            case .walk: return then.map { .text("Then walk " + Units.duration($0.seconds)) }
            case .ride, .stop, nil: return nil
            }
        }
    }
}

/// The speed limit and how fast the car goes.
struct SpeedSign: View {
    @Environment(AppModel.self) private var model
    let guide: Guide

    var body: some View {
        let kmh = model.speed * 3.6, units = model.settings.units, limit = guide.progress.limit
        HStack(spacing: 8) {
            if let limit {
                Text(units.speed(kmh: Double(limit)))
                    .font(.title3.bold())
                    .frame(width: 50, height: 50)
                    .background(.white, in: .circle)
                    .overlay { Circle().strokeBorder(Color(hex: "C8102E"), lineWidth: 5) }
                    .accessibilityLabel("Limit \(units.speed(kmh: Double(limit)))")
            }
            VStack(spacing: -2) {
                Text(units.speed(kmh: kmh)).font(.title2.bold()).monospacedDigit().foregroundStyle(limit.map { kmh > Double($0) + 5 } == true ? Theme.red : Theme.ink)
                Text(units.speedName).font(.caption2).foregroundStyle(Theme.muted)
            }
            .frame(minWidth: 40)
        }
        .padding(5)
        .padding(.trailing, 8)
        .background(.white, in: .capsule)
        .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
    }
}
