import Foundation
import Testing
@testable import WayfinderKit

/// Addresses as calendars, contacts and websites write them.
@Suite struct AddressTests {
    let both: MapSearch, bologna: Pack, gordes: Pack

    init() throws {
        (bologna, gordes) = (try Packs.bologna.get(), try Packs.gordes.get())
        both = MapSearch([bologna.places, gordes.places])
    }

    private func place(_ text: String) -> Place? { both.place(at: text, from: gordes.info.start.coordinate) }

    @Test func leavesOutWhatIsNoStreetAndNoTown() throws {
        func parts(_ text: String) -> [String]? { Address(text)?.parts.map { $0.joined(separator: " ") } }
        #expect(parts("Via Zamboni 33, 40126 Bologna BO, Italy") == ["via zamboni 33", "bologna bo"])
        #expect(parts("Via Zamboni, 33\n40126 Bologna\nItalia") == ["via zamboni 33", "bologna"])
        #expect(parts("Hauptstraße 5 10115 Berlin Deutschland") == ["hauptstrasse 5", "berlin"])
        #expect(parts("Seestrasse 1a, CH-8002 Zürich") == ["seestrasse 1a", "zurich"])
        #expect(parts("Via Emilia 1234, Modena") == ["via emilia 1234", "modena"])
        #expect(parts("12345 Main Street, San Francisco, CA 94102, USA") == ["12345 main street", "san francisco", "ca"])
        for text in ["Via Zamboni 33", "Milan, Italy", "café", "", ","] { #expect(Address(text) == nil, "\(text)") }
        #expect(Address("café, Bologna")?.isPostal == false)
    }

    @Test func findsTheNumberAtEitherEnd() {
        func houses(_ text: String) -> [String] { Address.houses(Words.split(text)).map { $0.numbers.joined(separator: "|") + " " + $0.street.joined(separator: " ") } }
        #expect(houses("Via 4 Novembre 12") == ["12 via 4 novembre"])
        #expect(houses("12 bis Rue Carnot") == ["12/bis|12bis|12 bis|12 rue carnot"])
        #expect(houses("12 Rue du 8 Mai 1945") == ["12 rue du 8 mai 1945", "1945 12 rue du 8 mai"])
        #expect(houses("Via Zamboni 33/a") == ["33/a|33a|33 a|33 via zamboni"] && houses("Via Zamboni 33-35") == ["33/35|33 35|33 via zamboni"])
        #expect(houses("Piazza Maggiore").isEmpty)
    }

    @Test(arguments: ["Via Zamboni 33, 40126 Bologna BO, Italy", "Via Zamboni, 33, 40126 Bologna BO, Italia", "Via Zamboni 33\n40126 Bologna\nItaly", "Via Zamboni 33, Bologna",
                      "Via Zamboni 33 40126 Bologna Italy", "Via Zamboni 33, I-40126 BOLOGNA (BO)", "Via Zamboni 33, Bologna, Emilia-Romagna, Italien"])
    func findsAHouse(_ text: String) {
        #expect(place(text)?.name == "Via Zamboni 33")
        #expect(both.search(text, from: gordes.info.start.coordinate).first?.place.name == "Via Zamboni 33")
    }

    @Test func findsAPlaceByItsNameAndAddress() throws {
        let square = try #require(place("Piazza Maggiore, 40124 Bologna, Italia"))
        #expect(square.name == "Piazza Maggiore" && square.city == "Bologna")
        #expect(place("Gordes, 84220 Gordes, France")?.name == "Gordes")
        #expect(place("84220 Gordes, France")?.kindID == "place:village")
    }

    /// People leave out first names. That's clear while no other street in the town has the words, too.
    @Test func findsAStreetByItsShortName() {
        #expect(place("Piazza Verdi 1, 40126 Bologna")?.name == "Piazza Giuseppe Verdi 1")
        #expect(place("Via San 1, 40126 Bologna") == nil)
    }

    /// A wrong place is worse than a search.
    @Test(arguments: ["Via Roma 5, 50123 Firenze, Italy", "Via Zamboni 33, 84220 Gordes, France", "Via Zamboni 9999, 40126 Bologna, Italy", "Via Zzyzx 1, 40126 Bologna", "Somewhere", "café, Bologna"])
    func isSilentWhenItIsNotClear(_ text: String) {
        #expect(place(text) == nil)
    }

    @Test func offersTheTownOfAnAddressWithoutAMap() throws {
        let towns = try #require(Towns.world), here = bologna.info.start.coordinate
        for (text, town) in [("Via Roma 5, 50123 Firenze FI, Italy", "Firenze"), ("Via del Corso 1, 00186 Rome, Italy", "Roma"), ("Hotel Adler, Hauptstraße 5, 10115 Berlin", "Berlin")] {
            let found = both.search(text, from: here) { _ in ["cafe"] }
            #expect(towns.add(to: found, asked: text, reading: both.read(text), from: here, outside: []).map(\.place.name) == [town], "\(text)")
        }
    }

    /// The places on the maps have addresses of their own, so each says where its address is.
    @Test(arguments: ["bologna", "gordes"])
    func findsTheAddressesOfThePlacesOnTheMap(_ id: String) {
        let pack = id == "bologna" ? bologna : gordes, isItaly = id == "bologna"
        let all = pack.places.places(ofKinds: ["restaurant", "hotel", "pharmacy"]).filter { !$0.city.isEmpty && !$0.name.isEmpty && $0.street.contains(where: \.isNumber) }
        let some = stride(from: 0, to: all.count, by: max(1, all.count / 100)).map { all[$0] }
        var missing: [String] = [], wrong: [String] = [], named = 0
        for p in some {
            let text = p.street + (isItaly ? ", 40100 \(p.city) BO, Italy" : ", 84000 \(p.city), France")
            guard let found = place(text) else { missing.append(text); continue }
            if found.coordinate.distance(to: p.coordinate) > 250 { wrong.append("\(text): \(found.name), \(found.city)") }
            if place(p.name + ", " + text)?.id == p.id { named += 1 }
        }
        #expect(some.count > 50 && missing.count * 20 <= some.count, "\(missing)")
        #expect(wrong.count * 50 < some.count, "\(wrong)")
        #expect(named * 10 > some.count * 9)
    }
}
