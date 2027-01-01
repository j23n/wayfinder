import CoreLocation
import SwiftUI
import WayfinderKit

@main
struct WayfinderApp: App {
    @State private var model: AppModel
    private let watch: WatchLink
    @Environment(\.scenePhase) private var phase
    @UIApplicationDelegateAdaptor private var pushes: PushListener

    init() {
        PackProtocol.register()
        #if PROFILE
        let model = Profile.scenario == nil ? AppModel() : Profile.model()
        #elseif DEBUG
        let model = ProcessInfo.processInfo.arguments.contains("-tour") ? AppModel.forTour() : AppModel()
        #else
        let model = AppModel()
        #endif
        _model = State(initialValue: model)
        watch = WatchLink(model)
        // Here and not in a view, because the watch also starts the app when it isn't on screen
        if !ProcessInfo.processInfo.arguments.contains("-tour"), !ProcessInfo.processInfo.arguments.contains("-profile") { watch.start() }
        PushListener.sync = { await model.sync.syncAfterPush() }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.light)
                .tint(Theme.accent)
                .task { if !ProcessInfo.processInfo.arguments.contains("-profile") { await model.sync.start() } }
                .onOpenURL { url in if url.isFileURL { Task { await model.open(file: url) } } else if let link = MapLink(url) { model.open(link) } }
                .onChange(of: phase, initial: true) {
                    model.sync.setActive(phase == .active)
                    model.downloads.setActive(phase == .active)
                    model.setActive(phase == .active)
                }
        }
    }
}

#if DEBUG
extension AppModel {
    /// A fresh start for the UI tests, which can't touch what the person saved.
    static func forTour() -> AppModel {
        let folder = URL.temporaryDirectory.appending(path: "tour")
        try? FileManager.default.removeItem(at: folder)
        let defaults = UserDefaults(suiteName: "tour") ?? .standard
        defaults.removePersistentDomain(forName: "tour")
        defaults.set(false, forKey: "voice")
        defaults.set(false, forKey: "miles")
        let environment = ProcessInfo.processInfo.environment
        let maps = environment["WAYFINDER_MAPS"].flatMap(URL.init) ?? folder.appending(path: "maps.json")
        // The maps that the tests bring, unless they want to see a new person's start
        if let source = environment["WAYFINDER_PACKS"].map({ URL(filePath: $0) }) {
            let place = folder.appending(path: "Maps")
            try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            for id in (try? FileManager.default.contentsOfDirectory(atPath: source.path)) ?? [] {
                try? FileManager.default.createSymbolicLink(at: place.appending(path: id), withDestinationURL: source.appending(path: id))
            }
        }
        let offline = URLSessionConfiguration.ephemeral
        offline.protocolClasses = [NoConnection.self]
        let osm = OpenStreetMap(keychain: TourSecrets(mapper: environment["WAYFINDER_MAPPER"]), web: URLSession(configuration: offline))
        let model = AppModel(support: folder, defaults: defaults, location: LocationService(isLive: false), maps: maps, osm: osm) { _ in .folder(folder.appending(path: "Cloud"), deviceName: "iPhone") }
        if let place = environment["WAYFINDER_LOCATION"]?.split(separator: ",").compactMap({ Double($0) }), place.count == 2 { model.location.received(CLLocation(latitude: place[0], longitude: place[1])) }
        return model
    }
}

/// Signs the tests in to OpenStreetMap with a made-up name.
private struct TourSecrets: Secrets {
    let mapper: String?

    func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? { mapper.map { OpenStreetMap.Session(user: $0, token: "") } as? T }
    func write<T: Encodable>(_ value: T?, _ name: String) -> Bool { true }
}

/// Keeps the tests away from the real OpenStreetMap.
private final class NoConnection: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
#endif
