import XCTest
@testable import Wayfinder

/// End-to-end .wayfinderpack install: unzip (flat and nested layouts),
/// SHA-256 verification, manifest persistence, region discovery.
final class RegionStoreTests: XCTestCase {
    private var work: URL!

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory
            .appendingPathComponent("region-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: work)
    }

    // MARK: - Fixtures

    /// A layer file with deterministic content, so checksums are stable.
    private func makeLayer(_ name: String, content: String) throws -> URL {
        let url = work.appendingPathComponent(name)
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func makeSearchLayer() throws -> URL {
        try makeLayer("search.sqlite", content: "fake sqlite for install tests")
    }

    private func makeManifest(id: String = "testville",
                              layers: [String: RegionManifest.Layer]) throws -> URL {
        let manifest = RegionManifest(
            id: id, name: "Testville",
            osmDataTimestamp: Date(timeIntervalSince1970: 1_700_000_000),
            boundingBox: [0, 0, 1, 1], layers: layers)
        let url = work.appendingPathComponent("manifest.json")
        try JSONEncoder.dateAware.encode(manifest).write(to: url)
        return url
    }

    /// Builds a pack zip from the given source directory.
    /// `nested: true` reproduces "zipped from a folder" archives.
    private func makePack(from sourceDir: URL, nested: Bool) throws -> URL {
        let fm = FileManager.default
        let pack = work.appendingPathComponent("\(sourceDir.lastPathComponent).wayfinderpack")
        var zipDir = sourceDir
        if nested {
            let outer = work.appendingPathComponent("outer-\(UUID().uuidString)")
            try fm.createDirectory(at: outer, withIntermediateDirectories: true)
            try fm.copyItem(at: sourceDir, to: outer.appendingPathComponent(sourceDir.lastPathComponent))
            zipDir = outer
        }
        try fm.zipItem(at: zipDir, to: pack)
        return pack
    }

    private func buildRegionDir(id: String = "testville",
                               corruptSHA: Bool = false,
                               omitLayer: Bool = false) throws -> URL {
        let dir = work.appendingPathComponent("region-\(id)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let search = try makeLayer("search.sqlite", content: "layer-content-\(id)")
        let sha = corruptSHA
            ? String(repeating: "0", count: 64)
            : try RegionStore.sha256(of: search)
        var layers: [String: RegionManifest.Layer] = [
            "search": RegionManifest.Layer(file: "search.sqlite", version: "1",
                                           sha256: sha, bytes: 26)
        ]
        if omitLayer { layers["routing"] = RegionManifest.Layer(file: "routing.tar", version: "1", sha256: String(repeating: "a", count: 64), bytes: 1) }
        _ = try makeManifest(id: id, layers: layers)
        // move the layer + manifest into the region dir
        try FileManager.default.moveItem(at: search, to: dir.appendingPathComponent("search.sqlite"))
        try FileManager.default.moveItem(
            at: work.appendingPathComponent("manifest.json"),
            to: dir.appendingPathComponent("manifest.json"))
        return dir
    }

    // MARK: - Tests

    func testInstallFlatPack() throws {
        let regionDir = try buildRegionDir()
        let pack = try makePack(from: regionDir, nested: false)
        let store = RegionStore(root: work.appendingPathComponent("installed"))

        let region = try store.install(packURL: pack)

        XCTAssertEqual(region.manifest.id, "testville")
        XCTAssertEqual(store.regions.count, 1)
        XCTAssertEqual(store.regions.first?.id, "testville")

        let dir = store.regionDirectory("testville")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("search.sqlite").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("manifest.json").path),
                      "manifest must be persisted so refresh() finds the region")
    }

    func testInstallNestedPack() throws {
        let regionDir = try buildRegionDir(id: "nested")
        let pack = try makePack(from: regionDir, nested: true)
        let store = RegionStore(root: work.appendingPathComponent("installed"))

        let region = try store.install(packURL: pack)
        XCTAssertEqual(region.manifest.id, "nested")
    }

    func testInstallVerifiesChecksums() throws {
        let regionDir = try buildRegionDir(corruptSHA: true)
        let pack = try makePack(from: regionDir, nested: false)
        let store = RegionStore(root: work.appendingPathComponent("installed"))

        XCTAssertThrowsError(try store.install(packURL: pack)) { error in
            guard case RegionStore.RegionError.checksumMismatch = error else {
                return XCTFail("expected checksumMismatch, got \(error)")
            }
        }
        XCTAssertTrue(store.regions.isEmpty, "failed installs must leave nothing behind")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: store.regionDirectory("testville").path))
    }

    func testInstallMissingLayerFails() throws {
        let regionDir = try buildRegionDir(omitLayer: true)
        let pack = try makePack(from: regionDir, nested: false)
        let store = RegionStore(root: work.appendingPathComponent("installed"))

        XCTAssertThrowsError(try store.install(packURL: pack)) { error in
            XCTAssertTrue("\(error)".contains("routing.tar"), "error should name the missing layer, got \(error)")
        }
        XCTAssertTrue(store.regions.isEmpty)
    }

    func testRefreshFindsPersistedManifest() throws {
        let regionDir = try buildRegionDir(id: "refresh")
        let pack = try makePack(from: regionDir, nested: false)
        let root = work.appendingPathComponent("installed")
        let store = RegionStore(root: root)

        _ = try store.install(packURL: pack)

        // A brand-new store over the same root must discover the region —
        // the regression the manifest-persistence fix covers.
        let second = RegionStore(root: root)
        XCTAssertEqual(second.regions.first?.id, "refresh")
    }

    func testRemove() throws {
        let regionDir = try buildRegionDir(id: "gone")
        let pack = try makePack(from: regionDir, nested: false)
        let store = RegionStore(root: work.appendingPathComponent("installed"))
        let region = try store.install(packURL: pack)

        try store.remove(region)
        XCTAssertTrue(store.regions.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: region.directoryURL.path))
    }
}
