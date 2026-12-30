import SwiftUI

@main
struct WayfinderApp: App {
    @StateObject private var regions = RegionStore.shared
    @StateObject private var bookmarks = try? BookmarkStore.shared
    @StateObject private var reviews = try? ReviewStore.shared

    var body: some Scene {
        WindowGroup {
            TabView {
                MapScreen()
                    .tabItem { Label("Map", systemImage: "map") }
                SavedScreen()
                    .tabItem { Label("Saved", systemImage: "bookmark") }
                SettingsScreen()
                    .tabItem { Label("Settings", systemImage: "gearshape") }
            }
            .environmentObject(regions)
            .environmentObject(bookmarks ?? BookmarkStorePlaceholder.shared)
            .environmentObject(reviews ?? ReviewStorePlaceholder.shared)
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
    @EnvironmentObject var regions: RegionStore
    @State private var packURL: URL?

    var body: some View {
        NavigationStack {
            List {
                Section("Offline regions") {
                    ForEach(regions.regions) { region in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(region.manifest.name)
                                Text(ByteCountFormatter.string(fromByteCount: region.totalBytes,
                                                               countStyle: .file))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Remove") { try? regions.remove(region) }
                                .foregroundStyle(.red)
                        }
                    }
                    if regions.regions.isEmpty {
                        Text("No regions installed").foregroundStyle(.secondary)
                    }
                }
                Section("About") {
                    LabeledContent("Map data", value: "© OpenStreetMap contributors")
                    LabeledContent("Reviews", value: "ATProto · user-owned")
                }
            }
            .navigationTitle("Settings")
            .fileImporter(isPresented: .constant(false), allowedContentTypes: [.zip]) { _ in }
        }
    }
}

/// Fallbacks so the app still runs if a store failed to open.
private final class BookmarkStorePlaceholder: ObservableObject {
    static let shared = BookmarkStorePlaceholder()
    @Published var bookmarks: [Bookmark] = []
    func remove(id: UUID) {}
    func exportKML() throws -> String { "" }
}
private final class ReviewStorePlaceholder: ObservableObject {
    static let shared = ReviewStorePlaceholder()
    @Published var outboxCount = 0
}
