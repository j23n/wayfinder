import SwiftUI
import SyncKitUI
import UniformTypeIdentifiers
import WayfinderKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var path: [Page] = []

    private enum Page { case maps }

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack(path: $path) {
            List {
                Section("Accounts") {
                    NavigationLink { ReviewerView() } label: { account("Mangrove", "To post reviews with stars", model.community.reviewer.map { $0.isEmpty ? "No name" : $0 }) }
                    NavigationLink { AccountView() } label: { account("AT Protocol", "To post reviews on cartes.app", model.community.handle.map { "@" + $0 }) }
                    if Community.canFix { NavigationLink { MapAccountView() } label: { account("OpenStreetMap", "To fix and add places", model.community.mapper) } }
                }
                Section("Saved places") {
                    NavigationLink("Import and export") { TransferView() }
                    NavigationLink { SyncPage() } label: {
                        if let sync = model.sync.model { SyncStatusRow(model: sync) } else { Text("Sync") }
                    }
                }
                Section("Offline maps") {
                    NavigationLink(value: Page.maps) { LabeledContent("Maps", value: size(model.library.bytes)) }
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
            .navigationDestination(for: Page.self) { _ in MapsView() }
        }
        .onAppear {
            if model.opensMaps { path = [.maps] }
            model.opensMaps = false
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

private func size(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style: .file, spellsOutZero: false)) }

/// The countries with their maps.
private struct MapsView: View {
    @Environment(AppModel.self) private var model
    @State private var isAdding = false
    @State private var problem = ""

    var body: some View {
        @Bindable var settings = model.settings
        let downloads = model.downloads
        let countries = downloads.countries, updates = downloads.updates
        let isHere = { (country: MapCountry) in !country.here.isEmpty || model.library.networks.contains { $0.info.country == country.name } }
        let here = countries.filter(isHere), more = countries.filter { !isHere($0) }
        let waiting = updates.filter { downloads.states[$0.id] == nil }
        List {
            Section("On this device") {
                ForEach(here) { CountryRow(country: $0, updates: updates) }
                if here.isEmpty { Text("There are no offline maps on this device.").foregroundStyle(Theme.muted) }
                if let first = waiting.first {
                    Button("Update \(waiting.count == 1 ? first.info.title : "\(waiting.count) maps") (\(size(waiting.reduce(0) { $0 + downloads.size(of: $1) })))") {
                        for map in waiting { downloads.start(map) }
                    }
                    .foregroundStyle(Theme.transit)
                }
            }
            Section {
                ForEach(more) { CountryRow(country: $0, updates: updates) }
                if downloads.maps == nil { MissingList() } else if more.isEmpty { Text("There are no maps of other countries yet.").foregroundStyle(Theme.muted) }
            } header: { Text(here.isEmpty ? "Countries" : "More countries") } footer: { Text(DownloadRow.note) }
            Section {
                Toggle("Use mobile data", isOn: $settings.usesMobileData).onChange(of: settings.usesMobileData) { downloads.dataUseChanged() }
            } footer: { Text("When this is off, maps are only downloaded on Wi-Fi.") }
            Section { Button("Add from a folder…") { isAdding = true }.foregroundStyle(Theme.transit) }
        }
        .foregroundStyle(Theme.ink)
        .navigationTitle("Offline maps")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", role: .confirm) { model.showsSettings = false } } }
        .task { await downloads.load() }
        .refreshable { await downloads.load() }
        .fileImporter(isPresented: $isAdding, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            do { try model.library.add(from: url) } catch Pack.Problem.needsNewerApp { problem = "This map needs a newer version of Wayfinder." } catch { problem = "This folder isn’t a Wayfinder map." }
        }
        .alert(problem, isPresented: .init(get: { !problem.isEmpty }, set: { if !$0 { problem = "" } })) { Button("OK") {} }
    }
}

/// Leads to a country's maps, and says how many there are and what happens with them.
private struct CountryRow: View {
    @Environment(AppModel.self) private var model
    let country: MapCountry
    let updates: [Catalog.Map]

    var body: some View {
        NavigationLink { CountryView(name: country.name) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(country.name)
                Text(count).font(.subheadline).foregroundStyle(Theme.muted)
                if let news { Text(news.text).font(.subheadline).foregroundStyle(news.color) }
            }
        }
    }

    private var count: String {
        let here = country.here.count, all = here + country.others.count
        if all == 0 { return "Main roads and trains" }
        let maps = here == 0 || here == all ? Self.maps(all) : "\(here) of \(Self.maps(all))"
        return here == 0 ? maps : "\(maps), \(size(country.bytes))"
    }

    private var news: (text: String, color: Color)? {
        let networks = model.library.networks.map(\.info) + model.downloads.otherNetworks.map(\.info)
        let ids = Set(country.here.map(\.id) + country.others.map(\.id) + networks.filter { $0.country == country.name }.map(\.id)), states = ids.compactMap { model.downloads.states[$0] }
        let stopped = states.count { if case .failed = $0 { true } else { false } }, new = updates.count { ids.contains($0.id) }
        if stopped > 0 { return (stopped == 1 ? "A download stopped" : "\(stopped) downloads stopped", Theme.red) }
        if !states.isEmpty { return ("Downloading \(Self.maps(states.count))", Theme.muted) }
        return new == 0 ? nil : (new == 1 ? "1 update" : "\(new) updates", Theme.accent)
    }

    private static func maps(_ count: Int) -> String { count == 1 ? "1 map" : "\(count) maps" }
}

