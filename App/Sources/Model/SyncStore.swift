import Foundation
import Observation
import os
import SyncKit
import SyncKitUI
import UIKit
import WayfinderKit

/// Keeps the saved places the same on all of the person's devices, end-to-end encrypted (docs/sync.md). It's off until
/// they turn it on, and the places are in the app's own file (``SavedStore``) either way.
@MainActor @Observable
final class SyncStore {
    static let info = SyncAppInfo(name: "Wayfinder", tagline: "Find your way without a connection", content: "saved places", isPlural: true,
                                  isInBackups: true, keepsOwnLibrary: true, takesEditsEarly: true)

    /// Where a device syncs, and where it keeps its keys.
    struct Backend: Sendable {
        var cloud: CloudKitObjectStore?
        var objects: any ObjectStore
        var places: SyncPlaceStore?
        var secrets: any SecretStore
        var deviceName: String
        var usesEnclave = true
    }

    /// What SyncKit's screens show. `nil` until sync's own files are open.
    private(set) var model: SyncModel?
    /// Why they couldn't be opened.
    private(set) var problem: (any Error)?

    @ObservationIgnored private let store: SavedStore
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let place: (URL) -> Backend
    @ObservationIgnored private(set) var service: SavedService?
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var isSubscribed = false
    @ObservationIgnored private var opening: Task<Void, Never>?
    /// Whether the saved places are changing because another device changed them.
    @ObservationIgnored private var isTaking = false
    /// The last hand-over that was started. Each waits for the one before.
    @ObservationIgnored private var handover: Task<Void, any Error>?
    nonisolated fileprivate static let log = Logger(subsystem: "com.j23n.wayfinder", category: "sync")

    /// - Parameters:
    ///   - folder: everything about sync on this device. It isn't in the device's backups.
    ///   - place: makes the store, given a folder for its own files.
    init(store: SavedStore, folder: URL, defaults: UserDefaults, place: @escaping (URL) -> Backend) {
        (self.store, self.folder, self.defaults, self.place) = (store, folder, defaults, place)
    }

    // MARK: Opening

    /// Opens sync's files, hands over what was saved before, and syncs.
    func start() async {
        guard model == nil else { return }
        if let opening { return await opening.value }
        let opening = Task { await open() }
        self.opening = opening
        await opening.value
        self.opening = nil
    }

