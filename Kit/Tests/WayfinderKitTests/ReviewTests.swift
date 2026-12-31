import Foundation
import Testing
@testable import WayfinderKit

@Suite struct ReviewTests {
    private let cafe = Place(id: "n42", name: "Café & \"Co\"", kind: "cafe", coordinate: Coordinate(lat: 44.5, lon: 11.3))

    @Test func aReviewSurvivesItsRecord() throws {
        let r = Review(handle: "a.example", place: cafe, text: " Quiet.\n")
        let json = try r.record(server: #require(URL(string: "https://pds.example")))
        let fields = try #require(try JSONSerialization.jsonObject(with: json) as? [String: String])
        // The fields that cartes.app writes
        #expect(Set(fields.keys) == ["$type", "osmCode", "text", "createdAt", "endpoint", "license"])
        #expect(fields["$type"] == "app.cartes.comment" && fields["osmCode"] == "n42" && fields["endpoint"] == "https://pds.example" && fields["license"] == "ODbL")
        let back = try #require(Review(id: "at://did:plc:a/app.cartes.comment/k1", record: json, handle: "a.example"))
        #expect(back.place == "n42" && back.text == "Quiet." && back.key == "k1" && back.author == "did:plc:a")
        #expect(abs(back.date.timeIntervalSince(r.date)) < 1)
    }

    @Test(arguments: [
        #"{"$type":"app.cartes.comment","osmCode":"https://evil.example","text":"A","createdAt":"2026-01-01T00:00:00Z"}"#,
        #"{"$type":"app.cartes.comment","osmCode":"n42","text":"  ","createdAt":"2026-01-01T00:00:00Z"}"#,
        #"{"$type":"app.bsky.feed.post","osmCode":"n42","text":"A","createdAt":"2026-01-01T00:00:00Z"}"#,
        "[]",
    ])
    func ignoresBadRecords(_ json: String) {
        #expect(Review(id: "at://did:plc:a/app.cartes.comment/k", record: Data(json.utf8), handle: "x") == nil)
    }

    @Test func onlyPlacesOnOpenStreetMapHaveReviews() {
        #expect(Review.canHave("w7") && !Review.canHave("p44.1,11.2") && !Review.canHave("n") && !Review.canHave("n٤"))
        let pin = Review(handle: "a", place: .point(Coordinate(lat: 1, lon: 1), name: "Here"), text: "A")
        #expect(throws: Review.Problem.self) { try pin.record(server: URL(fileURLWithPath: "/")) }
    }

    @Test func readsEveryonesReviews() throws {
        let list = #"""
        {"format": 1, "reviews": [
          {"id": "at://did:plc:a/app.cartes.comment/1", "handle": "a.example", "place": "n42", "text": "Old", "date": "2026-01-01T00:00:00Z"},
          {"id": "at://did:plc:b/app.cartes.comment/2", "handle": "b.example", "place": "n42", "text": "New", "date": "2026-02-01T00:00:00.123Z"},
          {"id": "at://did:plc:b/app.cartes.comment/3", "handle": "b.example", "place": "w7", "text": "Later", "date": "2999-02-01T00:00:00Z"},
          {"id": "https://evil.example/1/2", "handle": "c", "place": "n42", "text": "No", "date": ""}]}
        """#
        let all = try Review.all(in: Data(list.utf8))
        #expect(all["n42"]?.map(\.text) == ["New", "Old"] && all.count == 2)
        #expect(try #require(all["w7"]?.first).date <= Date())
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
