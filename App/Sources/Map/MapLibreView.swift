import SwiftUI
import MapLibre

/// SwiftUI wrapper around MLNMapView.
///
/// Besides the style, it renders two overlays on top of the style's layers:
/// the route polyline and a destination marker, and reports long-press
/// gestures (map point → destination) through `onLongPress`.
struct MapLibreView: UIViewRepresentable {
    var styleURL: URL
    var routeGeometry: [CLLocationCoordinate2D]?
    var destination: CLLocationCoordinate2D?
    var onMapReady: (MLNMapView) -> Void = { _ in }
    var onLongPress: (CLLocationCoordinate2D) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(onLongPress: onLongPress)
    }

    func makeUIView(context: Context) -> MLNMapView {
        let view = MLNMapView(frame: .zero)
        view.styleURL = styleURL
        view.logoView.isHidden = false   // OSM attribution must stay visible (ODbL)
        view.attributionButton.isHidden = false
        view.compassView.isHidden = true
        view.showsUserLocation = true
        view.userTrackingMode = .follow
        view.zoomLevel = 13
        view.delegate = context.coordinator
        context.coordinator.mapView = view

        // Long-press → destination. MapLibre's own recognizers keep working
        // (we allow simultaneous recognition).
        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:)))
        longPress.delegate = context.coordinator
        view.addGestureRecognizer(longPress)

        onMapReady(view)
        return view
    }

    func updateUIView(_ uiView: MLNMapView, context: Context) {
        if uiView.styleURL != styleURL {
            uiView.styleURL = styleURL
            context.coordinator.resetOverlays()   // new style: wait for it to load
        }
        context.coordinator.onLongPress = onLongPress
        context.coordinator.update(route: routeGeometry, destination: destination)
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, MLNMapViewDelegate, UIGestureRecognizerDelegate {
        private static let routeSourceID = "wayfinder-route"
        private static let routeLayerID = "wayfinder-route-line"
        private static let destSourceID = "wayfinder-destination"
        private static let destLayerID = "wayfinder-destination-circle"

        weak var mapView: MLNMapView?
        var onLongPress: (CLLocationCoordinate2D) -> Void
        private var style: MLNStyle?
        private var pendingRoute: [CLLocationCoordinate2D]?
        private var pendingDestination: CLLocationCoordinate2D?

        init(onLongPress: @escaping (CLLocationCoordinate2D) -> Void) {
            self.onLongPress = onLongPress
        }

        func resetOverlays() {
            style = nil
        }

        func update(route: [CLLocationCoordinate2D]?, destination: CLLocationCoordinate2D?) {
            pendingRoute = route
            pendingDestination = destination
            renderOverlaysIfReady()
        }

        @objc func handleLongPress(_ gr: UILongPressGestureRecognizer) {
            guard gr.state == .began, let mapView else { return }
            onLongPress(mapView.convert(gr.location(in: mapView), toCoordinateFrom: mapView))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                                shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        // MARK: Style lifecycle

        public func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            self.style = style
            renderOverlaysIfReady()
        }

        private func renderOverlaysIfReady() {
            guard let style else { return }
            if let route = pendingRoute, route.count > 1 {
                drawRoute(route, style: style)
            } else {
                clearRoute(style: style)
            }
            if let destination = pendingDestination {
                drawDestination(destination, style: style)
            } else {
                clearDestination(style: style)
            }
        }

        // MARK: Route polyline

        private func drawRoute(_ coordinates: [CLLocationCoordinate2D], style: MLNStyle) {
            clearRoute(style: style)
            let line = MLNPolyline(coordinates: coordinates, count: UInt(coordinates.count))
            let source = MLNShapeSource(identifier: Self.routeSourceID, shape: line, options: nil)
            style.addSource(source)

            let layer = MLNLineStyleLayer(identifier: Self.routeLayerID, source: source)
            layer.lineColor = NSExpression(forConstantValue: UIColor.systemBlue)
            layer.lineWidth = NSExpression(forConstantValue: 6.0)
            layer.lineOpacity = NSExpression(forConstantValue: 0.85)
            layer.lineCap = NSExpression(forConstantValue: MLNLineCap.round.rawValue)
            style.addLayer(layer)
        }

        private func clearRoute(style: MLNStyle) {
            if let layer = style.layer(withIdentifier: Self.routeLayerID) {
                style.removeLayer(layer)
            }
            if let source = style.source(withIdentifier: Self.routeSourceID) {
                style.removeSource(source)
            }
        }

        // MARK: Destination marker

        private func drawDestination(_ coordinate: CLLocationCoordinate2D, style: MLNStyle) {
            clearDestination(style: style)
            let point = MLNPointAnnotation()
            point.coordinate = coordinate
            let source = MLNShapeSource(identifier: Self.destSourceID, shape: point, options: nil)
            style.addSource(source)

            let layer = MLNCircleStyleLayer(identifier: Self.destLayerID, source: source)
            layer.circleColor = NSExpression(forConstantValue: UIColor.systemRed)
            layer.circleRadius = NSExpression(forConstantValue: 7.0)
            layer.circleStrokeColor = NSExpression(forConstantValue: UIColor.white)
            layer.circleStrokeWidth = NSExpression(forConstantValue: 2.0)
            style.addLayer(layer)
        }

        private func clearDestination(style: MLNStyle) {
            if let layer = style.layer(withIdentifier: Self.destLayerID) {
                style.removeLayer(layer)
            }
            if let source = style.source(withIdentifier: Self.destSourceID) {
                style.removeSource(source)
            }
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
