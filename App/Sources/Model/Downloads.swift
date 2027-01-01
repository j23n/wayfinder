import CryptoKit
import Foundation
import Network
import Observation
import os
import WayfinderKit

/// Downloads maps. It asks for the list when the person opens the page with the maps, and at most once a day when they
/// need a map that isn't here. The list is always the whole one, so nobody learns where that is. It asks for a map only
/// when they choose it.
///
/// Each map that is on its way has a folder with what is known about it and what has arrived. So a download goes on
/// when the app isn't open, and after the app or the phone has been restarted.
///
/// Files come in parts, and every part that arrived stays. iOS goes on by itself with a part that broke off, but
/// asks for the address that GitHub led it to, which works for less than an hour. After that the part starts again.
@MainActor @Observable
final class Downloads {
    enum State: Equatable {
        case downloading(Int, of: Int)
        case opening
        case failed(Problem)
    }

    enum Problem: Error, Equatable {
        case connection, missing, damaged, needsNewerApp
        /// How many bytes it takes.
        case space(Int)
    }

    enum Link { case fine, metered, none }

    /// Every map's list, in a release on GitHub. pipeline/publish.py puts it there.
    static let address = URL(string: "https://github.com/j23n/wayfinder/releases/download/maps/maps.json")

    /// The maps that can be downloaded, once they're known.
    private(set) var maps: [Catalog.Map]?
    /// Countries' main roads and trains that can be downloaded.
    private var listedNetworks: [Catalog.Map] = []
    private(set) var isLoading = false
    private(set) var couldNotLoad = false
    /// The list of maps arrived.
    @ObservationIgnored var listed: () -> Void = {}
    private(set) var states: [String: State] = [:]
    private(set) var link = Link.fine
    /// When something last arrived. iOS waits for a host that doesn't answer, and doesn't say so.
    private(set) var lastNews: [String: Date] = [:]

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let list: URL?
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var tasks: [String: URLSessionTask] = [:]
    @ObservationIgnored private var received: [String: Int] = [:]
    @ObservationIgnored private var installs: [String: Task<Void, Never>] = [:]
    /// Whether it knows what iOS went on downloading while the app wasn't running. Until then nothing is asked for, or files would come twice.
    @ObservationIgnored private var isCaughtUp = false
    @ObservationIgnored private var catchUp: Task<Void, Never>?
    /// When each part was asked for from its start, since the app was started.
    @ObservationIgnored private var asked: [String: Date] = [:]
    /// The parts that the host doesn't have or doesn't give out.
    @ObservationIgnored private var refused: Set<String> = []
    /// When the screen last heard of a map's bytes.
    @ObservationIgnored private var shown: [String: Date] = [:]
    /// Whether the person is about to leave the app, or has left it.
    @ObservationIgnored private var isLeaving = false
    @ObservationIgnored private var wasActive = false
    @ObservationIgnored private let partSize: Int
    /// A part that is refused longer than this after it was asked for gets a new link. One that is refused earlier isn't there.
    @ObservationIgnored private let linkAge: TimeInterval
    @ObservationIgnored private let protocols: [AnyClass]
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private lazy var relay = Relay(self)
    @ObservationIgnored private lazy var session: URLSession = {
        // The system can't fetch from this device in the background, which only tests do
        let configuration = list?.isFileURL == true ? URLSessionConfiguration.ephemeral : .background(withIdentifier: Self.sessionName)
        if !protocols.isEmpty { configuration.protocolClasses = protocols }
        configuration.sessionSendsLaunchEvents = true
        return URLSession(configuration: configuration, delegate: relay, delegateQueue: .main)
    }()
    private static let sessionName = "com.j23n.wayfinder.maps"
    private static let log = Logger(subsystem: "com.j23n.wayfinder", category: "downloads")
    /// iOS waits for this after it has started the app because downloads are done.
    static var eventsHandled: (() -> Void)?

    /// Tests have smaller parts, links that soon don't work, and a host of their own behind `protocols`.
    init(library: Library, settings: Settings, folder: URL, list: URL? = Downloads.address, partSize: Int = Catalog.File.partSize, linkAge: TimeInterval = 60, protocols: [AnyClass] = []) {
        (self.library, self.settings, self.folder, self.list) = (library, settings, folder, list)
        (self.partSize, self.linkAge, self.protocols) = (partSize, linkAge, protocols)
        monitor.pathUpdateHandler = { [weak self] path in
            let link: Link = path.status != .satisfied ? .none : path.isExpensive ? .metered : .fine
            Task { @MainActor in
                guard let self else { return }
                let isBack = self.link == .none && link != .none
                self.link = link
                if isBack, self.maps == nil, self.couldNotLoad { await self.load() }
            }
        }
        monitor.start(queue: .main)
        guard !waiting.isEmpty else {
            isCaughtUp = true
            return
        }
        for id in waiting { show(id); lastNews[id] = Date() }
        catchUp = Task {
            for task in await session.allTasks where task.state != .completed { if let key = task.taskDescription { tasks[key] = task } }
            isCaughtUp = true
            goOn()
        }
    }

