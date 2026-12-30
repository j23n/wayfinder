import Foundation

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
    public func install(packURL: URL) throws -> InstalledRegion {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("pack-\(UUID().uuidString)")
        try fm.unzipItem(at: packURL, to: temp)

        let manifestURL = temp.appendingPathComponent("manifest.json")
        guard let manifestData = fm.contents(atPath: manifestURL.path) else {
            throw RegionError.malformedPack("manifest.json missing")
        }
        let manifest = try JSONDecoder.dateAware.decode(RegionManifest.self, from: manifestData)

        let dest = regionDirectory(manifest.id)
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        for layer in manifest.layers.values {
            let from = temp.appendingPathComponent(layer.file)
            guard fm.fileExists(atPath: from.path) else {
                throw RegionError.malformedPack("layer \(layer.file) missing")
            }
            try fm.copyItem(at: from, to: dest.appendingPathComponent(layer.file))
        }
        try fm.removeItem(at: temp)

        // TODO(integration): verify SHA-256 of each layer against the manifest before activation.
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
        DispatchQueue.main.async { self.regions = found.sorted { $0.manifest.name < $1.manifest.name } }
    }

    public enum RegionError: LocalizedError {
        case malformedPack(String)
        public var errorDescription: String? {
            switch self {
            case .malformedPack(let why): return "Invalid region pack: \(why)"
            }
        }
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

private extension FileManager {
    /// Minimal zip extraction. In the real app, use ZIPFoundation (SPM: https://github.com/weichsel/ZIPFoundation).
    /// TODO(integration): add ZIPFoundation to project.yml and replace this.
    func unzipItem(at archiveURL: URL, to destination: URL) throws {
        try createDirectory(at: destination, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-q", "-o", archiveURL.path, "-d", destination.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }
}
