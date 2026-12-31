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
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)
            if !model.query.isEmpty { results } else if model.size != .bar { ideas }
        }
        .onChange(of: isTyping) { if isTyping { model.size = .large } }
        .onChange(of: model.size) { if model.size == .bar { isTyping = false } }
    }

    /// Whether nobody is searching. Without a map, the panel is open then and says how to get one.
    private var isResting: Bool { model.size == .bar || (model.library.packs.isEmpty && model.size == .middle) }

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
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .frame(minHeight: 46)
        .background(Theme.soft, in: .rect(cornerRadius: 12))
    }

    /// Whether something about sync waits for the person.
    private var needsAnswer: Bool { (model.sync.model?.badge ?? 0) > 0 }

    // MARK: Before a search

    private var ideas: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if model.library.packs.isEmpty { FirstMap() } else { categories }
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
                if !model.store.saved.all.isEmpty {
                    SectionTitle("Saved")
                    ForEach(model.store.saved.all.prefix(30)) { saved in
                        Line()
                        Button { isTyping = false; model.open(saved.place) } label: {
                            FoundRow(symbol: "bookmark.fill", ink: Theme.accent, title: saved.place.title, detail: detail(saved))
                        }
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

    private func detail(_ saved: SavedPlace) -> String {
        let isNear = model.area?.info.box.contains(saved.place.coordinate) == true
        return [model.store.saved.list(of: saved.id)?.name ?? "", isNear ? model.away(saved.place) : saved.place.city].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    // MARK: Results

    private var results: some View {
        let shown = model.shown
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(shown.isEmpty && model.isSearching ? "Searching" : shown.count == 1 ? "1 place" : "\(shown.count) places").font(.subheadline.bold())
                    Spacer()
                    if model.hits.contains(where: { !$0.place.hours.isEmpty }) { Chip(label: "Open now", isOn: model.openOnly) { model.openOnly.toggle() } }
                }
                .frame(minHeight: 40)
                .padding(.bottom, 6)
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, hit in
                    Line()
                    Button { model.openResult(hit.place) } label: { ResultRow(number: i + 1, hit: hit) }.buttonStyle(.plain)
                }
                if shown.isEmpty, !model.isSearching {
                    Text(model.hits.isEmpty ? "Nothing found." : "None of them is open now.").foregroundStyle(Theme.muted).padding(.vertical, 16)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.immediately)
    }
}

/// Leads to the first map, and shows it arrive.
private struct FirstMap: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let onTheWay = model.downloads.onTheWay
        VStack(alignment: .leading, spacing: 12) {
            Text("Download a map").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Streets, search and directions come with the map of an area. After that, they work without a connection.").foregroundStyle(Theme.muted)
            ForEach(onTheWay) { map in
                VStack(alignment: .leading, spacing: 6) {
                    Text(map.info.name).font(.headline)
                    DownloadRow(map: map, label: "Download")
                }
            }
            if onTheWay.isEmpty { Button("Choose a map") { model.openMaps() }.buttonStyle(BoxButton.main) } else { Button("Choose another map") { model.openMaps() }.buttonStyle(BoxButton()) }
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
                    Text(hit.place.title).font(.body.weight(.semibold)).lineLimit(2)
                    Spacer(minLength: 8)
                    if model.origin != nil { Text(model.away(hit.distance)).font(.subheadline).foregroundStyle(Theme.ink) }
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
