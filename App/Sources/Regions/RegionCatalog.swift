import Foundation

/// One entry of the remote region catalog (`regions.json`, format in
/// docs/regions.example.json). The app fetches this list, shows it in the
/// Regions tab, and offers install/download.
public struct RegionOffer: Codable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var packURL: URL
    public var sha256: String
    public var bytes: Int64
    public var boundingBox: [Double]?
    public var osmDataTimestamp: Date?

    public init(id: String, name: String, packURL: URL, sha256: String,
                bytes: Int64, boundingBox: [Double]? = nil, osmDataTimestamp: Date? = nil) {
        self.id = id
        self.name = name
        self.packURL = packURL
        self.sha256 = sha256
        self.bytes = bytes
        self.boundingBox = boundingBox
        self.osmDataTimestamp = osmDataTimestamp
    }
}

/// Fetches the region catalog from its index URL. The default points at this
/// repository's `regions.json`; publish packs as GitHub release assets (or any
/// static host) and list them there — see docs/regions.example.json.
@MainActor
public final class RegionCatalog: ObservableObject {
    @Published public private(set) var offers: [RegionOffer] = []
    @Published public private(set) var isLoading = false
    @Published public private(set) var lastError: String?

    /// Replace with your own host if you fork the app.
    public static let defaultIndexURL =
        URL(string: "https://raw.githubusercontent.com/j23n/wayfinder/main/regions.json")!

    private let indexURL: URL
    private let session: URLSession

    public init(indexURL: URL = RegionCatalog.defaultIndexURL) {
        self.indexURL = indexURL
        session = URLSession(configuration: .ephemeral)
    }

    public func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let (data, response) = try await session.data(from: indexURL)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            offers = try JSONDecoder.dateAware.decode([RegionOffer].self, from: data)
            lastError = nil
        } catch {
            lastError = "Could not load the region catalog: \(error.localizedDescription)"
        }
    }
}

/// Drives one pack download + install at a time, publishing progress for the UI.
@MainActor
public final class RegionInstaller: ObservableObject {
    public struct ActiveDownload: Identifiable {
        public var id: String { offer.id }
        public var offer: RegionOffer
        public var bytesWritten: Int64
        public var totalBytes: Int64
        public var error: String?
        public var fraction: Double {
            totalBytes > 0 ? Double(bytesWritten) / Double(totalBytes) : 0
        }
    }

    @Published public private(set) var active: ActiveDownload?
    @Published public private(set) var installedID: String?

    private let downloader = RegionDownloader()
    private let store: RegionStore

    public init(store: RegionStore = .shared) {
        self.store = store
    }

    public func install(_ offer: RegionOffer) async {
        guard active == nil else { return }
        set(offer, bytesWritten: 0, totalBytes: offer.bytes, error: nil)
        do {
            let local = try downloadDestination(for: offer)
            try await downloader.download(from: offer.packURL, to: local,
                                          expectedSHA256: offer.sha256,
                                          expectedBytes: offer.bytes) { [weak self] written, total in
                Task { @MainActor in
                    guard let self, let current = self.active, current.id == offer.id else { return }
                    self.set(offer, bytesWritten: written,
                             totalBytes: total ?? offer.bytes, error: nil)
                }
            }
            let region = try store.install(packURL: local)
            try? ReviewStore.shared.importSnapshot(from: region)
            try? FileManager.default.removeItem(at: local)
            installedID = region.id
            active = nil
        } catch {
            set(offer, bytesWritten: active?.bytesWritten ?? 0,
                totalBytes: offer.bytes, error: error.localizedDescription)
        }
    }

    public func dismissError() {
        active = nil
    }

    private func set(_ offer: RegionOffer, bytesWritten: Int64, totalBytes: Int64, error: String?) {
        active = ActiveDownload(offer: offer, bytesWritten: bytesWritten,
                                totalBytes: totalBytes, error: error)
    }

    private func downloadDestination(for offer: RegionOffer) throws -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let downloads = docs.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        return downloads.appendingPathComponent("\(offer.id).wayfinderpack")
    }
}
