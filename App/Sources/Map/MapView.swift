import CoreLocation
@preconcurrency import MapLibre
import SwiftUI
import WayfinderKit

/// The drawn map. It shows what AppModel says, and tells it what the person does.
struct MapView: UIViewRepresentable {
    let model: AppModel
    let marks: [MapMark]
    let lines: [MapLine]
    /// The part of the way right ahead of the person, which changes with each step.
    let nearLines: [MapLine]
    let overlays: Set<Overlay>
    /// Changes with the maps on this device.
    let maps: Int
    let camera: CameraMove
    /// What covers the map at its edges.
    let insets: UIEdgeInsets
    /// What covers it next to a place's card.
    let cardInsets: UIEdgeInsets
    let follows: Bool
    let isGuiding: Bool
    /// Whether the map follows someone who isn't in a car. Nobody sees the difference then when it draws half as often, and the
    /// battery lasts longer.
    let isSlow: Bool
    /// Without places and house numbers, so that a route stands out.
    let isPlain: Bool
    /// With the other lines of the public transport layer pale, so that one stands out.
    let isFaded: Bool
    let showsBusLines: Bool

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    func makeUIView(context: Context) -> MLNMapView {
        let style = Bundle.main.url(forResource: "style", withExtension: "json", subdirectory: "Style")
        let map = MLNMapView(frame: CGRect(x: 0, y: 0, width: 400, height: 800), styleURL: style)
        map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        map.automaticallyAdjustsContentInset = false
        map.logoView.isHidden = true
        map.attributionButton.isHidden = true
        map.minimumZoomLevel = 3
        map.maximumZoomLevel = 20
        map.allowsTilting = true
        map.compassViewPosition = .topRight
        // Far tiles of a tilted map can be coarser
        map.tileLodPitchThreshold = 0.6
        map.tintColor = UIColor(Theme.location)
        map.delegate = context.coordinator
        map.locationManager = model.location.relay
        context.coordinator.attach(map)
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        let c = context.coordinator
        (c.insets, c.cardInsets) = (insets, cardInsets)
        map.compassViewMargins = CGPoint(x: 14, y: isGuiding ? 0 : 8)
        map.compassView.isHidden = isGuiding
        let frames = isSlow ? MLNMapViewPreferredFramesPerSecond.lowPower : .default
        if map.preferredFramesPerSecond != frames { map.preferredFramesPerSecond = frames }
        let shows = !follows && model.location.fix != nil
        if map.showsUserLocation != shows { map.showsUserLocation = shows }
        c.use(maps)
        c.show(marks: marks, lines: lines, nearLines: nearLines, overlays: overlays, isPlain: isPlain, isFaded: isFaded, showsBusLines: showsBusLines)
        c.move(camera)
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency MLNMapViewDelegate, UIGestureRecognizerDelegate {
        private let model: AppModel
        private weak var map: MLNMapView?
        var insets = UIEdgeInsets.zero, cardInsets = UIEdgeInsets.zero
        private var marks: [MapMark] = [], lines: [MapLine] = [], nearLines: [MapLine] = [], overlays: Set<Overlay> = []
        private var shownOverlays: Set<Overlay>?
        private var isPlain = false, isFaded = false, showsBusLines = false
        private var lastMove = -1
        private var waiting: CameraMove?
        private var maps: Int?

        init(_ model: AppModel) { self.model = model }

        func attach(_ map: MLNMapView) {
            self.map = map
            #if PROFILE
            Profile.map = map
            #endif
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
            for case let other as UITapGestureRecognizer in map.gestureRecognizers ?? [] where other.numberOfTapsRequired > 1 { tap.require(toFail: other) }
            let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed))
            press.minimumPressDuration = 0.45
            map.addGestureRecognizer(tap)
            map.addGestureRecognizer(press)
        }

        #if PROFILE
        var profiledModel: AppModel { model }
        #endif

        // MARK: Content

        /// Asks for the tiles again when the maps have changed. They get new addresses, because the drawn map keeps the
        /// tiles of the old ones, also those of a deleted map.
        func use(_ maps: Int) {
            if let old = self.maps, old != maps, let url = Bundle.main.url(forResource: "style", withExtension: "json", subdirectory: "Style"), let style = try? String(contentsOf: url, encoding: .utf8) {
                map?.styleJSON = style.replacingOccurrences(of: "/tiles/{z}/{x}/{y}.mvt", with: "/tiles/{z}/{x}/{y}.mvt?maps=\(maps)")
            }
            self.maps = maps
        }

