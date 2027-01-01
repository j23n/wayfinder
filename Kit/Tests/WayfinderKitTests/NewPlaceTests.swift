import Foundation
import Testing
@testable import WayfinderKit

@Suite struct NewPlaceTests {
    private let here = Coordinate(lat: 44.492, lon: 11.3188)

    private func type(_ id: String) throws -> PlaceType { try #require(PlaceType.all.first { $0.id == id }) }

    /// The pipeline must sort what people add into the kind that the app shows, and it does that with kinds.json.
    @Test func everyTypeIsOfItsKind() throws {
        struct Rules: Decodable { var id: String; var match: [String] }
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/WayfinderKit/Resources/kinds.json")
        let kinds = try JSONDecoder().decode([Rules].self, from: Data(contentsOf: file))
        for t in PlaceType.all {
            let first = kinds.first { k in k.match.contains { rule in t.tags.contains { "\($0.key)=\($0.value)" == rule } } }
            #expect(first?.id == t.kindID, "\(t.id)")
            #expect(t.asks.allSatisfy(NewPlace.asks.contains), "\(t.id)")
        }
        #expect(PlaceType.all.count > 300 && Set(PlaceType.all.map(\.label)).count == PlaceType.all.count)
        #expect(PlaceType.common.count == 11)
    }

    @Test(arguments: [("bakery", "Bakery"), ("caf", "Café"), ("panificio", "Bakery"), ("barber", "Barber"), ("gelateria", "Ice cream shop"), ("toilets", "Toilets"), ("wc", "Toilets"), ("sushi rest", "Sushi restaurant"), ("bouquet", "Florist"), ("BENCH", "Bench"), ("pizza rest", "Pizza restaurant")])
    func findsTypes(text: String, label: String) { #expect(PlaceType.search(text).first?.label == label) }

    @Test func findsNothing() {
        #expect(PlaceType.search("xyzzy").isEmpty && PlaceType.search("  ") == PlaceType.common)
    }

    @Test func onlyShopsNeedAName() throws {
        #expect(try type("shop/bakery").needsName && type("amenity/cafe").needsName)
        #expect(try !type("amenity/bench").needsName && !type("leisure/playground").needsName)
    }

    @Test func writesANode() throws {
        let new = try NewPlace(type("shop/bakery"), at: Coordinate(lat: 44.49200001, lon: 11.3188), values: ["name": " Forno \"A & B\" ", "website": "forno.example", "phone": "", "fee": "no"])
        #expect(new.element(changeset: "9") == #"<osm><node changeset="9" lat="44.4920000" lon="11.3188000"><tag k="name" v="Forno &quot;A &amp; B&quot;"/><tag k="shop" v="bakery"/><tag k="website" v="https://forno.example"/></node></osm>"#)
        #expect(new.place.name == "Forno \"A & B\"" && new.place.kindID == "bakery" && new.place.website == "https://forno.example" && !new.isSent)
        #expect(new.comment == "Add bakery Forno \"A & B\"")
        let bench = try NewPlace(type("amenity/bench"), at: here, values: ["name": "Mine"])
        #expect(bench.tags == ["amenity": "bench"] && bench.comment == "Add bench")
        let long = try NewPlace(type("shop/bakery"), at: here, values: ["name": String(repeating: "é", count: 300)])
        #expect(long.tags["name"]?.unicodeScalars.count == 255)
    }

    @Test func becomesAPlaceOnOpenStreetMap() throws {
        var new = try NewPlace(type("amenity/restaurant/pizza"), at: here, values: ["name": "Da Me", "wheelchair": "yes"])
        #expect(new.place.facts.map(\.label) == ["Food", "Wheelchair access"])
        new.sent(as: "n42")
        #expect(new.isSent && new.place.id == "n42")
        new.apply(Fix(place: new.place, tags: ["name": "Da Te"]))
        #expect(new.place.name == "Da Te")
        #expect(try JSONDecoder().decode(NewPlace.self, from: JSONEncoder().encode(new)) == new)
    }

    @Test func aSearchFindsIt() throws {
        let new = try NewPlace(type("shop/bakery"), at: here, values: ["name": "Forno Ada"])
        for text in ["forno", "Ada", "ada f", "bakery ad", "Bakeries"] { #expect(new.isCalled(text), "\(text)") }
        for text in ["", "forno uno", "café", "bakery with a terrace"] { #expect(!new.isCalled(text), "\(text)") }
    }

    @Test func seesThatItIsAlreadyThere() throws {
        func twin(_ new: NewPlace, _ elements: String) -> (id: String, isOwn: Bool)? { new.twin(in: Data(#"{"elements":[\#(elements)]}"#.utf8), of: "me") }
        let cafe = try NewPlace(type("amenity/cafe"), at: here, values: ["name": "Caffè Uno"])
        let theirs = #"{"type":"way","id":7,"user":"you","nodes":[1],"tags":{"amenity":"cafe","name":"caffe uno"}}"#
        let mine = #"{"type":"node","id":8,"user":"me","lat":44.492,"lon":11.3188,"tags":{"amenity":"cafe","name":"Caffè Uno"}}"#
        #expect(twin(cafe, theirs).map { $0 == ("w7", false) } == true)
        #expect(twin(cafe, theirs + "," + mine).map { $0 == ("n8", true) } == true)
        #expect(twin(cafe, #"{"type":"node","id":9,"lat":44.492,"lon":11.3188,"tags":{"amenity":"cafe","name":"Caffè Due"}},{"type":"node","id":9,"lat":44.492,"lon":11.3188}"#) == nil)
        #expect(twin(cafe, #"{"type":"node","id":9,"lat":44.492,"lon":11.3188,"tags":{"amenity":"pharmacy","name":"Caffè Uno"}}"#) == nil)
        let bench = try NewPlace(type("amenity/bench"), at: here, values: [:])
        #expect(twin(bench, #"{"type":"node","id":1,"lat":44.492,"lon":11.3189,"tags":{"amenity":"bench"}}"#) == nil)
        #expect(twin(bench, #"{"type":"node","id":2,"lat":44.49201,"lon":11.3188,"tags":{"amenity":"bench"}}"#)?.id == "n2")
        let box = bench.around.split(separator: ",").compactMap { Double($0) }
        #expect(box.count == 4 && box[0] < 11.3188 && box[1] < 44.492 && box[2] > 11.3188 && box[3] > 44.492 && box[3] - box[1] < 0.002)
    }

    @Test func theExamplesForOpeningHoursWork() throws {
        func week(_ i: Int) throws -> [String] {
            let hours = try #require(OpeningHours(OpeningHours.examples[i].text, at: here), "\(OpeningHours.examples[i].text)")
            return hours.week(of: date("2027-06-16 12:00"), in: try #require(TimeZone(identifier: "Europe/Rome"))).map(\.hours)
        }
        // The last has only words, and no times
        let days = try OpeningHours.examples.indices.dropLast().map(week), closed = "Closed"
        #expect(days[0] == Array(repeating: "9:00 to 18:00", count: 5) + [closed, closed])
        #expect(days[1][0] == "8:00 to 12:00, 14:00 to 19:00" && days[1][5] == closed)
        #expect(days[2][4...] == ["9:00 to 18:00", "10:00 to 13:00", closed])
        #expect(days[3] == [closed, closed, "18:00 to 2:00", closed, "18:00 to 2:00", "18:00 to 2:00", closed])
        #expect(days[4][5...] == ["9:00 to 19:00", closed])
        #expect(Set(days[5]) == ["10:00 to 20:00"] && Set(days[6]) == ["Open all day"])
        let words = try #require(OpeningHours.examples.last).text
        #expect(OpeningHours.isNote(words) && OpeningHours(words, at: here) == nil)
        #expect(!OpeningHours.isNote("by appointment") && !OpeningHours.isNote("\"a\"; \"b\"") && !OpeningHours.isNote("\"\""))
        #expect(OpeningHours.plain("Mo–Fr 09:00-12:00 “on request”") == "Mo-Fr 09:00-12:00 \"on request\"")
    }

    @Test func aNewerMapHasIt() throws {
        var new = try NewPlace(type("amenity/bench"), at: here, values: [:])
        new.date = try Date("2027-01-01T15:00:00Z", strategy: .iso8601)
        #expect(!new.isOlder(thanMapOf: "2026-12-30") && !new.isOlder(thanMapOf: "2027-01-02") && new.isOlder(thanMapOf: "2027-01-03") && !new.isOlder(thanMapOf: ""))
    }

    @Test func theMapShowsWhatIsClose() throws {
        let places = try Packs.bologna.get().places
        let close = places.twins(ofKind: "bakery", named: "", near: here)
        #expect(close.map(\.name) == ["Briciole golose"])
        #expect(places.twins(ofKind: "cafe", named: "briciole golose", near: here).first?.name == "Briciole golose")
        #expect(places.twins(ofKind: "castle", named: "Nowhere", near: here).isEmpty)
    }
}
