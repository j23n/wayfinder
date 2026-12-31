import Foundation
import Observation
import os
import WayfinderKit

/// The offline maps on this device: the ones that come with the app, and any that were downloaded or added from a folder.
@MainActor @Observable
final class Library {
    private(set) var packs: [Pack] = []
    private(set) var problems: [String] = []
    /// Goes up whenever the maps change, so that the drawn map asks for its tiles again.
    private(set) var version = 0
    /// Where added maps are. Each has a folder with a name of its own, so that a new copy never touches the one in use.
    @ObservationIgnored let added: URL
    @ObservationIgnored var changed: (() -> Void)?
    @ObservationIgnored private let builtIn: URL?
    private static let log = Logger(subsystem: "com.j23n.wayfinder", category: "library")

    init(builtIn: URL? = Bundle.main.resourceURL?.appendingPathComponent("Maps"), added: URL) {
        self.builtIn = builtIn
        self.added = added
        // What an interrupted copy left behind
        for url in Self.folders(in: added) where url.pathExtension == "part" { try? FileManager.default.removeItem(at: url) }
        load()
    }

    var bytes: Int { packs.reduce(0) { $0 + $1.info.bytes } }

    func pack(at c: Coordinate) -> Pack? { packs.first { $0.info.box.contains(c) } }

    func pack(_ id: String) -> Pack? { packs.first { $0.id == id } }

    private static func folders(in folder: URL?) -> [URL] {
        folder.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
    }

    private func load() {
        var best: [String: Pack] = [:], bad: [String] = []
        for (folder, own) in [(added, false), (builtIn, true)] {
            for url in Self.folders(in: folder) where url.pathExtension != "part" && FileManager.default.fileExists(atPath: url.appendingPathComponent("manifest.json").path) {
                do {
                    let pack = try Pack(folder: url, isBuiltIn: own)
                    // An added copy replaces the one in the app, until an update of the app brings a newer one
                    if let other = best[pack.id], !pack.info.isNewer(than: other.info) { continue }
                    best[pack.id] = pack
                } catch {
                    Self.log.error("\(url.lastPathComponent, privacy: .public) can't be read: \(String(describing: error), privacy: .public)")
                    bad.append(url.lastPathComponent)
                }
            }
        }
        packs = best.values.sorted { $0.info.name > $1.info.name }
        problems = bad
        version += 1
        PackProtocol.use(packs)
    }

    /// Whether the app has a copy of its own of this map.
    func comesWithTheApp(_ id: String) -> Bool {
        builtIn.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(id).path) } ?? false
    }

    /// A new folder to put a map together in. It doesn't count until `adopt` takes it.
    nonisolated static func newFolder(for id: String, in added: URL) throws -> URL {
        let url = added.appendingPathComponent("\(id)-\(UUID().uuidString.prefix(8)).part")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Maps can be downloaded again
        var folder = added, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return url
    }

    /// Takes a finished map from `newFolder`, in place of an added copy that is there.
    func adopt(_ part: URL, id: String) throws {
        let old = Self.folders(in: added).filter { $0.pathExtension != "part" && (try? Pack(folder: $0))?.id == id }
        try FileManager.default.moveItem(at: part, to: part.deletingPathExtension())
        for url in old { try? FileManager.default.removeItem(at: url) }
        load()
        changed?()
    }

    /// Copies a map's folder into the app.
    func add(from url: URL) throws {
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        let pack = try Pack(folder: url)
        let part = try Self.newFolder(for: pack.id, in: added)
        try FileManager.default.copyItem(at: url, to: part)
        try adopt(part, id: pack.id)
    }

    func delete(_ pack: Pack) throws {
        guard !pack.isBuiltIn else { return }
        try FileManager.default.removeItem(at: pack.folder)
        load()
        changed?()
    }
}
