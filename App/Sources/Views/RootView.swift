import SwiftUI
import WayfinderKit

/// The map with the panel: at the bottom of an iPhone, at the side when there's room.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var isWide = false
    @State private var isReady = false
    @State private var height: CGFloat = 800
    /// What the system keeps free at the bottom. A panel is this much higher than its detent.
    @State private var below: CGFloat = 34

    private static let sidebar: CGFloat = 392

    var body: some View {
        GeometryReader { g in
            let full = CGSize(width: g.size.width + g.safeAreaInsets.leading + g.safeAreaInsets.trailing, height: g.size.height + g.safeAreaInsets.top + g.safeAreaInsets.bottom)
            let insets = insets(in: g)
            ZStack(alignment: .topLeading) {
                MapView(model: model, marks: model.marks, lines: model.lines, nearLines: model.nearLines, overlays: model.settings.overlays, maps: model.library.version, camera: model.camera, insets: insets,
                        cardInsets: self.insets(in: g, under: .small), follows: model.follows, isGuiding: model.guide != nil, isSlow: model.follows && model.guide?.trip.mode != .car, isPlain: model.isPlain, isFaded: model.isFaded, showsBusLines: model.settings.showsBusLines)
                    .ignoresSafeArea()
                    .accessibilityLabel("Map")
                if model.follows, model.guide != nil {
                    Puck(isTilted: model.guide?.trip.mode == .car, heading: model.isNorthUp ? model.guide?.progress.heading ?? 0 : 0)
                        .position(MapView.Coordinator.puck(in: full, insets, down: model.puckDown))
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                if model.screen.sizes == [.button] {
                    ChoosingPin()
                        .position(x: insets.left + (full.width - insets.left - insets.right) / 2, y: insets.top + (full.height - insets.top - insets.bottom) / 2)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                // Keeps the time readable over the map
                LinearGradient(colors: [.white.opacity(0.9), .white.opacity(0.7), .white.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: g.safeAreaInsets.top + 6)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                if isWide { side(g) }
                overMap(g)
            }
            .onChange(of: g.size, initial: true) {
                isWide = g.size.width > 620
                height = g.size.height
                below = g.safeAreaInsets.bottom
                isReady = true
            }
        }
        .ignoresSafeArea(.keyboard)
        .sheet(isPresented: .init(get: { isReady && !isWide }, set: { _ in })) { sheet }
    }

    // MARK: The panel

    private var sheet: some View {
        return PanelView()
            // A low panel floats, so its height doesn't say how much of the map it covers
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { model.panelTop = $0 }
            .presentationDetents(Set(model.screen.sizes.map(detent)), selection: .init(
                get: { detent(model.size) },
                set: { new in if let size = model.screen.sizes.first(where: { detent($0) == new }) { model.size = size } }))
            .presentationBackgroundInteraction(.enabled)
            // The bar has no room for it, and a tap on the search field opens it
            .presentationDragIndicator(model.size == .bar ? .hidden : .visible)
            .presentationBackground(.white)
            .presentationContentInteraction(.resizes)
            .interactiveDismissDisabled()
            .environment(model)
            .preferredColorScheme(.light)
            .tint(Theme.accent)
    }

    private var isPlace: Bool { if case .place = model.screen { true } else { false } }

    /// Nothing for the sizes that depend on the screen's. The directions and a place's card are as high as their part above the fold.
    private func fixed(_ size: AppModel.Size, in total: CGFloat) -> CGFloat? {
        switch size {
        case .bar: 70
        case .button: 126
        case .small where isPlace: min(model.cardHeight, total * 0.56) - below
        case .small:
            if let guide = model.guide, guide.progress.stop != nil || guide.progress.hasArrived { 98 } else if model.guide?.trip.mode == .transit { 112 } else { 128 }
        // The ways by public transport may be more than fit, and the route needs its place on the map too
        case .middle: model.screen == .directions ? min(model.headHeight, total * (model.settings.mode == .transit ? 0.7 : 0.8)) - below : nil
        case .large: nil
        }
    }

    private func detent(_ size: AppModel.Size) -> PresentationDetent {
        if let h = fixed(size, in: height) { return .height(h) }
        return size == .large ? .large : .fraction(0.56)
    }

    private func side(_ g: GeometryProxy) -> some View {
        // Where only the search bar or a button shows, the rest is map
        let short: CGFloat? = model.size == .bar ? 70 : model.size == .button ? 146 : nil, corner: CGFloat = model.size == .bar ? 35 : 20
        return PanelView()
            .frame(width: min(Self.sidebar, g.size.width * 0.44))
            .frame(height: short)
            .background(.white, in: .rect(cornerRadius: corner))
            .clipShape(.rect(cornerRadius: corner))
            .shadow(color: .black.opacity(0.16), radius: 12, y: 2)
            .padding(12)
    }

    private func insets(in g: GeometryProxy, under size: AppModel.Size? = nil) -> UIEdgeInsets {
        let top = g.safeAreaInsets.top + (model.guide.map { $0.trip.mode == .transit ? 150 : 110 } ?? 20)
        if isWide { return UIEdgeInsets(top: top, left: min(Self.sidebar, g.size.width * 0.44) + 24 + g.safeAreaInsets.leading, bottom: 24, right: g.safeAreaInsets.trailing) }
        return UIEdgeInsets(top: top, left: 0, bottom: panel(size ?? model.size, in: g.size.height) + g.safeAreaInsets.bottom, right: 0)
    }

    /// About how high the panel is, for the map to keep clear of it.
    private func panel(_ size: AppModel.Size, in total: CGFloat) -> CGFloat {
        fixed(size == .large ? .middle : size, in: total) ?? total * 0.56
    }

    // MARK: Over the map

    @ViewBuilder private func overMap(_ g: GeometryProxy) -> some View {
        let left = isWide ? min(Self.sidebar, g.size.width * 0.44) + 24 : 0
        let bottom = isWide ? 12 : max(0, g.frame(in: .global).maxY - model.panelTop) + 12
        if let guide = model.guide {
            Banner(guide: guide)
                .frame(maxWidth: 480)
                .padding(.horizontal, 12)
                .padding(.top, isWide ? 12 : 4)
                .frame(maxWidth: .infinity, alignment: isWide ? .leading : .center)
                .padding(.leading, left)
        }
        // With a big panel there's no room for buttons, and no need. On the way, there's even less below the banner
        if bottom < g.size.height * 0.68, isWide || model.guide == nil || model.size == .small {
            VStack(spacing: 10) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        if let guide = model.guide, guide.trip.mode == .car, !guide.progress.hasArrived { SpeedSign(guide: guide) }
                        Text("© OpenStreetMap contributors")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.ink)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.white.opacity(0.75), in: .rect(cornerRadius: 4))
                    }
                    Spacer()
                    VStack(spacing: 10) {
                        if model.guide != nil { guidingButtons } else { mapButtons(roomy: g.size.height - bottom > 260) }
                    }
                }
                .padding(.leading, 10)
                .padding(.trailing, 12)
                if let c = model.areaWithoutMap, !model.offersFirstMap, !cardOffersMap { NoMapBar(at: c).padding(.horizontal, 12) }
                if model.size.isLow { NoticeBar() }
            }
            .padding(.leading, left)
            .padding(.bottom, bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }

    /// A place's page offers the map that it needs.
    private var cardOffersMap: Bool { if case .place(let p) = model.screen { !model.hasMap(at: p.coordinate) } else { false } }

    @ViewBuilder private func mapButtons(roomy: Bool) -> some View {
        MapButton(symbol: "square.3.layers.3d", label: "Map layers", ink: model.settings.overlays.isEmpty ? Theme.ink : Theme.accent) { model.openLayers() }
        if roomy {
            MapButton(symbol: "plus", label: "Zoom in") { model.move(.zoom(by: 1)) }
            MapButton(symbol: "minus", label: "Zoom out") { model.move(.zoom(by: -1)) }
        }
        MapButton(symbol: "location", label: "My location", ink: Theme.location) { model.goToMyLocation() }
    }

    @ViewBuilder private var guidingButtons: some View {
        if !model.follows, !model.isOverview {
            MapButton(symbol: "location.north.fill", label: "Follow", ink: Theme.location) { model.goToMyLocation() }
        }
        MapButton(symbol: "point.topleft.down.to.point.bottomright.curvepath", label: "Whole route", ink: model.isOverview ? .white : Theme.ink, fill: model.isOverview ? Theme.ink : .white) { model.toggleOverview() }
        MapButton(symbol: model.settings.isVoiceOn ? "speaker.wave.2.fill" : "speaker.slash.fill", label: model.settings.isVoiceOn ? "Turn voice off" : "Turn voice on") { model.toggleVoice() }
    }
}

