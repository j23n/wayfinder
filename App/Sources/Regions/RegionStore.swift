import Foundation
import CryptoKit
import ZIPFoundation

/// Owns installed regions on disk.
///
/// Layout (inside the app container):
///   Documents/Regions/<region-id>/
///     manifest.json
///     map.mbtiles (or map.pmtiles)
///     routing.tar          Valhalla graph tiles
///     search.sqlite        FTS5 + embeddings + addresses
///     transit.sqlite       GTFS-derived (metro regions only)
///     reviews.sqlite       cached review snapshot
public final class RegionStore: ObservableObject {
    public static let shared = RegionStore()

    @Published public private(set) var regions: [InstalledRegion] = []

    private let root: URL

    public init(root: URL? = nil) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.root = root ?? docs.appendingPathComponent("Regions", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        refresh()
    }

    // MARK: - Paths

    public func url(for regionID: String, layer: String) -> URL {
        regionDirectory(regionID).appendingPathComponent(layer)
    }

    public func regionDirectory(_ regionID: String) -> URL {
        root.appendingPathComponent(regionID, isDirectory: true)
    }

    // MARK: - Install / remove

    /// Installs a .wayfinderpack (a zip) from a local URL (Files app, AirDrop, import picker).
    ///
    /// Every layer's SHA-256 is verified against the manifest before the region
    /// is activated; a failed layer aborts and leaves nothing behind.
    public func install(packURL: URL) throws -> InstalledRegion {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("pack-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: temp) }
        try fm.unzipItem(at: packURL, to: temp)

        // Packs zipped from a folder may nest everything a level (or two) down.
        var packRoot = temp
        if !fm.fileExists(atPath: packRoot.appendingPathComponent("manifest.json").path) {
            packRoot = Self.locateManifestRoot(in: temp) ?? temp
        }

        let manifestURL = packRoot.appendingPathComponent("manifest.json")
        guard let manifestData = fm.contents(atPath: manifestURL.path) else {
            throw RegionError.malformedPack("manifest.json missing")
        }
        let manifest = try JSONDecoder.dateAware.decode(RegionManifest.self, from: manifestData)

        let dest = regionDirectory(manifest.id)
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)

        for (key, layer) in manifest.layers {
            let from = packRoot.appendingPathComponent(layer.file)
            guard fm.fileExists(atPath: from.path) else {
                throw RegionError.malformedPack("layer \(layer.file) missing")
            }
            let digest = try Self.sha256(of: from)
            guard digest == layer.sha256.lowercased() else {
                try? fm.removeItem(at: dest)
                throw RegionError.checksumMismatch(layer: layer.file)
            }
            try fm.copyItem(at: from, to: dest.appendingPathComponent(layer.file))
        }

        // Persist the manifest inside the region directory — refresh() reads it back.
        try JSONEncoder.dateAware.encode(manifest)
            .write(to: dest.appendingPathComponent("manifest.json"))

        let region = InstalledRegion(manifest: manifest, directoryURL: dest)
        refresh()
        return region
    }

    public func remove(_ region: InstalledRegion) throws {
        try FileManager.default.removeItem(at: region.directoryURL)
        refresh()
    }

    public func refresh() {
        let fm = FileManager.default
        var found: [InstalledRegion] = []
        if let ids = try? fm.contentsOfDirectory(atPath: root.path) {
            for id in ids {
                let manifestURL = regionDirectory(id).appendingPathComponent("manifest.json")
                if let data = fm.contents(atPath: manifestURL.path),
                   let manifest = try? JSONDecoder.dateAware.decode(RegionManifest.self, from: data) {
                    found.append(InstalledRegion(manifest: manifest,
                                                 directoryURL: regionDirectory(id)))
                }
            }
        }
        let sorted = found.sorted { $0.manifest.name < $1.manifest.name }
        if Thread.isMainThread {
            regions = sorted
        } else {
            DispatchQueue.main.async { self.regions = sorted }
        }
    }

    public enum RegionError: LocalizedError {
        case malformedPack(String)
        case checksumMismatch(layer: String)
        public var errorDescription: String? {
            switch self {
            case .malformedPack(let why): return "Invalid region pack: \(why)"
            case .checksumMismatch(let layer): return "Checksum mismatch for \(layer); the pack is corrupt"
            }
        }
    }

    /// Streaming SHA-256 of a file (region layers can be gigabytes).
    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Finds the shallowest directory containing a manifest.json (packs zipped
    /// from a folder), or nil when the unpacked tree has none.
    static func locateManifestRoot(in unzippedRoot: URL) -> URL? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: unzippedRoot, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]) else { return nil }

        var best: (depth: Int, url: URL)?
        for case let url as URL in enumerator {
            guard url.lastPathComponent == "manifest.json" else { continue }
            let depth = url.pathComponents.count - unzippedRoot.pathComponents.count
            if best == nil || depth < best!.depth {
                best = (depth, url.deletingLastPathComponent())
            }
        }
        return best?.url
    }
}

extension JSONDecoder {
    /// ISO-8601 dates, as written by the build pipeline.
    static var dateAware: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

extension JSONEncoder {
    static var dateAware: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }
}