/// One country's maps, to download and delete.
private struct CountryView: View {
    @Environment(AppModel.self) private var model
    let name: String

    var body: some View {
        let downloads = model.downloads
        let country = downloads.countries.first { $0.name == name } ?? MapCountry(name: name)
        let network = model.library.networks.first { $0.info.country == name }?.info, other = downloads.otherNetworks.first { $0.info.country == name }
        List {
            if !country.here.isEmpty {
                Section("On this device") {
                    ForEach(country.here) { info in
                        if let pack = model.library.pack(info.id) {
                            PackRow(pack: pack)
                            if let map = downloads.update(of: info) { DownloadRow(map: map, label: "Update") }
                        }
                    }
                }
            }
            if let network {
                Section {
                    HStack {
                        Text("Main roads and trains")
                        Spacer()
                        Text(size(network.bytes)).foregroundStyle(Theme.muted)
                    }
                    if let map = downloads.update(of: network) { DownloadRow(map: map, label: "Update") }
                    DeleteButton(info: network, label: "Delete")
                } footer: { Text(Self.about) }
            } else if let other {
                Section { OfferRow(map: other, name: "Main roads and trains") } footer: { Text(Self.about) }
            }
            Section {
                ForEach(country.regions) { region in if region.hasParts { RegionRow(region: region) } else { ForEach(region.maps) { OfferRow(map: $0, name: $0.info.name) } } }
                if downloads.maps == nil { MissingList() } else if country.others.isEmpty { Text(country.here.isEmpty ? "There are no maps of this country yet." : "You have all the maps of this country.").foregroundStyle(Theme.muted) }
            } header: { Text(country.here.isEmpty ? "Maps" : "More maps") } footer: { Text(DownloadRow.note) }
        }
        .foregroundStyle(Theme.ink)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", role: .confirm) { model.showsSettings = false } } }
    }

    private static let about = "For long trips through regions whose maps you don’t have. Each end of a trip still needs its own map."
}

/// A map to download.
private struct OfferRow: View {
    @Environment(AppModel.self) private var model
    let map: Catalog.Map
    let name: String

    var body: some View {
        let downloads = model.downloads
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                    if downloads.states[map.id] == nil { Text(size(downloads.size(of: map))).font(.subheadline).foregroundStyle(Theme.muted) }
                }
                .accessibilityElement(children: .combine)
                Spacer()
                if downloads.states[map.id] == nil {
                    Button("Download") { downloads.start(map) }.buttonStyle(.borderless).foregroundStyle(Theme.transit).accessibilityLabel("Download \(map.info.title)")
                }
            }
            if downloads.states[map.id] != nil { DownloadRow(map: map, label: "Download") }
        }
    }
}

