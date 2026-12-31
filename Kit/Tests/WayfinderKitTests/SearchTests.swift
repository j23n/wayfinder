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

    @Test func readsKindsInSeveralLanguages() {
        for (q, kind) in [("café", "cafe"), ("Cafes", "cafe"), ("coff", "cafe"), ("somewhere to fix my bike", "bike_repair"), ("farmacia", "pharmacy"), ("boulangerie", "bakery"), ("bookshops", "bookshop"), ("fermata", "bus_stop"), ("swimming pool", "swimming")] {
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

    @Test func printsSomeAnswers() {
        for (q, p) in [("quiet place to read by the water", bologna), ("romantic dinner", bologna), ("ice cream", bologna), ("swimming", gordes), ("market", gordes), ("cafe terrasse", gordes), ("viewpoint", gordes), ("lavender", gordes), ("via zam", bologna), ("bories", gordes), ("bike repair", gordes)] {
            print("PRINT", q, "|", ask(q, p).prefix(5).map { "\($0.place.title) [\($0.place.kindID)] \(Int($0.distance))m \($0.why)" }.joined(separator: " ; "))
        }
    }
}
