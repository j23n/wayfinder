import XCTest
import CoreLocation
@testable import Wayfinder

/// Valhalla shape decoding: Google's ASCII-safe encoded polyline.
final class ValhallaPolylineTests: XCTestCase {

    /// Google's documented polyline5 example.
    func testGooglePolyline5Example() {
        let decoded = ValhallaPolyline.decode(
            "_p~iF~ps|U_ulLnnqC_mqNvxq`@", precision: 100_000)
        XCTAssertEqual(decoded.count, 3)
        XCTAssertEqual(decoded[0].latitude, 38.5, accuracy: 0.0001)
        XCTAssertEqual(decoded[0].longitude, -120.2, accuracy: 0.0001)
        XCTAssertEqual(decoded[1].latitude, 40.7, accuracy: 0.0001)
        XCTAssertEqual(decoded[1].longitude, -120.95, accuracy: 0.0001)
        XCTAssertEqual(decoded[2].latitude, 43.252, accuracy: 0.0001)
        XCTAssertEqual(decoded[2].longitude, -126.453, accuracy: 0.0001)
    }

    /// A Berlin polyline at polyline6 precision (1e6), generated with the
    /// reference algorithm: (52.516275, 13.377704) → (52.520008, 13.404954)
    /// → (52.533333, 13.416667).
    func testPolyline6Precision() {
        let decoded = ValhallaPolyline.decode6("ezidcBoiooXihFcft@y_Ya{U")
        XCTAssertEqual(decoded.count, 3)
        XCTAssertEqual(decoded[0].latitude, 52.516275, accuracy: 0.000001)
        XCTAssertEqual(decoded[0].longitude, 13.377704, accuracy: 0.000001)
        XCTAssertEqual(decoded[1].latitude, 52.520008, accuracy: 0.000001)
        XCTAssertEqual(decoded[1].longitude, 13.404954, accuracy: 0.000001)
        XCTAssertEqual(decoded[2].latitude, 52.533333, accuracy: 0.000001)
        XCTAssertEqual(decoded[2].longitude, 13.416667, accuracy: 0.000001)
    }

    func testTwoPointPolyline6() {
        let decoded = ValhallaPolyline.decode6("_cqdcBosdqX_pRowH")
        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded[0].latitude, 52.52, accuracy: 0.000001)
        XCTAssertEqual(decoded[0].longitude, 13.405, accuracy: 0.000001)
        XCTAssertEqual(decoded[1].latitude, 52.53, accuracy: 0.000001)
        XCTAssertEqual(decoded[1].longitude, 13.41, accuracy: 0.000001)
    }

    func testEmptyAndMalformed() {
        XCTAssertEqual(ValhallaPolyline.decode6(""), [])
        XCTAssertEqual(ValhallaPolyline.decode6("\u{7f}\u{7f}"), [])
    }

    func testManeuverMapping() {
        XCTAssertEqual(RouteStep.Maneuver(valhallaType: 1), .depart)
        XCTAssertEqual(RouteStep.Maneuver(valhallaType: 2), .arrive)
        XCTAssertEqual(RouteStep.Maneuver(valhallaType: 6), .turnRight)
        XCTAssertEqual(RouteStep.Maneuver(valhallaType: 10), .turnLeft)
        XCTAssertEqual(RouteStep.Maneuver(valhallaType: 8), .uTurn)
        XCTAssertEqual(RouteStep.Maneuver(valhallaType: 11), .slightLeft)
        XCTAssertEqual(RouteStep.Maneuver(valhallaType: 5), .slightRight)
        XCTAssertEqual(RouteStep.Maneuver(valhallaType: 4), .straight)
    }
}
