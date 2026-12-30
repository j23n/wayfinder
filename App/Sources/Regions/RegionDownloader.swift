import Foundation
import CryptoKit

/// Resumable, checksum-verifying downloader for .wayfinderpack files, built on
/// URLSessionDownloadTask. Progress arrives through the download delegate;
/// cancel(keepingResumeData:) stores resume data so the next attempt
/// continues where the download stopped.
public final class RegionDownloader: NSObject, ObservableObject, URLSessionDownloadDelegate {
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

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    private var continuation: CheckedContinuation<URL, Error>?
    private var onProgress: ((Int64, Int64?) -> Void)?
    private var activeTask: URLSessionDownloadTask?
    private var resumeData: (url: URL, data: Data)?

    deinit {
        session.finishTasksAndInvalidate()
    }

    /// Downloads `remote` to `local`, reporting progress through `onProgress`
    /// (on the session queue) and the `progress` property. Verifies SHA-256 and
    /// size before moving the file into place.
    @discardableResult
    public func download(from remote: URL, to local: URL, expectedSHA256: String,
                         expectedBytes: Int64? = nil,
                         onProgress: ((Int64, Int64?) -> Void)? = nil) async throws -> URL {
        await MainActor.run {
            isDownloading = true
            lastError = nil
            progress = Progress()
        }
        defer { Task { await MainActor.run { self.isDownloading = false } } }

        self.onProgress = onProgress
        try? FileManager.default.createDirectory(
            at: local.deletingLastPathComponent(), withIntermediateDirectories: true)

        let task: URLSessionDownloadTask
        if resumeData?.url == remote, let data = resumeData?.data, !data.isEmpty {
            task = session.downloadTask(withResumeData: data)
        } else {
            resumeData = nil
            task = session.downloadTask(with: remote)
        }
        activeTask = task

        let tempURL = try await withCheckedThrowingContinuation { cont in
            continuation = cont
            task.resume()
        }
        resumeData = nil

        if let expectedBytes {
            let size = (try? FileManager.default.attributesOfItem(atPath: tempURL.path)[.size] as? Int64) ?? nil
            if size != expectedBytes {
                throw DownloadError.sizeMismatch(expected: expectedBytes, got: size ?? -1)
            }
        }

        let digest = try RegionStore.sha256(of: tempURL)
        guard digest == expectedSHA256.lowercased() else {
            throw DownloadError.checksumMismatch(expected: expectedSHA256, got: digest)
        }

        try? FileManager.default.removeItem(at: local)
        try FileManager.default.moveItem(at: tempURL, to: local)
        onProgress?(expectedBytes ?? 0, expectedBytes ?? 0)
        return local
    }

    /// Cancels the active download; with `keepingResumeData`, the next
    /// download of the same URL continues instead of restarting.
    public func cancel(keepingResumeData: Bool = true) {
        guard let task = activeTask else { return }
        if keepingResumeData {
            task.cancel { [weak self] data in
                guard let self, let data else { return }
                if let url = task.originalRequest?.url {
                    self.resumeData = (url, data)
                }
            }
        } else {
            task.cancel()
        }
        activeTask = nil
    }

    // MARK: - URLSessionDownloadDelegate

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                           didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                           totalBytesExpectedToWrite: Int64) {
        let total: Int64? = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        onProgress?(totalBytesWritten, total)
        let written = totalBytesWritten
        Task { @MainActor in
            progress.bytesWritten = written
            progress.totalBytes = total
        }
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                           didFinishDownloadingTo location: URL) {
        // The system deletes `location` when this method returns; keep it.
        let keep = FileManager.default.temporaryDirectory
            .appendingPathComponent("dl-\(UUID().uuidString)")
        try? FileManager.default.removeItem(at: keep)
        do {
            try FileManager.default.moveItem(at: location, to: keep)
            continuation?.resume(returning: keep)
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           didCompleteWithError error: Error?) {
        guard let error else { return }   // success path handled above
        continuation?.resume(throwing: error)
        continuation = nil
        Task { @MainActor in self.lastError = error }
    }

    public enum DownloadError: LocalizedError {
        case checksumMismatch(expected: String, got: String)
        case sizeMismatch(expected: Int64, got: Int64)
        public var errorDescription: String? {
            switch self {
            case .checksumMismatch(let e, let g):
                return "Checksum mismatch (expected \(e.prefix(12))…, got \(g.prefix(12))…)"
            case .sizeMismatch(let e, let g):
                return "Download size mismatch (expected \(e) bytes, got \(g))"
            }
        }
    }
}
