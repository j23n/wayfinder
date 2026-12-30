import SwiftUI
import MapLibre

/// The main map screen: map + search overlay + route planning.
///
/// Long-press on the map (or the route button on a search hit) sets the
/// destination; routing runs on-device via Valhalla when the region has
/// routing tiles, and falls back to a straight-line preview otherwise.
struct MapScreen: View {
    @EnvironmentObject private var regions: RegionStore
    @State private var styleURL: URL?
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var routeError: String?

    // Routing state
    @State private var profile: TravelProfile = .walk
    @State private var destination: CLLocationCoordinate2D?
    @State private var destinationLabel: String?
    @State private var route: RouteResult?
    @State private var isRouting = false
    @State private var router: Router?
    @State private var routerApproximate = false
    @State private var mapView: MLNMapView?

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                if let styleURL {
                    MapLibreView(
                        styleURL: styleURL,
                        routeGeometry: route?.geometry,
                        destination: destination,
                        onMapReady: { mapView = $0 },
                        onLongPress: { setDestination($0, label: nil) }
                    )
                    .ignoresSafeArea(edges: .bottom)
                } else {
                    NoRegionView()
                }

                VStack(spacing: 10) {
                    searchField
                    if !hits.isEmpty { resultsCard }
                }
                .padding(.horizontal, 12)

                Spacer()
                if destination != nil {
                    VStack {
                        Spacer()
                        RoutePlanView(
                            profile: $profile,
                            route: route,
                            approximate: routerApproximate,
                            isRouting: isRouting,
                            error: routeError,
                            destinationLabel: destinationLabel,
                            onClear: clearRoute
                        )
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                    }
                }
            }
            .navigationTitle("Wayfinder")
            .navigationBarTitleDisplayMode(.inline)
        }
        .task { await activateFirstRegion() }
        .onChange(of: profile) { _, _ in Task { await computeRoute() } }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
            TextField("Try: quiet place to work, good coffee", text: $query)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { runSearch() }
            if !query.isEmpty {
                Button { query = ""; hits = [] } label: { Image(systemName: "xmark.circle.fill") }
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))
    }

    private var resultsCard: some View {
        VStack(spacing: 0) {
            ForEach(hits.prefix(5)) { hit in
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hit.place.name).font(.subheadline.weight(.semibold))
                        if let hints = hit.place.semanticHints {
                            Text(hints).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button {
                        setDestination(
                            CLLocationCoordinate2D(latitude: hit.place.latitude,
                                                    longitude: hit.place.longitude),
                            label: hit.place.name)
                    } label: {
                        Image(systemName: "arrow.turn.up.right")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Route to \(hit.place.name)")
                    Text(hit.origin == .semantic ? "semantic" : hit.origin.rawValue)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                }
                .padding(.vertical, 8)
                if hit.id != hits.prefix(5).last?.id { Divider() }
            }
        }
        .padding(.horizontal, 12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))
    }

    // MARK: - Region activation

    private func activateFirstRegion() async {
        guard let region = regions.regions.first else { return }
        styleURL = try? await RegionStyleLoader.styleURL(for: region)
        if region.manifest.layers["routing"] != nil,
           let engine = try? ValhallaRouter(region: region) {
            router = engine
            routerApproximate = false
        } else {
            router = StubRouter()
            routerApproximate = true
        }
    }

    // MARK: - Routing

    private func setDestination(_ coordinate: CLLocationCoordinate2D, label: String?) {
        destination = coordinate
        destinationLabel = label
        route = nil
        routeError = nil
        Task { await computeRoute() }
    }

    private func clearRoute() {
        destination = nil
        destinationLabel = nil
        route = nil
        routeError = nil
        VoiceGuide.shared.stop()
    }

    private func computeRoute() async {
        guard let router, let destination else { return }
        guard let origin = originCoordinate() else {
            routeError = "Pan the map to choose a starting point"
            return
        }
        isRouting = true
        routeError = nil
        defer { isRouting = false }
        do {
            route = try await router.route(from: origin, to: destination, profile: profile)
        } catch {
            route = nil
            routeError = error.localizedDescription
        }
    }

    /// The current map center is the route origin for v1 (no navigation
    /// session yet); it also matches where the user is looking.
    private func originCoordinate() -> CLLocationCoordinate2D? {
        mapView?.centerCoordinate
    }

    // MARK: - Search

    private func runSearch() {
        guard let region = regions.regions.first,
              let service = try? SearchService(region: region) else { return }
        hits = service.search(query)
    }
}

struct NoRegionView: View {
    var body: some View {
        ContentUnavailableView(
            "No offline maps yet",
            systemImage: "map",
            description: Text("Install a region from the Regions tab, or import a .wayfinderpack via Files.")
        )
    }
}
