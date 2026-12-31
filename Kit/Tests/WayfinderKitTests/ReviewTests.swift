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
        {"format": 2, "reviews": [
          {"id": "at://did:plc:a/app.cartes.comment/1", "handle": "a.example", "place": "n42", "text": "Old", "date": "2026-01-01T00:00:00Z"},
          {"id": "at://did:plc:b/app.cartes.comment/2", "handle": "b.example", "place": "n42", "text": "New", "date": "2026-02-01T00:00:00.123Z", "pictures": ["https://pds.example/1", "file:///etc"]},
          {"id": "at://did:plc:b/app.cartes.comment/3", "handle": "b.example", "place": "n42", "text": "Later", "date": "2999-02-01T00:00:00Z"},
          {"id": "at://did:plc:b/app.cartes.comment/4", "handle": "b.example", "place": "n42", "text": "Twice", "date": "2026-01-03T00:00:00Z"},
          {"id": "https://evil.example/1/2", "handle": "c", "place": "n42", "text": "No", "date": ""}],
         "mangrove": [
          {"id": "abcdefghijkl", "at": [44.5, 11.3], "name": "Cafe & Co", "within": 30, "stars": 9, "text": "Twice", "handle": "B", "date": "2026-01-02T00:00:00Z", "pictures": ["LACH6giiQLCZRYK5601fBI9b57U-EVQZ_MkfYHmzuI4", "../x"]},
          {"id": "abcdefghijko", "at": [44.5, 11.3], "name": "Its old name", "within": 30, "place": "n42", "stars": 1, "text": "Twice", "handle": "B", "date": "2025-01-02T00:00:00Z"},
          {"id": "abcdefghijkm", "at": [44.502, 11.3], "name": "Other name", "within": 30, "place": "n42", "stars": 2, "date": "2026-01-01T12:00:00Z"},
          {"id": "abcdefghijkn", "at": [144.5, 11.3], "name": "Nowhere", "within": 30, "stars": 2, "date": "2026-01-01T12:00:00Z"}]}
        """#
        let found = try Reviews(list: Data(list.utf8)).about(cafe)
        #expect(found.map(\.text) == ["Later", "New", "Twice", "", "Old"])
        #expect(found[0].date <= Date() && found[1].pictures.map(\.absoluteString) == ["https://pds.example/1"])
        #expect(found[2].source == .mangrove && found[2].stars == 5 && found[2].pictures.map(\.absoluteString) == ["https://files.mangrove.reviews/LACH6giiQLCZRYK5601fBI9b57U-EVQZ_MkfYHmzuI4"])
        let average = try #require(Reviews.average(found))
        #expect(average.stars == 3.5 && average.count == 2 && Reviews.average([found[0]]) == nil)
        #expect(try Reviews(list: Data(list.utf8)).about(.point(cafe.coordinate, name: "Cafe & Co")).isEmpty)
    }

    @Test(arguments: [
        ("Pizzeria Remo A Testaccio", "Pizzeria da Remo", 20, true), ("QCorner-Bologna", "QCorner", 7, true), ("Restaurant Maison de la Tour", "Maison de la Tour", 1, true),
        ("Caffè Nettuno", "Caffe\u{300} NETTUNO", 120, true), ("Caffè Nettuno", "Caffè Nettuno", 200, false),
        ("Hotel Remo", "Pizzeria Remo", 5, false), ("Pizzeria Nino", "Pizzeria", 5, false), ("Pizzeria Nino", "Ristorante", 5, false), ("Pizzeria Remo A Testaccio", "Pizzeria da Remo", 80, false), ("★", "☆", 5, false),
    ])
    func findsThePlaceOfAReview(_ said: String, _ name: String, _ meters: Double, _ isIt: Bool) {
        var review = Review(source: .mangrove, handle: "", place: Place(id: "", name: said, kind: "point", coordinate: cafe.coordinate), stars: 4, text: "")
        let place = Place(id: "n7", name: name, kind: "restaurant", coordinate: cafe.coordinate.moved(meters, bearing: 40))
        #expect(review.isAbout(place) == isIt)
        // It names the place itself, or another one
        review.place = "n7"
        #expect(review.isAbout(place))
        review.place = "n8"
        #expect(review.isAbout(place) == (Words.split(said) == Words.split(name) && isIt))
    }

    private let key = Data((0 ..< 91).map(UInt8.init))

    private func parts(_ token: String) throws -> [[String: Any]] {
        try token.split(separator: ".").map { part in
            let json = try #require(Data(base64URL: String(part)))
            return try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
        }
    }

    @Test func writesAReviewForMangrove() throws {
        var review = Review(source: .mangrove, handle: "Jo", place: cafe, stars: 4, text: " Quiet.", pictures: [try #require(Mangrove.picture("LACH6giiQLCZRYK5601fBI9b57U-EVQZ_MkfYHmzuI4"))])
        let token = try parts(Mangrove.token(for: review, key: key)), head = token[0], body = token[1]
        #expect(head["alg"] as? String == "ES256" && head["kid"] as? String == "-----BEGIN PUBLIC KEY-----\(key.base64EncodedString())-----END PUBLIC KEY-----")
        #expect(body["sub"] as? String == "geo:44.500000,11.300000?q=Caf%C3%A9%20%26%20%22Co%22&u=30")
        #expect(body["rating"] as? Int == 75 && body["opinion"] as? String == "Quiet." && body["iat"] as? Int == Int(review.date.timeIntervalSince1970))
        #expect((body["images"] as? [[String: String]])?.first?["src"] == "https://files.mangrove.reviews/LACH6giiQLCZRYK5601fBI9b57U-EVQZ_MkfYHmzuI4")
        #expect(body["metadata"] as? [String: String] == ["client_id": "https://j23n.github.io/wayfinder/", "nickname": "Jo", "osm_id": "node/42"])

        // The server sends the same payload back, with the signature
        let payload = String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self)
        let all = try Mangrove.reviews(in: Data(#"{"reviews": [{"signature": "sig-1234567890", "payload": \#(payload)}]}"#.utf8))
        let back = try #require(all.first)
        #expect(back.id == "sig-1234567890" && back.listID == "sig-12345678" && back.stars == 4 && back.place == "n42" && back.isAbout(cafe) && back.pictures == review.pictures && back.handle == "Jo")
        let gone = try parts(Mangrove.token(deleting: back, key: key))[1]
        #expect(gone["action"] as? String == "delete" && gone["sub"] as? String == "urn:maresi:sig-1234567890" && gone["rating"] == nil)

        (review.stars, review.text) = (nil, "")
        #expect(throws: Review.Problem.self) { try Mangrove.token(for: review, key: key) }
        let long = Review(source: .mangrove, handle: "", place: Place(id: "n1", name: String(repeating: "é", count: 80), kind: "cafe", coordinate: cafe.coordinate), text: String(repeating: "👩‍🚀", count: 500))
        let written = try parts(Mangrove.token(for: long, key: key))[1]
        let sub = try #require(written["sub"] as? String)
        #expect(sub.components(separatedBy: "%C3%A9").count == 51 && long.text.unicodeScalars.count == 1000)
    }

    @Test func aCorrectedReviewKeepsItsID() throws {
        let answer = #"{"reviews": [{"signature": "new", "original_sub": "geo:44.5,11.3?q=Caf%C3%A9&u=20", "payload": {"iat": 1, "action": "edit", "sub": "urn:maresi:old", "rating": 0}}, {"signature": "x", "payload": {"iat": 2, "sub": "https://example.com", "rating": 50}}]}"#
        let found = try Mangrove.reviews(in: Data(answer.utf8))
        #expect(found.count == 1 && found[0].id == "old" && found[0].stars == 1 && found[0].placeName == "Café" && found[0].within == 20)
    }

    @Test func readsAKeyFromMangrove() throws {
        let bytes = [1, 2, 250].map { Data(repeating: $0, count: 32) }
        let text = #"{"key_ops":["sign"],"ext":true,"kty":"EC","crv":"P-256","x":"\#(bytes[0].base64URL)","y":"\#(bytes[1].base64URL)","d":"\#(bytes[2].base64URL)","metadata":"Mangrove private key"}"#
        let key = try #require(Mangrove.Key(text))
        #expect(key.d == bytes[2] && Mangrove.Key(key.text) == key)
        #expect(Mangrove.Key(String(decoding: try JSONEncoder().encode(text), as: UTF8.self)) == key)
        #expect(Mangrove.Key(text.replacingOccurrences(of: "Mangrove private key", with: "")) == nil && Mangrove.Key("hello") == nil)
    }

    @Test func readsReviewsFromBefore() throws {
        // As the app kept them when there was only cartes.app
        let old = #"{"id":"at://did:plc:a/app.cartes.comment/1","author":"did:plc:a","handle":"a.example","place":"n42","placeName":"Café","text":"Quiet","date":0}"#
        let review = try JSONDecoder().decode(Review.self, from: Data(old.utf8))
        #expect(review.source == .cartes && review.isAbout(cafe) && review.pictures.isEmpty)
        #expect(try JSONDecoder().decode(Review.self, from: JSONEncoder().encode(review)) == review)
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
