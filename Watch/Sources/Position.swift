import CoreLocation
import Observation

/// Where the watch is. It doesn't need the iPhone for that.
@MainActor @Observable
final class Position: NSObject, CLLocationManagerDelegate {
    private(set) var fix: CLLocation?
    /// The direction that the watch points in.
    private(set) var heading: Double?
    private(set) var isDenied = false

    @ObservationIgnored var onFix: ((CLLocation) -> Void)?
    @ObservationIgnored private let manager = CLLocationManager()
    /// Whether it uses the watch's own position.
    @ObservationIgnored private let isLive: Bool
    /// How many wait for a position.
    @ObservationIgnored private var finding = 0

    init(isLive: Bool = true) {
        self.isLive = isLive
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    var coordinate: Coordinate? { fix.map { Coordinate(lat: $0.coordinate.latitude, lon: $0.coordinate.longitude) } }

    /// Where the person looks: what the compass says, or the way they move.
    var direction: Double { heading ?? fix.map(\.course).flatMap { $0 >= 0 ? $0 : nil } ?? 0 }

    func start() {
        guard isLive else { return }
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
    }

    /// The screen is on again. The system's own question for the location also covers the app for a moment.
    func goOn() { if finding > 0 { start() } }

    func stop() {
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
    }

    /// Directions go on while the wrist is down.
    func setGuiding(_ mode: TravelMode?) {
        guard isLive else { return }
        manager.activityType = switch mode {
        case .car: .automotiveNavigation
        case .walk: .fitness
        case .bike, .transit: .otherNavigation
        case nil: .other
        }
        manager.allowsBackgroundLocationUpdates = mode != nil
    }

    /// Waits for a position that is good enough to start from. Nil when none comes.
    func find() async -> Coordinate? {
        finding += 1
        defer { finding -= 1 }
        start()
        // The person may take their time with the system's question
        while isLive, manager.authorizationStatus == .notDetermined {
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return nil }
        }
        for i in 0 ..< 40 where !isDenied {
            if let fix, isFresh, fix.horizontalAccuracy < (i < 16 ? 50 : 200) { return coordinate }
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return nil }
        }
        return isDenied || !isFresh ? nil : coordinate
    }

    /// The last position may be from where the person was an hour ago.
    private var isFresh: Bool { fix.map { !isLive || $0.timestamp.timeIntervalSinceNow > -30 } ?? false }

    func received(_ location: CLLocation) {
        guard location.horizontalAccuracy >= 0 else { return }
        fix = location
        onFix?(location)
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        MainActor.assumeIsolated { received(last) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let value = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        MainActor.assumeIsolated { heading = value }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        MainActor.assumeIsolated { isDenied = status == .denied || status == .restricted }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {}
}
