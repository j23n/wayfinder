import Foundation
import Testing
@testable import WayfinderKit

/// The links that iOS gives the default navigation app.
@Suite struct MapLinkTests {
    private let square = Coordinate(lat: 44.4938, lon: 11.3387)

    private func link(_ text: String) throws -> MapLink? { MapLink(try #require(URL(string: text))) }

    @Test(arguments: ["geo-navigation:///place?coordinate=44.4938,11.3387", "geo-navigation:///place?coordinate=44.4938%2C%2011.3387", "geo-navigation://place?coordinate=44.4938,+11.3387",
                      "GEO-NAVIGATION:///place/?coordinate=44.4938,11.3387&other=1"])
    func readsAPosition(_ text: String) throws {
        #expect(try link(text) == .place(.at(square, name: "")))
    }

    @Test func readsAnAddress() throws {
        #expect(try link("geo-navigation:///place?address=Via%20Zamboni%2033,+Bologna") == .place(.text("Via Zamboni 33, Bologna")))
        #expect(try link("geo-navigation:///place?address=Piazza%20Maggiore&coordinate=44.4938,11.3387") == .place(.at(square, name: "Piazza Maggiore")))
        #expect(try link("geo-navigation:///place?address=Caf%C3%A9%20%2B%20Bar") == .place(.text("Café + Bar")))
    }

    @Test func readsDirections() throws {
        #expect(try link("geo-navigation:///directions?destination=44.4938,11.3387") == .directions(from: nil, stops: [], to: .at(square, name: "")))
        #expect(try link("geo-navigation:///directions?source=-33.5,-70.25&waypoint=1,2&waypoint=Gordes&destination=Bologna")
            == .directions(from: .at(Coordinate(lat: -33.5, lon: -70.25), name: ""), stops: [.at(Coordinate(lat: 1, lon: 2), name: ""), .text("Gordes")], to: .text("Bologna")))
        #expect(try link("geo-navigation:///directions?source=&destination=Bologna") == .directions(from: nil, stops: [], to: .text("Bologna")))
    }

    /// Two numbers that are no position on the earth, or only half of one, are text at most.
    @Test(arguments: ["95,11", "44,181", "44", "44,", ",11", "44,11,12", "nan,11", "12, Main Street"])
    func noPosition(_ text: String) throws {
        let query = try #require(text.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        #expect(try link("geo-navigation:///place?coordinate=" + query) == nil)
        #expect(try link("geo-navigation:///directions?destination=" + query) == .directions(from: nil, stops: [], to: .text(text)))
    }

    @Test(arguments: ["geo-navigation:///place", "geo-navigation:///directions?source=1,2", "geo-navigation:///search?address=Bologna", "geo-navigation://", "https://example.com/place?coordinate=1,2"])
    func leavesOthersAlone(_ text: String) throws {
        #expect(try link(text) == nil)
    }
}
