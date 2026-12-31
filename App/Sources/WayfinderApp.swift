import SwiftUI

@main
struct WayfinderApp: App {
    @State private var model: AppModel
    @Environment(\.scenePhase) private var phase
    @UIApplicationDelegateAdaptor private var pushes: PushListener

    init() {
        PackProtocol.register()
        #if DEBUG
        let model = ProcessInfo.processInfo.arguments.contains("-tour") ? AppModel.forTour() : AppModel()
        #else
        let model = AppModel()
        #endif
        _model = State(initialValue: model)
        PushListener.sync = { await model.sync.syncAfterPush() }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.light)
                .tint(Theme.accent)
                .task { await model.sync.start() }
                .onChange(of: phase, initial: true) { model.sync.setActive(phase == .active) }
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
        return AppModel(support: folder, defaults: defaults) { _ in .folder(folder.appending(path: "Cloud"), deviceName: "iPhone") }
    }
}
#endif