    deinit { monitor.cancel() }

    // MARK: What there is

    func load() async {
        guard let list, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let (data, response) = try await URLSession.shared.data(for: URLRequest(url: list, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
            if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 { throw Problem.connection }
            show(try await Task.detached(priority: .userInitiated) { try Catalog(json: data) }.value)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: listFile, options: .atomic)
        } catch is CancellationError {} catch {
            Self.log.error("No list of maps: \(String(describing: error), privacy: .public)")
            couldNotLoad = true
        }
    }

    /// Gets the list for someone who needs a map that isn't here. One from the last day is good enough.
    func loadIfNeeded() async {
        guard maps == nil, !isLoading, !couldNotLoad else { return }
        let file = listFile, date = try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        if let date, (0 ..< 86400).contains(Date().timeIntervalSince(date)) {
            isLoading = true
            let catalog = await Task.detached(priority: .userInitiated) { try? Catalog(json: Data(contentsOf: file)) }.value
            isLoading = false
            if let catalog { return show(catalog) }
        }
        await load()
    }

    /// The last list that arrived.
    private var listFile: URL { folder.appendingPathComponent("maps.json") }

    private func show(_ catalog: Catalog) {
        (maps, listedNetworks) = (catalog.maps, catalog.networks)
        couldNotLoad = false
        listed()
    }

    /// The maps that aren't on this device.
    var others: [Catalog.Map] { offered.filter { library.pack($0.id) == nil } }

    /// The list, and the maps on their way that it doesn't have, such as when it couldn't be loaded.
    private var offered: [Catalog.Map] { all(maps ?? []) { !$0.isNetwork } }

    private var offeredNetworks: [Catalog.Map] { all(listedNetworks, \.isNetwork) }

    private func all(_ listed: [Catalog.Map], _ isWanted: (PackInfo) -> Bool) -> [Catalog.Map] {
        listed + states.keys.sorted().filter { id in !listed.contains { $0.id == id } }.compactMap(map).filter { isWanted($0.info) }
    }

    /// The countries' networks that aren't on this device.
    var otherNetworks: [Catalog.Map] { offeredNetworks.filter { library.copy($0.id) == nil } }

    /// The networks with the trains between places, when no train from one of their maps goes to another.
    func trains(between places: [Coordinate]) -> [Catalog.Map] {
        let more = otherNetworks, infos = library.packs.map(\.info) + others.map(\.info), regions = infos + (library.networks.map(\.info) + more.map(\.info)).flatMap { $0.regions ?? [] }
        let countries = zip(places, places.dropFirst()).flatMap { a, b in
            infos.contains { $0.contains(a) && $0.contains(b) } ? [] : Timetables.countries(from: a, to: b, in: regions)
        }
        return more.filter { countries.contains($0.info.country) }
    }

    /// A network takes the place of the maps between the ends of a drive when it's smaller than they are.
    /// - Parameter places: the ends and the stops, which need their own maps.
    func needed(_ missing: [Catalog.Map], from places: [Coordinate], mode: TravelMode) -> [Catalog.Map] {
        guard mode == .car else { return missing }
        var out = missing
        for network in otherNetworks {
            let between = out.filter { map in map.info.country == network.info.country && !map.info.isNetwork && !places.contains(where: map.info.contains) }
            guard let first = between.first, size(of: network) < between.reduce(0, { $0 + size(of: $1) }), let at = out.firstIndex(of: first) else { continue }
            out[at] = network
            out.removeAll(where: between.contains)
        }
        return out
    }

    /// The maps on this device and those to download, by their country.
    var countries: [MapCountry] {
        MapCountry.all(here: library.packs.map(\.info), others: others, more: library.networks.map(\.info.country) + offeredNetworks.map(\.info.country))
    }

    /// The map to download that covers a point.
    func map(at c: Coordinate) -> Catalog.Map? { others.first { $0.info.contains(c) } }

    /// The maps that are being downloaded for the first time.
    var onTheWay: [Catalog.Map] { others.filter { states[$0.id] != nil } }

