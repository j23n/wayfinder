import SwiftUI
import UniformTypeIdentifiers

@main
struct WayfinderApp: App {
    @StateObject private var regions = RegionStore.shared
    @StateObject private var bookmarks = BookmarkStore.shared
    @StateObject private var reviews = ReviewStore.shared
    @StateObject private var catalog = RegionCatalog()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            TabView {
                MapScreen()
                    .tabItem { Label("Map", systemImage: "map") }
                RegionsScreen()
                    .tabItem { Label("Regions", systemImage: "arrow.down.circle") }
                SavedScreen()
                    .tabItem { Label("Saved", systemImage: "bookmark") }
                SettingsScreen()
                    .tabItem { Label("Settings", systemImage: "gearshape") }
            }
            .environmentObject(regions)
            .environmentObject(bookmarks)
            .environmentObject(reviews)
            .environmentObject(catalog)
            .onOpenURL { url in
                guard ["wayfinderpack", "zip"].contains(url.pathExtension.lowercased()) else { return }
                Task.detached(priority: .userInitiated) {
                    _ = try? regions.install(packURL: url)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    Task { await reviews.syncOutbox() }   // flush offline review queue
                }
            }
        }
    }
}

// MARK: - Saved

struct SavedScreen: View {
    @EnvironmentObject var bookmarks: BookmarkStore

    var body: some View {
        NavigationStack {
            List {
                ForEach(bookmarks.bookmarks) { bookmark in
                    VStack(alignment: .leading) {
                        Text(bookmark.name).font(.headline)
                        Text(String(format: "%.4f, %.4f", bookmark.latitude, bookmark.longitude))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onDelete { indexSet in
                    for i in indexSet { bookmarks.remove(id: bookmarks.bookmarks[i].id) }
                }
            }
            .navigationTitle("Saved")
            .toolbar {
                Button("Export KML") {
                    if let kml = try? bookmarks.exportKML() {
                        let url = FileManager.default.temporaryDirectory
                            .appendingPathComponent("wayfinder-bookmarks.kml")
                        try? kml.write(to: url, atomically: true, encoding: .utf8)
                    }
                }
            }
        }
    }
}

// MARK: - Settings

struct SettingsScreen: View {
    var body: some View {
        NavigationStack {
            List {
                Section("About") {
                    LabeledContent("Map data", value: "© OpenStreetMap contributors")
                    LabeledContent("Routing", value: "Valhalla · on-device")
                    LabeledContent("Reviews", value: "ATProto · user-owned")
                    LabeledContent("Version", value: "0.1.0")
                }
                Section {
                    Text("All maps, search, and routing run on your device. Nothing is sent anywhere except reviews you choose to publish to your own ATProto account.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
        }
    }
}

extension UTType {
    /// The exported type for .wayfinderpack region bundles (falls back to zip).
    static var wayfinderPack: UTType {
        UTType(filenameExtension: "wayfinderpack") ?? .zip
    }
}