/// A region that has several maps. It opens to show them.
private struct RegionRow: View {
    @Environment(AppModel.self) private var model
    let region: MapRegion

    var body: some View {
        let downloads = model.downloads, waiting = region.maps.filter { downloads.states[$0.id] == nil }, bytes = waiting.reduce(0) { $0 + downloads.size(of: $1) }
        let hasSome = model.library.packs.contains { $0.info.region == region.name }, coming = region.maps.count - waiting.count
        DisclosureGroup {
            if waiting.count > 1 {
                Button("Download \(hasSome || coming > 0 ? "the other \(waiting.count)" : "all \(waiting.count)") (\(size(bytes)))") { for map in waiting { downloads.start(map) } }.foregroundStyle(Theme.transit)
            }
            ForEach(region.maps) { OfferRow(map: $0, name: $0.info.name) }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(region.name)
                Text((hasSome ? "\(region.maps.count) more \(region.maps.count == 1 ? "map" : "maps")" : "\(region.maps.count) maps") + ", " + size(region.maps.reduce(0) { $0 + downloads.size(of: $1) }))
                    .font(.subheadline).foregroundStyle(Theme.muted)
                if coming > 0 { Text("Downloading \(coming == 1 ? "1 map" : "\(coming) maps")").font(.subheadline).foregroundStyle(Theme.muted) }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// A map on this device. It leads to its page.
private struct PackRow: View {
    let pack: Pack

    var body: some View {
        NavigationLink { MapDetail(id: pack.id) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pack.info.name)
                    Text(pack.info.region.map { "\($0), \(size(pack.info.bytes))" } ?? "\(size(pack.info.bytes)), from \(day(pack.info.date, .abbreviated))").font(.subheadline).foregroundStyle(Theme.muted)
                }
                Spacer()
                DeleteButton(info: pack.info, label: "Delete").buttonStyle(.borderless).accessibilityLabel("Delete \(pack.info.title)")
            }
        }
    }
}

/// Asks before it deletes a map or a network.
private struct DeleteButton: View {
    @Environment(AppModel.self) private var model
    let info: PackInfo
    let label: String
    var deleted: () -> Void = {}
    @State private var isAsking = false

    var body: some View {
        Button(label) { isAsking = true }.foregroundStyle(Theme.red)
            .confirmationDialog("Delete \(info.title)?", isPresented: $isAsking, titleVisibility: .visible) {
                Button(info.isNetwork ? "Delete" : "Delete map", role: .destructive) { try? model.downloads.delete(info.id); deleted() }
            } message: { Text("Saved places and reviews stay.") }
    }
}

/// Stands for the list of maps while it isn't there.
private struct MissingList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.downloads.couldNotLoad {
            Text("The list of maps couldn’t be loaded. Check your connection.").foregroundStyle(Theme.muted)
            Button("Try again") { Task { await model.downloads.load() } }.foregroundStyle(Theme.transit)
        } else { ProgressView().frame(maxWidth: .infinity) }
    }
}

/// Starts a map's download, and shows how far it is.
struct DownloadRow: View {
    static let note = "Maps come from GitHub, which sees your internet address and which map you download. Nothing else is sent for this."

    @Environment(AppModel.self) private var model
    let map: Catalog.Map
    let label: String

