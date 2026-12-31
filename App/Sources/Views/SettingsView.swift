import SwiftUI
import SyncKitUI
import UniformTypeIdentifiers
import WayfinderKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            List {
                Section("Accounts") {
                    NavigationLink { AccountView() } label: { account("AT Protocol", "To post reviews", model.community.handle.map { "@" + $0 }) }
                    if Community.canFix { NavigationLink { MapAccountView() } label: { account("OpenStreetMap", "To fix place information", model.community.mapper) } }
                }
                Section("Saved places") {
                    NavigationLink { ListsView() } label: { LabeledContent("Lists", value: "\(model.store.saved.lists.count)") }
                    NavigationLink { SyncPage() } label: {
                        if let sync = model.sync.model { SyncStatusRow(model: sync) } else { Text("Sync") }
                    }
                }
                Section("Offline maps") {
                    NavigationLink { MapsView() } label: { LabeledContent("Maps on this device", value: size(model.library.bytes)) }
                }
                Section {
                    choice("Start directions with", $settings.mode, TravelMode.allCases.map { ($0, $0.label) })
                    choice("Distances", $settings.miles, [(false, "Kilometers"), (true, "Miles")])
                }
                Section { NavigationLink("About") { AboutView() } }
            }
            .foregroundStyle(Theme.ink)
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", role: .confirm) { dismiss() } } }
        }
    }

    private func account(_ title: String, _ use: String, _ name: String?) -> some View {
        LabeledContent { Text(name ?? "Sign in").lineLimit(1) } label: {
            Text(title)
            Text(use)
        }
    }

    private func choice<V: Hashable>(_ title: String, _ value: Binding<V>, _ all: [(V, String)]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
            Picker(title, selection: value) { ForEach(all, id: \.0) { Text($0.1).tag($0.0) } }.pickerStyle(.segmented)
        }
        .padding(.vertical, 4)
    }
}

private func size(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style: .file)) }

private struct MapsView: View {
    @Environment(AppModel.self) private var model
    @State private var isAdding = false
    @State private var problem = ""

    var body: some View {
        List {
            Section {
                ForEach(model.library.packs) { pack in
                    NavigationLink { MapDetail(pack: pack) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pack.info.name)
                            Text("\(size(pack.info.bytes)), map data from \(day(pack.info.date))").font(.subheadline).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
            Section { Button("Add from a folder…") { isAdding = true }.foregroundStyle(Theme.transit) }
        }
        .foregroundStyle(Theme.ink)
        .navigationTitle("Maps on this device")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $isAdding, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            do { _ = try model.library.add(from: url) } catch Pack.Problem.needsNewerApp { problem = "This map needs a newer version of Wayfinder." } catch { problem = "This folder isn’t a Wayfinder map." }
        }
        .alert(problem, isPresented: .init(get: { !problem.isEmpty }, set: { if !$0 { problem = "" } })) { Button("OK") {} }
    }
}

private func day(_ text: String) -> String {
    (try? Date(text, strategy: .iso8601.year().month().day()))?.formatted(date: .long, time: .omitted) ?? text
}

private struct MapDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let pack: Pack
    @State private var isAsking = false

    private static let parts = [("map", "Map"), ("places", "Search"), ("directions", "Walk, bike and car directions"), ("timetable", "Public transport timetable")]

    var body: some View {
        List {
            Section { LabeledContent("Map data from", value: day(pack.info.date)) }
            Section("Parts") {
                ForEach(Self.parts, id: \.0) { key, label in if let bytes = pack.info.sizes[key] { LabeledContent(label, value: size(bytes)) } }
            }
            if let feeds = pack.timetable?.feeds, !feeds.isEmpty {
                Section {
                    ForEach(feeds, id: \.name) { LabeledContent($0.name, value: "until " + day($0.last)) }
                } header: { Text("Timetables") } footer: { Text("After a timetable's last day, the app shows the times of its last week.") }
            }
            Section {
                Button("Show on the map") { model.showsSettings = false; model.goHome(); model.look(at: pack) }.foregroundStyle(Theme.transit)
                if pack.isBuiltIn { Text("This map comes with the app.").foregroundStyle(Theme.muted) } else { Button("Delete map") { isAsking = true }.foregroundStyle(Theme.red) }
            }
        }
        .foregroundStyle(Theme.ink)
        .navigationTitle(pack.info.name)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete \(pack.info.name)?", isPresented: $isAsking, titleVisibility: .visible) {
            Button("Delete map", role: .destructive) { try? model.library.delete(pack); dismiss() }
        } message: { Text("Saved places and reviews stay.") }
    }
}

