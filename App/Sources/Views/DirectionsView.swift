import SwiftUI
import WayfinderKit

struct DirectionsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    PanelHeader(title: "Directions") { model.back() }.padding(.bottom, -8)
                    EndsCard()
                    modes
                    if model.settings.mode == .transit { LeavingRow() } else { OptionsRow() }
                    way
                }
                .padding(.bottom, 26)
                // The panel is as high as this, so the rest comes when it's pulled up
                .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { model.headHeight = $0 }
                if let trip = model.trip {
                    if !trip.ways.isEmpty { WayBar(trip: trip).padding(.bottom, 12) }
                    StepList(trip: trip)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
        .task(id: model.ways[.transit]) { await model.keepDeparturesNew() }
    }

    @ViewBuilder private var way: some View {
        switch model.ways[model.settings.mode] {
        case .found(let trips): found(trips)
        case .looking, nil: ProgressView().frame(maxWidth: .infinity, minHeight: 46)
        case .noLocation: noLocation
        case .failed(let problem): Text(text(problem)).font(.subheadline).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
        }
    }

    /// The way leads from or to where the person is, so it waits for that, or for another place.
    @ViewBuilder private var noLocation: some View {
        let i = model.ends.firstIndex(of: .here) ?? 0, isDenied = model.location.isDenied, isOutside = model.location.coordinate != nil
        HStack(spacing: 10) {
            if !isDenied, !isOutside { ProgressView() }
            Text(isDenied ? "Your location is off" : isOutside ? "You’re outside this offline map" : "Finding your location").font(.subheadline).foregroundStyle(Theme.muted).lineLimit(2)
            Spacer(minLength: 0)
            if isDenied, let url = URL(string: UIApplication.openSettingsURLString) { Button("Settings") { UIApplication.shared.open(url) }.buttonStyle(BoxButton(isWide: false)) }
            Button(i == 0 ? "Choose a start" : i == model.ends.count - 1 ? "Choose an end" : "Choose a stop") { model.choose(model.spot(at: i)) }.buttonStyle(BoxButton(fill: Theme.accent, ink: .white, isWide: false))
        }
        .frame(minHeight: 46)
    }

    private func text(_ problem: DirectionsProblem) -> String {
        switch problem {
        case .outside: model.ends.count > 2 ? "One of the places is outside this offline map." : "The start or the end is outside this offline map."
        case .walkingIsFaster: "Walking is faster than any bus or train here."
        case .noWay where model.settings.mode == .transit: "No bus or train goes there within a week."
        case .noWay: "There’s no way there that this map knows."
        case .broken: "Directions don’t work with this map."
        }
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
        case .noLocation: "–"
        }
    }

    @ViewBuilder private func found(_ trips: [Trip]) -> some View {
        if let trip = model.trip {
            if trip.mode == .transit { departures(trips) }
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Arrive " + Units.time(trip.arrive ?? Date().addingTimeInterval(trip.seconds), in: model.zone)).font(.headline)
                    Text(summary(trip)).font(.subheadline).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
                Button { model.startGuiding() } label: { Label(model.startsHere ? "Start" : "Preview", systemImage: model.startsHere ? "location.north.fill" : "play.fill") }
                    .buttonStyle(BoxButton(fill: Theme.accent, ink: .white, isWide: false))
            }
            .frame(minHeight: 46)
        }
    }

    private func summary(_ trip: Trip) -> String {
        let units = model.settings.units
        var out = [Units.duration(trip.seconds)]
        if !trip.stops.isEmpty { out.append(trip.stops.count == 1 ? "1 stop" : "\(trip.stops.count) stops") }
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
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(trips.enumerated()), id: \.offset) { i, t in
                        let isOn = i == model.departure
                        Button { model.choose(departure: i) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("\(Units.time(t.leave ?? Date(), in: model.zone).capitalizedFirst) – \(Units.clock(t.arrive ?? Date(), in: model.zone))").font(.subheadline.bold()).monospacedDigit()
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
            if let trip = model.trip, case .found(let walks)? = model.ways[.walk], let walk = walks.first, walk.seconds <= trip.seconds {
                Text("Walking is faster.").font(.footnote).foregroundStyle(Theme.muted)
            }
            if trips.contains(where: { t in t.leave.map { model.area?.timetable?.isPast($0) == true } ?? false }) { OldTimetable() }
        }
    }
}

