import CoreLocation
import CryptoKit
import Foundation
import ImageIO
import Synchronization
import Testing
import UIKit
import UniformTypeIdentifiers
import WayfinderKit
@testable import Wayfinder

// One after the other, because the drawn map's tiles come from the maps of the last model
@MainActor @Suite(.serialized) struct AppTests {
    private func model(hasMaps: Bool = true) throws -> AppModel {
        let name = "test-" + UUID().uuidString, support = URL.temporaryDirectory.appending(path: name)
        if hasMaps { try TestMaps.put(in: support) }
        return AppModel(support: support, defaults: try #require(UserDefaults(suiteName: name)), location: LocationService(isLive: false))
    }

    private func wait(_ seconds: Double = 20, until done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            try #require(Date() < end, "took too long")
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test func startsWithoutAMap() async throws {
        let m = try model(hasMaps: false)
        #expect(m.library.packs.isEmpty && m.area == nil && m.size == .middle)
        // The world's towns are there, but no directions
        m.query = "Florence"
        try await wait { !m.isSearching && !m.hits.isEmpty }
        let florence = try #require(m.hits.first).place
        #expect(florence.name == "Firenze" && !m.hasMap(at: florence.coordinate))
        m.openResult(florence)
        #expect(m.screen == .place(florence))
        m.goHome()
        #expect(m.size == .middle)
    }

    @Test func measuresFromThePerson() throws {
        let m = try model()
        m.settings.miles = false
        let cafe = Place.point(m.center.moved(420, bearing: 90), name: "Café")
        // Where the person is isn't known, and the middle of the map isn't where they are
        #expect(m.away(cafe) == nil)
        // Outside the map, it's still the way from the person
        stand(m, at: m.center.moved(600_000, bearing: 270))
        #expect(m.away(cafe) == "600 km" && m.here == nil)
    }

    /// The list says how long the walk takes, not the way as the crow flies.
    @Test(arguments: ["bologna", "gordes"])
    func aWalkTakesAsLongAsInDirections(_ id: String) async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack(id)))
        stand(m, at: m.center)
        for bearing in [20.0, 110, 200, 290] {
            let place = Place.point(m.center.moved(1000, bearing: bearing), name: "There")
            m.findWalks(to: [place])
            try await wait { m.away(place) != nil }
            m.directions(to: place)
            try await wait { m.ways[.walk] != nil && m.ways[.walk] != .looking }
            guard case .found(let trips)? = m.ways[.walk], let trip = trips.first else { continue }
            let shown = try #require(m.away(place))
            guard trip.seconds <= 44 * 60 else { continue }
            let minutes = try #require(shown.split(separator: " ").first.flatMap { Int($0) })
            #expect(shown.hasSuffix("min walk") && abs(Double(minutes) - trip.seconds / 60) <= 1.5, "\(shown), \(trip.seconds / 60) min in directions")
        }
    }

    @Test func findsAKindInATownWithoutSayingIn() async throws {
        let m = try model()
        for id in ["bologna", "gordes"] {
            m.query = ""
            m.look(at: try #require(m.library.pack(id)))
            m.query = "Cafè gordes"
            try await wait { !m.isSearching && !m.hits.isEmpty }
            #expect(m.hits.first?.place.name == "Cercle Républicain" && m.hits.count > 5)
        }
    }

    @Test func findsWhatIsNearby() async throws {
        let m = try model(), bologna = try #require(m.library.pack("bologna")).info, gordes = try #require(m.library.pack("gordes"))
        func isNear(_ c: Coordinate, _ meters: Double) -> Bool { !m.isSearching && !m.hits.isEmpty && m.hits.prefix(5).allSatisfy { $0.place.coordinate.distance(to: c) < meters } }
        m.look(at: gordes)
        m.query = "café"
        try await wait { isNear(gordes.info.start.coordinate, 30_000) }
        // The first position arrives while the person is already searching
        stand(m, at: bologna.start.coordinate)
        try await wait { isNear(bologna.start.coordinate, 2000) }
        #expect(m.area?.id == "bologna")
        // They look at Avignon, at the edge of the other map
        m.query = ""
        let avignon = Coordinate(lat: 43.9493, lon: 4.8055)
        m.mapMoved(to: avignon)
        m.query = "café"
        try await wait { isNear(avignon, 2000) }
    }

    @Test func showsEveryonesReviews() async throws {
        let support = URL.temporaryDirectory.appending(path: "test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let list = #"""
        {"reviews": [{"id": "at://did:plc:a/app.cartes.comment/1", "handle": "a.example", "place": "n1", "text": "Quiet", "date": "2026-01-01T00:00:00Z"}],
         "mangrove": [{"id": "abcdefghijkl", "at": [1, 1], "name": "Café", "within": 30, "stars": 4, "date": "2026-02-01T00:00:00Z"}]}
        """#
        try Data(list.utf8).write(to: support.appending(path: "reviews.json.gz"))
        let community = Community(file: support.appending(path: "community.json"))
        let cafe = Place(id: "n1", name: "Café", kind: "cafe", coordinate: Coordinate(lat: 1, lon: 1))
        await community.readList()
        #expect(community.reviews(of: cafe).map(\.text) == ["", "Quiet"])
        #expect(community.reviews(of: cafe).first?.stars == 4)
        #expect(community.reviews(of: .point(cafe.coordinate, name: "Café")).isEmpty)
    }

    @Test func showsANewPlaceRightAway() async throws {
        let m = try model(), bakery = try #require(PlaceType.common.first { $0.id == "shop/bakery" })
        let new = NewPlace(bakery, at: m.center, values: ["name": "Forno Nuovo"])
        // Nobody is signed in, so it waits
        #expect(await m.community.add(new) == .waiting)
        #expect(m.marks.contains { $0.place.id == new.place.id && $0.icon == "poi-bakery" && !$0.isPin })
        m.query = "forno nuovo"
        try await wait { !m.isSearching && !m.hits.isEmpty }
        #expect(m.hits.contains { $0.id == new.place.id })
        #expect(m.community.withdraw(new) && m.community.additions.isEmpty && !m.community.withdraw(new))
    }

    @Test func addsAPlaceStepByStep() async throws {
        let m = try model(), start = m.center, bakery = try #require(PlaceType.common.first { $0.id == "shop/bakery" }), bench = try #require(PlaceType.common.first { $0.id == "amenity/bench" })
        m.query = "Forno Nuovo"
        try await wait { !m.isSearching }
        m.addPlace(at: start, name: m.missingName)
        #expect(m.screen == .addPin && m.size == .button && m.draft?.values == ["name": "Forno Nuovo"])
        let there = start.moved(40, bearing: 90)
        m.mapMoved(to: there)
        m.pinPlaced()
        #expect(m.screen == .addType && m.draft?.at == there)
        m.choose(bench)
        #expect(m.screen == .addPlace && m.size == .large)
        // Changing something comes back to the same form
        m.changeType()
        m.choose(bakery)
        m.placePin()
        m.mapMoved(to: start)
        m.pinPlaced()
        #expect(m.screen == .addPlace && m.draft?.at == start && m.draft?.type == bakery && m.draft?.values["name"] == "Forno Nuovo")
        #expect(await m.sendDraft() == nil)
        let new = try #require(m.community.additions.first)
        #expect(m.screen == .place(new.place) && m.draft == nil && !new.place.street.isEmpty)
        m.withdraw(new)
        #expect(m.screen == .home && m.community.additions.isEmpty)
        // A search for a kind isn't a name
        m.query = "Bakeries"
        #expect(m.missingName.isEmpty)
        m.query = ""
        m.addPlace(at: start, name: m.missingName)
        #expect(m.draft?.values.isEmpty == true)
        m.back()
        #expect(m.screen == .home)
        // From a dropped pin, whose page the new place's takes over
        m.dropPin(at: start)
        m.addPlace(at: start)
        m.pinPlaced()
        m.choose(bench)
        _ = await m.sendDraft()
        #expect(m.screen.place?.kindID == "bench")
        m.back()
        #expect(m.screen == .home)
    }

    @Test func addsAPlaceToOpenStreetMap() async throws {
        let support = URL.temporaryDirectory.appending(path: "test-" + UUID().uuidString), configuration = URLSessionConfiguration.ephemeral, secrets = MemorySecrets()
        configuration.protocolClasses = [FakeOpenStreetMap.self]
        _ = secrets.write(OpenStreetMap.Session(user: "me", token: "t"), "openstreetmap")
        let osm = OpenStreetMap(keychain: secrets, web: URLSession(configuration: configuration), version: "1")
        let community = Community(file: support.appending(path: "community.json"), mangrove: MangroveAccount(keychain: MemorySecrets()), osm: osm)
        try await wait { community.mapper == "me" }
        let type = try #require(PlaceType.common.first { $0.id == "amenity/cafe" }), at = Coordinate(lat: 44.5, lon: 11.3)
        FakeOpenStreetMap.state.withLock { $0 = .init() }

        guard case .sent(let new) = await community.add(NewPlace(type, at: at, values: ["name": "Uno"])) else { Issue.record("not sent"); return }
        #expect(new.place.id == "n42" && community.additions == [new] && community.addition(of: .point(at)) == new)
        #expect(FakeOpenStreetMap.state.withLock { $0.calls } == ["GET /api/0.6/map.json", "PUT /api/0.6/changeset/create", "POST /api/0.6/nodes", "PUT /api/0.6/changeset/7/close"])

        // The connection ended before the answer came. The next try finds the place, and doesn't add another
        FakeOpenStreetMap.state.withLock { $0 = .init(elements: #"{"type":"node","id":43,"user":"me","lat":44.5,"lon":11.3,"tags":{"amenity":"cafe","name":"Due"}}"#) }
        guard case .sent(let again) = await community.add(NewPlace(type, at: at, values: ["name": "Due"])) else { Issue.record("not sent"); return }
        #expect(again.place.id == "n43" && FakeOpenStreetMap.state.withLock { $0.calls } == ["GET /api/0.6/map.json"])

        // Someone else was faster
        FakeOpenStreetMap.state.withLock { $0 = .init(elements: #"{"type":"node","id":44,"user":"you","lat":44.5,"lon":11.3,"tags":{"amenity":"cafe","name":"Tre"}}"#) }
        guard case .refused = await community.add(NewPlace(type, at: at, values: ["name": "Tre"])) else { Issue.record("not refused"); return }
        #expect(community.rejected.isEmpty && community.additions.count == 2)

        // Without a connection it waits, and goes out later
        FakeOpenStreetMap.state.withLock { $0 = .init(isOffline: true) }
        #expect(await community.add(NewPlace(type, at: at, values: ["name": "Quattro"])) == .waiting)
        FakeOpenStreetMap.state.withLock { $0 = .init() }
        await community.send()
        #expect(community.additions.count == 3 && community.additions.allSatisfy(\.isSent))

        // One that's added while another is on its way goes out too, and doesn't only wait
        async let five = community.add(NewPlace(type, at: at, values: ["name": "Cinque"])), six = community.add(NewPlace(type, at: at, values: ["name": "Sei"]))
        for added in await [five, six] { guard case .sent = added else { Issue.record("not sent"); return } }
    }

    @Test func picturesDontSayWhereTheyWereTaken() async throws {
        let size = CGSize(width: 2400, height: 1200), format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let drawn = UIGraphicsImageRenderer(size: size, format: format).image { UIColor.red.setFill(); $0.fill(CGRect(origin: .zero, size: size)) }
        let photo = NSMutableData(), file = try #require(CGImageDestinationCreateWithData(photo, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(file, try #require(drawn.cgImage), [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 44.5, kCGImagePropertyGPSLatitudeRef: "N"]] as CFDictionary)
        #expect(CGImageDestinationFinalize(file))
        func properties(_ data: Data) throws -> [CFString: Any] {
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        }
        #expect(try properties(photo as Data)[kCGImagePropertyGPSDictionary] != nil)
        let small = try properties(try #require(await Pictures.reduced(photo as Data)))
        #expect(small[kCGImagePropertyGPSDictionary] == nil && small[kCGImagePropertyPixelWidth] as? Int == 1000 && small[kCGImagePropertyPixelHeight] as? Int == 500)
    }

    @Test func aPictureFromTheCameraIsUpright() async throws {
        let size = CGSize(width: 2400, height: 1200), format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let drawn = try #require(UIGraphicsImageRenderer(size: size, format: format).image { UIColor.red.setFill(); $0.fill(CGRect(origin: .zero, size: size)) }.cgImage)
        // The camera's pixels lie on their side when the iPhone is held upright
        let data = try #require(await Pictures.reduced(UIImage(cgImage: drawn, scale: 1, orientation: .right)))
        let small = try #require(UIImage(data: data))
        #expect(small.size == CGSize(width: 500, height: 1000) && small.imageOrientation == .up)
    }

    @Test func findsReviewsInOtherLanguages() {
        let italian = "Ottimo caffè e personale molto gentile, ci torneremo sicuramente."
        #expect(Language.foreign(italian, preferred: ["en-US"]) == "it")
        #expect(Language.foreign("Sehr schöner Ort, aber am Wochenende ist es zu voll.", preferred: ["en-US", "it-CH"]) == "de")
        // The person reads it, also when it isn't their first language
        #expect(Language.foreign(italian, preferred: ["de-CH", "it-CH"]) == nil)
        #expect(Language.foreign("Great coffee and very friendly staff.", preferred: ["en-GB"]) == nil)
        #expect(Language.foreign("咖啡很好喝，服务也很周到。", preferred: ["en-US"]) == "zh-Hans")
        #expect(Language.foreign("咖啡很好喝，服务也很周到。", preferred: ["zh-Hans-CN"]) == nil)
        #expect(Language.foreign("👍👍 10/10", preferred: ["en-US"]) == nil)
    }

    @Test func postsToMangroveAndDeletes() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeMangrove.self]
        let account = MangroveAccount(keychain: MemorySecrets(), web: URLSession(configuration: configuration))
        #expect(await account.create(name: "Jo"))
        let cafe = Place(id: "n1", name: "Café", kind: "cafe", coordinate: Coordinate(lat: 1, lon: 1)), picture = Data("a picture".utf8)
        let posted = try await account.post(Review(source: .mangrove, handle: "", place: cafe, stars: 5, text: "Quiet"), pictures: [picture])
        try await account.delete(posted)
        #expect(posted.handle == "Jo" && posted.pictures == [Mangrove.picture(Data(SHA256.hash(data: picture)).base64URL)])

        let tokens = FakeMangrove.tokens.withLock { $0 }
        #expect(tokens.count == 2 && tokens[0].hasSuffix("." + posted.id))
        let copy = try #require(await account.copy), key = try #require(Mangrove.Key(copy))
        let own = try P256.Signing.PublicKey(rawRepresentation: key.x + key.y)
        for token in tokens {
            let end = try #require(token.lastIndex(of: ".")), signature = try #require(Data(base64URL: String(token[token.index(after: end)...])))
            #expect(own.isValidSignature(try P256.Signing.ECDSASignature(rawRepresentation: signature), for: Data(token[..<end].utf8)))
        }

        // The copy opens the same account somewhere else
        await account.signOut()
        #expect(await account.session == nil)
        try await account.use(copy)
        #expect(await account.copy == copy)
        await account.signOut()
    }

    @Test func opensMaps() throws {
        let m = try model()
        #expect(Set(m.library.packs.map(\.id)) == ["gordes", "bologna"] && m.size == .bar)
        #expect(m.library.problems.isEmpty && m.library.packs.allSatisfy { $0.timetable != nil })
        for pack in m.library.packs { try m.library.delete(pack) }
        #expect(m.area == nil && m.size == .middle)
        #expect(FileManager.default.fileExists(atPath: TestMaps.folder.appending(path: "gordes/manifest.json").path))
    }

    @Test func theMapFindsItsFiles() async throws {
        _ = try model()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PackProtocol.self]
        let session = URLSession(configuration: configuration)
        for path in ["tiles/14/8708/5926.mvt", "glyphs/Noto%20Sans%20Regular/0-255.pbf", "world.json", "world-names.json", "world/5/16/11.mvt"] {
            let url = try #require(URL(string: "http://wayfinder.map/" + path))
            let (data, response) = try await session.data(from: url)
            #expect((response as? HTTPURLResponse)?.statusCode == 200 && data.count > 1000, "\(path)")
        }
    }

    /// A detailed map has its own names, so the world's are marked there.
    @Test func theWorldKnowsWhichNamesAreInMaps() async throws {
        _ = try model()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PackProtocol.self]
        let (data, _) = try await URLSession(configuration: configuration).data(from: #require(URL(string: "http://wayfinder.map/world-names.json")))
        let all = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]), names = try #require(all["features"] as? [[String: Any]]).compactMap { $0["properties"] as? [String: Any] }
        let isInside = { (town: String) in names.filter { $0["name"] as? String == town }.map { $0["inside"] as? Bool ?? false } }
        #expect(isInside("Bologna") == [true] && isInside("Madrid") == [false])
    }

    @Test(arguments: ["bologna", "gordes"])
    func findsWaysOffline(_ id: String) async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack(id)))
        let to = m.center.moved(1500, bearing: 100)
        stand(m, at: m.center)
        m.directions(to: .point(to, name: "There"))
        try await wait { TravelMode.allCases.allSatisfy { m.ways[$0] != nil && m.ways[$0] != .looking } }
        for mode in [TravelMode.walk, .bike, .car] {
            guard case .found(let trips)? = m.ways[mode], let trip = trips.first else { Issue.record("no way for \(mode)"); continue }
            #expect(trip.meters > 1400 && trip.meters < 9000 && trip.steps.count > 1)
            guard mode == .bike else { continue }
            // What a bike's way is like only matters while planning
            #expect(!trip.ways.isEmpty && MapLine.lines(of: trip, from: 0, isPlanning: true).map(\.color) == trip.ways.map { Theme.wayHex($0.value) })
            #expect(MapLine.lines(of: trip, from: 0, isPlanning: false).map(\.color) == [Theme.accentHex])
        }
    }

    /// Closing the directions ends their searches, and going back to them from another page doesn't.
    @Test func stopsLookingOnceDirectionsClose() async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack("bologna")))
        let there = place(m, "There", 1500, 100)
        // Nothing starts later either, when the location arrives
        m.directions(to: there)
        #expect(m.ways[.walk] == .noLocation)
        m.back()
        stand(m, at: m.center)
        #expect(m.ways.isEmpty)
        for close in [{ m.back() }, { m.goHome() }] {
            m.directions(to: there)
            #expect(TravelMode.allCases.allSatisfy { m.ways[$0] == .looking })
            close()
            #expect(m.screen == .home && m.ways.isEmpty)
        }
        m.directions(to: there)
        m.choose(.newStop)
        m.back()
        #expect(m.screen == .directions)
        try await wait { TravelMode.allCases.allSatisfy { m.ways[$0] != nil && m.ways[$0] != .looking } }
    }

    /// The timetable's journeys, with walks from the directions engine: the main square to the airport's terminal by
    /// bus and people mover, and the central station to Pianoro by train.
    @Test(arguments: [(44.49381, 11.34293, 44.52953, 11.29338, "tram"), (44.5059, 11.3431, 44.3806, 11.3407, "train")])
    func findsJourneysOffline(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ mode: String) async throws {
        let pack = try #require(try model().library.pack("bologna")), leaving = Date(timeIntervalSince1970: 1_799_827_200)  // January 13, 2027, 9:00
        var q = DirectionsEngine.Question(from: Coordinate(lat: a, lon: b), to: Coordinate(lat: c, lon: d), name: "There", mode: .transit)
        q.leaving = leaving
        let trips = try await DirectionsEngine().trips(q, in: [pack])
        #expect(trips.count >= 3 && trips.contains { $0.rides.contains { $0.value.mode == mode } })
        for t in trips {
            let leave = try #require(t.leave), arrive = try #require(t.arrive)
            #expect(leave >= leaving.addingTimeInterval(-60) && arrive > leave)
        }
    }

    @Test func findsTownsWithoutAMap() async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack("bologna")))
        m.query = "Florence"
        try await wait { !m.isSearching && !m.hits.isEmpty }
        let florence = try #require(m.hits.first).place
        #expect(florence.name == "Firenze" && florence.address == "Tuscany, Italy" && !m.hasMap(at: florence.coordinate))
        m.openResult(florence)
        #expect(m.screen == .place(florence) && m.area?.id == "bologna")
        m.toggleSaved(florence)
        #expect(m.store.saved.list(of: florence.id) != nil)
        // One of the maps has its own Gordes
        m.goHome()
        m.query = "Gordes"
        try await wait { !m.isSearching && m.hits.first?.place.name == "Gordes" }
        #expect(m.hits.first.map { m.hasMap(at: $0.place.coordinate) } == true)
    }

    /// The way starts where the person is, never at some place in the middle of the map.
    @Test func startsWhereThePersonIs() async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack("bologna")))
        m.directions(to: place(m, "There", 1200, 100))
        #expect(m.ends.first == .here && TravelMode.allCases.allSatisfy { m.ways[$0] == .noLocation } && m.trip == nil)
        // In Berlin, far from this map
        m.location.received(CLLocation(latitude: 52.5, longitude: 13.4))
        #expect(m.here == nil && m.ways[.walk] == .noLocation)
        let c = m.center.moved(400, bearing: 200)
        stand(m, at: c)
        try await wait { m.trip != nil }
        #expect(try #require(m.trip?.path.points.first).distance(to: c) < 100 && m.startsHere)
    }

    @Test func findsWhatThePersonNamed() async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack("bologna")))
        let p = place(m, "Bar Uno", 300, 100)
        m.toggleSaved(p)
        m.store.saved.rename(p.id, to: "Writing spot")
        m.query = "writing"
        try await wait { !m.isSearching && m.hits.first?.place.id == p.id }
        #expect(m.title(of: p) == "Writing spot" && m.hits.filter { $0.place.id == p.id }.count == 1)
        // One across the world doesn't push away what is near, unless that's its whole name
        let far = Place.point(Coordinate(lat: 35.68, lon: 139.76), name: "Far")
        m.toggleSaved(far)
        m.store.saved.rename(far.id, to: "Pizza in Tokyo")
        m.query = "pizza"
        try await wait { !m.isSearching && m.hits.last?.place.id == far.id }
        #expect(m.hits.count > 1)
        m.query = "pizza in tokyo"
        try await wait { !m.isSearching && m.hits.first?.place.id == far.id }
    }

    @Test func aHiddenListHasNoPins() throws {
        let m = try model()
        let one = place(m, "One", 300, 100), two = place(m, "Two", 600, 100), first = Saved.first
        m.toggleSaved(one)
        m.toggleSaved(two)
        let coffee = try #require(m.addList(named: "Coffee", color: .teal))
        m.move([two.id], to: coffee)
        #expect(Set(m.marks.map(\.icon)) == ["saved-magenta", "saved-teal"])
        m.settings.shownLists.show(first, false, of: m.store.saved.lists)
        #expect(m.marks.map(\.name) == ["Two"])
        // An open list shows its places all the same
        m.open(first)
        #expect(m.marks.map(\.name) == ["One"])
        m.back()
        #expect(m.screen == .home && m.size == .large)
        m.open(coffee)
        m.edit(coffee)
        m.delete(coffee, movingPlacesTo: first)
        #expect(m.screen == .home && m.marks.isEmpty && m.store.saved.places(in: first).count == 2)
        #expect(m.notice?.text == "Everything in it is now in Want to go, which is hidden on the map")
        m.unsave([one.id, two.id])
        #expect(m.store.saved.all.isEmpty)
        m.noticeTapped()
        #expect(m.store.saved.all.count == 2)
    }

    private func stand(_ m: AppModel, at c: Coordinate) { m.location.received(CLLocation(latitude: c.lat, longitude: c.lon)) }

    @Test func leadsToTheEnd() async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack("bologna")))
        m.settings.mode = .bike
        m.directions(to: .point(m.center.moved(300, bearing: 100), name: "There"))
        m.set(.from, to: .place(.point(m.center, name: "Here")))
        try await wait { m.trip != nil }
        #expect(!m.startsHere)
        m.startGuiding()
        #expect(m.isPreview && m.guide != nil && m.follows)
        for _ in 0 ..< 40 { m.skipStep() }
        #expect(m.guide?.progress.hasArrived == true)
        m.goHome()
        #expect(m.guide == nil && m.screen == .home)
    }

    private func place(_ m: AppModel, _ name: String, _ meters: Double, _ bearing: Double) -> Place { .point(m.center.moved(meters, bearing: bearing), name: name) }

    @Test func goesThroughStops() async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack("bologna")))
        m.settings.mode = .walk
        let a = place(m, "A", 500, 100), b = place(m, "B", 900, 80), end = place(m, "End", 1300, 100)
        stand(m, at: m.center)
        m.directions(to: end)
        m.set(.newStop, to: .place(b))
        m.set(.newStop, to: .place(a))
        #expect(m.ends == [.here, .place(b), .place(a), .place(end)] && m.screen == .directions)
        m.moveEnd(from: 2, to: 1)
        #expect(m.ends == [.here, .place(a), .place(b), .place(end)])
        try await wait { TravelMode.allCases.allSatisfy { m.ways[$0] != nil && m.ways[$0] != .looking } }
        for mode in [TravelMode.walk, .bike, .car] {
            guard case .found(let trips)? = m.ways[mode], let trip = trips.first else { Issue.record("no way for \(mode)"); continue }
            #expect(trip.stops.map(\.step.text) == ["A", "B"] && trip.stops.map(\.number) == [1, 2])
        }
        m.startGuiding()
        for n in 1 ... 2 {
            for _ in 0 ..< 60 where m.guide?.progress.stop == nil { m.skipStep() }
            #expect(m.guide?.progress.stop == n)
            m.goOn()
            #expect(m.guide?.progress.stop == nil)
        }
        for _ in 0 ..< 60 { m.skipStep() }
        #expect(m.guide?.progress.hasArrived == true)
        m.endGuiding()
        m.removeEnd(at: 1)
        #expect(m.ends == [.here, .place(b), .place(end)])
    }

    @Test func ridesThroughAStop() async throws {
        let pack = try #require(try model().library.pack("bologna")), leaving = Date(timeIntervalSince1970: 1_799_827_200)  // January 13, 2027, 9:00
        var q = DirectionsEngine.Question(from: Coordinate(lat: 44.49381, lon: 11.34293), to: Coordinate(lat: 44.52953, lon: 11.29338), name: "Airport", mode: .transit)
        q.stops = [DirectionsEngine.Stop(coordinate: Coordinate(lat: 44.5059, lon: 11.3431), name: "Station")]
        q.leaving = leaving
        let trip = try #require(try await DirectionsEngine().trips(q, in: [pack]).first)
        #expect(trip.stops.map(\.step.text) == ["Station"] && trip.rides.contains { $0.value.mode == "tram" })
        #expect(try #require(trip.arrive) > leaving.addingTimeInterval(600))
    }

    @Test func leavesWhenThePersonWantsTo() async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack("bologna")))
        m.settings.mode = .transit
        stand(m, at: Coordinate(lat: 44.49381, lon: 11.34293))
        let airport = Place.point(Coordinate(lat: 44.52953, lon: 11.29338), name: "Airport")
        m.directions(to: airport)
        try await wait { m.trip != nil && m.ways[.walk] != .looking }
        let first = try #require(m.trip?.leave)
        #expect(m.leaving == nil && first > Date().addingTimeInterval(-60))
        // In two days, at the same time
        let later = Date().addingTimeInterval(2 * 86400)
        m.leave(at: later)
        #expect(m.trip == nil && m.ways[.walk] != .looking)
        try await wait { m.trip != nil }
        guard case .found(let trips)? = m.ways[.transit] else { Issue.record("no way"); return }
        #expect(trips.allSatisfy { ($0.leave ?? .distantPast) >= later.addingTimeInterval(-60) })
        // Another end keeps the time, and new directions start from now
        m.swapEnds()
        try await wait { m.trip != nil }
        #expect(try #require(m.trip?.leave) >= later.addingTimeInterval(-60))
        m.leave(at: nil)
        try await wait { m.trip != nil }
        #expect(try #require(m.trip?.leave) < later)
        m.leave(at: later)
        m.back()
        m.directions(to: airport)
        #expect(m.leaving == nil)
    }

    /// A trip by public transport has a page of its own, and the directions end there.
    @Test func followsATripByItsTimetable() async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack("bologna")))
        m.settings.mode = .transit
        m.directions(to: .point(Coordinate(lat: 44.52953, lon: 11.29338), name: "Airport"))
        m.set(.from, to: .place(.point(Coordinate(lat: 44.49381, lon: 11.34293), name: "Square")))
        m.leave(at: Date().addingTimeInterval(86400))
        try await wait { m.trip != nil }
        guard case .found(let trips)? = m.ways[.transit], let last = trips.indices.last else { Issue.record("no way"); return }
        #expect(trips.allSatisfy { !$0.parts.isEmpty && $0.parts.first?.start == $0.leave })
        m.open(departure: last)
        #expect(m.screen == .trip && m.trip == trips[last])
        m.startGuiding()
        #expect(m.isPreview && m.clock == trips[last].leave)
        // Nobody is late yet
        let arrival = try #require(m.guide?.arrival(at: m.clock)), planned = try #require(trips[last].arrive)
        #expect(abs(arrival.timeIntervalSince(planned)) < 60)
        var waits = 0
        for _ in 0 ..< 60 where m.guide?.progress.hasArrived == false {
            if case .wait(let ride)? = m.guide?.moment(at: m.clock) {
                waits += 1
                #expect(m.clock <= ride.start && ride.start.timeIntervalSince(m.clock) <= 120)
            }
            m.skipStep()
        }
        #expect(m.guide?.progress.hasArrived == true && waits == trips[last].rides.count)
        m.endGuiding()
        #expect(m.screen == .trip && m.guide == nil && m.trip == trips[last])
        m.back()
        #expect(m.screen == .directions)
    }

    @Test func leadsFromOnePlaceToAnother() async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack("bologna")))
        let a = place(m, "A", 800, 100), b = place(m, "B", 900, 280)
        m.open(a)
        m.directions(from: a)
        #expect(m.screen == .choose(.to) && m.ends == [.place(a)])
        m.set(.to, to: .place(b))
        #expect(m.screen == .directions && m.ends == [.place(a), .place(b)])
        try await wait { m.trip != nil }
        m.swapEnds()
        #expect(m.ends == [.place(b), .place(a)])
        try await wait { m.trip != nil }
        #expect(try #require(m.trip?.path.points.first).distance(to: b.coordinate) < 100)
        m.choose(.from)
        m.pickOnMap(.from)
        #expect(m.pickedPlace != nil && m.size == .button)
        m.set(.from, to: .here)
        #expect(m.ends == [.here, .place(a)] && m.screen == .directions)
        m.back()
        #expect(m.screen == .place(a))
        #expect(m.settings.recents.places.map(\.name) == ["B", "A"])
    }

    /// The start, a stop and the end can be on any of the maps, whichever the person looks at.
    @Test func choosesPlacesOnEveryMap() async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack("bologna")))
        let near = place(m, "A", 800, 100), gordes = try #require(m.library.pack("gordes")).info
        m.directions(from: near)
        m.spotQuery = "Cercle Républicain"
        try await wait { !m.isSearchingSpot && !m.spotHits.isEmpty }
        let far = try #require(m.spotHits.first).place
        #expect(far.name == "Cercle Républicain" && gordes.contains(far.coordinate))
        // What is near still comes first, and nothing is there twice
        m.spotQuery = "café"
        try await wait { !m.isSearchingSpot && m.spotHits.count > 5 }
        #expect(m.spotHits.prefix(5).allSatisfy { $0.place.coordinate.distance(to: m.center) < 3000 })
        #expect(Set(m.spotHits.map(\.id)).count == m.spotHits.count)
        // A place with a name of the person's own, on the other map
        m.store.saved.save(far)
        m.store.saved.rename(far.id, to: "Our bar")
        m.spotQuery = "our bar"
        try await wait { !m.isSearchingSpot && m.spotHits.first?.id == far.id }
        m.set(.to, to: .place(far))
        try await wait { m.ways[.car] == .failed(.outside) }
        // The last places of all maps are there to choose from
        m.choose(.from)
        #expect(!m.knownPlaces.contains { $0.id == far.id })
        m.set(.from, to: .place(.point(far.coordinate.moved(300, bearing: 90), name: "B")))
        try await wait { m.trip != nil }
        let end = try #require(m.trip?.path.points.last)
        #expect(m.area?.id == "bologna" && gordes.contains(end))
        m.choose(.to)
        #expect(m.knownPlaces.contains { $0.id == near.id })
        // A town without a map can be the end, but not a stop on the way
        m.spotQuery = "Florence"
        try await wait { !m.isSearchingSpot && m.spotHits.first?.place.name == "Firenze" }
        m.back()
        m.choose(.newStop)
        m.spotQuery = "Florence"
        try await wait { !m.isSearchingSpot }
        #expect(!m.spotHits.contains { $0.place.name == "Firenze" && !m.hasMap(at: $0.place.coordinate) })
    }

    /// Someone in Bologna who looks at Gordes still starts where they are.
    @Test func startsOnAnotherMapThanTheOneOnScreen() async throws {
        let m = try model(), bologna = try #require(m.library.pack("bologna")).info.start.coordinate
        stand(m, at: bologna)
        m.look(at: try #require(m.library.pack("gordes")))
        #expect(m.here == nil && m.located == bologna)
        m.directions(to: place(m, "There", 500, 100))
        #expect(m.place(of: .here)?.coordinate == bologna)
        try await wait { m.ways[.car] == .failed(.outside) }
        m.set(.to, to: .place(.point(bologna.moved(900, bearing: 100), name: "Near")))
        try await wait { m.trip != nil }
        #expect(try #require(m.trip?.path.points.first).distance(to: bologna) < 100 && m.startsHere)
    }

    /// The one that the person taps comes first, and the others still come.
    @Test func changesTheModeWhileItLooks() async throws {
        let m = try model(), bologna = try #require(m.library.pack("bologna")), c = bologna.info.start.coordinate
        m.look(at: bologna)
        m.settings.mode = .car
        stand(m, at: c)
        m.directions(to: .point(c.moved(1500, bearing: 120), name: "There"))
        #expect(TravelMode.allCases.allSatisfy { m.ways[$0] == .looking })
        m.choose(.bike)
        try await wait { m.ways[.bike] != .looking }
        #expect(m.trip?.mode == .bike)
        try await wait { TravelMode.allCases.allSatisfy { m.ways[$0] != .looking } }
        for mode in TravelMode.allCases where mode != .transit { guard case .found? = m.ways[mode] else { Issue.record("no way for \(mode)"); continue } }
    }

    /// The map on screen may be another one than those of the trip.
    @Test func namesTheTimetableThatEnded() throws {
        let m = try model(), bologna = try #require(m.library.pack("bologna")), last = try #require(bologna.timetable?.last)
        m.look(at: try #require(m.library.pack("gordes")))
        let there = Place.point(bologna.info.start.coordinate, name: "There")
        #expect(m.endedTimetable(at: [there], before: .distantFuture) == last)
        #expect(m.endedTimetable(at: [there], before: .distantPast) == nil && m.endedTimetable(at: [], before: .distantFuture) == nil)
    }

    @Test func remembersSearchesThatFoundSomething() async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack("bologna")))
        m.search(for: "quiet café")
        try await wait { !m.hits.isEmpty }
        m.openResult(try #require(m.hits.first).place)
        #expect(m.settings.recents.searches == ["quiet café"])
        m.goHome()
        #expect(m.size == .bar && m.query.isEmpty)
    }

    @Test func findsATownOnAnotherMap() async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack("bologna")))
        m.query = "Gordes"
        try await wait { !m.hits.isEmpty }
        m.openResult(try #require(m.hits.first).place)
        #expect(m.area?.id == "gordes")
    }

    @Test func theMapStaysAroundAPlace() throws {
        let m = try model()
        m.look(at: try #require(m.library.pack("bologna")))
        let cafe = Place.point(m.center, name: "Café"), before = m.camera
        m.tapped(cafe)
        #expect(m.screen == .place(cafe) && m.size == .small && m.camera == before)
        // Only its card says what it covers
        m.showed(card: 170)
        #expect(m.camera.kind == .uncover(cafe.coordinate))
        let shown = m.camera
        m.size = .middle
        m.review(cafe)
        m.back()
        #expect(m.screen == .place(cafe) && m.size == .middle)
        m.back()
        #expect(m.screen == .home && m.size == .bar && m.camera == shown)
        // Nor does it move once the person moved it
        m.tapped(cafe)
        m.mapMoved(to: cafe.coordinate)
        m.showed(card: 200)
        #expect(m.camera == shown)
        // From a list, it can be anywhere
        m.goHome()
        m.open(cafe)
        #expect(m.size == .small && m.camera.kind == .go(cafe.coordinate, zoom: nil))
    }

    @Test func movesAPlaceOnlyFromUnderItsCard() {
        let map = CGRect(x: 0, y: 0, width: 400, height: 800), free = CGRect(x: 0, y: 80, width: 400, height: 500)
        func shift(_ x: Double, _ y: Double) -> CGVector { MapView.Coordinator.shift(CGPoint(x: x, y: y), to: free, in: map) }
        #expect(shift(200, 300) == .zero && shift(5, 90) == .zero && shift(390, 200) == .zero)
        #expect(shift(200, 700) == CGVector(dx: 0, dy: -168))
        // From below the buttons
        #expect(shift(390, 500) == CGVector(dx: -62, dy: 0))
        #expect(shift(-900, 2000) == CGVector(dx: 1100, dy: -1670))
        // From under an iPad's panel, which is at the side
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800), beside = CGRect(x: 416, y: 44, width: 584, height: 732)
        #expect(MapView.Coordinator.shift(CGPoint(x: 200, y: 300), to: beside, in: screen) == CGVector(dx: 228, dy: 0))
        #expect(MapView.Coordinator.shift(CGPoint(x: 500, y: 300), to: beside, in: screen) == .zero)
    }

    @Test func readsAnArticleAndComesBackFromALink() throws {
        let m = try model()
        let tower = try #require(m.articles.place("Q16511590"))
        m.open(tower)
        m.read(tower)
        #expect(m.screen == .article(tower) && m.size == .large)
        m.reading[tower.id]?.part = 4
        m.openLinked("Q5875446")
        let other = try #require(m.screen.place)
        #expect(m.screen == .place(other) && other.name == "Garisenda" && m.cameFrom == tower)
        m.read(other)
        m.back()
        m.back()
        #expect(m.screen == .article(tower) && m.reading[tower.id]?.part == 4)
        m.back()
        #expect(m.screen == .place(tower) && m.cameFrom == nil)
        // No map on the device has it
        m.openLinked("Q0")
        #expect(m.screen == .place(tower))
    }

    @Test func everyLayerIsInTheStyleAndHasAPicture() throws {
        let url = try #require(Bundle.main.url(forResource: "style", withExtension: "json", subdirectory: "Style"))
        let style = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]), layers = try #require(style["layers"] as? [[String: Any]])
        let ids = layers.compactMap { $0["id"] as? String }
        for overlay in Overlay.allCases {
            #expect(ids.contains { $0.hasPrefix("overlay-\(overlay.rawValue)-") } && !overlay.detail.isEmpty)
            #expect(UIImage(named: "layer-" + overlay.rawValue) != nil)
        }
        #expect(UIImage(named: "layer-saved") != nil)
    }

    @Test func savesAndUndoes() throws {
        let m = try model()
        let p = Place(id: "n1", name: "Café", kind: "cafe", coordinate: m.center)
        m.toggleSaved(p)
        #expect(m.store.saved.list(of: "n1")?.name == "Want to go" && m.notice?.text == "Saved to Want to go")
        m.unsave([p.id])
        #expect(m.store.saved.all.isEmpty)
        m.noticeTapped()
        #expect(m.store.saved.all.count == 1)
    }

    @Test func opensLinksFromOtherApps() async throws {
        let m = try model(), bologna = try #require(m.library.pack("bologna")).info.start.coordinate, gordes = try #require(m.library.pack("gordes")).info.start.coordinate
        func open(_ text: String) throws {
            let url = try #require(URL(string: "geo-navigation:///" + text))
            m.open(try #require(MapLink(url)))
        }
        func at(_ c: Coordinate) -> String { "\(c.lat),\(c.lon)" }
        m.look(at: try #require(m.library.pack("bologna")))
        m.showsSettings = true
        try open("place?coordinate=" + at(gordes))
        #expect(m.screen.place?.coordinate == gordes && m.area?.id == "gordes" && !m.showsSettings)

        // Directions in another map than the one on screen, from somewhere else and with a stop
        let from = bologna.moved(900, bearing: 90), stop = bologna.moved(500, bearing: 0)
        try open("directions?source=\(at(from))&waypoint=\(at(stop))&destination=\(at(bologna))")
        #expect(m.screen == .directions && m.area?.id == "bologna" && m.notice == nil)
        #expect(m.ends.map { m.place(of: $0)?.coordinate } == [from, stop, bologna])
        m.choose(.walk)
        try await wait { m.trip != nil }

        // On the way, a link waits until the person wants it
        m.startGuiding()
        try open("place?coordinate=" + at(gordes))
        #expect(m.guide != nil && m.screen == .navigation && m.notice?.button == "Open")
        m.noticeTapped()
        #expect(m.guide == nil && m.screen.place?.coordinate == gordes)

        // Only the start's name: the way starts here, and the app says what's missing
        try open("directions?source=Somewhere&destination=" + at(bologna))
        try await wait { m.screen == .directions }
        #expect(m.ends.first == .here && m.ends.count == 2 && m.notice != nil)

        // No map there. The directions offer the ones to download, and without a start the place's page does
        let florence = Coordinate(lat: 43.7696, lon: 11.2558)
        try open("directions?source=\(at(from))&destination=" + at(florence))
        #expect(m.screen == .directions && m.unmapped.map(\.coordinate) == [florence])
        try open("directions?destination=" + at(florence))
        #expect(m.screen.place?.coordinate == florence)

        // An address that the map knows opens at once, and one that it doesn't is a search
        try open("place?address=Via%20Zamboni%2033,%2040126%20Bologna%20BO,%20Italy")
        try await wait { m.screen.place?.title == "Via Zamboni 33" }
        try open("directions?source=Piazza%20Giuseppe%20Verdi%201,%20Bologna&destination=Via%20Zamboni%2033%0A40126%20Bologna%0AItalia")
        try await wait { m.screen == .directions }
        #expect(m.ends.map { m.place(of: $0)?.title } == ["Piazza Giuseppe Verdi 1", "Via Zamboni 33"])
        try open("place?address=Via%20Roma%205,%2050123%20Firenze,%20Italy")
        try await wait { m.query.isEmpty == false && !m.isSearching && !m.hits.isEmpty }
        #expect(m.screen == .home && m.hits.map(\.place.name) == ["Firenze"])
    }

    /// Nothing ends where one downloaded map goes on in the next.
    @Test func drawsNoLineBetweenMaps() {
        func square(_ x: Double) -> [[Coordinate]] { [[(0, 0), (0, 1), (1, 1), (1, 0), (0, 0)].map { Coordinate(lat: $0.0, lon: x + $0.1) }] }
        let (one, next, far) = (square(0), square(1), square(5)), line = MapView.Coordinator.edges
        #expect(line([one]) == one && line([one, far]) == one + far)
        let both = line([one, next]).flatMap { zip($0, $0.dropFirst()).map { [$0, $1] } }
        #expect(both.count == 6 && !both.contains { $0.allSatisfy { $0.lon == 1 } })
    }

    // MARK: Trails

    /// A trail of 2 km to the north from the middle of the map, as a file.
    private func gpx(from c: Coordinate, named name: String = "To the hut") throws -> URL {
        let points = (0 ... 20).map { i in c.moved(Double(i) * 100, bearing: 0) }.map { "<trkpt lat=\"\($0.lat)\" lon=\"\($0.lon)\"/>" }.joined()
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + "/Inbox/hut.gpx")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("<gpx><trk><name>\(name)</name><trkseg>\(points)</trkseg></trk></gpx>".utf8).write(to: file)
        return file
    }

    @Test func aSharedFileBecomesASavedTrail() async throws {
        let m = try model(), file = try gpx(from: m.center)
        m.showsSettings = true
        await m.open(file: file)
        guard case .addTrails(let trails, "hut.gpx") = m.screen, let trail = trails.first else { Issue.record("\(m.screen)"); return }
        #expect(!m.showsSettings && trail.name == "To the hut" && m.lines.count == 1)
        // The system's copy is gone
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let added = m.addList(named: "Weekend", color: .teal), list = try #require(added)
        m.add([trail], to: list)
        #expect(m.screen == .trail(trail) && m.lines.first?.color == PinColor.teal.hex)
        #expect(m.store.saved.trails(in: list).map(\.title) == ["To the hut"])
        m.goHome()
        #expect(m.lines.count == 1 && m.marks.map(\.place.id) == [trail.id])
        // The same file again only shows it
        await m.open(file: try gpx(from: m.center))
        #expect(m.screen == .trail(trail) && m.store.saved.trails.count == 1)
        m.unsave([trail.id])
        #expect(m.store.saved.trails.isEmpty)
        m.noticeTapped()
        #expect(m.store.saved.trails.count == 1)
    }

    @Test func aFileWithoutATrailChangesNothing() async throws {
        let m = try model(), file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".gpx")
        try Data("<gpx></gpx>".utf8).write(to: file)
        await m.open(file: file)
        #expect(m.screen == .home && m.notice?.text == "There’s no trail in this file")
        // Somebody's own file isn't deleted
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func followsATrailAndLeadsBackToIt() async throws {
        let m = try model(), start = m.center
        await m.open(file: try gpx(from: start))
        let trail = try #require(m.screen.trails.first)
        m.add([trail], to: try #require(m.store.saved.lists.first))
        stand(m, at: start.moved(20, bearing: 180))
        m.follow(trail)
        #expect(m.screen == .navigation && !m.isPreview && m.guide?.trip.isTrail == true)
        for i in 1 ... 5 { stand(m, at: start.moved(Double(i) * 100, bearing: 0)) }
        #expect(abs((m.guide?.progress.at ?? 0) - 500) < 5)
        // The far part stays the same with each step, and the near one leads up to it
        let far = m.lines
        #expect(far.count == 1 && m.nearLines.count == 1 && m.nearLines.first?.points.last == far.first?.points.first)
        stand(m, at: start.moved(550, bearing: 0))
        #expect(m.lines == far && m.nearLines.count == 1)
        for _ in 0 ..< 5 { stand(m, at: start.moved(600, bearing: 0).moved(150, bearing: 90)) }
        // No new route, only the way back
        #expect(m.guide?.progress.isOff == true && m.guide?.trip.isTrail == true && m.nearLines.count == 2)
        for i in 7 ... 20 { stand(m, at: start.moved(Double(i) * 100, bearing: 0)) }
        #expect(m.guide?.progress.hasArrived == true)
        m.endGuiding()
        #expect(m.screen == .trail(trail) && m.guide == nil && m.ways.isEmpty)
    }

    @Test func findsTrailsAroundHere() async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack("gordes")))
        try #require(m.hasTrails)
        m.search(for: AppModel.allTrails)
        try await wait { !m.isSearching && !m.trailHits.isEmpty }
        #expect(m.asksForTrails && m.hits.isEmpty && !m.lines.isEmpty && m.marks.count == min(25, m.trailHits.count))
        m.trailFilter.isBike = false
        try await wait { !m.isSearching && m.trailHits.allSatisfy { $0.trail.kind == .hiking } }
        let trail = try #require(m.trailHits.first).trail
        m.openResult(trail)
        #expect(m.screen == .trail(trail) && m.settings.recents.searches.isEmpty)
        m.back()
        #expect(m.screen == .home && m.asksForTrails)
        m.query = "café"
        try await wait { !m.isSearching && !m.hits.isEmpty }
        #expect(!m.asksForTrails && m.trailFilter == TrailFilter())
    }

    @Test func aTapFindsTheTrail() async throws {
        let m = try model(), pack = try #require(m.library.pack("gordes"))
        m.look(at: pack)
        let near = TrailSearch([try #require(pack.trails)]).trails(near: pack.info.start.coordinate, TrailFilter(isBike: false)), trail = try #require(near.first).trail, path = try #require(trail.line.parts.first)
        // Without the layer, nobody sees it
        m.tapped(at: path.point(at: path.length / 2), within: 20, zoom: 15)
        try await Task.sleep(for: .milliseconds(300))
        #expect(m.screen == .home)
        m.settings.overlays = [.hiking]
        m.tapped(at: path.point(at: path.length / 2), within: 20, zoom: 15)
        try await wait { m.screen != .home }
        #expect(m.screen.trails.contains { $0.id == trail.id })
    }

    @Test func aTapOpensTheStopAndNotItsDistrict() throws {
        let m = try model(), at = Coordinate(lat: 44.500997, lon: 11.322082)
        let stop = try #require(m.place(drawn: DrawnPlace(id: "n2434000136", name: "Saffi", kind: "bus_stop", coordinate: at)))
        m.tapped(stop)
        guard case .place(let shown) = m.screen else { Issue.record("no place"); return }
        #expect(shown.kindID == "bus_stop" && shown.coordinate == at)
    }

    @Test func searchesAsThePersonTypes() async throws {
        let m = try model()
        m.look(at: try #require(m.library.pack("bologna")))
        m.query = "quiet café"
        try await wait { !m.hits.isEmpty }
        #expect(m.hits.first?.place.kindID == "cafe" && !m.marks.isEmpty)
    }

    @Test func drawsAPictureForEveryKind() {
        for kind in Kind.all { #expect(UIImage(systemName: kind.symbol) != nil, "\(kind.id): \(kind.symbol)") }
        for name in ["saved-teal", "target", "stop", "start", "oneway", "shield-motorway", "shield-road", "pin-12", "poi-cafe"] { #expect(MapImages.image(named: name) != nil) }
    }

    @Test func everySignHasAPicture() {
        let signs: [Sign] = [.straight, .slightLeft, .left, .sharpLeft, .slightRight, .right, .sharpRight, .uTurn, .merge, .ferry, .start, .arrive, .roundabout(exit: 2), .stop(1), .stop(8)]
        for s in signs + ["bus", "tram", "train", "ferry", "cable"].map(Sign.ride) { #expect(UIImage(systemName: s.symbol) != nil, "\(s.symbol)") }
        for a in Lane.Arrow.allCases { #expect(UIImage(systemName: a.symbol) != nil) }
    }
}

/// Forgets everything when the test is over.
private final class MemorySecrets: Secrets {
    private let all = Mutex<[String: Data]>([:])

    func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? { all.withLock { $0[name] }.flatMap { try? JSONDecoder().decode(type, from: $0) } }

    func write<T: Encodable>(_ value: T?, _ name: String) -> Bool {
        let data = value.flatMap { try? JSONEncoder().encode($0) }
        all.withLock { $0[name] = data }
        return true
    }
}

/// Takes what the app sends to Mangrove, and answers as its servers do.
private final class FakeMangrove: URLProtocol {
    static let tokens = Mutex<[String]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else { return }
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var chunk = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&chunk, maxLength: chunk.count), n > 0 { body += chunk[..<n] }
            stream.close()
        }
        var answer = "{\"reviews\": []}"
        if url.path() == "/submit" { Self.tokens.withLock { $0.append(String(decoding: body, as: UTF8.self)) } } else if url.host() == "upload.mangrove.reviews" {
            let parts = String(decoding: body, as: UTF8.self).components(separatedBy: "\r\n")
            answer = "[\"" + Data(SHA256.hash(data: Data(parts[4].utf8))).base64URL + "\"]"
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Answers as OpenStreetMap does, so that no test adds a place to the real one.
private final class FakeOpenStreetMap: URLProtocol {
    struct State { var elements = ""; var isOffline = false; var calls: [String] = [] }
    static let state = Mutex(State())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else { return }
        let call = "\(request.httpMethod ?? "") \(url.path())"
        let (elements, isOffline) = Self.state.withLock { $0.calls.append(call); return ($0.elements, $0.isOffline) }
        if isOffline { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        let answer = switch call {
        case "GET /api/0.6/map.json": "{\"elements\":[\(elements)]}"
        case "PUT /api/0.6/changeset/create": "7"
        case "POST /api/0.6/nodes": "42"
        default: ""
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
