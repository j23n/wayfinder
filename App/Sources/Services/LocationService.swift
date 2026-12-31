import CoreLocation
import MapLibre
import Observation
import WayfinderKit

/// Where the device is. The map and the directions both read it here, so they always agree.
///
/// A preview of a route puts made-up positions in place of the real ones, and the map can't tell.
@MainActor @Observable
final class LocationService: NSObject, CLLocationManagerDelegate {
    private(set) var fix: CLLocation?
    private(set) var heading: Double?
    private(set) var status: CLAuthorizationStatus
    var isPreview = false { didSet { if !isPreview, oldValue { fix = real; relay.send(fix) } } }

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var real: CLLocation?
    /// What the map listens to.
    @ObservationIgnored let relay = LocationRelay()
    @ObservationIgnored var onFix: ((CLLocation) -> Void)?

    /// Whether it uses the device's position. Tests say where they are with `received`.
    private let isLive: Bool

    init(isLive: Bool = true) {
        self.isLive = isLive
        status = isLive ? manager.authorizationStatus : .notDetermined
        super.init()
        if isLive { manager.delegate = self }
        manager.desiredAccuracy = kCLLocationAccuracyBest
        relay.status = status
        relay.owner = self
    }

    var coordinate: Coordinate? { fix.map { Coordinate(lat: $0.coordinate.latitude, lon: $0.coordinate.longitude) } }
    var isDenied: Bool { status == .denied || status == .restricted }

    func start() {
        guard isLive else { return }
        if status == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.startUpdatingLocation()
        manager.startUpdatingHeading()
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
    }

    /// Directions go on while the phone is locked or another app is open.
    func setNavigating(_ on: Bool) {
        manager.activityType = on ? .otherNavigation : .other
        manager.pausesLocationUpdatesAutomatically = !on
        manager.allowsBackgroundLocationUpdates = on && status != .notDetermined && !isDenied
        manager.showsBackgroundLocationIndicator = on
    }

    /// A made-up position, for a preview.
    func pretend(_ location: CLLocation) {
        guard isPreview else { return }
        accept(location)
    }

    private func accept(_ location: CLLocation) {
        fix = location
        relay.send(location)
        onFix?(location)
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last, last.horizontalAccuracy >= 0 else { return }
        MainActor.assumeIsolated { received(last) }
    }

    func received(_ location: CLLocation) {
        real = location
        if !isPreview { accept(location) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let value = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        // The manager calls on the main thread, where it was made
        nonisolated(unsafe) let sent = newHeading
        MainActor.assumeIsolated {
            heading = value
            relay.send(sent)
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let now = manager.authorizationStatus
        MainActor.assumeIsolated {
            status = now
            relay.status = now
            relay.changed()
            if now == .authorizedWhenInUse || now == .authorizedAlways { start() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {}
}

/// The map's side of LocationService: MapLibre asks for a location manager of its own.
@MainActor
final class LocationRelay: NSObject, @preconcurrency MLNLocationManager {
    weak var delegate: (any MLNLocationManagerDelegate)?
    weak var owner: LocationService?
    var status = CLAuthorizationStatus.notDetermined
    private var last: CLLocation?

    var authorizationStatus: CLAuthorizationStatus { status == .notDetermined && last != nil ? .authorizedWhenInUse : status }
    var headingOrientation = CLDeviceOrientation.portrait

    func requestAlwaysAuthorization() {}
    func requestWhenInUseAuthorization() {}
    func startUpdatingLocation() { if let last { send(last) } }
    func stopUpdatingLocation() {}
    func startUpdatingHeading() {}
    func stopUpdatingHeading() {}
    func dismissHeadingCalibrationDisplay() {}

    func send(_ location: CLLocation?) {
        last = location
        if let location { delegate?.locationManager(self, didUpdate: [location]) }
    }

    func send(_ heading: CLHeading) { delegate?.locationManager(self, didUpdate: heading) }
    func changed() { delegate?.locationManagerDidChangeAuthorization(self) }
}
