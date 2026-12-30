import Foundation
import Network
import GRDB
import PMTiles
import PMTilesIO

/// A loopback-only HTTP server that serves vector tiles to MapLibre from a local
/// MBTiles or PMTiles file. MapLibre treats it like any tile source; nothing
/// ever leaves the device because we bind to the loopback interface only.
///
/// The served URL template is:  http://127.0.0.1:<port>/tiles/{z}/{x}/{y}
///
/// MBTiles schema (what tilemaker writes):
///   CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB)
///   CREATE TABLE metadata (name TEXT, value TEXT)
///
/// PMTiles v3 archives are read with pmtiles-swift (FileSource is pread-based
/// and safe to share across requests; the reader caches the root directory).
/// MBTiles stores TMS y, PMTiles and MapLibre use XYZ — the flip happens per
/// source. Tile payloads are served as stored; MapLibre transparently
/// inflates tiles with gzip magic bytes.
public final class TileServer {
    public static let shared = TileServer()

    private enum Source {
        case mbtiles(DatabaseQueue)
        case pmtiles(PMTilesReader<FileSource>)
    }

    private var listener: NWListener?
    private var connectionQueue = DispatchQueue(label: "tile.server")
    private var source: Source?
    private(set) public var port: UInt16 = 0

    private init() {}

    /// Starts serving the region's map layer (map.mbtiles or map.pmtiles).
    /// Returns the style-usable tile URL template (with the current port).
    @discardableResult
    public func start(serving tilesURL: URL) async throws -> String {
        stop()

        switch tilesURL.pathExtension.lowercased() {
        case "pmtiles":
            let file = try FileSource(path: tilesURL.path)
            source = .pmtiles(try await PMTilesReader(file))
        default:
            var config = Configuration()
            config.readonly = true
            source = .mbtiles(try DatabaseQueue(path: tilesURL.path, configuration: config))
        }

        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 0) // loopback, ephemeral
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params, on: 0)
        self.listener = listener

        listener.newConnectionHandler = { [weak self] conn in
            self?.handle(conn)
        }

        let assignedPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if !resumed {
                        resumed = true
                        continuation.resume(returning: listener.port?.rawValue ?? 0)
                    }
                case .failed:
                    if !resumed {
                        resumed = true
                        continuation.resume(throwing: TileServerError.startFailed)
                    }
                default:
                    break
                }
            }
            listener.start(queue: connectionQueue)
        }
        port = assignedPort
        guard port != 0 else { throw TileServerError.startFailed }
        return "http://127.0.0.1:\(port)/tiles/{z}/{x}/{y}"
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        source = nil
    }

    // MARK: - Connection handling (minimal HTTP/1.1)

    private func handle(_ conn: NWConnection) {
        conn.start(queue: connectionQueue)
        receiveRequest(conn, buffer: Data())
    }

    private func receiveRequest(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, done, error in
            var buf = buffer
            if let data { buf.append(data) }
            guard error == nil, !done else { conn.cancel(); return }
            guard let head = String(data: buf, encoding: .utf8),
                  head.contains("\r\n\r\n") else {
                self.receiveRequest(conn, buffer: buf)
                return
            }
            let requestLine = head.split(separator: "\r\n").first.map(String.init) ?? ""
            let parts = requestLine.split(separator: " ")
            guard parts.count >= 2 else { conn.cancel(); return }
            let path = String(parts[1])
            self.serve(path: path, to: conn)
        }
    }

    private func serve(path: String, to conn: NWConnection) {
        // Expect /tiles/{z}/{x}/{y} in XYZ order.
        let comps = path.split(separator: "/").map(String.init)
        guard comps.count == 4, comps[0] == "tiles",
              let z = Int(comps[1]), let x = Int(comps[2]), let y = Int(comps[3]) else {
            respond(conn, status: "404 Not Found", contentType: "text/plain", body: Data("not found".utf8))
            return
        }

        switch source {
        case .mbtiles(let queue):
            let tmsY = (1 << z) - 1 - y   // XYZ → TMS flip
            let tile: Data? = try? queue.read { db in
                try Data.fetchOne(
                    db,
                    sql: "SELECT tile_data FROM tiles WHERE zoom_level = ? AND tile_column = ? AND tile_row = ?",
                    arguments: [z, x, tmsY]
                )
            }
            respond(conn, tile: tile)

        case .pmtiles(let reader):
            Task {
                // PMTiles addresses tiles in XYZ order directly.
                let coord = TileCoord(z: UInt8(z), x: UInt32(x), y: UInt32(y))
                let bytes = try? await reader.tile(coord)
                respond(conn, tile: bytes.map { Data($0) })
            }

        case nil:
            respond(conn, status: "503 Service Unavailable", contentType: "text/plain",
                    body: Data("tile source not started".utf8))
        }
    }

    private func respond(_ conn: NWConnection, tile: Data?) {
        if let tile {
            respond(conn, status: "200 OK", contentType: "application/vnd.mapbox-vector-tile",
                    body: tile, cacheControl: "max-age=31536000, immutable")
        } else {
            respond(conn, status: "204 No Content", contentType: "application/octet-stream", body: Data())
        }
    }

    private func respond(_ conn: NWConnection, status: String, contentType: String,
                         body: Data, cacheControl: String = "no-cache") {
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nCache-Control: \(cacheControl)\r\nConnection: close\r\n\r\n"
        var payload = Data(head.utf8)
        payload.append(body)
        conn.send(content: payload, completion: .contentProcessed { _ in conn.cancel() })
    }

    public enum TileServerError: LocalizedError {
        case startFailed
        public var errorDescription: String? { "Could not start the local tile server" }
    }
}
