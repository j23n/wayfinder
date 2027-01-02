import Foundation
import Testing
@testable import WayfinderKit

@Suite struct SearchTests {
    let bologna: Pack, gordes: Pack

    init() throws {
        bologna = try Packs.bologna.get()
        gordes = try Packs.gordes.get()
    }

    private func ask(_ q: String, _ pack: Pack? = nil, now: String = "2026-06-03 11:00") -> [Hit] {
        let p = pack ?? bologna
        return p.places.search(q, from: p.info.start.coordinate, now: date(now), zone: TimeZone(identifier: p.info.timezone)!)
    }

    /// What the app offers when the person taps the search field.
    @Test(arguments: [("Groceries", "supermarket"), ("Cafés", "cafe"), ("Restaurants", "restaurant"), ("Bakeries", "bakery"), ("Bars", "bar"),
                      ("Pharmacies", "pharmacy"), ("Toilets", "toilets"), ("Cash", "atm")])
    func knowsTheCategories(_ word: String, _ kind: String) throws {
        let read = bologna.places.read(word)
        #expect(read.kinds.first == kind && read.rest.isEmpty)
        #expect(!bologna.places.search(word, from: bologna.info.start.coordinate).isEmpty)
    }

    /// A café there is called "Bar", kilometers away.
    @Test func aKindIsNotAFarName() throws {
        let hits = bologna.places.search("bar", from: bologna.info.start.coordinate)
        #expect(hits.first?.place.kindID == "bar" && (hits.first?.distance ?? 9999) < 500)
    }

    /// The index has only one of a stop's platforms that are close together, and the map draws them all.
    @Test func aPlatformIsNotItsDistrict() throws {
        let at = Coordinate(lat: 44.500997, lon: 11.322082), drawn = DrawnPlace(id: "n2434000136", name: "Saffi", kind: "bus_stop", coordinate: at)
        #expect(bologna.places.place("n2434000136") == nil)
        let stop = try #require(bologna.places.place(drawn: drawn))
        // At its own place, where its own buses leave
        #expect(stop.id == drawn.id && stop.name == "Saffi" && stop.kindID == "bus_stop" && stop.coordinate == at && stop.city == "Bologna")
        let district = bologna.places.place(drawn: DrawnPlace(at: Coordinate(lat: 44.501828, lon: 11.319196)) { ["class": "suburb", "name": "Saffi"][$0] })
        #expect(district?.id == "n4413680820" && district?.kindID == "place:suburb")
        // Part of a station, which has neither its name nor an ID
        #expect(bologna.places.place(drawn: DrawnPlace(at: at) { ["mode": "tram"][$0] }) == nil)
    }

    @Test func aBoatsMarkIsAFerryStop() {
        let kinds = ["tram", "ferry", "train", "subway"].map { mode in DrawnPlace(at: bologna.info.start.coordinate) { ["mode": mode][$0] }.kindID }
        #expect(kinds == ["bus_stop", "ferry_stop", "station", "station"])
    }

