import Foundation
import MapLibre
import os
import WayfinderKit

/// Hands the map its tiles, letters and the plain world around them, all from this device.
///
/// The style asks for them at http://wayfinder.map/, an address that doesn't exist. This answers before any
/// network does, so the map never waits for one, and several areas' maps look like one.
final class PackProtocol: URLProtocol {
    static let host = "wayfinder.map"
    private static let world = Bundle.main.resourceURL.flatMap { try? WorldTiles(file: $0.appendingPathComponent("Style/world.mbtiles")) }
    private static let packs = OSAllocatedUnfairLock<[Pack]>(initialState: [])

    /// The maps that tiles come from.
    static func use(_ all: [Pack]) { packs.withLock { $0 = all } }

    /// Before the first map view is made.
    @MainActor static func register() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PackProtocol.self]
        configuration.urlCache = nil
        MLNNetworkConfiguration.sharedManager.sessionConfiguration = configuration
        // The tiles are on the device already.
        MLNOfflineStorage.shared.setMaximumAmbientCacheSize(0) { _ in }
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        #if PROFILE
        let start = Date()
        #endif
        let body = Self.content(of: url.pathComponents.filter { $0 != "/" })
        #if PROFILE
        Meter.served(Date().timeIntervalSince(start), bytes: body?.count ?? 0)
        #endif
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: ["Cache-Control": "no-store"])
        if let response { client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed) }
        client?.urlProtocol(self, didLoad: body ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func content(of path: [String]) -> Data? {
        switch (path.first, path.count) {
        case ("tiles", 4):
            guard let z = Int(path[1]), let x = Int(path[2]), let y = Int(path[3].prefix { $0.isNumber }) else { return nil }
            return packs.withLock { $0 }.tile(z: z, x: x, y: y)
        case ("world", 4):
            guard let z = Int(path[1]), let x = Int(path[2]), let y = Int(path[3].prefix { $0.isNumber }) else { return nil }
            return world?.tile(z: z, x: x, y: y)
        case ("glyphs", 3):
            // The map asks for a list of fonts. The first is ours.
            let font = path[1].split(separator: ",").first.map(String.init) ?? path[1]
            return resource("Glyphs/\(font)/\(path[2])")
        case ("world.json", 1): return resource("Style/world.json.gz")?.unpacked()
        case ("world-names.json", 1): return names(in: packs.withLock { $0 })
        default: return nil
        }
    }

    /// The world's towns, peaks and lakes. Those in a detailed map are marked, because it has its own names. The style could find
    /// them by the maps' borders too, but then it asks for every name and every tile, and for long borders that takes long.
    private static func names(in packs: [Pack]) -> Data? {
        let data = resource("Style/world-names.json.gz")?.unpacked()
        guard !packs.isEmpty, let data, var all = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let names = all["features"] as? [[String: Any]] else { return data }
        all["features"] = names.map { name in
            guard let at = (name["geometry"] as? [String: Any])?["coordinates"] as? [Double], at.count == 2,
                  packs.contains(where: { $0.info.contains(Coordinate(lat: at[1], lon: at[0])) }) else { return name }
            var name = name, properties = name["properties"] as? [String: Any] ?? [:]
            properties["inside"] = true
            name["properties"] = properties
            return name
        }
        return try? JSONSerialization.data(withJSONObject: all)
    }

    private static func resource(_ path: String) -> Data? {
        Bundle.main.resourceURL.flatMap { try? Data(contentsOf: $0.appendingPathComponent(path)) }
    }
}
