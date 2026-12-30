import Foundation
import Network
import GRDB

/// A loopback-only HTTP server that serves vector tiles to MapLibre from a local
/// MBTiles (or PMTiles) file. MapLibre treats it like any tile source; nothing
/// ever leaves the device because we bind to the loopback interface only.
///
/// The served URL template is:  http://127.0.0.1:<port>/tiles/{z}/{x}/{y}
///
/// MBTiles schema (what tilemaker writes):
///   CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB)
///   CREATE TABLE metadata (name TEXT, value TEXT)
///
/// TODO(integration): for single-file PMTiles regions, swap the GRDB lookup for
/// the official protomaps PMTiles Swift reader (https://github.com/protomaps/PMTiles,
/// Swift package). The HTTP surface stays identical.
public final class TileServer {
    public static let shared = TileServer()

    private var listener: NWListener?
    private var connectionQueue = DispatchQueue(label: "tile.server")
    private var dbPool: DatabasePool?
    private(set) public var port: UInt16 = 0

    private init() {}

    /// Starts serving `map.mbtiles` from an installed region. Returns the style-usable
    /// tile URL template (with the current port).
    @discardableResult
    public func start(serving mbtilesURL: URL) throws -> String {
        stop()
        let pool = try DatabasePool(path: mbtilesURL.path, readOnly: true)
        dbPool = pool

        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 0) // loopback, ephemeral
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params, on: 0)
        self.listener = listener

        let ready = DispatchSemaphore(value: 0)
        listener.newConnectionHandler = { [weak self] conn in
            self?.handle(conn)
        }
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.start(queue: connectionQueue)
        _ = ready.wait(timeout: .now() + 5)
        port = listener.port?.rawValue ?? 0
        guard port != 0 else { throw TileServerError.startFailed }
        return "http://127.0.0.1:\(port)/tiles/{z}/{x}/{y}"
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        dbPool = nil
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
        // Expect /tiles/{z}/{x}/{y} — MBTiles stores TMS y, MapLibre asks XYZ.
        let comps = path.split(separator: "/").map(String.init)
        guard comps.count == 4, comps[0] == "tiles",
              let z = Int(comps[1]), let x = Int(comps[2]), var y = Int(comps[3]) else {
            respond(conn, status: "404 Not Found", contentType: "text/plain", body: Data("not found".utf8))
            return
        }
        y = (1 << z) - 1 - y   // XYZ → TMS flip

        let tile: Data? = try? dbPool?.read { db in
            try Data.fetchOne(
                db,
                sql: "SELECT tile_data FROM tiles WHERE zoom_level = ? AND tile_column = ? AND tile_row = ?",
                arguments: [z, x, y]
            )
        }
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
