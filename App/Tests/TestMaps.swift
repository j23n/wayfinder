import Foundation

/// Gordes and Bologna, which come with the tests and not with the app.
enum TestMaps {
    private final class Here {}

    static var folder: URL { (Bundle(for: Here.self).resourceURL ?? .temporaryDirectory).appending(path: "TestMaps") }

    /// Puts them where the app keeps its maps, as links, so that nothing is copied and deleting a map only deletes its link.
    static func put(in support: URL) throws {
        let maps = support.appending(path: "Maps")
        try FileManager.default.createDirectory(at: maps, withIntermediateDirectories: true)
        for id in ["bologna", "gordes"] {
            let link = maps.appending(path: id)
            if !FileManager.default.fileExists(atPath: link.path) { try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appending(path: id)) }
        }
    }
}
