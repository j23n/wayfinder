import SwiftUI
import WayfinderKit

/// The map with the panel: at the bottom of an iPhone, at the side when there's room.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var isWide = false
    @State private var isReady = false

    private static let sidebar: CGFloat = 392

    var body: some View {
        GeometryReader { g in
            let full = CGSize(width: g.size.width + g.safeAreaInsets.leading + g.safeAreaInsets.trailing, height: g.size.height + g.safeAreaInsets.top + g.safeAreaInsets.bottom)
            let insets = insets(in: g)
            ZStack(alignment: .topLeading) {
                MapView(model: model, marks: model.marks, lines: model.lines, overlays: model.settings.overlays, maps: model.library.version, camera: model.camera, insets: insets,
                        follows: model.follows, isGuiding: model.guide != nil, isPlain: !model.lines.isEmpty)
                    .ignoresSafeArea()
                    .accessibilityLabel("Map")
                if model.follows, model.guide != nil {
                    Puck(isTilted: model.guide?.trip.mode == .car)
                        .position(MapView.Coordinator.puck(in: full, insets))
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
                isReady = true
            }
        }
        .ignoresSafeArea(.keyboard)
        .sheet(isPresented: .init(get: { isReady && !isWide }, set: { _ in })) { sheet }
    }

    // MARK: The panel

    private var sheet: some View {
        @Bindable var model = model
        return PanelView()
            .onGeometryChange(for: CGFloat.self) { $0.size.height + $0.safeAreaInsets.bottom } action: { model.covered = $0 }
            .presentationDetents(Set(AppModel.Size.allCases.map(\.detent)), selection: .init(get: { model.size.detent }, set: { model.size = AppModel.Size($0) }))
            .presentationBackgroundInteraction(.enabled)
            .presentationDragIndicator(.visible)
            .presentationBackground(.white)
            .presentationContentInteraction(.resizes)
            .interactiveDismissDisabled()
            .environment(model)
            .preferredColorScheme(.light)
            .tint(Theme.accent)
    }

    private func side(_ g: GeometryProxy) -> some View {
        PanelView()
            .frame(width: min(Self.sidebar, g.size.width * 0.44))
            .background(.white, in: .rect(cornerRadius: 20))
            .clipShape(.rect(cornerRadius: 20))
            .shadow(color: .black.opacity(0.16), radius: 12, y: 2)
            .padding(12)
    }

    private func insets(in g: GeometryProxy) -> UIEdgeInsets {
        let top = g.safeAreaInsets.top + (model.guide != nil ? 110 : 20)
        if isWide { return UIEdgeInsets(top: top, left: min(Self.sidebar, g.size.width * 0.44) + 24 + g.safeAreaInsets.leading, bottom: 24, right: g.safeAreaInsets.trailing) }
        return UIEdgeInsets(top: top, left: 0, bottom: model.size.height(in: g.size.height) + g.safeAreaInsets.bottom, right: 0)
    }

    // MARK: Over the map

    @ViewBuilder private func overMap(_ g: GeometryProxy) -> some View {
        let left = isWide ? min(Self.sidebar, g.size.width * 0.44) + 24 : 0
        let bottom = isWide ? 12 : max(0, model.covered - g.safeAreaInsets.bottom) + 12
        if let guide = model.guide {
            Banner(guide: guide)
                .frame(maxWidth: 480)
                .padding(.horizontal, 12)
                .padding(.top, isWide ? 12 : 4)
                .frame(maxWidth: .infinity, alignment: isWide ? .leading : .center)
                .padding(.leading, left)
        }
        // With a big panel there's no room for buttons, and no need
        if bottom < g.size.height * 0.68 {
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
                if model.isOffMaps { NoMapBar { model.openMaps() } }
            }
            .padding(.leading, left + 10)
            .padding(.trailing, 12)
            .padding(.bottom, bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }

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
    var detent: PresentationDetent {
        switch self {
        case .small: .height(128)
        case .low: .fraction(0.4)
        case .middle: .fraction(0.56)
        case .large: .large
        }
    }

    init(_ detent: PresentationDetent) { self = Self.allCases.first { $0.detent == detent } ?? .middle }

    /// About how high the panel is, for the map to keep clear of it.
    func height(in total: CGFloat) -> CGFloat {
        switch self {
        case .small: 128
        case .low: total * 0.4
        case .middle, .large: total * 0.56
        }
    }
}

/// Says that the map has no more to show here.
private struct NoMapBar: View {
    let action: () -> Void

    var body: some View {
        HStack {
            Text("No detailed map here").font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
            Spacer()
            Button("Get maps", action: action).font(.subheadline.weight(.semibold)).buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(Theme.green)
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .frame(maxWidth: 480)
        .background(.white, in: .rect(cornerRadius: 16))
        .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
    }
}

/// The person on their way.
private struct Puck: View {
    let isTilted: Bool

    var body: some View {
        Image(systemName: "location.north.fill")
            .font(.system(size: 24, weight: .bold))
            .foregroundStyle(Theme.location)
            .frame(width: 46, height: 46)
            .background(.white, in: .circle)
            .rotation3DEffect(.degrees(isTilted ? 40 : 0), axis: (1, 0, 0))
            .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
            .accessibilityHidden(true)
    }
}
