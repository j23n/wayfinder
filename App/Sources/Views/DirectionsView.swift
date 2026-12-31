import SwiftUI
import WayfinderKit

struct DirectionsView: View {
    @Environment(AppModel.self) private var model
    let place: Place

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                modes.padding(.bottom, 12)
                OptionsRow().padding(.bottom, 12)
                switch model.ways[model.settings.mode] {
                case .found(let trips): found(trips)
                case .looking, nil: ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
                case .failed(let problem): Text(text(problem)).font(.subheadline).foregroundStyle(Theme.muted).padding(.vertical, 16)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
    }

    private func text(_ problem: DirectionsProblem) -> String {
        switch problem {
        case .outside: "The start or the end is outside this offline map."
        case .noWay where model.settings.mode == .transit: "No bus or train goes there in the next few hours."
        case .noWay: "There’s no way there that this map knows."
        case .broken: "Directions don’t work with this map."
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button { model.back() } label: { Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold)) }.buttonStyle(RoundButton()).accessibilityLabel("Back")
            VStack(alignment: .leading, spacing: 1) {
                Text(place.title).font(.title3.bold()).lineLimit(1).accessibilityAddTraits(.isHeader)
                Menu {
                    if model.here != nil { Button("Your location", systemImage: "location") { model.startFrom(nil) } }
                    if let start = model.area?.info.start { Button(start.name, systemImage: "mappin") { model.startFrom(.point(start.coordinate, name: start.name)) } }
                    ForEach(model.store.saved.all.filter { $0.id != place.id && model.area?.info.box.contains($0.place.coordinate) == true }.prefix(12)) { s in
                        Button(s.place.title, systemImage: "bookmark") { model.startFrom(s.place) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("From " + model.start.title).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption2.bold())
                    }
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Start: \(model.start.title)")
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 18)
        .padding(.bottom, 14)
    }

    private var modes: some View {
        HStack(spacing: 8) {
            ForEach(TravelMode.allCases) { mode in
                let isOn = model.settings.mode == mode
                Button { model.choose(mode) } label: {
                    VStack(spacing: 3) {
                        Image(systemName: mode.symbol).font(.system(size: 17, weight: .medium)).frame(height: 20)
                        Text(time(mode)).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.7)
                        Text(mode.label).font(.caption)
                    }
                    .frame(maxWidth: .infinity, minHeight: 72)
                    .foregroundStyle(isOn ? .white : Theme.ink)
                    .background(isOn ? Theme.ink : Theme.soft, in: .rect(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }

    private func time(_ mode: TravelMode) -> String {
        switch model.ways[mode] {
        case .found(let trips): Units.duration(trips.first?.seconds ?? 0)
        case .failed: "None"
        case .looking, nil: "…"
        }
    }

    @ViewBuilder private func found(_ trips: [Trip]) -> some View {
        if let trip = model.trip {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Arrive " + Units.clock(trip.arrive ?? Date().addingTimeInterval(trip.seconds), in: model.zone)).font(.headline)
                    Text(summary(trip)).font(.subheadline).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
                Button { model.startGuiding() } label: { Label(model.startsHere ? "Start" : "Preview", systemImage: model.startsHere ? "location.north.fill" : "play.fill") }
                    .buttonStyle(BoxButton(fill: Theme.accent, ink: .white, isWide: false))
            }
            .padding(.bottom, 12)
            if trip.mode == .transit { departures(trips) }
            if !trip.ways.isEmpty { WayBar(trip: trip).padding(.bottom, 12) }
            StepList(trip: trip)
        }
    }

    private func summary(_ trip: Trip) -> String {
        let units = model.settings.units
        var out = [Units.duration(trip.seconds)]
        if trip.mode == .transit {
            out.append(trip.rides.count == 1 ? "1 ride" : "\(trip.rides.count) rides")
            out.append(units.distance(trip.steps.filter { $0.line == nil }.reduce(0) { $0 + $1.meters }) + " on foot")
        } else {
            out.append(units.distance(trip.meters))
            if let climb = trip.climb, climb >= 20, trip.mode != .car { out.append("\(Int(model.settings.miles ? climb * 3.281 : climb)) \(model.settings.miles ? "ft" : "m") up") }
            if trip.mode == .car { out.append(trip.hasToll ? "with tolls" : "parking not included") }
            if trip.hasFerry { out.append("with a ferry") }
        }
        // A number stays with its unit
        return out.map { $0.replacingOccurrences(of: " ", with: "\u{A0}") }.joined(separator: ", ")
    }

    @ViewBuilder private func departures(_ trips: [Trip]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if trips.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(trips.enumerated()), id: \.offset) { i, t in
                            let isOn = i == model.departure
                            Button { model.departure = i } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("\(Units.clock(t.leave ?? Date(), in: model.zone)) – \(Units.clock(t.arrive ?? Date(), in: model.zone))").font(.subheadline.bold()).monospacedDigit()
                                    HStack(spacing: 4) { ForEach(Array(t.rides.enumerated()), id: \.offset) { _, r in LineBadge(line: r.value) } }
                                }
                                .padding(10)
                                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(isOn ? Theme.ink : Theme.line, lineWidth: isOn ? 2 : 1) }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isOn ? .isSelected : [])
                        }
                    }
                }
            }
            if model.area?.timetable?.isPast(Date()) == true { OldTimetable() }
        }
        .padding(.bottom, 12)
    }
}