    private func open() async {
        do {
            var folder = folder
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            let place = place(folder)
            let engine = try await Self.engine(folder.appending(path: "Engine"), place, deviceKind: SyncText.deviceKind)
            let service = SavedService(engine: engine, cloud: place.cloud, places: place.places, host: self)
            self.service = service
            problem = nil
            try await exchange()
            let model = SyncModel(app: Self.info, service: service, defaults: defaults)
            self.model = model
            store.onChange = { [weak self] in self?.changed() }
            await model.start()
            model.setActive(isActive)
        } catch {
            Self.log.error("Sync can't be opened: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
            (service, problem) = (nil, error)
        }
    }

    /// Away from the main thread, because it opens a database.
    @concurrent private static func engine(_ folder: URL, _ place: Backend, deviceKind: String) async throws -> SyncEngine {
        try SyncEngine(app: SyncDocuments.app, folder: folder, store: place.objects, secrets: place.secrets, deviceName: place.deviceName, deviceKind: deviceKind,
                       usesEnclave: place.usesEnclave)
    }

    /// Deletes sync's files, for good, after they can't be read any more. The saved places stay.
    func startAgain() async {
        guard problem != nil else { return }
        try? FileManager.default.removeItem(at: folder)
        await start()
    }

    /// Syncs at once and every minute while the app is in front.
    func setActive(_ isActive: Bool) {
        self.isActive = isActive
        model?.setActive(isActive)
        if isActive, problem != nil { Task { await start() } }
    }

    /// iCloud said that another device wrote something. The app may have been started for it.
    func syncAfterPush() async {
        await start()
        await model?.syncWithFiles()
    }

    /// Has iCloud tell this device about changes. The person isn't asked, because these pushes show nothing.
    fileprivate func subscribe() async {
        guard !isSubscribed, let service, let cloud = service.cloud, service.places?.isCloud != false else { return }
        isSubscribed = true
        do { try await cloud.subscribe() } catch { isSubscribed = false }
        UIApplication.shared.registerForRemoteNotifications()
    }

    // MARK: Passing changes on

    private func changed() {
        guard !isTaking else { return }
        Task {
            do { try await exchange() } catch { Self.log.error("Saved places weren't handed to sync: \(String(describing: type(of: error)), privacy: .public)") }
            if model?.isOn == true { model?.requestSync() }
        }
    }

    /// Gives SyncKit what the person changed since the last time, and takes over what it has from other devices.
    func exchange() async throws {
        let before = handover
        let task = Task {
            _ = await before?.result
            try await exchangeNow()
        }
        handover = task
        try await task.value
    }

    private func exchangeNow() async throws {
        // While a joined library arrives, SyncKit takes no edits, and has only some of it.
        guard let service, await service.phase != .catchingUp else { return }
        let documents = SyncDocuments(engine: service.engine), here = store.saved
        try await documents.write(here.changes(since: handed))
        let all = try await documents.read()
        // The person may have changed something meanwhile. Its own hand-over is waiting already.
        let new = all.applying(store.saved.changes(since: here)).completed
        // In this order: a stop in between only hands over the same again.
        isTaking = true
        store.saved = new
        isTaking = false
        if handed != all { handed = all }
    }

    /// The saved places as SyncKit had them the last time.
    private var handed: Saved {
        get { (try? Data(contentsOf: folder.appending(path: "handed.json"))).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved(lists: [], places: []) }
        set {
            do { try JSONEncoder().encode(newValue).write(to: folder.appending(path: "handed.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) } catch {
                Self.log.error("What was handed to sync can't be noted")
            }
        }
    }

    fileprivate var contents: SyncContents? {
        let count = store.saved.all.count, trails = store.saved.trails.count
        if trails > 0 { return SyncContents(Saved.count(places: count, trails: trails)) }
        return count == 0 ? nil : SyncContents(count == 1 ? "1 saved place" : "\(count) saved places")
    }
}

/// What SyncKit's screens ask of the app.
struct SavedService: SyncService {
    let engine: SyncEngine
    let cloud: CloudKitObjectStore?
    let places: SyncPlaceStore?
    let host: SyncStore

    func contents() async -> SyncContents? { await host.contents }
    func title(of id: EntityID) async -> String? { await SyncDocuments(engine: engine).title(of: id) }

    func apply(_ report: SyncReport) async throws {
        try await host.exchange()
        if await phase == .on { await host.subscribe() }
    }

    func reload() async throws { try await host.exchange() }

    func failed(_ work: SyncWork, _ error: any Error) async {
        SyncStore.log.notice("Sync didn't work: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
    }
}

// MARK: - Where it syncs

extension SyncStore.Backend {
    /// iCloud, or a folder or account that the person chose. Every device looks for the folder's name: never change it.
    @MainActor static func chosen(folder: URL, defaults: UserDefaults) -> SyncStore.Backend {
        let secrets = KeychainSecretStore(service: "com.j23n.wayfinder.sync"), name = UIDevice.current.name
        // CloudKit stops an app that isn't signed for iCloud, such as one built for tests.
        let isSigned = (Bundle.main.object(forInfoDictionaryKey: "SyncSigning") as? String)?.hasPrefix("YES ") == true
        let cloud = isSigned ? CloudKitObjectStore(container: "iCloud." + (Bundle.main.bundleIdentifier ?? ""), folder: folder.appending(path: "Engine"), secrets: secrets) : nil
        // Google Drive and OneDrive appear once the app has a client ID from each.
        let services = SyncServices(googleClientID: nil, microsoftClientID: nil, microsoftRedirect: nil, folder: folder.appending(path: "Service"),
                                    secrets: secrets, deviceName: "Wayfinder (\(name))")
        let places = SyncPlaceStore(cloud: cloud, folderName: "Wayfinder Sync", reach: PickedFolderReach(), services: services, defaults: defaults)
        return .init(cloud: cloud, objects: places, places: places, secrets: secrets, deviceName: name)
    }

    /// A folder on this device, for tests.
    @MainActor static func folder(_ url: URL, deviceName: String) -> SyncStore.Backend {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return .init(objects: FolderObjectStore(folder: url), secrets: SecretsInMemory(), deviceName: deviceName, usesEnclave: false)
    }
}

private final class SecretsInMemory: SecretStore {
    private let values = OSAllocatedUnfairLock(initialState: [String: Data]())
    func read(_ name: String) throws -> Data? { values.withLock { $0[name] } }
    func write(_ name: String, _ data: Data) throws { values.withLock { $0[name] = data } }
    func remove(_ name: String) throws { values.withLock { $0[name] = nil } }
}

/// Hears iCloud's silent pushes, which say that another device wrote something.
@MainActor
final class PushListener: NSObject, UIApplicationDelegate {
    /// The app sets it as it starts, also when it's started for a push.
    static var sync: (@MainActor () async -> Void)?

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        guard let sync = Self.sync else { return .noData }
        await sync()
        return .newData
    }

    /// Maps have arrived while the app wasn't open. The app has gone on with them as it started (Downloads.swift).
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        Downloads.eventsHandled = completionHandler
    }
}