    @Test(arguments: [
        // A chapel that the index has under another kind, with its article
        (DrawnPlace(id: "w148805437", name: "Cripta di San Zama", kind: "building", coordinate: Coordinate(lat: 44.497378, lon: 11.334441)), "n13904050060"),
        // A supermarket's parking, close to the supermarket with the same name
        (DrawnPlace(id: "n4696941646", name: "Esselunga", kind: "car_parking", coordinate: Coordinate(lat: 44.505615, lon: 11.307308)), "n4696941646"),
        // A station that OpenStreetMap has twice is one place
        (DrawnPlace(id: "n389900774", name: "Sasso Marconi", kind: "station", coordinate: Coordinate(lat: 44.394948, lon: 11.254318)), "n14019535953"),
        // Two parts of a large area
        (DrawnPlace(id: "w164814286", name: "SIC/ZPS IT4050023", kind: "park", coordinate: Coordinate(lat: 44.638762, lon: 11.589004)), "w164813863"),
        // The index leaves out a garden pool, and a residents' parking without a name
        (DrawnPlace(id: "w1", name: "", kind: "swimming", coordinate: Coordinate(lat: 44.505615, lon: 11.307308)), nil),
        (DrawnPlace(id: "w1", name: "", kind: "car_parking", coordinate: Coordinate(lat: 44.505615, lon: 11.307308)), nil),
        // A stop without an ID is only one close by, and the stops Saffi are 1.5 km away
        (DrawnPlace(id: nil, name: "Saffi", kind: "bus_stop", coordinate: Coordinate(lat: 44.5009, lon: 11.3005)), nil),
    ])
    func findsWhatTheMapDraws(_ drawn: DrawnPlace, _ id: String?) { #expect(bologna.places.place(drawn: drawn)?.id == id) }

    @Test func findsAStopByItsName() throws {
        let a = bologna.info.start.coordinate, path = Path([a.moved(300, bearing: 300), a.moved(2500, bearing: 120)])
        #expect(bologna.places.search("Basilica di San Domenico", along: path).first?.place.name == "Basilica di San Domenico")
    }

    @Test func findsStopsAlongTheWay() throws {
        let a = bologna.info.start.coordinate, path = Path([a, a.moved(4000, bearing: 100)])
        let hits = bologna.places.search("Cafés", along: path)
        #expect(hits.count == 40 && zip(hits, hits.dropFirst()).allSatisfy { $0.distance <= $1.distance })
        #expect((hits.last?.distance ?? 999) < 300)
        // Not only around the start
        #expect(hits.contains { $0.place.coordinate.distance(to: a) > 2000 })
        #expect(bologna.places.search("Giardini Margherita", along: path).first?.place.name.contains("Margherita") == true)
    }

    @Test func findsStopsInEveryMapOnTheWay() throws {
        let gordes = try Packs.gordes.get(), a = bologna.info.start.coordinate, b = gordes.info.start.coordinate, all = MapSearch([bologna.places, gordes.places])
        let hits = all.search("Cafés", along: Path([a, b]))
        #expect(hits.contains { bologna.info.contains($0.place.coordinate) } && hits.contains { gordes.info.contains($0.place.coordinate) })
        #expect(Timetables.packs(from: a, to: b, in: [bologna, gordes]).map(\.id) == ["bologna", "gordes"])
        #expect(Timetables.packs(from: a, to: a.moved(500, bearing: 0), in: [bologna, gordes]).isEmpty && Timetables.packs(from: a, to: b, in: [bologna]).isEmpty)
    }

    @Test func remembersTheLastSearches() throws {
        var r = Recents()
        for i in 0 ..< 12 { r.add(search: "Search \(i)") }
        r.add(search: " search 5 ")
        r.add(search: "  ")
        #expect(r.searches.count == 10 && r.searches.prefix(2) == ["search 5", "Search 11"])
        r.add(place: .point(Coordinate(lat: 1, lon: 1)))
        r.add(place: .point(Coordinate(lat: 1, lon: 1), name: "Home"))
        #expect(r.places.map(\.name) == ["Home"])
        #expect(try JSONDecoder().decode(Recents.self, from: JSONEncoder().encode(r)) == r)
    }

    @Test func readsKindsInSeveralLanguages() {
        for (q, kind) in [("café", "cafe"), ("Cafes", "cafe"), ("coff", "cafe"), ("somewhere to fix my bike", "bike_repair"), ("farmacia", "pharmacy"), ("boulangerie", "bakery"), ("bookshops", "bookshop"), ("fermata", "bus_stop"), ("vaporetto", "ferry_stop"), ("ferry", "ferry_stop"), ("water taxi", "water_taxi"), ("taxi", "taxi"), ("swimming pool", "swimming")] {
            #expect(bologna.places.read(q).kinds.first == kind, "\(q)")
        }
    }

    @Test func combinesKindsAndTraits() {
        let hits = ask("café with a terrace")
        #expect(hits.count > 5)
        #expect(hits.prefix(5).allSatisfy { $0.place.kindID == "cafe" && $0.why == "Seats outside" })
        let read = bologna.places.read("Quiet café to work in")
        #expect(read.kinds.first == "cafe" && read.traits == ["quiet"] && read.rest.isEmpty)
    }

    @Test func findsNamesTownsAndAddresses() {
        #expect(ask("Giardini Margherita").first?.place.name == "Giardini Margherita")
        #expect(ask("Basilica di San Petronio").first?.place.name.contains("San Petronio") == true)
        #expect(ask("via zamboni 33").first?.place.title == "Via Zamboni 33")
        #expect(ask("Roussillon", gordes).first?.place.name == "Roussillon")
        #expect(ask("abbaye de senanque", gordes).first?.place.name.contains("Sénanque") == true)
        #expect(ask("gordes", gordes).first?.place.kindID == "place:village")
    }

    @Test func looksInTheTownThatIsNamed() throws {
        let hits = ask("restaurant in Roussillon", gordes)
        let town = try #require(ask("Roussillon", gordes).first).place.coordinate
        #expect(hits.count > 3)
        #expect(hits.prefix(3).allSatisfy { $0.place.kindID == "restaurant" && $0.place.coordinate.distance(to: town) < 3000 })
    }

    @Test func openNowLeavesOutTheClosed() {
        let day = ask("pharmacy open now"), night = ask("pharmacy open now", now: "2026-06-03 03:30")
        #expect(day.count > 5 && night.count < day.count)
    }

    @Test func pizzaIsAKindOfFood() {
        let hits = ask("pizza")
        #expect(hits.count > 10 && hits.allSatisfy { $0.why.contains("Pizza") || $0.place.name.lowercased().contains("pizz") })
    }

    @Test func asksTheModelOnlyForWordsNobodyKnows() {
        var asked: [String] = []
        let p = bologna
        _ = p.places.search("café", from: p.info.start.coordinate) { asked.append($0); return [] }
        #expect(asked.isEmpty)
        let hits = p.places.search("xylophone zzz", from: p.info.start.coordinate) { asked.append($0); return ["theatre"] }
        #expect(asked == ["xylophone zzz"] && hits.first?.place.kindID == "theatre")
    }

    @Test func packsHaveTilesWhereTheyShould() {
        // Piazza Maggiore at zoom 14
        #expect((bologna.tile(z: 14, x: 8708, y: 5925)?.count ?? 0) > 5000)
        #expect(bologna.covers(z: 14, x: 8708, y: 5925) && !gordes.covers(z: 14, x: 8708, y: 5925))
        #expect(bologna.tile(z: 14, x: 0, y: 0) == nil)
    }
}
