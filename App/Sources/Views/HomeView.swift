import SwiftUI
import WayfinderKit

/// Search, its results, and the saved places.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var isTyping: Bool

    private static let ideas = [("Cafés", "Café"), ("Bike repair", "Bike repair"), ("Bookshops", "Bookshop"), ("By the water", "By the water"), ("Viewpoints", "Viewpoint")]

    var body: some View {
        VStack(spacing: 0) {
            field.padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 12)
            if model.query.isEmpty { home } else { results }
        }
        .onChange(of: isTyping) { if isTyping { model.size = .large } }
    }

    private var field: some View {
        @Bindable var model = model
        return HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted).accessibilityHidden(true)
            TextField("Search", text: $model.query)
                .focused($isTyping)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit { model.size = .middle }
            if model.query.isEmpty {
                Button { model.showsSettings = true } label: { Image(systemName: "slider.horizontal.3").frame(width: 40, height: 44) }
                    .overlay(alignment: .topTrailing) { if needsAnswer { Circle().fill(Theme.red).frame(width: 8, height: 8).padding(8).accessibilityHidden(true) } }
                    .accessibilityLabel("Settings")
                    .accessibilityValue(needsAnswer ? "Sync needs you" : "")
            } else {
                Button {
                    model.query = ""
                    isTyping = false
                    model.size = .low
                } label: { Image(systemName: "xmark").foregroundStyle(Theme.muted).frame(width: 40, height: 44) }
                    .accessibilityLabel("Clear search")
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

    // MARK: Without a search

    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) { ForEach(Self.ideas, id: \.0) { idea in Chip(label: idea.0) { model.search(for: idea.1) } } }.padding(.horizontal, 20)
                }
                VStack(alignment: .leading, spacing: 0) {
                    if !model.store.saved.all.isEmpty {
                        SectionTitle("Saved")
                        ForEach(model.store.saved.all.prefix(30)) { saved in
                            Line()
                            Button { model.open(saved.place) } label: { row(saved) }.buttonStyle(.plain)
                        }
                    }
                    if model.library.packs.count > 1 {
                        SectionTitle("Offline maps")
                        ForEach(model.library.packs) { pack in
                            Line()
                            Button { model.look(at: pack) } label: {
                                HStack {
                                    Text(pack.info.name).font(.body.weight(.medium))
                                    Spacer()
                                    if pack.id == model.area?.id { Image(systemName: "checkmark").font(.subheadline.bold()).foregroundStyle(Theme.accent).accessibilityLabel("On the map") }
                                }
                                .frame(minHeight: 50)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if model.library.packs.isEmpty { Text("There are no offline maps on this device.").foregroundStyle(Theme.muted).padding(.vertical, 20) }
                }
                .padding(.horizontal, 20)
            }
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private func row(_ saved: SavedPlace) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "bookmark.fill").foregroundStyle(Theme.accent).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(saved.place.title).font(.body.weight(.medium)).lineLimit(1)
                Text([model.store.saved.list(of: saved.id)?.name ?? "", model.area?.info.box.contains(saved.place.coordinate) == true ? model.away(saved.place) : saved.place.city]
                    .filter { !$0.isEmpty }.joined(separator: ", ")).font(.footnote).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 56)
        .contentShape(.rect)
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
                    Button { model.open(hit.place) } label: { ResultRow(number: i + 1, hit: hit) }.buttonStyle(.plain)
                }
                if shown.isEmpty, !model.isSearching {
                    Text(model.hits.isEmpty ? "Nothing found in \(model.area?.info.name ?? "")." : "None of them is open now.").foregroundStyle(Theme.muted).padding(.vertical, 16)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 30)
        }
        .scrollDismissesKeyboard(.immediately)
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
                    Text(model.away(hit.distance)).font(.subheadline).foregroundStyle(Theme.ink)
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
