import SwiftUI
import WayfinderKit

/// What the panel shows: one screen at a time.
struct PanelView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            switch model.screen {
            case .home: HomeView()
            case .layers: LayersView()
            case .place(let place): PlaceView(place: model.community.fixed(place)).id(place.id)
            case .article(let place): ArticleView(place: place).id(place.id)
            case .directions: DirectionsView()
            case .trip: TripView()
            case .choose(let spot): ChooseView(spot: spot)
            case .pickOnMap(let spot): PickView(spot: spot)
            case .addPin: AddPinView()
            case .addType: AddTypeView()
            case .addPlace: AddPlaceView()
            case .navigation: GuidanceView()
            case .review(let place): ReviewView(place: place)
            case .edit(let place): FixView(place: place)
            case .list(let id): ListView(id: id).id(id)
            case .editList(let id): EditListView(id: id)
            case .trail(let trail): TrailView(trail: trail).id(trail.id)
            case .trails(let trails): TrailsHereView(trails: trails)
            case .line(let line, let way): LineView(line: line, way: way).id(line.id)
            case .lines(let lines): LinesHereView(lines: lines)
            case .addTrails(let trails, let file): AddTrailsView(trails: trails, file: file)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottom) { if !model.size.isLow { NoticeBar() } }
        .foregroundStyle(Theme.ink)
        .fullScreenCover(isPresented: $model.showsSettings) {
            SettingsView().environment(model).preferredColorScheme(.light).tint(Theme.accent)
        }
        .sheet(item: $model.editsSaved) { SavedItemView(item: $0).environment(model).preferredColorScheme(.light).tint(Theme.accent) }
    }
}

/// Says what just happened, for a few seconds, without moving anything.
struct NoticeBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let notice = model.notice {
            HStack {
                Text(notice.text).font(.subheadline)
                Spacer()
                if !notice.button.isEmpty {
                    Button(notice.button) { model.noticeTapped() }.font(.subheadline.bold()).buttonStyle(.plain)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .background(Theme.ink, in: .rect(cornerRadius: 12))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .transition(.opacity)
        }
    }
}

/// What else the map can show, each with a picture of it.
struct LayersView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let settings = model.settings, lists = model.store.saved.lists
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PanelHeader(title: "Map layers", closes: true) { model.back() }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 2), spacing: 16) {
                    ForEach(Overlay.allCases) { overlay in
                        LayerTile(picture: "layer-" + overlay.rawValue, label: overlay.label, detail: overlay.detail, isOn: .init(
                            get: { settings.overlays.contains(overlay) },
                            set: { if $0 { settings.overlays.insert(overlay) } else { settings.overlays.remove(overlay) } }))
                    }
                    let shown = lists.count(where: settings.shownLists.shows)
                    LayerTile(picture: "layer-saved", label: "Saved places", detail: lists.count == 1 ? "Your bookmarks" : "\(shown) of \(lists.count) lists", isOn: .init(
                        get: { shown > 0 },
                        set: { settings.shownLists.showAny($0, of: lists) }))
                }
                ForEach(Overlay.allCases.filter { settings.overlays.contains($0) && !$0.legend.isEmpty }) { overlay in
                    Line().padding(.top, 18)
                    HStack(spacing: 14) {
                        ForEach(overlay.legend, id: \.label) { key in
                            HStack(spacing: 6) {
                                Dashes().stroke(Color(hex: key.color), style: StrokeStyle(lineWidth: 3, dash: [6, 2.5])).frame(width: 22, height: 3).accessibilityHidden(true)
                                Text(key.label).lineLimit(1).minimumScaleFactor(0.8)
                            }
                        }
                    }
                    .font(.footnote)
                    .padding(.top, 14)
                }
                if settings.overlays.contains(.transit) {
                    Line().padding(.top, 18)
                    Toggle(isOn: .init(get: { settings.showsBusLines }, set: { settings.showsBusLines = $0 })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Bus lines")
                            Text("When off, tap a stop to see its lines").font(.footnote).foregroundStyle(Theme.muted)
                        }
                    }
                    .tint(Theme.green)
                    .frame(minHeight: 60)
                }
                if lists.count > 1 {
                    SectionTitle("Lists")
                    ForEach(lists) { list in
                        Line()
                        Toggle(isOn: .init(get: { settings.shownLists.shows(list) }, set: { settings.shownLists.show(list, $0, of: lists) })) {
                            HStack(spacing: 14) { ListPin(color: list.pin); Text(list.name).lineLimit(1) }
                        }
                        .tint(Theme.green)
                        .frame(minHeight: 52)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 30)
        }
    }
}

private struct Dashes: Shape {
    func path(in r: CGRect) -> SwiftUI.Path { SwiftUI.Path { $0.move(to: CGPoint(x: r.minX, y: r.midY)); $0.addLine(to: CGPoint(x: r.maxX, y: r.midY)) } }
}

private struct LayerTile: View {
    let picture: String
    let label: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            VStack(alignment: .leading, spacing: 6) {
                Image(picture)
                    .resizable()
                    .aspectRatio(5 / 3, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(isOn ? Theme.green : Theme.ink.opacity(0.14), lineWidth: isOn ? 3 : 1) }
                    .overlay(alignment: .topTrailing) {
                        if isOn { Image(systemName: "checkmark.circle.fill").font(.title2).symbolRenderingMode(.palette).foregroundStyle(.white, Theme.green).background(.white, in: .circle.inset(by: -1)).padding(8) }
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(label).font(.subheadline.bold())
                    Text(detail).font(.footnote).foregroundStyle(Theme.muted)
                }
                .multilineTextAlignment(.leading)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityHint(detail)
        .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
        .accessibilityAction { isOn.toggle() }
    }
}
