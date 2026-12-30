import SwiftUI
import MapLibre

/// The main map screen: map + search overlay + region picker.
struct MapScreen: View {
    @EnvironmentObject private var regions: RegionStore
    @State private var styleURL: URL?
    @State private var query = ""
    @State private var hits: [SearchHit] = []
    @State private var routeError: String?

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                if let styleURL {
                    MapLibreView(styleURL: styleURL)
                } else {
                    NoRegionView()
                }

                VStack(spacing: 10) {
                    searchField
                    if !hits.isEmpty { resultsCard }
                }
                .padding(.horizontal, 12)
            }
            .navigationTitle("Wayfinder")
            .navigationBarTitleDisplayMode(.inline)
        }
        .task { await activateFirstRegion() }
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

    private func activateFirstRegion() async {
        guard let region = regions.regions.first else { return }
        styleURL = try? await RegionStyleLoader.styleURL(for: region)
    }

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
            description: Text("Import a .wayfinderpack via Files, or download a region in Settings.")
        )
    }
}