    var body: some View {
        let downloads = model.downloads
        switch downloads.states[map.id] {
        case nil:
            Button("\(label) (\(size(downloads.size(of: map))))") { downloads.start(map) }.foregroundStyle(Theme.transit)
                .accessibilityLabel("\(label) \(map.info.title), \(size(downloads.size(of: map)))")
        case .downloading(let done, let all):
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: Double(min(done, all)), total: Double(max(all, 1))).tint(Theme.accent)
                    TimelineView(.periodic(from: .now, by: 5)) { time in
                        Text(waits(at: time.date) ?? "\(size(done)) of \(size(all))").font(.footnote).monospacedDigit().foregroundStyle(Theme.muted)
                    }
                }
                .accessibilityElement(children: .combine)
                Button("Stop") { downloads.stop(map.id) }.buttonStyle(.borderless).foregroundStyle(Theme.transit).accessibilityLabel("Stop downloading \(map.info.title)")
            }
        case .opening:
            HStack(spacing: 10) {
                ProgressView()
                Text("Checking the map").foregroundStyle(Theme.muted)
            }
        case .failed(let problem):
            VStack(alignment: .leading, spacing: 8) {
                Text(text(problem)).font(.subheadline).foregroundStyle(Theme.red)
                HStack(spacing: 24) {
                    if problem != .needsNewerApp { Button("Try again") { downloads.start(map) } }
                    Button("Cancel") { downloads.stop(map.id) }
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Theme.transit)
            }
        }
    }

    private func waits(at now: Date) -> String? {
        switch model.downloads.link {
        case .none: "Waiting for a connection"
        case .metered where !model.settings.usesMobileData: "Waiting for Wi-Fi"
        default: model.downloads.isInLine(map.id) ? "Waiting for the other maps" : now.timeIntervalSince(model.downloads.lastNews[map.id] ?? now) > 15 ? "Waiting for GitHub to answer" : nil
        }
    }

    private func text(_ problem: Downloads.Problem) -> String {
        switch problem {
        case .connection: "The download stopped. Check your connection."
        case .missing: "This map isn’t available right now."
        case .damaged: "The map didn’t arrive in one piece."
        case .needsNewerApp: "This map needs a newer version of Wayfinder."
        case .space(let bytes): "There isn’t enough space. This map needs \(size(bytes)) while it’s being downloaded."
        }
    }
}

private func day(_ text: String, _ style: Date.FormatStyle.DateStyle = .long) -> String {
    (try? Date(text, strategy: .iso8601.year().month().day()))?.formatted(date: style, time: .omitted) ?? text
}

