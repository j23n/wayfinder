import SwiftUI
import UniformTypeIdentifiers
import WayfinderKit

/// A trail's page: how long and steep it is, what it's like, and what is on the way.
struct TrailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let trail: Trail
    @State private var onTheWay: [Passed] = []
    @State private var nearStart: [Passed] = []
    @State private var showsAll = false

    /// A place along the trail, and how far it is from the start and from the trail.
    private struct Passed: Identifiable, Sendable {
        var place: Place
        var at: Double
        var off: Double
        var id: String { place.id }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                buttons
                stats
                if let heights = trail.heights, heights.count > 1 { HeightProfile(heights: heights, meters: trail.length, color: color, marks: shown.map(\.at)) }
                if !hasMap { MapOffer(place: trail.place, text: "You have no offline map of this area. The trail is here, but the map has no details.").padding(.top, 14) }
                stages
                parts("What it’s like", trail.ways, order: Self.ways)
                if trail.ways?.isEmpty != false || trail.kind.isBike { parts("Surface", trail.surface, order: [("paved", "Paved"), ("unpaved", "Unpaved")], hasRest: true) }
                places
                gettingThere
                facts.padding(.top, 14)
                if !trail.isFromFile { ReviewList(place: trail.place) }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
        .task(id: trail.id) { await lookAround() }
    }

    private var units: Units { model.settings.units }
    private var hasMap: Bool { trail.line.start.map(model.hasMap(at:)) ?? false }
    private var color: Color { Color(hex: Theme.trailHex(trail.kind)) }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title(of: trail)).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.subheadline).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
            Menu {
                if hasMap, let start = trail.line.start { Button("Directions to the start", systemImage: "arrow.triangle.turn.up.right.diamond") { model.directions(to: .point(start, name: "Start of " + model.title(of: trail))) } }
                ShareLink("Share as a GPX file", item: TrailFile(trail: trail, name: model.title(of: trail)), preview: SharePreview(model.title(of: trail)))
                if !trail.isFromFile, let url = URL(string: "https://www.openstreetmap.org/relation/\(trail.id.dropFirst())") { Button("Show on OpenStreetMap", systemImage: "globe") { openURL(url) } }
            } label: { Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold)) }
                .buttonStyle(RoundButton())
                .accessibilityLabel("More")
            Button { model.back() } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)) }
                .buttonStyle(RoundButton())
                .accessibilityLabel("Close")
        }
        .padding(.top, 20)
        .padding(.bottom, 14)
    }

    /// "Hiking trail 509, one way"
    private var subtitle: String {
        var parts = [trail.isFromFile ? "Your " + trail.label.lowercasedFirst : [trail.label, trail.name.isEmpty ? "" : trail.ref ?? ""].filter { !$0.isEmpty }.joined(separator: " ")]
        if model.store.saved.trails[trail.id]?.isRenamed == true { parts.append(trail.title) }
        if let stages = trail.stages { parts.append("\(stages.count) stages") } else if trail.isLoop { parts.append("loop") } else if let from = trail.from, let to = trail.to, !trail.name.contains(from) { parts.append(from + " to " + to) } else if trail.canFollow { parts.append("one way") }
        return parts.joined(separator: ", ")
    }

    private var buttons: some View {
        let list = model.store.saved.list(of: trail.id), isNear = model.isNear(trail)
        return HStack(spacing: 8) {
            if trail.canFollow {
                Button { model.follow(trail) } label: { Label(isNear ? "Follow" : "Preview", systemImage: isNear ? "location.north.fill" : "play.fill") }.buttonStyle(BoxButton.main)
            }
            Button { model.toggleSaved(trail) } label: {
                Label { Text(list == nil ? "Save" : "Saved") } icon: { Image(systemName: list == nil ? "bookmark" : "bookmark.fill").foregroundStyle(list.map { Theme.pin($0.pin) } ?? Theme.ink) }
            }
            .buttonStyle(BoxButton())
            .accessibilityValue(list?.name ?? "")
            if !trail.isFromFile { Button { model.review(trail.place) } label: { Label("Review", systemImage: "square.and.pencil") }.buttonStyle(BoxButton()) }
        }
    }

    private var stats: some View {
        HStack(alignment: .top, spacing: 8) {
            stat(units.distance(trail.length), "Length")
            if let ascent = trail.ascent { stat(units.height(Double(ascent)), "Ascent") }
            if let descent = trail.descent { stat(units.height(Double(descent)), "Descent") }
            // Nobody walks a trail of a week in one go
            if trail.seconds < 24 * 3600 { stat(Units.duration(trail.seconds), "Duration") }
        }
        .padding(.top, 16)
        .padding(.bottom, 14)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.footnote).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: Stages

    @ViewBuilder private var stages: some View {
        if let stages = trail.stages, !stages.isEmpty {
            SectionTitle("Stages")
            ForEach(Array(stages.enumerated()), id: \.offset) { i, stage in
                Line()
                Button { if let trail = model.trail(stage.id) { model.open(trail, onTop: true) } } label: {
                    HStack(spacing: 12) {
                        Text("\(i + 1)").font(.footnote.bold()).foregroundStyle(.white).frame(width: 26, height: 26).background(color, in: .circle)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(stage.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                            Text([units.distance(Double(stage.meters)), stage.ascent.map { units.height(Double($0)) + " ascent" }].compactMap { $0 }.joined(separator: ", ")).font(.footnote).foregroundStyle(Theme.muted)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Theme.muted).accessibilityHidden(true)
                    }
                    .padding(.vertical, 9)
                    .contentShape(.rect)
                    .accessibilityElement(children: .combine)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: What it's like

    private static let ways = [("path", "Path"), ("mountain", "Mountain path"), ("alpine", "Alpine path"), ("track", "Track"), ("cycleway", "Cycle path"), ("quiet", "Quiet road"), ("road", "Road")]

    /// A bar with a color for each part, and what they mean.
    @ViewBuilder private func parts(_ title: String, _ meters: [String: Int]?, order: [(String, String)], hasRest: Bool = false) -> some View {
        let known = order.compactMap { id, label in meters?[id].map { (id: id, label: label, meters: Double($0)) } }.filter { $0.meters >= max(50, trail.length / 100) }
        if !known.isEmpty {
            let rest = trail.length - known.reduce(0) { $0 + $1.meters }
            let unknown = [(id: "", label: "Not known", meters: rest)], all = hasRest && rest > trail.length / 50 ? known + unknown : known
            let sum = all.reduce(0) { $0 + $1.meters }
            SectionTitle(title)
            GeometryReader { g in
                HStack(spacing: 0) { ForEach(all, id: \.id) { part in Color(hex: Theme.trailWayHex(part.id)).frame(width: g.size.width * part.meters / max(1, sum)) } }
            }
            .frame(height: 12)
            .clipShape(.capsule)
            .accessibilityHidden(true)
            Flow {
                ForEach(all, id: \.id) { part in
                    HStack(spacing: 6) {
                        Circle().fill(Color(hex: Theme.trailWayHex(part.id))).frame(width: 10, height: 10).accessibilityHidden(true)
                        Text(part.label + " " + units.distance(part.meters))
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.footnote)
            .foregroundStyle(Theme.muted)
            .padding(.top, 9)
        }
    }

    // MARK: Places

    /// The places with a row of their own. Water is one row when there's a lot of it.
    private var shown: [Passed] { showsAll ? all : Array(all.prefix(6)) }
    private var all: [Passed] { onTheWay.filter { $0.place.kindID != "water_point" || water.count < 3 } }
    private var water: [Passed] { onTheWay.filter { $0.place.kindID == "water_point" } }

    @ViewBuilder private var places: some View {
        if hasMap, !onTheWay.isEmpty {
            SectionTitle("On the way")
            ForEach(shown) { row($0, at: units.distance($0.at)) }
            if all.count > shown.count {
                Line()
                Button("Show all \(all.count)") { showsAll = true }.buttonStyle(.plain).font(.subheadline.weight(.medium)).foregroundStyle(Theme.transit).frame(minHeight: 44)
            }
            if water.count >= 3 {
                Line()
                HStack(spacing: 12) {
                    KindIcon(kind: .named("water_point"))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Drinking water").font(.subheadline.weight(.semibold))
                        Text("At \(water.count) places, the first after \(units.distance(water[0].at))").font(.footnote).foregroundStyle(Theme.muted)
                    }
                }
                .frame(minHeight: 52)
                .accessibilityElement(children: .combine)
            }
        }
        if hasMap, water.isEmpty, trail.length > 3000, !trail.kind.isBike {
            Line()
            Text("The map has no drinking water along this trail.").font(.subheadline).foregroundStyle(Theme.muted).padding(.vertical, 12)
        }
    }

    private func row(_ p: Passed, at: String) -> some View {
        VStack(spacing: 0) {
            Line()
            Button { model.open(p.place) } label: {
                HStack(spacing: 12) {
                    KindIcon(kind: p.place.kind)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.place.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        let detail = [p.place.name.isEmpty ? "" : p.place.kind.label, p.place.tags["ele"].flatMap(Double.init).map(units.height) ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
                        if !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(Theme.muted).lineLimit(1) }
                    }
                    Spacer(minLength: 8)
                    Text(at).font(.subheadline).foregroundStyle(Theme.muted)
                }
                .frame(minHeight: 52)
                .contentShape(.rect)
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private var gettingThere: some View {
        if hasMap, let start = trail.line.start {
            SectionTitle("Getting there")
            Line()
            Button { model.directions(to: .point(start, name: "Start of " + model.title(of: trail))) } label: {
                Label("Directions to the start", systemImage: "arrow.triangle.turn.up.right.diamond").font(.subheadline.weight(.medium)).foregroundStyle(Theme.transit).frame(minHeight: 48).contentShape(.rect)
            }
            .buttonStyle(.plain)
            ForEach(nearStart) { row($0, at: units.distance($0.off)) }
        }
    }

    private func lookAround() async {
        guard let start = trail.line.start, let index = model.library.pack(at: start)?.places else { return }
        let line = trail.line
        let found = await Task.detached(priority: .userInitiated) { () -> ([Passed], [Passed]) in
            // The tables of one picnic site are each a place without a name
            var last: [String: Double] = [:]
            let way = index.places(ofKinds: Trail.kindsOnTheWay, along: line, within: 60).filter { p in
                guard p.place.name.isEmpty else { return true }
                if let before = last[p.place.kindID], p.at - before < 200 { return false }
                last[p.place.kindID] = p.at
                return true
            }.map { Passed(place: $0.place, at: $0.at, off: $0.off) }
            let door = TrailLine([[start, start.moved(1, bearing: 0)]])
            let stops = index.places(ofKinds: ["station", "bus_stop", "car_parking"], along: door, within: 1000).map { Passed(place: $0.place, at: 0, off: $0.off) }.sorted { $0.off < $1.off }
            // The closest of each kind
            var kinds: Set<String> = []
            return (way, stops.filter { kinds.insert($0.place.kindID).inserted })
        }.value
        guard !Task.isCancelled else { return }
        (onTheWay, nearStart) = found
    }

    // MARK: Facts

    private static let scale = ["Easy path", "Mountain path", "Demanding mountain path", "Alpine path", "Demanding alpine path", "Difficult alpine path"]

    private var facts: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let about = trail.about, !about.isEmpty { Line(); Text(about).padding(.vertical, 12) }
            if let away = trail.away, trail.kind == .biking { fact("Away from cars", "\(Int((away * 100).rounded()))%") }
            if let hard = trail.hard, Self.scale.indices.contains(hard - 1) { fact("Hardest part", Self.scale[hard - 1]) }
            if let marks = trail.marks { fact("Signs", marks) }
            if let by = trail.runBy { fact("Looked after by", by) }
            if let checked = trail.checked { fact("Last checked on the spot", day(checked)) }
            if let text = trail.website, let url = URL(string: text.contains("://") ? text : "https://" + text), let host = url.host() {
                Line()
                HStack(spacing: 16) {
                    Text("Website").foregroundStyle(Theme.muted)
                    Spacer(minLength: 0)
                    Button(host.replacingOccurrences(of: "www.", with: "")) { openURL(url) }.buttonStyle(.plain).fontWeight(.medium).foregroundStyle(Theme.transit).lineLimit(1)
                }
                .frame(minHeight: 44)
            }
            if trail.isCut == true { note("This trail goes on where your map ends.") }
            if !trail.canFollow { note("This trail has gaps on the map, so the app can’t lead you along it.") }
        }
        .font(.subheadline)
    }

    private func day(_ text: String) -> String { (try? Date(text, strategy: .iso8601.year().month().day()))?.formatted(date: .long, time: .omitted) ?? text }

    @ViewBuilder private func note(_ text: String) -> some View {
        Line()
        Text(text).foregroundStyle(Theme.muted).padding(.vertical, 12)
    }

    @ViewBuilder private func fact(_ label: String, _ value: String) -> some View {
        Line()
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(label).foregroundStyle(Theme.muted)
            Spacer(minLength: 0)
            Text(value).fontWeight(.medium).multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}

extension Trail {
    /// What people want to know about before they go.
    static let kindsOnTheWay = ["viewpoint", "peak", "spring", "water_point", "cave", "castle", "ruins", "picnic", "camping"]
}

/// Puts its views next to each other, and starts a new line when one doesn't fit.
private struct Flow: Layout {
    private static let gap = CGSize(width: 16, height: 4)

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { place(subviews, in: proposal.width ?? .infinity).size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, at) in zip(subviews, place(subviews, in: bounds.width).points) { view.place(at: CGPoint(x: bounds.minX + at.x, y: bounds.minY + at.y), proposal: .unspecified) }
    }

    private func place(_ views: Subviews, in width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0, widest: CGFloat = 0
        for size in views.map({ $0.sizeThatFits(.unspecified) }) {
            if x > 0, x + size.width > width { (x, y, height) = (0, y + height + Self.gap.height, 0) }
            points.append(CGPoint(x: x, y: y))
            x += size.width + Self.gap.width
            (height, widest) = (max(height, size.height), max(widest, x - Self.gap.width))
        }
        return (points, CGSize(width: widest, height: y + height))
    }
}

/// How a trail goes up and down.
struct HeightProfile: View {
    @Environment(AppModel.self) private var model
    let heights: [Int]
    let meters: Double
    let color: Color
    /// Places along it, in meters from the start.
    var marks: [Double] = []
    /// Where the person is.
    var at: Double?
    var height: CGFloat = 84

    var body: some View {
        let low = heights.min() ?? 0, high = heights.max() ?? 0, units = model.settings.units
        VStack(spacing: 4) {
            HStack { Text("Highest " + units.height(Double(high))); Spacer(); Text("Lowest " + units.height(Double(low))) }
            GeometryReader { g in
                let shape = HeightShape(heights: heights, least: 80)
                shape.fill(color.opacity(0.14))
                HeightShape(heights: heights, least: 80, isLine: true).stroke(color, style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
                ForEach(marks, id: \.self) { m in dot(shape.point(at: m / max(1, meters), in: g.size), Theme.ink, 9) }
                if let at { dot(shape.point(at: at / max(1, meters), in: g.size), Theme.location, 14) }
            }
            .frame(height: height)
            Line()
            HStack { Text(model.settings.units.distance(0)); Spacer(); Text(model.settings.units.distance(meters)) }
        }
        .font(.footnote)
        .foregroundStyle(Theme.muted)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Height along the trail, from \(units.height(Double(low))) to \(units.height(Double(high)))")
    }

    private func dot(_ p: CGPoint, _ edge: Color, _ size: CGFloat) -> some View {
        Circle().fill(.white).strokeBorder(edge, lineWidth: size > 10 ? 4 : 2).frame(width: size, height: size).position(p)
    }
}

/// The heights as a hill, or only its edge.
struct HeightShape: Shape {
    let heights: [Int]
    /// The least difference that fills the picture, so that a flat trail looks flat.
    let least: Double
    var isLine = false

    func point(at part: Double, in size: CGSize) -> CGPoint {
        guard heights.count > 1, let low = heights.min(), let high = heights.max() else { return .zero }
        let x = max(0, min(1, part)) * Double(heights.count - 1), i = min(heights.count - 2, Int(x))
        let h = Double(heights[i]) + Double(heights[i + 1] - heights[i]) * (x - Double(i))
        let up = (h - Double(low)) / max(least, Double(high - low))
        return CGPoint(x: size.width * max(0, min(1, part)), y: size.height - 4 - up * (size.height - 10))
    }

    func path(in rect: CGRect) -> SwiftUI.Path {
        SwiftUI.Path { p in
            guard heights.count > 1 else { return }
            let points = heights.indices.map { point(at: Double($0) / Double(heights.count - 1), in: rect.size) }
            if isLine { p.addLines(points) } else {
                p.addLines([CGPoint(x: 0, y: rect.height)] + points + [CGPoint(x: rect.width, y: rect.height)])
                p.closeSubpath()
            }
        }
    }
}

/// A trail in a list: its name, how long it is, and how it goes up and down.
struct TrailRow: View {
    @Environment(AppModel.self) private var model
    let trail: Trail
    /// Its number on the map.
    var number: Int?
    var showsKind = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let number, number <= 25 { Text("\(number)").font(.footnote.bold()).foregroundStyle(.white).frame(width: 26, height: 26).background(Theme.accent, in: .circle) } else { TrailIcon(kind: trail.kind) }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title(of: trail)).font(.body.weight(.semibold)).lineLimit(2)
                Text(trail.summary(model.settings.units, kind: showsKind)).font(.subheadline).foregroundStyle(Theme.muted).lineLimit(2)
            }
            Spacer(minLength: 0)
            if let heights = trail.heights {
                HeightShape(heights: heights, least: 400).fill(Color(hex: Theme.trailHex(trail.kind)).opacity(0.22))
                    .overlay { HeightShape(heights: heights, least: 400, isLine: true).stroke(Color(hex: Theme.trailHex(trail.kind)), lineWidth: 1.5) }
                    .frame(width: 64, height: 30)
                    .padding(.top, 4)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 11)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

struct TrailIcon: View {
    let kind: Trail.Kind

    var body: some View {
        Image(systemName: kind.isBike ? "bicycle" : "figure.hiking")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(Color(hex: Theme.trailHex(kind)), in: .circle)
            .accessibilityHidden(true)
    }
}

extension Trail {
    /// "Hiking trail 509, 7.1 km, 285 m ascent, 2 h 30"
    func summary(_ units: Units, kind showsKind: Bool = false) -> String {
        var parts: [String] = []
        if showsKind { parts.append(isFromFile ? "Your trail" : name.isEmpty ? label : [label, ref ?? ""].filter { !$0.isEmpty }.joined(separator: " ")) }
        parts.append(units.distance(length) + (isLoop ? " loop" : ""))
        if let ascent { parts.append(units.height(Double(ascent)) + " ascent") }
        if seconds < 24 * 3600 { parts.append(Units.duration(seconds)) } else if let stages { parts.append("\(stages.count) stages") }
        return parts.joined(separator: ", ")
    }
}

/// The trails under the person's finger, when several share a path.
struct TrailsHereView: View {
    @Environment(AppModel.self) private var model
    let trails: [Trail]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PanelHeader(title: "\(trails.count) trails here", closes: true) { model.back() }
                ForEach(trails) { trail in
                    Line()
                    Button { model.open(trail) } label: { TrailRow(trail: trail, showsKind: true) }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 30)
        }
    }
}

/// The trails of a file, before the person saves them.
struct AddTrailsView: View {
    @Environment(AppModel.self) private var model
    let file: String
    @State private var trails: [Trail]
    /// The ones to save, when the file has several.
    @State private var chosen: Set<String>
    @State private var listID = ""
    @State private var isNaming = false
    @State private var listName = ""

    init(trails: [Trail], file: String) {
        self.file = file
        _trails = State(initialValue: trails)
        _chosen = State(initialValue: Set(trails.map(\.id)))
    }

    private var list: SavedList? { model.store.saved.lists.first { $0.id == listID } ?? model.store.saved.lists.first }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                PanelHeader(title: trails.count == 1 ? "Add trail" : "Add trails") { model.back() }
                Button("Save", action: save).buttonStyle(BoxButton(fill: Theme.accent, ink: .white, isWide: false)).fixedSize().padding(.top, 8).disabled(chosen.isEmpty)
            }
            .padding(.horizontal, 20)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if trails.count == 1 { one } else { several }
                    lists
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .alert("New list", isPresented: $isNaming) {
            TextField("Name of the list", text: $listName)
            Button("Add") { if let new = model.addList(named: listName, color: model.store.saved.nextColor) { listID = new.id } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func save() {
        guard let list else { return }
        model.add(trails.filter { chosen.contains($0.id) }.map { trail in
            var trail = trail
            trail.name = trail.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trail
        }, to: list)
    }

    @ViewBuilder private var one: some View {
        Text("Name").font(.subheadline.bold()).padding(.bottom, 6).accessibilityHidden(true)
        TextField("Name", text: $trails[0].name)
            .submitLabel(.done)
            .padding(.horizontal, 14)
            .frame(minHeight: 46)
            .background(Theme.soft, in: .rect(cornerRadius: 12))
        Text(trails[0].summary(model.settings.units) + ", from " + file).font(.subheadline).foregroundStyle(Theme.muted).padding(.top, 10).padding(.bottom, 12)
        Picker("Kind", selection: $trails[0].kind) {
            Text("Hiking").tag(Trail.Kind.hiking)
            Text("Biking").tag(Trail.Kind.biking)
            Text("Mountain biking").tag(Trail.Kind.mountainBiking)
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder private var several: some View {
        Text("\(trails.count) trails in " + file).font(.subheadline).foregroundStyle(Theme.muted).padding(.bottom, 8)
        ForEach(trails) { trail in
            let isChosen = chosen.contains(trail.id)
            Line()
            Button { if isChosen { chosen.remove(trail.id) } else { chosen.insert(trail.id) } } label: {
                HStack(spacing: 12) {
                    Image(systemName: isChosen ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(isChosen ? Theme.ink : Theme.muted).accessibilityHidden(true)
                    TrailRow(trail: trail)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isChosen ? .isSelected : [])
        }
    }

    @ViewBuilder private var lists: some View {
        SectionTitle("List")
        ForEach(model.store.saved.lists) { l in
            let isIn = l.id == list?.id
            Line()
            Button { listID = l.id } label: {
                HStack(spacing: 14) {
                    ListPin(color: l.pin)
                    Text(l.name).lineLimit(1)
                    Spacer()
                    if isIn { Image(systemName: "checkmark").fontWeight(.semibold) }
                }
                .frame(minHeight: 50)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isIn ? .isSelected : [])
        }
        Line()
        Button { listName = ""; isNaming = true } label: {
            HStack(spacing: 14) {
                Image(systemName: "plus").frame(width: 22).accessibilityHidden(true)
                Text("New list")
                Spacer()
            }
            .foregroundStyle(Theme.transit)
            .frame(minHeight: 50)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// A trail as a file for other apps and devices.
struct TrailFile: Transferable {
    let trail: Trail
    let name: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .gpx) { $0.trail.gpx(name: $0.name) }.suggestedFileName { file in
            file.name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: " ") + ".gpx"
        }
    }
}

extension UTType {
    /// The same as in Info.plist.
    static var gpx: UTType { UTType(importedAs: "com.topografix.gpx", conformingTo: .xml) }
}