        func show(marks: [MapMark], lines: [MapLine], nearLines: [MapLine], overlays: Set<Overlay>, isPlain: Bool, isFaded: Bool, showsBusLines: Bool) {
            let changedMarks = marks != self.marks, changedLines = lines != self.lines, changedNear = nearLines != self.nearLines
            (self.marks, self.lines, self.nearLines, self.overlays) = (marks, lines, nearLines, overlays)
            if (isPlain, isFaded, showsBusLines) != (self.isPlain, self.isFaded, self.showsBusLines) {
                (self.isPlain, self.isFaded, self.showsBusLines) = (isPlain, isFaded, showsBusLines)
                shownOverlays = nil
            }
            guard let style = map?.style else { return }
            if changedMarks { draw(marks, in: style) }
            if changedLines { draw(lines, as: "route", in: style) }
            if changedNear { draw(nearLines, as: "route-near", in: style) }
            draw(overlays, in: style)
        }

        /// Where there are detailed maps. The style frames them, and grays out the world around them.
        private func draw(_ maps: [PackInfo], in style: MLNStyle) {
            let polygons = maps.flatMap(\.polygons)
            let shapes = polygons.map { lines in
                let holes = lines.dropFirst().map { MLNPolygon(coordinates: $0.map(\.location), count: UInt($0.count)) }
                return MLNPolygonFeature(coordinates: lines[0].map(\.location), count: UInt(lines[0].count), interiorPolygons: holes)
            }
            (style.source(withIdentifier: "maps") as? MLNShapeSource)?.shape = MLNShapeCollectionFeature(shapes: shapes)
            let edges = Self.edges(of: polygons).map { line in
                var points = line.map(\.location)
                return MLNPolylineFeature(coordinates: &points, count: UInt(points.count))
            }
            (style.source(withIdentifier: "map-edges") as? MLNShapeSource)?.shape = MLNShapeCollectionFeature(shapes: edges)
            // A detailed map has its own names
            guard !polygons.isEmpty else { return }
            let rings = polygons.map { $0.map { $0.map { [$0.lon, $0.lat] } } }
            let outside: [Any] = ["!", ["within", ["type": "MultiPolygon", "coordinates": rings]]]
            for (id, kind) in [("world-town", "city"), ("world-peak-outside", "peak"), ("world-lake-name-outside", "lake-name")] {
                (style.layer(withIdentifier: id) as? MLNSymbolStyleLayer)?.predicate = NSPredicate(mglJSONObject: ["all", ["==", ["get", "t"], kind], ["has", "name"], outside])
            }
        }

        /// The lines around all maps together. Neighbors have the same points along their border, where nothing ends.
        nonisolated static func edges(of polygons: [[[Coordinate]]]) -> [[Coordinate]] {
            let side = { (a: Coordinate, b: Coordinate) in (a.lat, a.lon) < (b.lat, b.lon) ? [a, b] : [b, a] }
            let rings = polygons.flatMap { $0 }
            let times = Dictionary(rings.flatMap { zip($0, $0.dropFirst()).map { (side($0, $1), 1) } }, uniquingKeysWith: +)
            return rings.flatMap { ring in
                zip(ring, ring.dropFirst()).reduce(into: [[Coordinate]]()) { lines, ends in
                    guard times[side(ends.0, ends.1)] == 1 else { return }
                    if lines.last?.last == ends.0 { lines[lines.count - 1].append(ends.1) } else { lines.append([ends.0, ends.1]) }
                }
            }
        }

        private func draw(_ marks: [MapMark], in style: MLNStyle) {
            let shapes = marks.map { m in
                let f = MLNPointFeature()
                f.coordinate = m.place.coordinate.location
                // A new place looks like the map's own ones
                let at = m.icon.hasPrefix("poi-") ? "place" : m.isPin ? "bottom" : "center"
                f.attributes = ["icon": m.icon, "name": m.name, "at": at, "group": m.place.kind.group, "order": m.order, "id": m.place.id]
                return f
            }
            (style.source(withIdentifier: "marks") as? MLNShapeSource)?.shape = MLNShapeCollectionFeature(shapes: shapes)
        }

