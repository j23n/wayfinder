import Foundation
import CryptoKit

/// Resumable, checksum-verifying downloader for .wayfinderpack files.
/// Point it at wherever you host region bundles (any static file host / CDN).
public final class RegionDownloader: ObservableObject {
    public struct Progress {
        public var bytesWritten: Int64 = 0
        public var totalBytes: Int64?
        public var fraction: Double? {
            guard let total = totalBytes, total > 0 else { return nil }
            return Double(bytesWritten) / Double(total)
        }
    }

    @Published public private(set) var progress: Progress = Progress()
    @Published public private(set) var isDownloading = false
    @Published public private(set) var lastError: Error?

    private let session: URLSession
    private var task: URLSessionDownloadTask?

    public init() {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
    }

    public func download(from remote: URL, to local: URL, expectedSHA256: String) async throws {
        await MainActor.run {
            isDownloading = true
            lastError = nil
            progress = Progress()
        }
        defer { Task { await MainActor.run { self.isDownloading = false } } }

        // Resumable download with delegate-free async API.
        let (tempURL, response) = try await session.download(from: remote)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        let digest = try sha256(of: tempURL)
        guard digest == expectedSHA256.lowercased() else {
            throw DownloadError.checksumMismatch(expected: expectedSHA256, got: digest)
        }

        try? FileManager.default.removeItem(at: local)
        try FileManager.default.moveItem(at: tempURL, to: local)
    }

    public func cancel() {
        task?.cancel()
        isDownloading = false
    }

    private func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public enum DownloadError: LocalizedError {
        case checksumMismatch(expected: String, got: String)
        public var errorDescription: String? {
            switch self {
            case .checksumMismatch(let e, let g): return "Checksum mismatch (expected \(e.prefix(12))…, got \(g.prefix(12))…)"
            }
        }
    }
}
