import SwiftUI
import WayfinderKit

/// Only a search bar over the map. Tapping it shows what people often look for, the last searches and the saved places.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                field
                if !isResting, model.query.isEmpty { Button("Cancel") { close() }.foregroundStyle(Theme.transit).frame(minHeight: 44).padding(.horizontal, 6) }
            }
            // As far from every edge of the bar, whose ends are round like the field's
            .padding(.horizontal, model.size == .bar ? 12 : 20)
            .padding(.top, model.size == .bar ? 12 : 20)
            .padding(.bottom, 12)
            if !model.query.isEmpty { results } else if model.size != .bar { ideas }
        }
        .onChange(of: isTyping) { if isTyping { model.size = .large } }
        .onChange(of: model.size) { if model.size == .bar { isTyping = false } }
    }

    /// Whether nobody is searching. Without a map, the panel is open then and says how to get one.
    private var isResting: Bool { model.size == .bar || (model.offersFirstMap && model.size == .middle) }

    private func close() {
        model.query = ""
        isTyping = false
        model.size = .bar
    }

    private var field: some View {
        @Bindable var model = model
        return HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted).accessibilityHidden(true)
            TextField("Search", text: $model.query)
                .focused($isTyping)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit {
                    model.settings.recents.add(search: model.query)
                    model.size = model.query.isEmpty ? .bar : .middle
                }
            if !model.query.isEmpty {
                Button { model.query = "" } label: { Image(systemName: "xmark").foregroundStyle(Theme.muted).frame(width: 40, height: 44).contentShape(.rect) }
                    .accessibilityLabel("Clear search")
            } else if isResting {
                Button { model.showsSettings = true } label: { Image(systemName: "slider.horizontal.3").frame(width: 40, height: 44).contentShape(.rect) }
                    .overlay(alignment: .topTrailing) { if needsAnswer { Circle().fill(Theme.red).frame(width: 8, height: 8).padding(8).accessibilityHidden(true) } }
                    .accessibilityLabel("Settings")
                    .accessibilityValue(needsAnswer ? "Sync needs you" : "")
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(minHeight: 46)
        .background(Theme.soft, in: .capsule)
    }

    /// Whether something about sync waits for the person.
    private var needsAnswer: Bool { (model.sync.model?.badge ?? 0) > 0 }

    // MARK: Before a search

    private var ideas: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if model.library.packs.isEmpty { FirstMap() } else { categories; trails }
                if !model.store.saved.isEmpty || model.store.saved.lists.count > 1 { SavedLists { isTyping = false } }
                if !model.settings.recents.searches.isEmpty {
                    HStack(alignment: .lastTextBaseline) {
                        SectionTitle("Recent")
                        Spacer()
                        Button("Clear") { model.settings.recents = Recents() }.font(.subheadline).foregroundStyle(Theme.transit).accessibilityLabel("Clear recent searches")
                    }
                    ForEach(model.settings.recents.searches.prefix(5), id: \.self) { text in
                        Line()
                        Button { isTyping = false; model.search(for: text) } label: { FoundRow(symbol: "clock", title: text) }
                    }
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private var categories: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 14) {
            ForEach(Category.all) { c in
                Button { isTyping = false; model.search(for: c.label) } label: {
                    VStack(spacing: 5) {
                        Text(c.emoji).font(.system(size: 28)).frame(width: 58, height: 58).background(Theme.soft, in: .rect(cornerRadius: 18)).accessibilityHidden(true)
                        Text(c.label).font(.footnote.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(.rect)
                }
            }
        }
        .padding(.top, 6)
    }

    @ViewBuilder private var trails: some View {
        if model.hasTrails {
            Button { isTyping = false; model.search(for: AppModel.allTrails) } label: {
                HStack(spacing: 14) {
                    TrailIcon(kind: .hiking)
                    Text("Hiking and bike trails").font(.body.weight(.medium))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Theme.muted).accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 52)
                .background(Theme.soft, in: .rect(cornerRadius: 14))
                .contentShape(.rect)
            }
            .padding(.top, 16)
        }
    }

    // MARK: Results

    @ViewBuilder private var results: some View { if model.asksForTrails { trailResults } else { placeResults } }

    private var trailResults: some View {
        @Bindable var model = model
        let count = model.trailHits.count
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        Chip(label: "Hiking", isOn: model.trailFilter.isBike == false) { model.trailFilter.isBike = model.trailFilter.isBike == false ? nil : false }
                        Chip(label: "Biking", isOn: model.trailFilter.isBike == true) { model.trailFilter.isBike = model.trailFilter.isBike == true ? nil : true }
                        Chip(label: "Loops", isOn: model.trailFilter.onlyLoops) { model.trailFilter.onlyLoops.toggle() }
                        Chip(label: "Under 3 h", isOn: model.trailFilter.most != nil) { model.trailFilter.most = model.trailFilter.most == nil ? 3 * 3600 : nil }
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.horizontal, -20)
                .padding(.bottom, 10)
                ForEach(Array(model.trailHits.enumerated()), id: \.element.id) { i, hit in
                    Line()
                    Button { model.openResult(hit.trail) } label: { TrailRow(trail: hit.trail, number: i + 1) }.buttonStyle(.plain)
                }
                if count == 0 { Text(model.isSearching ? "Searching" : "No trails like this around here.").foregroundStyle(Theme.muted).padding(.vertical, 16) }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    /// The few trails with a name like the search.
    @ViewBuilder private var namedTrails: some View {
        ForEach(model.trailHits) { hit in
            Line()
            Button { model.openResult(hit.trail) } label: { TrailRow(trail: hit.trail, showsKind: true) }.buttonStyle(.plain)
        }
    }

    private func rows(_ places: [(offset: Int, element: Hit)]) -> some View {
        ForEach(places, id: \.element.id) { i, hit in
            Line()
            Button { model.openResult(hit.place) } label: { ResultRow(number: i + 1, hit: hit) }.buttonStyle(.plain)
        }
    }

    private var placeResults: some View {
        let shown = model.shown, numbered = Array(shown.enumerated()), before = model.placesBeforeTrails
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(shown.isEmpty && model.isSearching ? "Searching" : Saved.count(places: shown.count, trails: model.trailHits.count)).font(.subheadline.bold())
                    Spacer()
                    if model.hits.contains(where: { !$0.place.hours.isEmpty }) { Chip(label: "Open now", isOn: model.openOnly) { model.openOnly.toggle() } }
                }
                .frame(minHeight: 40)
                .padding(.bottom, 6)
                rows(Array(numbered.prefix(before)))
                namedTrails
                rows(Array(numbered.dropFirst(before)))
                if shown.isEmpty, model.trailHits.isEmpty || !model.hits.isEmpty, !model.isSearching {
                    Text(model.hits.isEmpty ? "Nothing found." : "None of them is open now.").foregroundStyle(Theme.muted).padding(.vertical, 16)
                }
                if !model.isSearching, !model.openOnly, model.canAdd(at: model.origin), let c = model.origin {
                    Line()
                    Button { model.addPlace(at: c, name: model.missingName) } label: {
                        HStack(spacing: 14) {
                            FoundRow(symbol: "mappin.and.ellipse", ink: Theme.transit, title: "Add a missing place", detail: "It goes to OpenStreetMap, for everyone")
                            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Theme.muted).accessibilityHidden(true)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.immediately)
    }
}

