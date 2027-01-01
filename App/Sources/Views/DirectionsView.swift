import SwiftUI
import WayfinderKit

struct DirectionsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    PanelHeader(title: "Directions") { model.back() }.padding(.bottom, -8)
                    EndsCard()
                    modes
                    if model.settings.mode == .transit { LeavingCard(trips: trips, isShort: isShort) } else { OptionsRow() }
                    way
                }
                .padding(.bottom, 26)
                // The panel is as high as this, so the rest comes when it's pulled up. Then it can have more departures, which
                // go again when it's pulled down.
                .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { if model.size != .large || trips.count <= LeavingCard.few { model.headHeight = $0 } }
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

    /// The journeys by public transport, when that's how the person goes.
    private var trips: [Trip] {
        guard model.settings.mode == .transit, case .found(let trips)? = model.ways[.transit] else { return [] }
        return trips
    }

    /// Whether the panel only has room for a few departures.
    private var isShort: Bool { width != .regular && model.size != .large }

    @ViewBuilder private var way: some View {
        switch model.ways[model.settings.mode] {
        case .found: found
        case .looking, nil: ProgressView().frame(maxWidth: .infinity, minHeight: 46)
        case .noLocation: noLocation
        case .needs(let maps, let trips): MissingMaps(maps: maps, without: trips.first)
        case .failed(.outside) where model.downloads.maps == nil: LookForMaps()
        case .failed(let problem): Text(text(problem)).font(.subheadline).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
        }
    }

    /// The way leads from or to where the person is, so it waits for that, or for another place.
    @ViewBuilder private var noLocation: some View {
        let i = model.ends.firstIndex(of: .here) ?? 0, isDenied = model.location.isDenied, isOutside = model.location.coordinate != nil
        HStack(spacing: 10) {
            if !isDenied, !isOutside { ProgressView() }
            Text(isDenied ? "Your location is off" : isOutside ? "You’re outside your offline maps" : "Finding your location").font(.subheadline).foregroundStyle(Theme.muted).lineLimit(2)
            Spacer(minLength: 0)
            if isDenied, let url = URL(string: UIApplication.openSettingsURLString) { Button("Settings") { UIApplication.shared.open(url) }.buttonStyle(BoxButton(isWide: false)) }
            Button(i == 0 ? "Choose a start" : i == model.ends.count - 1 ? "Choose an end" : "Choose a stop") { model.choose(model.spot(at: i)) }.buttonStyle(BoxButton(fill: Theme.accent, ink: .white, isWide: false))
        }
        .frame(minHeight: 46)
    }

    private func text(_ problem: DirectionsProblem) -> String {
        switch problem {
        case .outside where model.unmapped.isEmpty: "Your maps don’t have a way there."
        case .outside: "There’s no map to download for \(names(model.unmapped.map(model.title))) yet."
        case .tooFar: model.settings.mode == .walk ? "That’s too far to walk." : "That’s too far to go by bike."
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
        case .failed(.outside) where model.downloads.maps == nil: "No map"
        case .failed: "None"
        case .needs(_, let trips): trips.first.map { Units.duration($0.seconds) } ?? "No map"
        case .looking, nil: "…"
        case .noLocation: "–"
        }
    }

    @ViewBuilder private var found: some View {
        if let trip = model.trip {
            if trip.mode == .transit { notes(trip) }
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
            if let ascent = trip.ascent, ascent >= 20, trip.mode != .car { out.append(model.settings.units.height(ascent) + " ascent") }
            if trip.mode == .car { out.append(trip.hasToll ? "with tolls" : "parking not included") }
            if trip.hasFerry { out.append("with a ferry") }
        }
        // A number stays with its unit
        return out.map { $0.replacingOccurrences(of: " ", with: "\u{A0}") }.joined(separator: ", ")
    }

    @ViewBuilder private func notes(_ trip: Trip) -> some View {
        if case .found(let walks)? = model.ways[.walk], let walk = walks.first, walk.seconds <= trip.seconds {
            Text("Walking is faster.").font(.footnote).foregroundStyle(Theme.muted)
        }
        if let leave = trips.compactMap(\.leave).max(), let last = model.endedTimetable(at: model.ends.compactMap(model.place), before: leave) { OldTimetable(last: last) }
    }
}

