import SwiftUI
import WayfinderKit

/// Where the way starts, ends or stops: found by name, from the last places, or on the map.
struct ChooseView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var isTyping: Bool
    let spot: AppModel.Spot

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { model.back() } label: { Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold)) }.buttonStyle(RoundButton()).accessibilityLabel("Back")
                HStack(spacing: 4) {
                    TextField(spot.title, text: $model.spotQuery).focused($isTyping).submitLabel(.search).autocorrectionDisabled()
                    if !model.spotQuery.isEmpty {
                        Button { model.spotQuery = "" } label: { Image(systemName: "xmark").foregroundStyle(Theme.muted).frame(width: 40, height: 44).contentShape(.rect) }
                            .accessibilityLabel("Clear search")
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, 6)
                .frame(minHeight: 46)
                .background(Theme.soft, in: .capsule)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { if model.spotQuery.isEmpty { ideas } else { results } }.padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .buttonStyle(.plain)
        // The keyboard takes a moment to load, in which nothing moves. So it waits until the page has come in
        .task {
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { isTyping = true }
        }
    }

    @ViewBuilder private var ideas: some View {
        if spot.isStop {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) { ForEach(Category.all) { c in Chip(label: c.emoji + " " + c.label) { isTyping = false; model.spotQuery = c.label } } }.padding(.horizontal, 20).padding(.vertical, 2)
            }
            .padding(.bottom, 8)
        }
        VStack(alignment: .leading, spacing: 0) {
            if model.located != nil, !model.ends.contains(.here) {
                Button { model.set(spot, to: .here) } label: { FoundRow(symbol: "location.fill", ink: Theme.location, title: "Your location") }
                Line()
            }
            Button { isTyping = false; model.pickOnMap(spot) } label: { FoundRow(symbol: "mappin.and.ellipse", ink: Theme.ink, title: "Choose on the map") }
            let places = model.knownPlaces
            if !places.isEmpty {
                SectionTitle("Recent and saved")
                ForEach(places) { place in
                    Line()
                    let list = model.store.saved.list(of: place.id)
                    Button { model.set(spot, to: .place(place)) } label: {
                        FoundRow(symbol: list == nil ? "clock" : "bookmark.fill", ink: list.map { Theme.pin($0.pin) } ?? Theme.muted, title: model.title(of: place), detail: detail(place))
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .task(id: model.knownPlaces.map(\.id)) { model.findWalks(to: model.knownPlaces) }
    }

    @ViewBuilder private var results: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(model.spotHits) { hit in
                Line()
                Button { model.set(spot, to: .place(hit.place)) } label: {
                    HStack(spacing: 14) {
                        KindIcon(kind: hit.place.kind, size: 26)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(model.title(of: hit.place)).font(.body.weight(.medium)).lineLimit(1)
                            Text(detail(hit.place)).font(.footnote).foregroundStyle(Theme.muted).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 56)
                    .contentShape(.rect)
                    .accessibilityElement(children: .combine)
                }
            }
            if model.spotHits.isEmpty, !model.isSearchingSpot { Text("Nothing found.").foregroundStyle(Theme.muted).padding(.vertical, 16) }
        }
        .padding(.horizontal, 20)
    }

    private func detail(_ place: Place) -> String {
        [place.kind.label, model.offRoute(place), spot.isStop ? "" : place.address].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// Moving the map under a pin. RootView draws the pin.
struct PickView: View {
    @Environment(AppModel.self) private var model
    let spot: AppModel.Spot

    var body: some View {
        let place = model.pickedPlace
        VStack(alignment: .leading, spacing: 4) {
            PanelHeader(title: place?.title ?? "No offline map here", subtitle: "Move the map to the right place") { model.back() }
            Button(spot.button) { if let place { model.set(spot, to: .place(place)) } }.buttonStyle(BoxButton.main).disabled(place == nil)
        }
        .padding(.horizontal, 20)
    }
}

extension AppModel.Spot {
    var title: String {
        switch self {
        case .from: "Start from"
        case .to: "Go to"
        case .newStop: "Add a stop"
        case .stop(let n): "Change stop \(n)"
        }
    }

    var button: String {
        switch self {
        case .from: "Start here"
        case .to: "Go here"
        case .newStop, .stop: "Stop here"
        }
    }
}
