import SwiftUI

@main
struct WatchApp: App {
    @State private var model: WatchModel
    @Environment(\.scenePhase) private var phase

    init() {
        #if DEBUG
        let model = ProcessInfo.processInfo.arguments.contains("-tour") ? WatchModel.forTour() : WatchModel()
        #else
        let model = WatchModel()
        #endif
        _model = State(initialValue: model)
        model.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(Theme.pink)
                .onChange(of: phase, initial: true) { model.isActive = phase == .active }
        }
    }
}