/// What to prefer or avoid on the way, before it and during it.
struct OptionsRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let o = model.settings.options
        HStack(spacing: 8) {
            switch model.guide?.trip.mode ?? model.settings.mode {
            case .walk:
                title("Avoid")
                toggle("Stairs", \.avoidStairs)
            case .bike:
                title("Prefer")
                Chip(label: "Quiet streets", isOn: o.quietStreets) { set(\.quietStreets, true) }
                Chip(label: "Fastest", isOn: !o.quietStreets) { set(\.quietStreets, false) }
            case .car:
                title("Avoid")
                toggle("Motorways", \.avoidMotorways)
                toggle("Tolls", \.avoidTolls)
                toggle("Ferries", \.avoidFerries)
            case .transit: EmptyView()
            }
        }
    }

    private func title(_ text: String) -> some View { Text(text).font(.subheadline).foregroundStyle(Theme.muted) }

    private func toggle(_ label: String, _ key: WritableKeyPath<RouteOptions, Bool>) -> some View {
        let isOn = model.settings.options[keyPath: key]
        return Chip(label: label, isOn: isOn) { set(key, !isOn) }
    }

    private func set(_ key: WritableKeyPath<RouteOptions, Bool>, _ value: Bool) {
        var o = model.settings.options
        o[keyPath: key] = value
        model.choose(o)
    }
}

/// A bike route's length in the colors of what each part is like, with what they mean.
struct WayBar: View {
    @Environment(AppModel.self) private var model
    let trip: Trip
    var at = 0.0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                HStack(spacing: 0) {
                    ForEach(Array(trip.ways.enumerated()), id: \.offset) { _, w in
                        Color(hex: Theme.wayHex(w.value)).frame(width: g.size.width * w.length / max(1, trip.meters))
                    }
                }
                .overlay(alignment: .leading) { Color(hex: "C9C6BE").frame(width: g.size.width * min(1, at / max(1, trip.meters))) }
            }
            .frame(height: 7)
            .clipShape(.capsule)
            .accessibilityHidden(true)
            HStack(spacing: 14) {
                ForEach(WayKind.allCases, id: \.self) { kind in
                    let meters = trip.ways.filter { $0.value == kind }.reduce(0) { $0 + max(0, $1.to - max($1.from, at)) }
                    if meters > 5 {
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 2).fill(Color(hex: Theme.wayHex(kind))).frame(width: 9, height: 9)
                            Text(kind.label)
                            Text(model.settings.units.distance(meters)).foregroundStyle(Theme.muted)
                        }
                        .font(.footnote)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    }
                }
            }
        }
    }
}

struct StepList: View {
    @Environment(AppModel.self) private var model
    let trip: Trip
    var current: Int?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(trip.steps.enumerated()), id: \.offset) { i, step in
                Line()
                HStack(spacing: 12) {
                    if let line = step.line { LineBadge(line: line).frame(minWidth: 32) } else {
                        Image(systemName: trip.mode == .transit && step.sign == .straight ? "figure.walk" : step.sign.symbol)
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 32, height: 32)
                            .background(Theme.soft, in: .rect(cornerRadius: 8))
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(step.text).font(.subheadline.weight(i == current ? .bold : .medium))
                        if !step.detail.isEmpty { Text(step.detail).font(.footnote).foregroundStyle(Theme.muted) }
                    }
                    Spacer(minLength: 4)
                    Text(measure(step)).font(.subheadline).foregroundStyle(Theme.muted)
                }
                .padding(.vertical, 9)
                .opacity(i < current ?? 0 ? 0.45 : 1)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func measure(_ step: Step) -> String {
        if step.line != nil { return step.stops.count == 2 ? "1 stop" : "\(step.stops.count - 1) stops" }
        return step.sign == .arrive || step.meters < 5 ? "" : trip.mode == .transit ? Units.duration(step.seconds) : model.settings.units.distance(step.meters)
    }
}