/// Leads to the first map, offers the one of the area on screen, and shows it arrive.
private struct FirstMap: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let onTheWay = model.downloads.onTheWay
        // One that is on its way is there already
        let area = model.areaWithoutMap.flatMap { c in onTheWay.contains { $0.info.contains(c) } ? nil : c }
        VStack(alignment: .leading, spacing: 12) {
            Text("Download a map").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            ForEach(onTheWay) { map in
                VStack(alignment: .leading, spacing: 6) {
                    Text(map.info.title).font(.headline)
                    DownloadRow(map: map, label: "Download")
                }
            }
            if let area { MapOffer(at: area, button: .main) }
            if onTheWay.isEmpty { Button("Choose a map") { model.openMaps() }.buttonStyle(area == nil ? BoxButton.main : BoxButton()) } else { Button("Choose another map") { model.openMaps() }.buttonStyle(BoxButton()) }
        }
        .padding(.top, 6)
    }
}

/// A line in a list of places or searches.
struct FoundRow: View {
    let symbol: String
    var ink = Theme.muted
    let title: String
    var detail = ""

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).foregroundStyle(ink).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body.weight(.medium)).lineLimit(1)
                if !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(Theme.muted).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: detail.isEmpty ? 48 : 56)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private struct ResultRow: View {
    @Environment(AppModel.self) private var model
    let number: Int
    let hit: Hit

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if number <= 25 {
                Text("\(number)").font(.footnote.bold()).foregroundStyle(.white).frame(width: 26, height: 26).background(Theme.accent, in: .circle)
            } else { KindIcon(kind: hit.place.kind, size: 26) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(model.title(of: hit.place)).font(.body.weight(.semibold)).lineLimit(2)
                    Spacer(minLength: 8)
                    if let away = model.away(hit.place) { Text(away).font(.subheadline).foregroundStyle(Theme.ink) }
                }
                Text(detail).font(.subheadline).foregroundStyle(Theme.muted).lineLimit(2)
                if !hit.why.isEmpty { Text(hit.why).font(.subheadline) }
            }
        }
        .padding(.vertical, 11)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        let p = hit.place
        var parts = [p.kind.label]
        if let hours = p.openingHours { parts.append(hours.summary(at: Date(), in: model.zone).lowercasedFirst) } else if !p.address.isEmpty { parts.append(p.address) }
        return parts.joined(separator: ", ")
    }
}

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
