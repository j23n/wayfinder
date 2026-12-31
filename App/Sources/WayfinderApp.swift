import SwiftUI

@main
struct WayfinderApp: App {
    @State private var model: AppModel

    init() {
        PackProtocol.register()
        #if DEBUG
        _model = State(initialValue: ProcessInfo.processInfo.arguments.contains("-tour") ? .forTour() : AppModel())
        #else
        _model = State(initialValue: AppModel())
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.light)
                .tint(Theme.accent)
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
        return AppModel(support: folder, defaults: defaults)
    }
}
#endif