/// Where the way starts, the stops, and where it ends. Each can change, and with stops their order too.
private struct EndsCard: View {
    @Environment(AppModel.self) private var model
    @ScaledMetric private var height = 48.0

    private struct Row: Identifiable {
        /// The same place can be there twice.
        struct ID: Hashable { let end: AppModel.End; let time: Int }
        let id: ID
        let index: Int
    }

    private var rows: [Row] {
        var times: [AppModel.End: Int] = [:]
        return model.ends.enumerated().map { i, end in
            times[end, default: 0] += 1
            return Row(id: Row.ID(end: end, time: times[end] ?? 0), index: i)
        }
    }

    var body: some View {
        let count = model.ends.count
        VStack(spacing: 0) {
            List {
                ForEach(rows) { row in
                    line(row.index, of: count)
                        .frame(height: height)
                        .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 6))
                        .listRowBackground(Color.clear.overlay(alignment: .top) { if row.index > 0 { Rectangle().fill(Color(hex: "DCD9D0")).frame(height: 1).padding(.leading, 14) } })
                        .listRowSeparator(.hidden)
                }
                .onMove { from, to in
                    guard let i = from.first else { return }
                    model.moveEnd(from: i, to: to > i ? to - 1 : to)
                }
                .moveDisabled(count < 3)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .environment(\.defaultMinListRowHeight, height)
            .environment(\.editMode, .constant(count < 3 ? .inactive : .active))
            .contentMargins(.all, 0, for: .scrollContent)
            .frame(height: height * Double(count))
            .padding(.trailing, count < 3 ? 0 : 8)
            Rectangle().fill(Color(hex: "DCD9D0")).frame(height: 1).padding(.leading, 14).padding(.trailing, count < 3 ? 0 : 8)
            HStack(spacing: 0) {
                Button { model.choose(.newStop) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "plus").fontWeight(.semibold).frame(width: 24)
                        Text("Add stop").font(.body.weight(.semibold))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Theme.transit)
                    .frame(minHeight: 46)
                    .contentShape(.rect)
                }
                .disabled(count >= AppModel.mostStops + 2)
                if count == 2 {
                    Button { model.swapEnds() } label: { Image(systemName: "arrow.up.arrow.down").font(.system(size: 15, weight: .semibold)).frame(width: 44, height: 46).contentShape(.rect) }
                        .accessibilityLabel("Swap start and end")
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
        }
        .buttonStyle(.plain)
        .background(Theme.soft, in: .rect(cornerRadius: 14))
    }

    private func line(_ i: Int, of count: Int) -> some View {
        let isLast = i == count - 1, end = model.ends[min(i, model.ends.count - 1)], name = model.place(of: end).map(model.title) ?? "Your location"
        let label = i == 0 ? "From" : isLast ? "To" : "Stop \(i)"
        return HStack(spacing: 0) {
            Button { model.choose(model.spot(at: i)) } label: {
                HStack(spacing: 12) {
                    icon(end, number: i > 0 && !isLast ? i : nil, isLast: isLast).frame(width: 24)
                    Text(name).font(.body.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
            }
            .accessibilityLabel("\(label): \(name)")
            if count > 2 {
                Button { model.removeEnd(at: i) } label: { Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted).frame(width: 40, height: 44).contentShape(.rect) }
                    .accessibilityLabel("Remove \(name)")
            }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Theme.ink)
        .accessibilityActions {
            if count > 2, i > 0 { Button("Move up") { model.moveEnd(from: i, to: i - 1) } }
            if count > 2, !isLast { Button("Move down") { model.moveEnd(from: i, to: i + 1) } }
        }
    }

    @ViewBuilder private func icon(_ end: AppModel.End, number: Int?, isLast: Bool) -> some View {
        if let number {
            Text("\(number)").font(.footnote.bold()).foregroundStyle(.white).frame(width: 22, height: 22).background(Theme.accent, in: .circle)
        } else if end == .here {
            // Gray until the location is known
            Circle().fill(model.here == nil ? Color(hex: "A9A69C") : Theme.location).strokeBorder(.white, lineWidth: 3).frame(width: 17, height: 17).background { Circle().fill(Theme.ink.opacity(0.25)).padding(-1) }
        } else if isLast {
            Image(systemName: "mappin.and.ellipse").foregroundStyle(Theme.accent)
        } else {
            Circle().strokeBorder(Theme.ink, lineWidth: 4).frame(width: 15, height: 15)
        }
    }
}

