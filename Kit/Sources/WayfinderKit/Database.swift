import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// A read-only SQLite file. The packs are written once, by pipeline/build.py, and only read here.
///
/// SQLite is opened in its serialized mode, so one connection can be used from any thread.
public final class Database: @unchecked Sendable {
    public struct Failure: Error, CustomStringConvertible {
        public let description: String
    }

    public enum Value: Sendable {
        case int(Int)
        case real(Double)
        case text(String)
    }

    /// One row of an answer, valid only inside the closure that gets it.
    public struct Row {
        fileprivate let statement: OpaquePointer

        public func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(statement, i)) }
        public func double(_ i: Int32) -> Double { sqlite3_column_double(statement, i) }
        public func text(_ i: Int32) -> String { sqlite3_column_text(statement, i).map { String(cString: $0) } ?? "" }
        public func bytes(_ i: Int32) -> [UInt8] {
            guard let start = sqlite3_column_blob(statement, i) else { return [] }
            return Array(UnsafeRawBufferPointer(start: start, count: Int(sqlite3_column_bytes(statement, i))))
        }
    }

    private let url: URL
    private let lock = NSLock()
    /// Only open once something asks: many maps have hundreds of files, and most of them aren't needed until the app ends.
    private var handle: OpaquePointer?

    public init(readOnly url: URL) throws {
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw Failure(description: "\(url.lastPathComponent) isn't there") }
        self.url = url
    }

    /// Call it with the lock.
    private func open() throws -> OpaquePointer {
        if let handle { return handle }
        var db: OpaquePointer?
        // immutable: the file is inside the app or was put in place whole, so SQLite needs no lock files.
        let path = "file:" + (url.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? url.path) + "?immutable=1"
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let db else {
            let why = db.map { String(cString: sqlite3_errmsg($0)) } ?? "no memory"
            sqlite3_close(db)
            throw Failure(description: "\(url.lastPathComponent): \(why)")
        }
        // The file's pages come straight from the system, which can drop them at any time. By default each connection copies
        // up to 2 MB of them and keeps them, and every map has several databases. If this fails, SQLite reads as it always does.
        sqlite3_exec(db, "PRAGMA mmap_size=1073741824; PRAGMA cache_size=-128", nil, nil, nil)
        handle = db
        return db
    }

    deinit { sqlite3_close_v2(handle) }

    public func rows<T>(_ sql: String, _ values: [Value] = [], _ read: (Row) throws -> T) throws -> [T] {
        // One statement at a time: the error message belongs to the connection.
        lock.lock()
        defer { lock.unlock() }
        let handle = try open()
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw Failure(description: String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, value) in values.enumerated() {
            let n = Int32(i + 1)
            switch value {
            case .int(let v): sqlite3_bind_int64(statement, n, Int64(v))
            case .real(let v): sqlite3_bind_double(statement, n, v)
            case .text(let v): sqlite3_bind_text(statement, n, v, -1, transient)
            }
        }
        var out: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: out.append(try read(Row(statement: statement)))
            case SQLITE_DONE: return out
            default: throw Failure(description: String(cString: sqlite3_errmsg(handle)))
            }
        }
    }
}