private func names(_ all: [String]) -> String { all.formatted(.list(type: .and)) }

/// The maps that the best way needs, and one button to download them all.
private struct MissingMaps: View {
    @Environment(AppModel.self) private var model
    let maps: [Catalog.Map]
    /// A way that does without them.
    let without: Trip?

    var body: some View {
        let downloads = model.downloads, waiting = maps.filter { downloads.states[$0.id] == nil }
        let size = Int64(waiting.reduce(0) { $0 + downloads.size(of: $1) }).formatted(.byteCount(style: .file))
        VStack(alignment: .leading, spacing: 12) {
            Text("\(without == nil ? "This trip" : "The fastest way") needs \(maps.count == 1 ? "a map" : "\(maps.count) maps") that you don’t have yet.").foregroundStyle(Theme.muted)
            ForEach(maps) { map in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(map.info.title).font(.headline)
                        Spacer()
                        if downloads.states[map.id] == nil { Text(Int64(downloads.size(of: map)).formatted(.byteCount(style: .file))).foregroundStyle(Theme.muted).monospacedDigit() }
                    }
                    .accessibilityElement(children: .combine)
                    if downloads.states[map.id] != nil { DownloadRow(map: map, label: "Download") }
                }
            }
            if !waiting.isEmpty {
                Button("Download \(waiting.count == 1 ? "map" : "\(waiting.count) maps") (\(size))") { for map in waiting { downloads.start(map) } }.buttonStyle(BoxButton())
            }
            if let without {
                Button("Go without \(maps.count == 1 ? "it" : "them") (\(Units.duration(without.seconds)))") { model.goWithoutMoreMaps() }.buttonStyle(BoxButton())
            }
            if !waiting.isEmpty { Text(DownloadRow.note).font(.footnote).foregroundStyle(Theme.muted) }
        }
        .font(.subheadline)
    }
}

/// Without the list of maps, nobody knows which ones a way needs. The app only asks for it when the person wants it.
private struct LookForMaps: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let downloads = model.downloads, places = model.unmapped.map(model.title)
        VStack(alignment: .leading, spacing: 10) {
            Text(places.isEmpty ? "Your maps don’t have a way there. Another map may help." : "You have no offline map of \(names(places)) yet.").foregroundStyle(Theme.muted)
            if downloads.isLoading {
                ProgressView().frame(maxWidth: .infinity, minHeight: 46)
            } else {
                if downloads.couldNotLoad { Text("The list of maps couldn’t be loaded. Check your connection.").foregroundStyle(Theme.red) }
                Button(downloads.couldNotLoad ? "Try again" : "Look for maps") { Task { await model.lookForMaps() } }.buttonStyle(BoxButton())
                Text(DownloadRow.note).font(.footnote).foregroundStyle(Theme.muted)
            }
        }
        .font(.subheadline)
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
                        .listRowBackground(Color.clear.overlay(alignment: .top) { if row.index > 0 { Rectangle().fill(Theme.cardLine).frame(height: 1).padding(.leading, 14) } })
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
            Rectangle().fill(Theme.cardLine).frame(height: 1).padding(.leading, 14).padding(.trailing, count < 3 ? 0 : 8)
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

/// When to leave by public transport, and what leaves then. It looks like the card with the ends above it.
private struct LeavingCard: View {
    @Environment(AppModel.self) private var model
    @ScaledMetric private var height = 48.0
    @State private var isChoosing = false
    let trips: [Trip]
    /// Shows only a few departures, with the chosen one among them.
    let isShort: Bool
    static let few = 3

    private var shown: Range<Int> {
        guard isShort, trips.count > Self.few else { return trips.indices }
        let end = min(max(Self.few, model.departure + 1), trips.count)
        return end - Self.few ..< end
    }