private struct ListsView: View {
    @Environment(AppModel.self) private var model
    @State private var isNaming = false
    @State private var isImporting = false
    @State private var name = ""
    @State private var renamed: SavedList?
    @State private var message = ""

    var body: some View {
        List {
            if let sync = model.sync.model {
                SyncProgressView(model: sync)
                SyncOfferView(model: sync)
            }
            Section {
                ForEach(model.store.saved.lists) { list in
                    let count = model.store.saved.places(in: list).count
                    LabeledContent(list.name, value: count == 1 ? "1 place" : "\(count) places")
                        .swipeActions {
                            if model.store.saved.lists.count > 1 { Button("Delete", role: .destructive) { model.store.saved.remove(list) } }
                            Button("Rename") { renamed = list; name = list.name; isNaming = true }
                        }
                }
                Button("New list…") { renamed = nil; name = ""; isNaming = true }.foregroundStyle(Theme.transit)
            }
            Section {
                Button("Import places…") { isImporting = true }.foregroundStyle(Theme.transit)
                if !model.store.saved.all.isEmpty { ShareLink("Export places", item: Export(saved: model.store.saved), preview: SharePreview("Wayfinder places")).labelStyle(.titleOnly).foregroundStyle(Theme.transit) }
            } footer: { Text("Reads GeoJSON and KML, from this app and others.") }
        }
        .foregroundStyle(Theme.ink)
        .navigationTitle("Lists")
        .navigationBarTitleDisplayMode(.inline)
        .alert(renamed == nil ? "New list" : "Rename list", isPresented: $isNaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { if let renamed { model.store.saved.rename(renamed, to: name) } else { model.store.saved.add(listNamed: name) } }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.json, .xml, UTType(filenameExtension: "geojson") ?? .json, UTType(filenameExtension: "kml") ?? .xml]) { result in
            guard case .success(let url) = result else { return }
            let open = url.startAccessingSecurityScopedResource()
            defer { if open { url.stopAccessingSecurityScopedResource() } }
            do {
                let new = try model.store.saved.add(from: Data(contentsOf: url))
                message = new == 1 ? "1 place added" : "\(new) places added"
            } catch { message = "There are no places in this file." }
        }
        .alert(message, isPresented: .init(get: { !message.isEmpty }, set: { if !$0 { message = "" } })) { Button("OK") {} }
    }
}

/// SyncKit's page, which every j23n app has.
private struct SyncPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let sync = model.sync.model {
            SyncView(model: sync)
        } else if let problem = model.sync.problem {
            SyncOpeningFailureView(app: SyncStore.info, error: problem) { Task { await model.sync.start() } } startAgain: { Task { await model.sync.startAgain() } }
                .navigationTitle("Sync")
        } else {
            ProgressView().navigationTitle("Sync")
        }
    }
}

private struct Export: Transferable {
    let saved: Saved

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: UTType(filenameExtension: "geojson") ?? .json) { try $0.saved.geoJSON() }.suggestedFileName("Wayfinder places.geojson")
    }
}

private struct AboutView: View {
    var body: some View {
        List {
            Section {
                LabeledContent("Version", value: "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))")
            }
            Section("Map data") {
                if let url = URL(string: "https://www.openstreetmap.org/copyright") { Link("© OpenStreetMap contributors", destination: url) }
                LabeledContent("License", value: "ODbL 1.0")
                if let url = URL(string: "https://docs.overturemaps.org/attribution/") { Link("Towns from Overture Maps Foundation, ODbL 1.0, with names from Esri Community Maps and LINZ, CC BY 4.0", destination: url) }
                if let url = URL(string: "https://github.com/tilezen/joerd/blob/master/docs/attribution.md") { Link("Heights from Terrain Tiles by Mapzen", destination: url) }
            }
            Section("Timetables") {
                Text("ZOU! and Orizo, Licence Ouverte 2.0")
                Text("TPER and Marconi Express, CC BY 3.0 IT")
                Text("Trenitalia, from Italy's National Access Point")
            }
            Section("Made with") {
                Text("MapLibre Native, BSD 2-Clause")
                Text("Valhalla, MIT")
                Text("nigiri with cista, ctx, date, fmt, geo, unordered_dense and utl, MIT")
                Text("OpenTelemetry C++, Apache 2.0")
                Text("opening-hours-rs and its libraries, MIT or Apache 2.0")
                Text("Noto Sans, SIL Open Font License")
                Text("Natural Earth, public domain")
                Text("SQLCipher, BSD 3-Clause")
                Text("Automerge, MIT")
                Text("Swift Crypto, Apache 2.0")
            }
        }
        .foregroundStyle(Theme.ink)
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}