        private func draw(_ lines: [MapLine], as source: String, in style: MLNStyle) {
            let shapes = lines.map { l in
                var points = l.points.map(\.location)
                let f = MLNPolylineFeature(coordinates: &points, count: UInt(points.count))
                f.attributes = ["color": "#" + l.color, "dots": l.isDotted]
                return f
            }
            (style.source(withIdentifier: source) as? MLNShapeSource)?.shape = MLNShapeCollectionFeature(shapes: shapes)
        }

        private func draw(_ overlays: Set<Overlay>, in style: MLNStyle) {
            guard overlays != shownOverlays else { return }
            shownOverlays = overlays
            for layer in style.layers where layer.identifier.hasPrefix("overlay-") {
                layer.isVisible = overlays.contains { layer.identifier.hasPrefix("overlay-\($0.rawValue)-") }
            }
            let hasLines = overlays.contains(.transit)
            if !showsBusLines || isFaded { style.layer(withIdentifier: "overlay-transit-bus")?.isVisible = false }
            // The names and signs of the other lines would be above the one that the person chose
            for id in ["overlay-transit-badge", "overlay-transit-ferry-name", "overlay-transit-entrance", "overlay-transit-station-points", "overlay-transit-points"] where isFaded { style.layer(withIdentifier: id)?.isVisible = false }
            // So they're pale then, and the map below them stays as clear as without the layer: people look where the line goes
            // Once hidden, the light cover would only come back when the map moves, so it's always there, without color
            let wash = style.layer(withIdentifier: "overlay-transit-wash") as? MLNBackgroundStyleLayer
            wash?.isVisible = true
            wash?.backgroundOpacity = NSExpression(forConstantValue: hasLines && !isFaded ? 0.45 : 0)
            for (id, usual) in [("rail", 0.8), ("ferry", 0.9), ("regional-case", 1), ("regional", 1), ("case", 1), ("line", 1), ("link", 1)] {
                let layer = style.layer(withIdentifier: "overlay-transit-" + id) as? MLNLineStyleLayer
                layer?.lineOpacity = NSExpression(forConstantValue: isFaded ? 0.3 : usual)
                // The round ends of a line's short pieces lie on each other, which shows as dark dots in a pale one. The links are dots
                if !["link", "rail", "ferry"].contains(id) { layer?.lineCap = NSExpression(forConstantValue: isFaded ? "butt" : "round") }
            }
            for id in ["poi", "number"] { style.layer(withIdentifier: id)?.isVisible = !isPlain && !isFaded }
            // Names of parts of a town look like those of the line's stops
            for id in ["place-minor", "place-district", "main-districts", "main-squares", "place-village"] { style.layer(withIdentifier: id)?.isVisible = !isFaded }
            style.layer(withIdentifier: "without-transit-stations")?.isVisible = !isPlain && !isFaded && !hasLines
            // The best known sights and stations, which are there before all others
            for id in ["main", "main-names"] { style.layer(withIdentifier: id)?.isVisible = !isPlain && !isFaded && !hasLines }
            style.layer(withIdentifier: "without-transit-ferry")?.isVisible = !hasLines
            // Between the lines, cafés and shops only have room up close
            style.layer(withIdentifier: "poi")?.minimumZoomLevel = hasLines ? 16 : 10
            // Next to its street, a name leaves the route in one piece
            for id in ["street-name", "path-name"] {
                (style.layer(withIdentifier: id) as? MLNSymbolStyleLayer)?.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: isPlain ? 1.25 : 0)))
            }
        }

        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            shownOverlays = nil
            draw(model.library.packs.map(\.info), in: style)
            draw(marks, in: style)
            draw(lines, as: "route", in: style)
            draw(nearLines, as: "route-near", in: style)
            draw(overlays, in: style)
        }

        func mapView(_ mapView: MLNMapView, didFailToLoadImage imageName: String) -> UIImage? { MapImages.image(named: imageName) }

        // MARK: Camera

        func move(_ move: CameraMove) {
            guard move.id != lastMove, let map else { return }
            guard map.bounds.height > 100, map.window != nil else {
                // Not on screen yet
                waiting = move
                DispatchQueue.main.async { [weak self] in if let self, let waiting = self.waiting { self.waiting = nil; self.move(waiting) } }
                return
            }
            lastMove = move.id
            let size = map.bounds.size
            func go(_ c: Coordinate, zoom: Double, heading: Double = 0, pitch: Double = 0, seconds: Double, timing: CAMediaTimingFunctionName = .easeInEaseOut, insets: UIEdgeInsets) {
                let zoom = min(20, max(3, zoom))
                let altitude = MLNAltitudeForZoomLevel(zoom, pitch, c.lat, size)
                let camera = MLNMapCamera(lookingAtCenter: c.location, altitude: altitude, pitch: pitch, heading: heading)
                map.setCamera(camera, withDuration: move.animated ? seconds : 0, animationTimingFunction: CAMediaTimingFunction(name: timing), edgePadding: insets, completionHandler: nil)
            }
            switch move.kind {
            case .none: break
            case .go(let c, let zoom): go(c, zoom: zoom ?? max(map.zoomLevel, 15.5), seconds: 0.5, insets: insets)
            case .uncover(let c):
                let free = map.bounds.inset(by: cardInsets), by = Self.shift(map.convert(c.location, toPointTo: map), to: free, in: map.bounds)
                guard by != .zero else { return }
                let middle = map.convert(CGPoint(x: free.midX - by.dx, y: free.midY - by.dy), toCoordinateFrom: map)
                go(Coordinate(middle), zoom: map.zoomLevel, heading: map.direction, pitch: map.camera.pitch, seconds: 0.3, insets: cardInsets)
            case .show(let points, let maxZoom):
                guard let box = Box(points) else { return }
                // Not under the buttons
                var insets = insets
                insets.right += 48
                let width = max(60, size.width - insets.left - insets.right - 64), height = max(60, size.height - insets.top - insets.bottom - 90)
                let y = { (lat: Double) in log(tan(.pi / 4 + lat * .pi / 360)) / (2 * .pi) }
                let zoom = min(log2(width / 512 / max(1e-9, (box.east - box.west) / 360)), log2(height / 512 / max(1e-9, y(box.north) - y(box.south))))
                go(box.center, zoom: min(maxZoom, zoom), seconds: 0.6, insets: insets)
            case .ride(let c, let heading, let zoom, let pitch, let down, let seconds):
                let puck = Self.puck(in: size, insets, down: down)
                let below = 2 * puck.y - size.height
                let around = UIEdgeInsets(top: max(0, below), left: insets.left, bottom: max(0, -below), right: insets.right)
                go(c, zoom: zoom, heading: heading, pitch: pitch, seconds: seconds, timing: .linear, insets: around)
            case .zoom(let by): map.setZoomLevel(map.zoomLevel + by, animated: true)
            }
        }

        /// How far a point has to move to be seen: not at all in the free part of the map, and to its middle from outside the map.
        static func shift(_ p: CGPoint, to free: CGRect, in map: CGRect) -> CGVector {
            guard map.contains(p) else { return CGVector(dx: free.midX - p.x, dy: free.midY - p.y) }
            // The map's copyright line is there too, right above the card
            let y = min(p.y, free.maxY - 48)
            // The map's buttons are on the right, above the card
            let right = y > free.maxY - 220 ? free.maxX - 72 : free.maxX
            // On an iPad, the panel is on the left, and would cut off half of a pin at its edge
            let left = free.minX > map.minX ? free.minX + 12 : map.minX
            return CGVector(dx: max(left, min(right, p.x)) - p.x, dy: y - p.y)
        }

        /// Where the person is on screen while the map follows them.
        /// - Parameter down: how far down the free part of the map, from 0 to 1.
        static func puck(in size: CGSize, _ insets: UIEdgeInsets, down: Double) -> CGPoint {
            CGPoint(x: insets.left + (size.width - insets.left - insets.right) / 2, y: insets.top + (size.height - insets.top - insets.bottom) * down)
        }

        func mapView(_ mapView: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated: Bool) {
            if Self.isByPerson(reason), model.follows { model.mapMoved(to: center(of: mapView)) }
        }

        func mapView(_ mapView: MLNMapView, regionDidChangeWith reason: MLNCameraChangeReason, animated: Bool) {
            if Self.isByPerson(reason) { model.mapMoved(to: center(of: mapView)) }
            model.mapStopped(at: center(of: mapView), zoom: mapView.zoomLevel)
        }

        private static func isByPerson(_ reason: MLNCameraChangeReason) -> Bool {
            !reason.isDisjoint(with: [.gesturePan, .gesturePinch, .gestureRotate, .gestureZoomIn, .gestureZoomOut, .gestureOneFingerZoom, .gestureTilt])
        }

        private func center(of map: MLNMapView) -> Coordinate {
            let r = map.bounds.inset(by: insets)
            return Coordinate(map.convert(CGPoint(x: r.midX, y: r.midY), toCoordinateFrom: map))
        }

        // MARK: Fingers

        @objc private func tapped(_ tap: UITapGestureRecognizer) {
            guard let map, tap.state == .ended else { return }
            let at = tap.location(in: map), around = CGRect(x: at.x - 18, y: at.y - 18, width: 36, height: 36)
            // A pin's body is above the point it stands for
            let hit = map.visibleFeatures(in: around, styleLayerIdentifiers: ["mark-pins", "mark-dots", "mark-places"]).compactMap { $0.attribute(forKey: "id") as? String }
            if let mark = marks.first(where: { hit.contains($0.place.id) }) { model.tapped(mark.place); return }
            let ids = Set((map.style?.layers ?? []).map(\.identifier).filter { $0 == "poi" || $0.hasPrefix("main") || $0 == "without-transit-stations" || $0 == "peak" || $0.hasPrefix("place-") || ($0.hasPrefix("overlay-") && $0.hasSuffix("-points")) })
            // What is right under the finger comes first: the end of a long name can be closer to another place's icon than to its own
            let features = [map.visibleFeatures(at: at, styleLayerIdentifiers: ids), map.visibleFeatures(in: around, styleLayerIdentifiers: ids)].flatMap { found in
                found.sorted { distance($0, at, map) < distance($1, at, map) }
            }
            for f in features {
                if let place = model.place(drawn: DrawnPlace(at: Coordinate(f.coordinate)) { f.attribute(forKey: $0) as? String }) {
                    model.tapped(place)
                    return
                }
            }
            let c = Coordinate(map.convert(at, toCoordinateFrom: map)), close = CGRect(x: at.x - 12, y: at.y - 12, width: 24, height: 24)
            func lineIDs(in layer: String) -> [String] { map.visibleFeatures(in: close, styleLayerIdentifiers: [layer]).compactMap { $0.attribute(forKey: "id") as? String } }
            // The regional trains are below the others, where nobody sees them
            let local = lineIDs(in: "overlay-transit-line"), lines = local.isEmpty ? lineIDs(in: "overlay-transit-regional") : local
            func signs(in layer: String) -> [String] { map.visibleFeatures(in: close, styleLayerIdentifiers: [layer]).compactMap { $0.attribute(forKey: "refs") as? String } }
            let buses = signs(in: "overlay-transit-bus"), boats = signs(in: "overlay-transit-ferry")
            let within = 18 * map.metersPerPoint(atLatitude: c.lat)
            if lines.isEmpty, buses.isEmpty, boats.isEmpty { model.tapped(at: c, within: within, zoom: map.zoomLevel) } else { model.tapped(lines: lines, buses: buses, boats: boats, at: c, within: within, zoom: map.zoomLevel) }
        }

        private func distance(_ f: any MLNFeature, _ p: CGPoint, _ map: MLNMapView) -> CGFloat {
            let q = map.convert(f.coordinate, toPointTo: map)
            return hypot(q.x - p.x, q.y - p.y)
        }

        @objc private func pressed(_ press: UILongPressGestureRecognizer) {
            guard let map, press.state == .began else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            model.dropPin(at: Coordinate(map.convert(press.location(in: map), toCoordinateFrom: map)))
        }
    }
}

extension Coordinate {
    var location: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
    init(_ c: CLLocationCoordinate2D) { self.init(lat: c.latitude, lon: c.longitude) }
}
