import Foundation
import Testing
@testable import WayfinderKit

/// Opening maps.
@Suite struct PackTests {
    @Test func opensAMapAgainWithoutLookingAtItsFiles() throws {
        let map = try Packs.bologna.get(), again = try Pack(folder: map.folder, isKnown: true), at = map.info.start.coordinate
        #expect(again.info == map.info && again.timetable?.last == map.timetable?.last)
        #expect(!again.places.search("pizza", from: at).isEmpty && again.places.search("pizza", from: at).map(\.id) == map.places.search("pizza", from: at).map(\.id))
    }

    /// The size says whether a file arrived whole, and only a new map is asked for it.
    @Test func looksAtTheFilesOfANewMap() throws {
        let map = try Packs.bologna.get(), files = FileManager.default, folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: folder) }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in try files.contentsOfDirectory(atPath: map.folder.path) where file != "map.mbtiles" {
            try files.createSymbolicLink(at: folder.appendingPathComponent(file), withDestinationURL: map.folder.appendingPathComponent(file))
        }
        try Data("short".utf8).write(to: folder.appendingPathComponent("map.mbtiles"))
        #expect(throws: Pack.Problem.self) { try Pack(folder: folder) }
        #expect(throws: Never.self) { try Pack(folder: folder, isKnown: true) }
    }

    @Test func answersInTheOrderOfTheQuestions() {
        #expect(atOnce(Array(0 ..< 500)) { $0 * 2 } == (0 ..< 500).map { $0 * 2 })
        #expect(atOnce([Int]()) { $0 }.isEmpty)
    }
}
