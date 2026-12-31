import Foundation
import Observation
import os
import WayfinderKit

/// The offline maps on this device: the ones that come with the app, and any the person added from a file.
@MainActor @Observable
final class Library {
    private(set) var packs: [Pack] = []
    private(set) var problems: [String] = []
    @ObservationIgnored private let builtIn: URL?
    @ObservationIgnored private let added: URL
    private static let log = Logger(subsystem: "com.j23n.wayfinder", category: "library")

    init(builtIn: URL? = Bundle.main.resourceURL?.appendingPathComponent("Maps"), added: URL) {
        self.builtIn = builtIn
        self.added = added
        load()
    }

    var bytes: Int { packs.reduce(0) { $0 + $1.info.bytes } }

    func pack(at c: Coordinate) -> Pack? { packs.first { $0.info.box.contains(c) } }

    func pack(_ id: String) -> Pack? { packs.first { $0.id == id } }

    private func load() {
        var all: [Pack] = [], bad: [String] = []
        for (folder, own) in [(added, false), (builtIn, true)] {
            guard let folder, let inside = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            for url in inside where FileManager.default.fileExists(atPath: url.appendingPathComponent("manifest.json").path) {
                do {
                    let pack = try Pack(folder: url, isBuiltIn: own)
                    // A newer copy that was added replaces the one in the app
                    if !all.contains(where: { $0.id == pack.id }) { all.append(pack) }
                } catch {
                    Self.log.error("\(url.lastPathComponent, privacy: .public) can't be read: \(String(describing: error), privacy: .public)")
                    bad.append(url.lastPathComponent)
                }
            }
        }
        packs = all.sorted { $0.info.name > $1.info.name }
        problems = bad
        PackProtocol.use(packs)
    }

    /// Copies a map's folder into the app.
    func add(from url: URL) throws -> Pack {
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        let pack = try Pack(folder: url)
        let files = FileManager.default
        try files.createDirectory(at: added, withIntermediateDirectories: true)
        let place = added.appendingPathComponent(pack.id), part = added.appendingPathComponent(pack.id + ".part")
        if files.fileExists(atPath: part.path) { try files.removeItem(at: part) }
        try files.copyItem(at: url, to: part)
        if files.fileExists(atPath: place.path) { try files.removeItem(at: place) }
        try files.moveItem(at: part, to: place)
        load()
        return self.pack(pack.id) ?? pack
    }

    func delete(_ pack: Pack) throws {
        guard !pack.isBuiltIn else { return }
        try FileManager.default.removeItem(at: pack.folder)
        load()
    }
}
