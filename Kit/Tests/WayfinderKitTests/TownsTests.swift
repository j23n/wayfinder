import Foundation
import Testing
@testable import WayfinderKit

/// The index of the world's towns that comes with the app, asked from Bologna.
@Suite struct TownsTests {
    let towns: Towns
    let bologna: Pack

    init() throws {
        towns = try #require(Towns.world)
        bologna = try Packs.bologna.get()
    }

    /// What the app shows: the map's own places and the towns.
    private func ask(_ text: String) -> [Hit] {
        let origin = bologna.info.start.coordinate
        return towns.add(to: bologna.places.search(text, from: origin), asked: text, reading: bologna.places.read(text), from: origin, outside: [bologna.info])
    }

    @Test(arguments: [("Firenze", "Firenze", "Tuscany, Italy"), ("florence", "Firenze", "Tuscany, Italy"), ("münchen", "München", "Bavaria, Germany"), ("Gießen", "Gießen", "Hesse, Germany"), ("giessen", "Gießen", "Hesse, Germany"), ("Munich", "München", "Bavaria, Germany"),
                      ("new york", "New York", "United States"), ("東京", "Tokyo", "Japan"), ("Tokio", "Tokyo", "Japan")])
    func findsTownsFarAway(_ text: String, _ name: String, _ area: String) throws {
        let first = try #require(ask(text).first).place
        #expect(first.name == name && first.kind.group == "place" && first.city.hasSuffix(area))
    }

    @Test(arguments: [("Milan, Italy", "Milano", "Lombardy, Italy"), ("milan italy", "Milano", "Lombardy, Italy"), ("Milan, It", "Milano", "Lombardy, Italy"), ("Milano, Italia", "Milano", "Lombardy, Italy"),
                      ("Milan, Lombardy", "Milano", "Lombardy, Italy"), ("München, Deutschland", "München", "Bavaria, Germany"), ("Paris, France", "Paris", "France"), ("Paris, Texas", "Paris", "Texas, United States"),
                      ("London, UK", "London", "United Kingdom"), ("New York, USA", "New York", "United States"), ("hotel in Milan, Italy", "Milano", "Lombardy, Italy")])
    func findsATownWithItsCountry(_ text: String, _ name: String, _ area: String) throws {
        let first = try #require(ask(text).first { $0.place.kind.group == "place" }).place
        #expect(first.name == name && first.city.hasSuffix(area), "\(first.name), \(first.city)")
    }

    @Test func aCountryDoesNotGetInTheWay() {
        // No town has this name in Italy, and San Marino is a town itself
        #expect(ask("Springfield, Italy").isEmpty && towns.search(["san", "marino"], from: nil).first?.hit.place.name.contains("San Marino") == true)
        // The map's own town stays first
        #expect(ask("Bologna, Italy").first?.place.name == "Bologna")
    }

    @Test func aTownsOtherNameCanBeTheStartOfItsOwn() throws {
        // A garage in Aosta
        let origin = Coordinate(lat: 45.737, lon: 7.32)
        let garage = Hit(place: Place(id: "n1", name: "Carrozzeria Milano", kind: "car_repair", coordinate: origin), distance: 0, why: "")
        let first = try #require(towns.add(to: [garage], asked: "Milan", reading: PlaceIndex.read("Milan"), from: origin, outside: []).first)
        #expect(first.place.name == "Milano" && first.why == "Also called Milan")
    }

    @Test func knowsATownWithTwoNames() {
        #expect(Words.isTown("Bolzano - Bozen", called: "bozen") && Words.isTown("Aosta / Aoste", called: "aosta") && Words.isTown("Biel/Bienne", called: "biel bienne"))
        #expect(!Words.isTown("Bolzano Vicentino", called: "bolzano") && !Words.isTown("Aix-en-Provence", called: "provence"))
        for (text, name) in [("aosta", "Aosta / Aoste"), ("bozen", "Bolzano - Bozen")] {
            #expect(towns.search([text], from: bologna.info.start.coordinate).first.map { $0.isExact && $0.hit.place.name == name } == true)
        }
    }

    @Test func showsALargeTownWhileItsNameIsTyped() {
        let hits = ask("San Franc")
        #expect((hits.first?.distance ?? .infinity) < 50_000 && hits.prefix(4).contains { $0.place.name == "San Francisco" && $0.place.city == "California, United States" })
        // It is also the start of an Italian name for Saint Petersburg
        #expect(ask("San Pietro").first?.place.name == "San Pietro")
    }

    @Test func worksWithoutAnyMap() {
        let find = { (text: String) in towns.add(to: [], asked: text, reading: PlaceIndex.read(text), from: nil, outside: []).map(\.place.name) }
        #expect(find("florence").first == "Firenze" && find("Paris").first == "Paris" && find("restaurant in Florence").first == "Firenze")
        #expect(find("Bologna").first == "Bologna" && find("restaurants").isEmpty && !find("flor").isEmpty)
    }

    @Test func saysWhichNameItFound() {
        #expect(ask("florence").first?.why == "Also called Florence")
        #expect(ask("Firenze").first?.why == "")
    }

    @Test func leavesTheMapsOwnTownsToTheMap() {
        let hits = ask("Bologna")
        #expect(hits.first?.place.kindID == "place:city" && hits.first?.why == "")
        #expect(hits.filter { $0.place.name == "Bologna" && $0.place.kindID == "place:city" }.count == 1)
    }

    @Test func findsTheMapsOwnTownByItsOtherNames() throws {
        // A map of an area around Rome, of which the search finds only a hotel
        let origin = Coordinate(lat: 41.89, lon: 12.48)
        var map = try Packs.bologna.get().info
        map.bbox = [12.3, 41.7, 12.7, 42.1]
        let hotel = Hit(place: Place(id: "n1", name: "Hyatt Regency Rome Central", kind: "hotel", coordinate: origin), distance: 0, why: "")
        for found in [[hotel], []] {
            let hits = towns.add(to: found, asked: "Rome", reading: PlaceIndex.read("Rome"), from: origin, outside: [map])
            #expect(hits.first?.place.name == "Roma" && hits.first?.why == "Also called Rome")
            #expect(hits.contains { $0.place.name == "Rome" } && Set(hits.map(\.id)).count == hits.count)
        }
    }

    @Test func aKindIsNoTown() {
        for text in ["bar", "café", "pharmacy"] { #expect(ask(text).prefix(20).allSatisfy { !$0.place.kindID.hasPrefix("place:") }, "\(text)") }
    }

    @Test func aStreetStaysBeforeSmallTowns() {
        #expect(ask("via zamboni 33").first?.place.title == "Via Zamboni 33")
        #expect(ask("Giardini Margherita").first?.place.name == "Giardini Margherita")
    }

    @Test func findsTheTownThatAKindIsLookedForIn() {
        #expect(ask("restaurant in Florence").first?.place.name == "Firenze")
    }

    @Test func keepsOpenStreetMapsObject() {
        // The same as in a map of Florence, so that a saved town stays saved
        #expect(ask("Firenze").first?.place.id == "n61753360")
    }

    @Test func givesNothingForNonsense() {
        #expect(ask("xqzzy").isEmpty && ask("\"*").isEmpty && towns.search([], from: bologna.info.start.coordinate).isEmpty)
    }
}
