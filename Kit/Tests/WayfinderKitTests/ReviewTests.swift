import Foundation
import Testing
@testable import WayfinderKit

@Suite struct ReviewTests {
    private let cafe = Place(id: "n42", name: "Café & \"Co\"", kind: "cafe", coordinate: Coordinate(lat: 44.5, lon: 11.3))

    @Test func aReviewSurvivesItsRecord() throws {
        let r = Review(author: "did:plc:a", handle: "a.example", place: cafe, rating: 4, text: "Quiet.")
        let json = try r.record()
        #expect(String(decoding: json, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/").contains("\"subject\":\"https://www.openstreetmap.org/node/42\""))
        let back = try #require(Review(id: "at://did:plc:a/com.j23n.wayfinder.review/k1", record: json, author: "did:plc:a", handle: "a.example"))
        #expect(back.place == "n42" && back.rating == 4 && back.text == "Quiet." && back.key == "k1" && back.placeName == cafe.name)
        #expect(abs(back.date.timeIntervalSince(r.date)) < 1)
    }

    @Test(arguments: [
        #"{"$type":"com.j23n.wayfinder.review","subject":"https://evil.example/node/42","rating":5,"createdAt":"2026-01-01T00:00:00Z"}"#,
        #"{"$type":"com.j23n.wayfinder.review","subject":"https://www.openstreetmap.org/node/42","rating":9,"createdAt":"2026-01-01T00:00:00Z"}"#,
        #"{"$type":"app.bsky.feed.post","subject":"https://www.openstreetmap.org/node/42","rating":5,"createdAt":"2026-01-01T00:00:00Z"}"#,
        "[]",
    ])
    func ignoresBadRecords(_ json: String) {
        #expect(Review(id: "at://x/y/z", record: Data(json.utf8), author: "x", handle: "x") == nil)
    }

    @Test func onlyPlacesOnOpenStreetMapHaveReviews() {
        #expect(Review.subject("p44.1,11.2") == nil && Review.subject("w7") == "https://www.openstreetmap.org/way/7")
    }

    @Test func fixesANode() throws {
        let now = Data(#"{"elements":[{"type":"node","id":42,"lat":44.4938100,"lon":11.3429300,"version":3,"tags":{"amenity":"cafe","name":"Old","contact:phone":"+39 1"}}]}"#.utf8)
        let fix = Fix(place: cafe, tags: ["name": "A & \"B\"", "phone": "+39 2", "wheelchair": "yes"])
        let xml = try #require(fix.element(from: now, changeset: "9"))
        #expect(xml == #"<osm><node id="42" version="3" changeset="9" lat="44.49381" lon="11.34293"><tag k="amenity" v="cafe"/><tag k="contact:phone" v="+39 2"/><tag k="name" v="A &amp; &quot;B&quot;"/><tag k="wheelchair" v="yes"/></node></osm>"#)
        #expect(Fix(place: cafe, tags: ["name": "Old"]).element(from: now, changeset: "9") == nil)
        #expect(fix.applied(to: cafe).name == "A & \"B\"" && fix.applied(to: cafe).tags["wheelchair"] == "yes")
    }

    @Test func keepsAWaysNodesAndARelationsMembers() throws {
        let way = Data(#"{"elements":[{"type":"way","id":7,"version":1,"nodes":[1,2,1],"tags":{"name":"X"}}]}"#.utf8)
        #expect(Fix(place: cafe, tags: ["name": "Y"]).element(from: way, changeset: "1")?.contains(#"<nd ref="1"/><nd ref="2"/><nd ref="1"/>"#) == true)
        let relation = Data(#"{"elements":[{"type":"relation","id":7,"version":1,"members":[{"type":"way","ref":5,"role":"outer"}],"tags":{"name":"X"}}]}"#.utf8)
        #expect(Fix(place: cafe, tags: ["name": ""]).element(from: relation, changeset: "1") == #"<osm><relation id="7" version="1" changeset="1"><member type="way" ref="5" role="outer"/></relation></osm>"#)
    }
}