    /// What is newer than the maps on this device.
    var updates: [Catalog.Map] { (offered + offeredNetworks).filter { map in library.copy(map.id).map { map.isNewer(than: $0.info) } ?? false } }

    /// What is newer than a map on this device.
    func update(of info: PackInfo) -> Catalog.Map? { updates.first { $0.id == info.id } }

    /// How much there is to download, without the files that the device has already.
    func size(of map: Catalog.Map) -> Int { needed(map).reduce(0) { $0 + $1.download } }

    // MARK: Start and stop

    func start(_ map: Catalog.Map) {
        switch states[map.id] {
        case .downloading, .opening: return
        case .failed, nil: break
        }
        do {
            let need = self.need(map)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
            // The maps before it take their space too
            let others = waiting.filter { if case .downloading = states[$0] { $0 != map.id } else { false } }.compactMap(self.map).reduce(0) { $0 + self.need($1) }
            if let free, free < Int64(need + others) { throw Problem.space(need) }
            if self.map(map.id) != map { keep(map) }
            try FileManager.default.createDirectory(at: place(map.id), withIntermediateDirectories: true)
            var all = folder, values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? all.setResourceValues(values)
            try JSONEncoder().encode(map).write(to: place(map.id).appendingPathComponent("map.json"), options: .atomic)
            show(map.id)
            lastNews[map.id] = Date()
            go(on: map.id)
        } catch {
            fail(map.id, error as? Problem ?? .damaged, error)
        }
    }

    /// How many bytes a map still takes. Both the packed and the unpacked files are there for a while.
    private func need(_ map: Catalog.Map) -> Int { missing(map).reduce(0) { $0 + $1.range.count } + map.info.bytes }

    func stop(_ id: String) {
        guard states[id] != .opening else { return }
        try? FileManager.default.removeItem(at: place(id))
        states[id] = nil
        cancel { $0.hasPrefix(id + "/") }
        goOn()
    }

    private func cancel(_ isUnwanted: (String) -> Bool) {
        for (key, task) in tasks where isUnwanted(key) {
            tasks[key] = nil
            received[key] = nil
            task.cancel()
        }
    }

    /// A newer list may name other files. What arrived of those that it still names stays.
    private func keep(_ map: Catalog.Map) {
        let wanted = Set(map.files.map(\.sha256)), isUnwanted = { (name: String) in !wanted.contains(String(name.prefix(64))) }
        cancel { $0.hasPrefix(map.id + "/") && isUnwanted(String($0.dropFirst(map.id.count + 1))) }
        for url in (try? FileManager.default.contentsOfDirectory(at: place(map.id), includingPropertiesForKeys: nil)) ?? [] where isUnwanted(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Deletes a map from this device. An update on its way would bring it back.
    func delete(_ id: String) throws {
        stop(id)
        try library.delete(id)
    }

    /// The person allowed or forbade mobile data. The parts on their way start again with that.
    func dataUseChanged() {
        // What a part needs to go on has the old choice in it
        for id in waiting {
            for url in (try? FileManager.default.contentsOfDirectory(at: place(id), includingPropertiesForKeys: nil)) ?? [] where url.pathExtension == "rest" { try? FileManager.default.removeItem(at: url) }
        }
        for task in tasks.values { task.cancel() }
    }

    /// The person opened the app or is leaving it. iOS only goes on with what it was asked for, so then it's asked for everything.
    func setActive(_ isActive: Bool) {
        // An app that is starting isn't active yet
        if isActive { wasActive = true }
        guard wasActive, isLeaving == isActive else { return }
        isLeaving = !isActive
        if isLeaving { goOn() }
    }

    // MARK: On the way

    private var waiting: [String] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).map(\.lastPathComponent).filter { map($0) != nil }
    }

    private func place(_ id: String) -> URL { folder.appendingPathComponent(id) }

    /// A piece of a file that is asked for on its own.
    private struct Part {
        let key: String
        let file: Catalog.File
        let range: Range<Int>
        var isWhole: Bool { range.count == file.download }
    }

    private func parts(_ map: Catalog.Map) -> [Part] {
        needed(map).flatMap { f in
            f.parts(of: partSize).map { Part(key: map.id + "/" + f.partName($0), file: f, range: $0) }
        }
    }

    private func place(of key: String) -> URL { folder.appendingPathComponent(key) }

    /// What iOS needs to go on with a part that broke off.
    private func rest(_ key: String) -> URL { folder.appendingPathComponent(key + ".rest") }

    /// Whether a part has arrived, on its own or already put together with those before it.
    private func isHere(_ part: Part, of map: Catalog.Map) -> Bool {
        fileSize(place(of: part.key)) == part.range.count || fileSize(part.file.whole(in: place(map.id))) >= part.range.upperBound
    }