private struct MapDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: String

    private static let parts = [("map", "Map"), ("places", "Search"), ("trails", "Hiking and bike trails"), ("railways", "Metro, tram, train and boat lines"), ("directions", "Walk, bike and car directions"), ("timetable", "Public transport timetable"), ("articles", "Wikipedia articles and pictures")]

    var body: some View {
        // An update replaces the map while this page is open
        if let pack = model.library.pack(id) { page(pack) }
    }

    private func page(_ pack: Pack) -> some View {
        List {
            Section {
                LabeledContent("Map data from", value: day(pack.info.date))
                Button("Show on the map") { model.showsSettings = false; model.goHome(); model.look(at: pack) }.foregroundStyle(Theme.transit)
            }
            Section("Parts") {
                ForEach(Self.parts, id: \.0) { key, label in if let bytes = pack.info.sizes[key] { LabeledContent(label, value: size(bytes)) } }
            }
            if let feeds = pack.timetable?.feeds, !feeds.isEmpty {
                Section {
                    ForEach(feeds, id: \.name) { LabeledContent($0.name, value: "until " + day($0.last)) }
                } header: { Text("Timetables") } footer: { Text("After a timetable’s last day, the app shows the times of its last week.") }
            }
            Section {
                DeleteButton(info: pack.info, label: "Delete map") { dismiss() }
            }
        }
        .foregroundStyle(Theme.ink)
        .navigationTitle(pack.info.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Takes saved places in and out.
private struct TransferView: View {
    @Environment(AppModel.self) private var model
    @State private var isImporting = false
    @State private var message = ""

    var body: some View {
        List {
            if let sync = model.sync.model {
                SyncProgressView(model: sync)
                SyncOfferView(model: sync)
            }
            Section {
                Button("Import places…") { isImporting = true }.foregroundStyle(Theme.transit)
                if !model.store.saved.isEmpty { ShareLink("Export places", item: Export(saved: model.store.saved), preview: SharePreview("Wayfinder places")).labelStyle(.titleOnly).foregroundStyle(Theme.transit) }
            } footer: { Text("Reads GeoJSON and KML, from this app and others, and GPX files with a trail.") }
        }
        .foregroundStyle(Theme.ink)
        .navigationTitle("Import and export")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.json, .xml, .gpx, UTType(filenameExtension: "geojson") ?? .json, UTType(filenameExtension: "kml") ?? .xml]) { result in
            guard case .success(let url) = result else { return }
            // Its trails show on the map first
            if url.pathExtension.lowercased() == "gpx" { Task { await model.open(file: url) }; return }
            let open = url.startAccessingSecurityScopedResource()
            defer { if open { url.stopAccessingSecurityScopedResource() } }
            do {
                let new = try model.store.saved.add(from: Data(contentsOf: url))
                message = "\(new) added"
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
                if let url = URL(string: "https://mangrove.reviews") { Link("Reviews and pictures by their authors, from Mangrove, CC BY 4.0 unless a review says otherwise", destination: url) }
                if let url = URL(string: "https://cartes.app") { Link("Reviews and pictures by their authors, from cartes.app and Wayfinder, ODbL 1.0", destination: url) }
                if let url = URL(string: "https://creativecommons.org/licenses/by-sa/4.0/") { Link("Articles from Wikipedia by their authors, shortened, CC BY-SA 4.0. Each has a link to the whole article", destination: url) }
                if let url = URL(string: "https://commons.wikimedia.org") { Link("Their pictures from Wikimedia Commons, made smaller. Each names its author and its license", destination: url) }
                if let url = URL(string: "https://docs.overturemaps.org/attribution/") { Link("Towns from Overture Maps Foundation, ODbL 1.0, with data from Microsoft, ODbL 1.0, and Esri Community Maps, LINZ and geoBoundaries, CC BY 4.0", destination: url) }
                if let url = URL(string: "https://github.com/tilezen/joerd/blob/master/docs/attribution.md") { Link("Heights from Terrain Tiles by Mapzen", destination: url) }
            }
            Section {
                Text("ArcticDEM: made from DigitalGlobe imagery, funded under National Science Foundation awards 1043681, 1559691 and 1542736")
                Text("Australia: © Commonwealth of Australia (Geoscience Australia) 2017")
                Text("Austria: © offene Daten Österreichs, Digitales Geländemodell (DGM) Österreich")
                Text("Canada: contains information licensed under the Open Government Licence – Canada")
                Text("Europe: produced using Copernicus data and information funded by the European Union, EU-DEM layers")
                Text("Mexico: INEGI, Continental relief, 2016")
                Text("New Zealand: Copyright 2011 Crown copyright © Land Information New Zealand and the New Zealand Government. All rights reserved")
                Text("Norway: © Kartverket")
                Text("United Kingdom: © Environment Agency copyright and/or database right 2015. All rights reserved")
                Text("United States 3DEP, GMTED2010 and SRTM: courtesy of the U.S. Geological Survey")
                Text("ETOPO1: U.S. National Oceanic and Atmospheric Administration")
            } header: { Text("Heights") } footer: { Text("From Terrain Tiles by Mapzen.") }
            Section("Forests, deserts and ice") {
                Text("© ESA WorldCover project, contains modified Copernicus Sentinel data (2021) processed by the ESA WorldCover consortium, CC BY 4.0")
            }
            Section("Timetables") {
                Text("ZOU! and Orizo, Licence Ouverte 2.0")
                Text("TPER and Marconi Express, CC BY 3.0 IT")
                Text("Roma Mobilità, CC BY-SA")
                Text("Trenitalia, from Italy's National Access Point")
                if let url = URL(string: "https://transitous.org/sources/") { Link("Every region's operators and their licenses, at Transitous", destination: url) }
            }
            Section("Made with") {
                Text("MapLibre Native, BSD 2-Clause")
                Text("Valhalla, MIT")
                Text("nigiri with cista, ctx, date, fmt, geo, unordered_dense and utl, MIT")
                Text("OpenTelemetry C++, Apache 2.0")
                Text("opening-hours-rs and its libraries, MIT or Apache 2.0")
                Text("OpenStreetMap’s tagging schema, ISC")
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
