import Foundation
import SyncKit
import SyncKitUI
import Testing
import WayfinderKit
@testable import Wayfinder

/// Two devices that sync through a folder.
@MainActor @Suite struct SyncTests {
    private let root = URL.temporaryDirectory.appending(path: "sync-\(UUID().uuidString)")

    private func device(_ name: String, saving ids: [String]) async throws -> (store: SavedStore, sync: SyncStore) {
        let store = SavedStore(file: root.appending(path: name + "/saved.json"))
        for id in ids { store.saved.save(place(id)) }
        let defaults = try #require(UserDefaults(suiteName: "sync-\(UUID().uuidString)")), cloud = root.appending(path: "Cloud")
        let sync = SyncStore(store: store, folder: root.appending(path: name + "/Sync"), defaults: defaults) { _ in .folder(cloud, deviceName: name) }
        await sync.start()
        #expect(sync.problem == nil)
        return (store, sync)
    }

    private func place(_ id: String) -> Place { Place(id: id, name: "Place " + id, kind: "cafe", coordinate: Coordinate(lat: 43.9, lon: 5.2)) }

    @Test func twoDevicesHaveTheSamePlaces() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let one = try await device("One", saving: ["n1", "p43.91000,5.20000"])
        let first = try #require(one.sync.service), firstModel = try #require(one.sync.model)
        #expect(await first.contents() == SyncContents("2 saved places"))
        try await first.start(savedCode: RecoveryCode(), besidesOthers: false)
        await firstModel.sync()

        // The second one joins, and brings what it has.
        let two = try await device("Two", saving: ["w2"])
        let second = try #require(two.sync.service), secondModel = try #require(two.sync.model)
        let code = PairingCode(app: SyncDocuments.app.id), offered = Date()
        try await second.requestToJoin(with: code, keepingEdits: true)
        _ = try await second.continueJoining(with: code)
        _ = try await first.joinRequest(for: code, offeredAt: offered)
        _ = try await second.continueJoining(with: code)
        let request = try #require(try await first.joinRequest(for: code, offeredAt: offered))
        try await second.confirmJoining(with: code)
        try await first.approve(request, for: code, offeredAt: offered)
        #expect(try await second.continueJoining(with: code) == .joined)
        try await second.reload()
        for _ in 0..<3 {
            await secondModel.sync()
            await firstModel.sync()
        }
        #expect(Set(one.store.saved.places.keys) == ["n1", "p43.91000,5.20000", "w2"])
        #expect(two.store.saved == one.store.saved)

        // Edits go both ways, and so does what is removed.
        let added = two.store.saved.add(listNamed: "Food")
        let food = try #require(added)
        two.store.saved.save(place("n1"), to: food)
        two.store.saved.rename("n1", to: "My café")
        two.store.saved.color(food, .teal)
        one.store.saved.remove("w2")
        // A trail from a file, whose list and name change on the other device
        let line = TrailLine([(0 ... 2000).map { Coordinate(lat: 43.9 + Double($0) / 1000, lon: 5.2 + Double($0 % 7) / 1000) }])
        one.store.saved.save(Trail(id: "g0123456789abcdef", name: "Long way", kind: .hiking, line: line))
        try await two.sync.exchange()
        try await one.sync.exchange()
        for _ in 0..<2 {
            await secondModel.sync()
            await firstModel.sync()
        }
        #expect(one.store.saved.list(of: "n1")?.name == "Food" && one.store.saved.list(of: "n1")?.pin == .teal)
        #expect(one.store.saved.title(of: place("n1")) == "My café")
        #expect(two.store.saved.places["w2"] == nil)
        #expect(two.store.saved == one.store.saved)
        #expect(two.store.saved.trails["g0123456789abcdef"]?.trail.line == line)
        two.store.saved.move("g0123456789abcdef", to: food)
        two.store.saved.rename("g0123456789abcdef", to: "Our way")
        try await two.sync.exchange()
        for _ in 0..<2 {
            await secondModel.sync()
            await firstModel.sync()
        }
        #expect(one.store.saved.trails["g0123456789abcdef"]?.title == "Our way" && one.store.saved.list(of: "g0123456789abcdef")?.name == "Food")
    }

    @Test func savedPlacesOutliveSyncsFiles() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await device("One", saving: ["n1"])
        try FileManager.default.removeItem(at: root.appending(path: "One/Sync"))
        let again = try await device("One", saving: [])
        #expect(again.store.saved.places.count == 1)
    }

    @Test func anUndoneRemovalStays() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let one = try await device("One", saving: ["n1"])
        let old = try #require(one.store.saved.places["n1"])
        one.store.saved.remove("n1")
        try await one.sync.exchange()
        one.store.saved.put(back: old)
        try await one.sync.exchange()
        #expect(one.store.saved.places["n1"] != nil)
    }

    @Test func aNameThatIsTakenAwayStaysAway() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let one = try await device("One", saving: ["n1"])
        one.store.saved.rename("n1", to: "My café")
        try await one.sync.exchange()
        one.store.saved.rename("n1", to: "")
        try await one.sync.exchange()
        #expect(one.store.saved.title(of: place("n1")) == "Place n1")
    }

    @Test func namesFitSyncKit() {
        #expect(SyncDocuments.place("n123")?.description == "place:n123")
        #expect(SyncDocuments.place("p43.91,-5.2")?.description == "place:p43.91_2c-5.2")
        #expect(SyncDocuments.trail("r123")?.description == "trail:r123")
        #expect(SyncDocuments.name("Café") == "_43af_c3_a9")
    }
}