    private func missing(_ map: Catalog.Map) -> [Part] { parts(map).filter { !isHere($0, of: map) } }

    private func map(_ id: String) -> Catalog.Map? {
        (try? Data(contentsOf: place(id).appendingPathComponent("map.json"))).flatMap { try? JSONDecoder().decode(Catalog.Map.self, from: $0) }
    }

    /// The downloaded files of a map on this device, by their SHA-256.
    private func known(_ id: String) -> [String: URL] {
        library.copy(id).map { Self.sources(in: $0.folder) } ?? [:]
    }

    nonisolated private static func sources(in folder: URL) -> [String: URL] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("files.json")), let files = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return Dictionary(files.map { ($0.value, folder.appendingPathComponent($0.key)) }, uniquingKeysWith: { a, _ in a })
    }

    /// The files that a download takes, each once.
    private func needed(_ map: Catalog.Map) -> [Catalog.File] {
        let known = known(map.id)
        var seen: Set<String> = []
        return map.files.filter { known[$0.sha256] == nil && seen.insert($0.sha256).inserted }
    }

    private func show(_ id: String) {
        guard let map = map(id) else { return }
        let parts = parts(map)
        let done = parts.reduce(0) { $0 + (isHere($1, of: map) ? $1.range.count : min($1.range.count, received[$1.key] ?? 0)) }
        states[id] = .downloading(done, of: parts.reduce(0) { $0 + $1.range.count })
        shown[id] = Date()
    }

    /// Goes on with every map that is on its way, if there's room for more parts.
    private func goOn() {
        for id in waiting.sorted() { if case .downloading = states[id] { go(on: id) } }
    }

    /// Whether a map waits until the maps before it have arrived.
    func isInLine(_ id: String) -> Bool { !tasks.isEmpty && !tasks.keys.contains { $0.hasPrefix(id + "/") } }

    /// Asks for the parts that are missing, or opens the map when none is.
    private func go(on id: String) {
        guard isCaughtUp, let map = map(id), installs[id] == nil else { return }
        let missing = missing(map)
        guard !missing.isEmpty else { return open(map) }
        // Parts that arrive side by side are all done at the end only, so there are few at once, of all maps together. iOS makes an app wait that asks for more while it isn't open
        let most = isLeaving || Self.eventsHandled != nil ? Int.max : 4
        for part in missing where tasks[part.key] == nil && tasks.count < most {
            let task: URLSessionDownloadTask
            if let data = try? Data(contentsOf: rest(part.key)) {
                try? FileManager.default.removeItem(at: rest(part.key))
                task = session.downloadTask(withResumeData: data)
            } else {
                var request = URLRequest(url: part.file.url)
                request.allowsExpensiveNetworkAccess = settings.usesMobileData
                if !part.isWhole { request.setValue("bytes=\(part.range.lowerBound)-\(part.range.upperBound - 1)", forHTTPHeaderField: "Range") }
                task = session.downloadTask(with: request)
                asked[part.key] = Date()
            }
            task.taskDescription = part.key
            task.countOfBytesClientExpectsToReceive = Int64(part.range.count)
            tasks[part.key] = task
            task.resume()
        }
    }

    fileprivate func got(_ bytes: Int, of key: String) {
        received[key] = bytes
        let id = Self.id(of: key)
        lastNews[id] = Date()
        // It looks at every part
        if case .downloading = states[id], Date().timeIntervalSince(shown[id] ?? .distantPast) > 0.25 { show(id) }
    }

    fileprivate func arrived(_ key: String, at url: URL, status: Int) {
        let id = Self.id(of: key)
        guard let map = map(id), let part = parts(map).first(where: { $0.key == key }) else { return }
        guard status == 200 || status == 206, fileSize(url) == part.range.count else {
            refused.insert(key)
            return Self.log.error("A part of a map answers \(status) with \(fileSize(url)) bytes")
        }
        try? FileManager.default.removeItem(at: place(of: key))
        do { try FileManager.default.moveItem(at: url, to: place(of: key)) } catch { Self.log.error("A part of a map can't be kept: \(String(describing: error), privacy: .public)") }
    }

    fileprivate func ended(_ key: String, _ task: URLSessionTask, _ error: (any Error)?) {
        let id = Self.id(of: key)
        // Stopped by the person, maybe to start it again
        guard tasks[key] == nil || tasks[key] === task else { return }
        tasks[key] = nil
        received[key] = nil
        guard FileManager.default.fileExists(atPath: place(id).path) else { return goOn() }
        let wasRefused = refused.remove(key) != nil, wait = Date().timeIntervalSince(asked.removeValue(forKey: key) ?? .distantPast)
        // The last parts can arrive together. Then the map opens before iOS has said that all of them ended
        guard installs[id] == nil else { return goOn() }
        let error = error as? URLError, isCancelled = error?.code == .cancelled
        // Mobile data that was allowed or forbidden cancels a part without a reason, and it mustn't go on as before
        if let data = error?.downloadTaskResumeData, !isCancelled || error?.backgroundTaskCancelledReason != nil { try? data.write(to: rest(key)) }
        if fileSize(place(of: key)) > 0 {
            show(id)
            go(on: id)
        } else if isCancelled || wasRefused && wait > linkAge {
            // Mobile data was allowed or forbidden, the person closed the app, or GitHub's link didn't work any more
            go(on: id)
        } else {
            fail(id, wasRefused ? .missing : .connection, error)
        }
        // Another map may have waited for the room
        goOn()
    }

    private static func id(of key: String) -> String { String(key.prefix { $0 != "/" }) }

    private func fail(_ id: String, _ problem: Problem, _ error: (any Error)?) {
        Self.log.error("\(id, privacy: .public) can't be downloaded: \(String(describing: error), privacy: .public)")
        states[id] = .failed(problem)
        // The list may be older than the maps that are there now
        if problem == .missing { Task { await load() } }
    }

    // MARK: Arrived

    private func open(_ map: Catalog.Map) {
        let id = map.id, from = place(id), known = known(id), added = library.home(of: map.info), partSize = partSize
        states[id] = .opening
        installs[id] = Task {
            do {
                let part = try await Task.detached(priority: .userInitiated) { try Self.unpack(map, from: from, partSize: partSize, known: known, added: added) }.value
                try library.adopt(part, id: id)
                try? FileManager.default.removeItem(at: from)
                states[id] = nil
            } catch {
                let problem: Problem = switch error {
                case let p as Problem: p
                case Pack.Problem.needsNewerApp: .needsNewerApp
                case let e as CocoaError where e.code == .fileWriteOutOfSpace: .space(map.info.bytes)
                default: .damaged
                }
                fail(id, problem, error)
            }
            installs[id] = nil
        }
    }

    /// Puts the files together, checks and unpacks them into a new folder, and makes sure that they are a map.
    nonisolated private static func unpack(_ map: Catalog.Map, from: URL, partSize: Int, known: [String: URL], added: URL) throws -> URL {
        let files = FileManager.default
        let part = try Library.newFolder(for: map.id, in: added)
        do {
            var checked: Set<String> = []
            for f in map.files {
                let target = part.appendingPathComponent(f.path)
                try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let here = known[f.sha256] {
                    try files.copyItem(at: here, to: target)
                    continue
                }
                let source = try f.join(f.parts(of: partSize), in: from)
                if !checked.contains(f.sha256), try sha256(of: source) != f.sha256 {
                    try? files.removeItem(at: source)
                    throw Problem.damaged
                }
                checked.insert(f.sha256)
                if f.isFolder == true { try unpackFolder(source, to: target) } else { try WayfinderKit.unpack(source, to: target) }
            }
            try JSONEncoder().encode(Dictionary(map.files.map { ($0.path, $0.sha256) }, uniquingKeysWith: { a, _ in a })).write(to: part.appendingPathComponent("files.json"))
            guard try Library.id(in: part) == map.id else { throw Problem.damaged }
            return part
        } catch {
            try? files.removeItem(at: part)
            throw error
        }
    }

    nonisolated private static func sha256(of url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let piece = try file.read(upToCount: 1 << 20), !piece.isEmpty { hash.update(data: piece) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    fileprivate func eventsEnded() {
        Task {
            await catchUp?.value
            for install in Array(installs.values) { await install.value }
            Self.eventsHandled?()
            Self.eventsHandled = nil
        }
    }
}

/// Hands on what the session says. The session calls it on the main queue.
private final class Relay: NSObject, URLSessionDownloadDelegate {
    @MainActor private weak var downloads: Downloads?

    @MainActor init(_ downloads: Downloads) { self.downloads = downloads }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData new: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let key = downloadTask.taskDescription else { return }
        MainActor.assumeIsolated { downloads?.got(Int(totalBytesWritten), of: key) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let key = downloadTask.taskDescription else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        MainActor.assumeIsolated { downloads?.arrived(key, at: location, status: status) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let key = task.taskDescription else { return }
        MainActor.assumeIsolated { downloads?.ended(key, task, error) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated { downloads?.eventsEnded() }
    }
}
