import Foundation
import Observation
import os
import WayfinderKit

/// The offline maps on this device: downloaded, or added from a folder.
@MainActor @Observable
final class Library {
    private(set) var packs: [Pack] = []
    /// Countries' main roads and trains. They aren't maps to look at, so they have a folder of their own.
    private(set) var networks: [Network] = []
    private(set) var problems: [String] = []
    /// Goes up whenever the maps change, so that the drawn map asks for its tiles again.
    private(set) var version = 0
    /// Where they are. Each has a folder with a name of its own, so that a new copy never touches the one in use.
    @ObservationIgnored let added: URL
    private var roads: URL { added.deletingLastPathComponent().appending(path: "Networks") }
    @ObservationIgnored var changed: (() -> Void)?
    private static let log = Logger(subsystem: "com.j23n.wayfinder", category: "library")

    init(added: URL) {
        self.added = added
        // What an interrupted copy left behind
        for url in Self.folders(in: added) + Self.folders(in: roads) where url.pathExtension == "part" { try? FileManager.default.removeItem(at: url) }
        load()
    }

    var bytes: Int { (packs.map(\.info) + networks.map(\.info)).reduce(0) { $0 + $1.bytes } }

    func pack(at c: Coordinate) -> Pack? { packs.first { $0.info.contains(c) } }

    func pack(_ id: String) -> Pack? { packs.first { $0.id == id } }

    /// What is on this device of a map or a network, as the list of maps has it, and its folder.
    func copy(_ id: String) -> (info: PackInfo, folder: URL)? {
        if let pack = pack(id) { return (pack.info, pack.folder) }
        return networks.first { $0.id == id }.map { ($0.info, $0.folder) }
    }

    /// Where a map or a network goes.
    func home(of info: PackInfo) -> URL { info.isNetwork ? roads : added }

    private static func folders(in folder: URL?) -> [URL] {
        folder.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
    }

    private func load() {
        var bad: [String] = []
        func read<M: Sendable>(_ folder: URL, _ open: @Sendable (URL) throws -> M, _ info: (M) -> PackInfo) -> [M] {
            var best: [String: M] = [:]
            let there = Self.folders(in: folder).filter { $0.pathExtension != "part" && FileManager.default.fileExists(atPath: $0.appendingPathComponent("manifest.json").path) }
            for (url, map) in zip(there, atOnce(there) { url in Result { try open(url) } }) {
                do {
                    let map = try map.get()
                    // An interrupted update can leave the old copy
                    if let other = best[info(map).id], !info(map).isNewer(than: info(other)) { continue }
                    best[info(map).id] = map
                } catch {
                    Self.log.error("\(url.lastPathComponent, privacy: .public) can't be read: \(String(describing: error), privacy: .public)")
                    bad.append(url.lastPathComponent)
                }
            }
            return best.values.sorted { info($0).name > info($1).name }
        }
        // A map only gets here once it was opened in the folder that it arrived in, which looks at each of its files
        packs = read(added, { try Pack(folder: $0, isKnown: true) }, \.info)
        networks = read(roads, { try Network(folder: $0, isKnown: true) }, \.info)
        problems = bad
        version += 1
        PackProtocol.use(packs)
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

    /// Opens a map or a network, and says which one it is.
    /// - Parameter isKnown: whether it was opened before, so that its files are whole.
    nonisolated static func id(in folder: URL, isKnown: Bool = false) throws -> String {
        do { return try Pack(folder: folder, isKnown: isKnown).id } catch {
            if let network = try? Network(folder: folder, isKnown: isKnown) { return network.id }
            throw error
        }
    }

    /// Takes a finished map or network from `newFolder`, in place of the copy that is there.
    func adopt(_ part: URL, id: String) throws {
        let old = Self.folders(in: part.deletingLastPathComponent()).filter { $0.pathExtension != "part" && (try? Self.id(in: $0, isKnown: true)) == id }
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

    func delete(_ pack: Pack) throws { try delete(pack.id) }

    /// Deletes a map or a network.
    func delete(_ id: String) throws {
        guard let folder = copy(id)?.folder else { return }
        try FileManager.default.removeItem(at: folder)
        load()
        changed?()
    }
}

extension PackInfo {
    /// A country's main roads and trains have no places.
    var isNetwork: Bool { sizes["places"] == nil }

    /// Its name where it stands alone: "Milan, Lombardy" for a part of a region.
    var title: String { isNetwork ? "Main roads and trains of \(country)" : region.map { "\(name), \($0)" } ?? name }
}