extension AppModel.Size {
    /// Whether the panel has no room for a notice.
    var isLow: Bool { self != .middle && self != .large }
}

/// Stays in the middle of the map while the person moves the map under it. Its point is where the place is.
private struct ChoosingPin: View {
    var body: some View {
        VStack(spacing: -3) {
            Circle().fill(Theme.accent).strokeBorder(.white, lineWidth: 3).frame(width: 36, height: 36).overlay { Circle().fill(.white).frame(width: 11, height: 11) }
            Rectangle().fill(Theme.accent).frame(width: 4, height: 20)
        }
        .shadow(color: .black.opacity(0.3), radius: 3, y: 2)
        .alignmentGuide(VerticalAlignment.center) { $0[.bottom] }
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

/// Offers the map of the area on screen, where there are no details without it.
private struct NoMapBar: View {
    @Environment(AppModel.self) private var model
    let at: Coordinate

    var body: some View {
        let downloads = model.downloads
        Group {
            if downloads.map(at: at) != nil {
                MapOffer(at: at, button: BoxButton(fill: Theme.green, ink: .white)).padding(16)
            } else if downloads.maps != nil {
                line("No map of this area yet") {}
            } else if downloads.couldNotLoad, !downloads.isLoading {
                line("The list of maps couldn’t be loaded") {
                    Button("Try again") { Task { await downloads.load() } }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(Theme.green)
                }
            } else {
                line("Looking for a map") { ProgressView().padding(.trailing, 8) }
            }
        }
        .frame(maxWidth: 480)
        // On the card alone, or its text would have a shadow too
        .background { RoundedRectangle(cornerRadius: 16).fill(.white).shadow(color: .black.opacity(0.18), radius: 4, y: 1) }
    }

    private func line(_ text: String, @ViewBuilder _ end: () -> some View) -> some View {
        HStack {
            Text(text).fontWeight(.medium).foregroundStyle(Theme.ink)
            Spacer()
            end().fontWeight(.semibold)
        }
        .font(.subheadline)
        .frame(minHeight: 36)
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
    }
}

/// The person on their way.
private struct Puck: View {
    let isTilted: Bool
    /// Which way they go on a map that doesn't turn with them.
    let heading: Double

    var body: some View {
        Image(systemName: "location.north.fill")
            .font(.system(size: 24, weight: .bold))
            .foregroundStyle(Theme.location)
            .rotationEffect(.degrees(heading))
            .frame(width: 46, height: 46)
            .background(.white, in: .circle)
            .rotation3DEffect(.degrees(isTilted ? 40 : 0), axis: (1, 0, 0))
            .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
            .accessibilityHidden(true)
    }
}