/// When to leave by public transport.
private struct LeavingRow: View {
    @Environment(AppModel.self) private var model

    /// The person's own, with 24 hours like all times in the app.
    private static let locale: Locale = {
        var parts = Locale.Components(locale: .current)
        parts.hourCycle = .zeroToTwentyThree
        return Locale(components: parts)
    }()

    var body: some View {
        HStack(spacing: 8) {
            Text("Leave").font(.subheadline).foregroundStyle(Theme.muted)
            Chip(label: "Now", isOn: model.leaving == nil) { model.leave(at: nil) }.fixedSize()
            if let time = model.leaving {
                DatePicker("Leave at", selection: Binding { time } set: { model.leave(at: $0) }, in: min(time, Date())..., displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .datePickerStyle(.compact)
                    // The times are those of the place, not of the device
                    .environment(\.timeZone, model.zone)
                    .environment(\.locale, Self.locale)
                    .tint(Theme.accent)
            } else {
                // The next full quarter of an hour, at least half an hour away
                Chip(label: "Later") { model.leave(at: Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 900 + 2).rounded(.up) * 900)) }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 36)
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
        let start = trip.leave ?? Date(), after = Dictionary(trip.stops.map { ($0.number, $0.after) }) { a, _ in a }
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(trip.steps.enumerated()), id: \.offset) { i, step in
                Line()
                HStack(spacing: 12) {
                    if let line = step.line { LineBadge(line: line).frame(minWidth: 32) } else if case .stop(let n) = step.sign {
                        Text("\(n)").font(.footnote.bold()).foregroundStyle(.white).frame(width: 32, height: 32).background(Theme.accent, in: .circle).accessibilityLabel("Stop \(n)")
                    } else {
                        Image(systemName: trip.mode == .transit && step.sign == .straight ? "figure.walk" : step.sign.symbol)
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 32, height: 32)
                            .background(Theme.soft, in: .rect(cornerRadius: 8))
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(step.text).font(.subheadline.weight(i == current || isStop(step) ? .bold : .medium))
                        if !step.detail.isEmpty { Text(step.detail).font(.footnote).foregroundStyle(Theme.muted) }
                    }
                    Spacer(minLength: 4)
                    Text(measure(step, start, after)).font(.subheadline).foregroundStyle(Theme.muted)
                }
                .padding(.vertical, 9)
                .opacity(i < current ?? 0 ? 0.45 : 1)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func isStop(_ step: Step) -> Bool { if case .stop = step.sign { true } else { false } }

    private func measure(_ step: Step, _ start: Date, _ after: [Int: TimeInterval]) -> String {
        // During the way, the times from its start are no longer right
        if case .stop(let n) = step.sign { return current == nil ? after[n].map { Units.clock(start.addingTimeInterval($0), in: model.zone) } ?? "" : "" }
        if step.line != nil { return step.stops.count == 2 ? "1 stop" : "\(step.stops.count - 1) stops" }
        return step.sign == .arrive || step.meters < 5 ? "" : trip.mode == .transit ? Units.duration(step.seconds) : model.settings.units.distance(step.meters)
    }
}
