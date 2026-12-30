import SwiftUI
import MapLibre

/// SwiftUI wrapper around MLNMapView.
struct MapLibreView: UIViewRepresentable {
    var styleURL: URL
    var onMapReady: (MLNMapView) -> Void = { _ in }

    func makeUIView(context: Context) -> MLNMapView {
        let view = MLNMapView(frame: .zero)
        view.styleURL = styleURL
        view.logoView.isHidden = false   // OSM attribution must stay visible (ODbL)
        view.attributionButton.isHidden = false
        view.compassView.isHidden = true
        view.showsUserLocation = true
        view.userTrackingMode = .follow
        view.zoomLevel = 13
        onMapReady(view)
        return view
    }

    func updateUIView(_ uiView: MLNMapView, context: Context) {
        if uiView.styleURL != styleURL {
            uiView.styleURL = styleURL
        }
    }
}

/// Builds a style URL for an installed region: rewrites the bundled style's
/// tile source to the loopback tile server, entirely offline.
enum RegionStyleLoader {
    /// Starts the loopback server on the region's map layer (map.mbtiles or
    /// map.pmtiles, per the manifest), copies style/wayfinder-light.json into
    /// the region dir with the tiles URL injected, and returns a file:// style
    /// URL MapLibre can load offline.
    static func styleURL(for region: InstalledRegion) async throws -> URL {
        let mapFile = region.manifest.layers["map"]?.file ?? "map.mbtiles"
        let template = try await TileServer.shared.start(
            serving: region.directoryURL.appendingPathComponent(mapFile))
        let styleText = try String(contentsOf: BundledStyle.url, encoding: .utf8)
            .replacingOccurrences(of: "__TILES_URL__", with: template)
        let out = region.directoryURL.appendingPathComponent("style.active.json")
        try styleText.write(to: out, atomically: true, encoding: .utf8)
        return out
    }

    enum BundledStyle {
        static var url: URL {
            Bundle.main.url(forResource: "wayfinder-light", withExtension: "json")
                ?? Bundle.main.bundleURL // fallback; style ships via App/Resources in the real target
        }
    }
}