    private var title: String {
        guard let time = model.leaving else { return "Leave now" }
        let day = Units.day(time, in: model.zone)
        return "Leave " + (day.isEmpty ? "" : day + " ") + "at " + Units.clock(time, in: model.zone)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { isChoosing = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "clock").frame(width: 24)
                        Text(title).font(.body.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                        if model.leaving == nil { Image(systemName: "chevron.down").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted).frame(width: 44) }
                    }
                    .frame(minHeight: height)
                    .contentShape(.rect)
                }
                .accessibilityLabel(title)
                .accessibilityHint("Changes when to leave")
                if model.leaving != nil {
                    Button { model.leave(at: nil) } label: { Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted).frame(width: 44, height: 44).contentShape(.rect) }
                        .accessibilityLabel("Leave now instead")
                }
            }
            .padding(.trailing, 6)
            ForEach(shown, id: \.self) { i in
                Rectangle().fill(Theme.cardLine).frame(height: 1)
                row(i)
            }
        }
        .padding(.leading, 14)
        .foregroundStyle(Theme.ink)
        .buttonStyle(.plain)
        .background(Theme.soft, in: .rect(cornerRadius: 14))
        .sheet(isPresented: $isChoosing) { LeavingView(leaving: model.leaving).environment(model).preferredColorScheme(.light).tint(Theme.accent) }
    }

    private func row(_ i: Int) -> some View {
        let trip = trips[i], isOn = i == model.departure
        let times = Text(Units.times(trip.leave ?? Date(), trip.arrive ?? Date(), in: model.zone).capitalizedFirst).font(.body.weight(isOn ? .semibold : .regular)).monospacedDigit()
        let lines = HStack(spacing: 4) { ForEach(Array(trip.rides.enumerated()), id: \.offset) { _, r in LineBadge(line: r.value) } }
        return Button { model.choose(departure: i) } label: {
            HStack(spacing: 12) {
                Circle().fill(.white).strokeBorder(isOn ? Theme.ink : Color(hex: "8A9199"), lineWidth: isOn ? 6 : 2).frame(width: 18, height: 18).frame(width: 24)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        times.lineLimit(1)
                        Spacer(minLength: 0)
                        lines
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        times
                        lines
                    }
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.trailing, 14)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Asks for the day and the time to leave.
private struct LeavingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var time: Date
    @State private var height: CGFloat = 270
    private let first: Date

    /// The person's own, with 24 hours like all times in the app.
    private static let locale: Locale = {
        var parts = Locale.Components(locale: .current)
        parts.hourCycle = .zeroToTwentyThree
        return Locale(components: parts)
    }()

    init(leaving: Date?) {
        let now = Date()
        // The next full quarter of an hour, at least half an hour away
        let time = leaving ?? Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 900 + 2).rounded(.up) * 900)
        _time = State(initialValue: time)
        first = min(time, now)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("When to leave").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                picker("Day", .date)
                Rectangle().fill(Theme.cardLine).frame(height: 1).padding(.leading, 14)
                picker("Time", .hourAndMinute)
            }
            .background(Theme.soft, in: .rect(cornerRadius: 14))
            HStack(spacing: 8) {
                Button("Leave now") { choose(nil) }.buttonStyle(BoxButton())
                Button("Done") { choose(time) }.buttonStyle(BoxButton.main)
            }
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 16)
        .frame(idealWidth: 380, maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { height = $0 }
        .presentationDetents([.height(height)])
        .presentationSizing(.fitted)
        .presentationBackground(.white)
    }

    private func picker(_ label: String, _ parts: DatePickerComponents) -> some View {
        DatePicker(label, selection: $time, in: first..., displayedComponents: parts)
            .datePickerStyle(.compact)
            .font(.body.weight(.semibold))
            // The times are those of the place, not of the device
            .environment(\.timeZone, model.zone)
            .environment(\.locale, Self.locale)
            .padding(.leading, 14)
            .padding(.trailing, 10)
            .frame(minHeight: 54)
    }

    private func choose(_ time: Date?) {
        model.leave(at: time)
        dismiss()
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
