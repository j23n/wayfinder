#if PROFILE
import CoreLocation
import Darwin
@preconcurrency import MapLibre
import os
import QuartzCore
import UIKit
import WayfinderKit

/// Drives the app through a scenario and measures it, without the accessibility queries of UI tests, which would take most
/// of the main thread's time. Only builds with the PROFILE condition have it (profile/run.py).
///
/// -profile <scenario>, with PROFILE_SUPPORT (the folder with Maps and Networks), PROFILE_OUT (a file for the results)
/// and PROFILE_CITY (bologna or rome).
@MainActor
enum Profile {
    static let scenario: String? = ProcessInfo.processInfo.arguments.firstIndex(of: "-profile").map { ProcessInfo.processInfo.arguments[$0 + 1] }
    static let environment = ProcessInfo.processInfo.environment
    weak static var map: MLNMapView?
    private static var launch: [String: Double] = [:]
    private static var isStarted = false

    // MARK: The app under test

    static func model() -> AppModel {
        mark("init")
        let support = environment["PROFILE_SUPPORT"].map { URL(filePath: $0) } ?? URL.temporaryDirectory.appending(path: "profile")
        let defaults = UserDefaults(suiteName: "profile") ?? .standard
        defaults.removePersistentDomain(forName: "profile")
        defaults.set(false, forKey: "voice")
        defaults.set(false, forKey: "miles")
        if let area = environment["PROFILE_AREA"] { defaults.set(area, forKey: "area") }
        // Saved places come from the scenario, not from the last run
        try? FileManager.default.removeItem(at: support.appending(path: "saved.json"))
        let start = CACurrentMediaTime()
        let model = AppModel(support: support, defaults: defaults, location: LocationService(isLive: false),
                             maps: environment["PROFILE_LIST"].map { URL(filePath: $0) } ?? support.appending(path: "none.json"))
        launch["model_ms"] = (CACurrentMediaTime() - start) * 1000
        mark("model")
        return model
    }

    /// Milliseconds since the process started.
    static func mark(_ name: String) { if launch[name] == nil { launch[name] = sinceStart() } }

    private static func sinceStart() -> Double {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &info, &size, nil, 0)
        let t = info.kp_proc.p_starttime
        return (Date().timeIntervalSince1970 - Double(t.tv_sec) - Double(t.tv_usec) / 1e6) * 1000
    }

    /// The map drew everything that it knows of.
    static func drawn(isWhole: Bool, _ model: AppModel) {
        mark("first_frame")
        guard isWhole else { return }
        mark("whole_map")
        guard !isStarted else { return }
        isStarted = true
        Meter.shared.watch()
        Task { await run(model) }
    }

    // MARK: Results

    private static let out: FileHandle? = environment["PROFILE_OUT"].flatMap { path in
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        let handle = FileHandle(forWritingAtPath: path)
        handle?.seekToEndOfFile()
        return handle
    }

    static func write(_ name: String, _ values: [String: Any]) {
        var all = values
        (all["phase"], all["scenario"], all["label"]) = (name, scenario ?? "", environment["PROFILE_LABEL"] ?? "")
        all["clock"] = Date().timeIntervalSince1970
        guard let data = try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys]) else { return }
        out?.write(data + Data("\n".utf8))
    }

    /// Runs one thing, then lets the app rest, and writes down what that took. `extra` gets the results of the thing itself.
    static func phase(_ name: String, rest: Double = 0.3, _ body: () async -> [String: Any] = { [:] }) async {
        Meter.shared.start()
        let extra = await body()
        try? await Task.sleep(for: .seconds(rest))
        write(name, Meter.shared.stop().merging(extra) { _, b in b })
    }

    /// Waits until something is true, and says how many milliseconds that took. -1 after a time.
    static func wait(upTo seconds: Double = 120, _ isDone: () -> Bool) async -> Double {
        let start = CACurrentMediaTime()
        while !isDone() {
            if CACurrentMediaTime() - start > seconds { return -1 }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return (CACurrentMediaTime() - start) * 1000
    }

    static func sleep(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    // MARK: Scenarios

    struct City {
        var center: Coordinate, from: Coordinate, to: Coordinate
        var queries: [String]
        var landmark: String, other: String, stop: String, station: String
    }

    static let city: City = environment["PROFILE_CITY"] == "rome"
        ? City(center: Coordinate(lat: 41.8986, lon: 12.4769), from: Coordinate(lat: 41.9109, lon: 12.4763), to: Coordinate(lat: 41.8722, lon: 12.5010),
               queries: ["Basilica di San Pietro", "pizza", "quiet café with a terrace", "Via del Corso 300", "Trastevere", "cobbler", "hotel paris"],
               landmark: "Colosseo", other: "Pantheon", stop: "Argentina", station: "Roma Termini")
        : City(center: Coordinate(lat: 44.4938, lon: 11.3430), from: Coordinate(lat: 44.4938, lon: 11.3229), to: Coordinate(lat: 44.4949, lon: 11.3626),
               queries: ["Basilica di San Petronio", "pizza", "quiet café with a terrace", "Via Zamboni 33", "San Donato", "cobbler", "hotel paris"],
               landmark: "Basilica di San Petronio", other: "Basilica di Santo Stefano", stop: "Piazza Maggiore", station: "Bologna Centrale")

    private static func run(_ m: AppModel) async {
        write("launch", (launch as [String: Any]).merging(Meter.shared.now()) { a, _ in a }.merging(["packs": m.library.packs.count, "networks": m.library.networks.count, "problems": m.library.problems]) { a, _ in a })
        await sleep(1)
        switch scenario {
        case "launch": break
        case "idle": await idle(m)
        case "map": await map(m)
        case "search": await search(m)
        case "places": await places(m)
        case "directions": await directions(m)
        case "far": await far(m)
        case "mind": await mind(m)
        case "guiding": await guiding(m)
        case "saved": await saved(m)
        case "catalog": await catalog(m)
        case "tiles": await tiles(m)
        default: break
        }
        write("end", Meter.shared.now())
        // For a look at the memory
        if let hold = environment["PROFILE_HOLD"].flatMap(Double.init) { await sleep(hold) }
        exit(0)
    }

    /// Nothing should happen while nobody touches the screen.
    private static func idle(_ m: AppModel) async {
        m.move(.go(city.center, zoom: 15))
        await sleep(4)
        await phase("home", rest: 0) { await sleep(10); return [:] }
        m.settings.overlays = [.transit, .hiking]
        await sleep(4)
        await phase("home with layers", rest: 0) { await sleep(10); return [:] }
        m.location.received(CLLocation(latitude: city.center.lat, longitude: city.center.lon))
        await sleep(3)
        await phase("home with position", rest: 0) { await sleep(10); return [:] }
    }

    /// Moves the map like a finger does: one step for each frame, without the app's own animations.
    private static func drag(_ seconds: Double, _ step: @escaping (MLNMapView, Double) -> Void) async {
        guard let map else { return }
        await withCheckedContinuation { done in Dragger.shared.go(seconds, map, step) { done.resume() } }
    }

    private static func map(_ m: AppModel) async {
        for (name, overlays) in [("plain", []), ("transit", [.transit]), ("hiking and cycling", [.hiking, .cycling]), ("all", Set(Overlay.allCases))] as [(String, Set<Overlay>)] {
            m.settings.overlays = overlays
            for zoom in [12.0, 14, 16] {
                m.move(.go(city.center, zoom: zoom))
                await sleep(3)
                await phase("pan \(Int(zoom)) \(name)", rest: 1) {
                    await drag(6) { map, t in
                        // 1,000 points a second, as a quick finger, in a loop
                        map.setCenter(map.convert(CGPoint(x: map.bounds.midX + 16 * cos(t), y: map.bounds.midY + 16 * sin(t)), toCoordinateFrom: map), animated: false)
                    }
                    return [:]
                }
            }
            m.move(.go(city.center, zoom: 16))
            await sleep(3)
            await phase("zoom 16 to 6 and back \(name)", rest: 1) {
                await drag(8) { map, t in map.setZoomLevel(t < 4 ? 16 - t * 2.5 : 6 + (t - 4) * 2.5, animated: false) }
                return [:]
            }
        }
    }

    private static func search(_ m: AppModel) async {
        m.move(.go(city.center, zoom: 14))
        m.mapMoved(to: city.center)
        m.size = .large
        await sleep(2)
        for round in ["first", "again"] {
            for query in city.queries {
                await phase("type '\(query)' \(round)", rest: 1) {
                    // For each letter: how long it blocks the main thread, and the time to its answer, or -1 when the next letter comes first
                    var blocked: [Double] = [], answers: [Double] = []
                    for i in query.indices {
                        let start = CACurrentMediaTime(), isLast = query.index(after: i) == query.endIndex
                        m.query = String(query[...i])
                        blocked.append((CACurrentMediaTime() - start) * 1000)
                        answers.append(await wait(upTo: isLast ? 120 : 0.15) { !m.isSearching })
                        if !isLast { await sleep(0.15 - (CACurrentMediaTime() - start)) }
                    }
                    return ["answer_ms": answers.last ?? -1, "hits": m.hits.count, "letters_blocked_ms": blocked, "letters_answer_ms": answers]
                }
                m.query = ""
                await sleep(0.5)
            }
            for c in Category.all.prefix(4) {
                await phase("category \(c.label) \(round)", rest: 1) {
                    m.search(for: c.label)
                    let ms = await wait { !m.isSearching }
                    return ["answer_ms": ms, "hits": m.hits.count]
                }
                m.query = ""
                await sleep(0.5)
            }
        }
        // With a position, search also times the walks to what it found
        m.location.received(CLLocation(latitude: city.center.lat, longitude: city.center.lon))
        await sleep(2)
        await phase("type 'pizza' with a position", rest: 2) {
            for i in "pizza".indices { m.query = String("pizza"[...i]); await sleep(0.15) }
            let ms = await wait { !m.isSearching }
            let walks = await wait(upTo: 20) { m.hits.first.map { m.away($0.place) != nil } ?? true }
            return ["answer_ms": ms, "walks_ms": walks]
        }
    }

    private static func find(_ m: AppModel, _ name: String) async -> Place? {
        m.search(for: name)
        _ = await wait { !m.isSearching }
        return m.hits.first?.place
    }

    private static func places(_ m: AppModel) async {
        m.move(.go(city.center, zoom: 15))
        await sleep(2)
        guard let landmark = await find(m, city.landmark) else { write("no landmark", [:]); return }
        await sleep(1)
        for round in ["first", "again"] {
            await phase("open landmark \(round)", rest: 2) { m.openResult(landmark); return [:] }
            await phase("open article \(round)", rest: 2) { m.read(landmark); return [:] }
            await phase("back \(round)", rest: 1) { m.back(); m.back(); return [:] }
        }
        // The first page of all also loads what every page needs, so this one says what a new page takes
        if let other = await find(m, city.other) {
            await sleep(1)
            await phase("open another landmark", rest: 2) { m.openResult(other); return [:] }
            m.back()
            await sleep(1)
        }
        for name in [city.station, city.stop] {
            guard let stop = await find(m, name) else { continue }
            await sleep(1)
            await phase("open \(name)", rest: 4) { m.openResult(stop); return ["kind": stop.kindID] }
            m.back()
            await sleep(1)
        }
        m.query = ""
        await sleep(1)
        // What a tap does on the main thread, alone and while a search reads the same file
        guard let pack = m.library.pack(at: city.center) else { return }
        func look() -> Double {
            let start = CACurrentMediaTime()
            _ = m.place(drawn: DrawnPlace(id: landmark.id, name: landmark.name, kind: landmark.kindID,
                                          coordinate: landmark.coordinate))
            _ = pack.places.near(city.center)
            return (CACurrentMediaTime() - start) * 1000
        }
        var alone: [Double] = [], during: [Double] = []
        for _ in 0 ..< 50 { alone.append(look()); await sleep(0.01) }
        for text in ["restaurant", "via", "pizza", "san"] {
            m.query = text
            for _ in 0 ..< 20 { during.append(look()); await sleep(0.005) }
            m.query = ""
            await sleep(0.3)
        }
        write("look up a tapped place", ["alone_max_ms": alone.max() ?? 0, "alone_median_ms": alone.sorted()[alone.count / 2], "during_search_max_ms": during.max() ?? 0, "during_search_median_ms": during.sorted()[during.count / 2]])
    }

    /// Two phases: until the way on screen is there, and until the others are.
    private static func route(_ m: AppModel, _ name: String, from: Coordinate, to: Coordinate, first: TravelMode) async {
        m.settings.mode = first
        m.directions(from: .point(from, name: "Start"))
        await sleep(1)
        let start = CACurrentMediaTime()
        func answers(_ modes: [TravelMode]) async -> [String: Any] {
            var out: [String: Any] = [:]
            _ = await wait(upTo: 300) {
                for mode in modes where out["\(mode)_ms"] == nil {
                    guard let way = m.ways[mode], way != .looking else { continue }
                    out["\(mode)_ms"] = (CACurrentMediaTime() - start) * 1000
                    switch way {
                    case .found(let trips): out["\(mode)"] = "\(trips.count) trips, \(Int((trips.first?.path.length ?? 0) / 1000)) km, \(trips.first?.path.points.count ?? 0) points, \(trips.first?.steps.count ?? 0) steps"
                    case .failed(let problem): out["\(mode)"] = "failed \(problem)"
                    case .needs(let maps, _): out["\(mode)"] = "needs " + maps.map(\.info.id).joined(separator: " ")
                    default: out["\(mode)"] = "\(way)".prefix(40).description
                    }
                }
                return modes.allSatisfy { out["\($0)_ms"] != nil }
            }
            return out
        }
        await phase(name, rest: 0) {
            m.set(.to, to: .place(.point(to, name: "End")))
            return await answers([first])
        }
        await phase("\(name), the other ways", rest: 1) { await answers(TravelMode.allCases.filter { $0 != first }) }
    }

    /// PROFILE_MODE is the way to travel that's on screen.
    private static func directions(_ m: AppModel) async {
        let mode = environment["PROFILE_MODE"].flatMap(TravelMode.init)
        for round in ["first", "again", "third"] {
            await route(m, "across town \(round)", from: city.from, to: city.to, first: mode ?? .walk)
            m.goHome()
            await sleep(1)
        }
        // Each map's far corners
        if let box = m.library.pack(at: city.center)?.info.box {
            let c = box.center, a = Coordinate(lat: c.lat + (box.south - c.lat) * 0.6, lon: c.lon + (box.west - c.lon) * 0.6), b = Coordinate(lat: c.lat + (box.north - c.lat) * 0.6, lon: c.lon + (box.east - c.lon) * 0.6)
            await route(m, "across the map", from: a, to: b, first: mode ?? .car)
            m.goHome()
        }
    }

    /// PROFILE_FAR has the ends of long trips: name,lat,lon,lat,lon;…
    private static func far(_ m: AppModel) async {
        for line in (environment["PROFILE_FAR"] ?? "").split(separator: ";") {
            let p = line.split(separator: ",").map(String.init), n = p.dropFirst().compactMap(Double.init)
            guard n.count == 4 else { continue }
            let from = Coordinate(lat: n[0], lon: n[1]), to = Coordinate(lat: n[2], lon: n[3])
            for round in ["first", "again"] {
                await route(m, "\(p[0]) \(round)", from: from, to: to, first: .car)
                if round == "again" { await guide(m, p[0], seconds: 15) }
                m.goHome()
                await sleep(2)
            }
        }
    }

    /// Someone looks at a long trip, leaves it again after a second, and then wants a short walk. PROFILE_FAR has the long one,
    /// PROFILE_MODE the way to travel, and PROFILE_WAIT the seconds at home.
    private static func mind(_ m: AppModel) async {
        let n = (environment["PROFILE_FAR"] ?? "").split(separator: ";").first.map { $0.split(separator: ",").dropFirst().compactMap { Double($0) } } ?? []
        guard n.count == 4 else { return }
        func walk(_ name: String) async {
            m.settings.mode = .walk
            await phase(name, rest: 1) {
                m.directions(from: .point(city.from, name: "Start"))
                m.set(.to, to: .place(.point(city.to, name: "End")))
                return ["answer_ms": await wait(upTo: 300) { m.ways[.walk].map { $0 != .looking } ?? false }]
            }
            _ = await wait(upTo: 300) { TravelMode.allCases.allSatisfy { m.ways[$0].map { $0 != .looking } ?? true } }
            m.goHome()
            await sleep(1)
        }
        await walk("a walk")
        m.settings.mode = environment["PROFILE_MODE"].flatMap(TravelMode.init) ?? .car
        m.directions(from: .point(Coordinate(lat: n[0], lon: n[1]), name: "Start"))
        m.set(.to, to: .place(.point(Coordinate(lat: n[2], lon: n[3]), name: "End")))
        await sleep(1)
        m.goHome()
        await phase("home after leaving a long trip", rest: 0) { await sleep(environment["PROFILE_WAIT"].flatMap(Double.init) ?? 5); return [:] }
        await walk("a walk after leaving a long trip")
    }

    /// A preview, which has one made-up position a second, like a real trip.
    private static func guide(_ m: AppModel, _ name: String, seconds: Double) async {
        guard m.trip != nil else { write("guide \(name)", ["problem": "no trip"]); return }
        await phase("start guiding \(name)", rest: 2) { m.startGuiding(); return [:] }
        await phase("guide \(name)", rest: 0) { await sleep(seconds); return ["at": Int(m.guide?.progress.at ?? -1), "points": m.guide?.trip.path.points.count ?? 0] }
        m.endGuiding()
        await sleep(1)
    }

    private static func guiding(_ m: AppModel) async {
        for mode in TravelMode.allCases {
            m.settings.mode = mode
            m.directions(from: .point(city.from, name: "Start"))
            m.set(.to, to: .place(.point(city.to, name: "End")))
            _ = await wait { TravelMode.allCases.allSatisfy { m.ways[$0].map { $0 != .looking } ?? false } }
            await sleep(1)
            await guide(m, "\(mode)", seconds: 20)
            m.goHome()
            await sleep(1)
        }
    }

    /// Someone with many saved places.
    private static func saved(_ m: AppModel) async {
        guard let pack = m.library.pack(at: city.center) else { return }
        let all = pack.places.places(ofKinds: ["restaurant", "cafe", "bar", "hotel", "museum", "shop", "supermarket", "pharmacy", "viewpoint", "church"])
        for count in [50, 500, 2000] {
            var saved = m.store.saved
            for place in all.prefix(count) { saved.save(place) }
            let known = saved
            await phase("save \(count) at once", rest: 2) { m.store.saved = known; return ["saved": known.places.count] }
            m.move(.go(city.center, zoom: 13))
            await sleep(2)
            await phase("save one more of \(count)", rest: 2) { m.toggleSaved(.point(Coordinate(lat: city.center.lat + Double(count) * 1e-5, lon: city.center.lon), name: "New")); return [:] }
            await phase("pan with \(count) saved", rest: 1) {
                await drag(5) { map, t in map.setCenter(map.convert(CGPoint(x: map.bounds.midX + 16 * cos(t), y: map.bounds.midY + 16 * sin(t)), toCoordinateFrom: map), animated: false) }
                return [:]
            }
            await phase("drag the panel with \(count) saved", rest: 1) { for size in [AppModel.Size.large, .bar, .middle, .bar] { m.size = size; await sleep(0.7) }; return [:] }
        }
    }

    /// The page with the maps, with the whole list.
    private static func catalog(_ m: AppModel) async {
        await phase("read the list", rest: 1) {
            let start = CACurrentMediaTime()
            await m.downloads.load()
            return ["answer_ms": (CACurrentMediaTime() - start) * 1000, "maps": m.downloads.maps?.count ?? 0]
        }
        await phase("open the page with the maps", rest: 3) { m.openMaps(); return [:] }
        m.showsSettings = false
        await sleep(1)
        await phase("look at 100 places without a map", rest: 1) {
            for i in 0 ..< 100 { m.mapStopped(at: Coordinate(lat: 45 + Double(i % 10), lon: 2 + Double(i / 10)), zoom: 9); await sleep(0.02) }
            return [:]
        }
    }

    /// How long the tiles of a view take, without the map.
    private static func tiles(_ m: AppModel) async {
        let packs = m.library.packs
        for z in [6, 8, 10, 12, 14] {
            let n = Double(1 << z), x = Int((city.center.lon + 180) / 360 * n)
            let r = city.center.lat * .pi / 180, y = Int((1 - log(tan(r) + 1 / cos(r)) / .pi) / 2 * n)
            var times: [Double] = [], bytes = 0, most = 0
            for dx in -3 ... 3 {
                for dy in -3 ... 3 {
                    let start = CACurrentMediaTime(), data = packs.tile(z: z, x: x + dx, y: y + dy)
                    times.append((CACurrentMediaTime() - start) * 1000)
                    bytes += data?.count ?? 0
                    most = max(most, data?.count ?? 0)
                }
            }
            write("tiles at \(z)", ["sum_ms": times.reduce(0, +), "max_ms": times.max() ?? 0, "median_ms": times.sorted()[times.count / 2], "bytes": bytes, "largest": most])
        }
    }
}

/// Calls something for each frame.
@MainActor
private final class Dragger: NSObject {
    static let shared = Dragger()
    private var link: CADisplayLink?, start = 0.0, seconds = 0.0
    private var step: (() -> Void)?, done: (() -> Void)?

    func go(_ seconds: Double, _ map: MLNMapView, _ step: @escaping (MLNMapView, Double) -> Void, _ done: @escaping () -> Void) {
        start = CACurrentMediaTime()
        self.seconds = seconds
        self.done = done
        self.step = { [weak map, unowned self] in if let map { step(map, CACurrentMediaTime() - start) } }
        link = CADisplayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick() {
        step?()
        guard CACurrentMediaTime() - start > seconds else { return }
        link?.invalidate()
        (link, step) = (nil, nil)
        let done = done
        self.done = nil
        done?()
    }
}

/// Measures the main thread's busy stretches, the processor's time, the memory and the map's frames.
@MainActor
final class Meter {
    static let shared = Meter()

    private var busy: [Double] = [], frames: [(at: Double, encoding: Double, rendering: Double)] = [], awake: Double?
    private var began = 0.0, cpu = 0.0, main = 0.0
    private nonisolated let peak = OSAllocatedUnfairLock(initialState: 0)
    private nonisolated static let served = OSAllocatedUnfairLock<(count: Int, seconds: Double, bytes: Int, most: Double)>(initialState: (0, 0, 0, 0))

    /// Each stretch from when the main thread wakes up until it waits again. Nothing on screen can move within one.
    func watch() {
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, .max) { [weak self] _, activity in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = CACurrentMediaTime()
                if activity == .afterWaiting { self.awake = now } else if let awake = self.awake {
                    self.busy.append(now - awake)
                    self.awake = nil
                    if Profile.environment["PROFILE_PAUSES"] != nil, now - awake > 0.05 {
                        Profile.write("pause", ["from": Date().timeIntervalSince1970 - (now - awake), "ms": (now - awake) * 1000])
                    }
                }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        let peak = peak
        Thread.detachNewThread { while true { let now = Self.memory(); peak.withLock { $0 = max($0, now) }; usleep(20_000) } }
    }

    func frame(encoding: Double, rendering: Double) { frames.append((CACurrentMediaTime(), encoding, rendering)) }

    nonisolated static func served(_ seconds: Double, bytes: Int) { served.withLock { $0 = ($0.count + 1, $0.seconds + seconds, $0.bytes + bytes, max($0.most, seconds)) } }

    func start() {
        (busy, frames) = ([], [])
        peak.withLock { $0 = Self.memory() }
        Self.served.withLock { $0 = (0, 0, 0, 0) }
        (began, cpu, main) = (CACurrentMediaTime(), Self.processor(), Self.thread())
    }

    func stop() -> [String: Any] {
        let seconds = CACurrentMediaTime() - began, long = busy.sorted(by: >).map { $0 * 1000 }, tiles = Self.served.withLock { $0 }
        let gaps = zip(frames, frames.dropFirst()).map { ($1.at - $0.at) * 1000 }.sorted(by: >)
        func round(_ v: Double) -> Double { (v * 10).rounded() / 10 }
        return [
            "seconds": round(seconds), "cpu_percent": round((Self.processor() - cpu) / seconds * 100), "main_percent": round((Self.thread() - main) / seconds * 100),
            "stalls_over_16": long.count { $0 > 16.7 }, "stalls_over_50": long.count { $0 > 50 }, "stalls_over_100": long.count { $0 > 100 }, "stalls_over_250": long.count { $0 > 250 },
            "longest_stalls_ms": long.prefix(5).map(round),
            "memory_mb": Self.memory() >> 20, "peak_mb": peak.withLock { $0 } >> 20,
            "frames": frames.count, "longest_frame_gaps_ms": gaps.prefix(5).map(round),
            "encoding_ms": frames.isEmpty ? 0 : round(frames.map(\.encoding).reduce(0, +) / Double(frames.count) * 1000),
            "rendering_ms": frames.isEmpty ? 0 : round(frames.map(\.rendering).reduce(0, +) / Double(frames.count) * 1000),
            "tiles": tiles.count, "tile_ms_sum": round(tiles.seconds * 1000), "tile_ms_max": round(tiles.most * 1000), "tile_kb": tiles.bytes >> 10,
        ]
    }

    func now() -> [String: Any] { ["memory_mb": Self.memory() >> 20, "peak_mb": peak.withLock { $0 } >> 20, "cpu_seconds": Self.processor()] }

    /// What iOS counts against the app's limit.
    private nonisolated static func memory() -> Int {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Int(info.phys_footprint)
    }

    private nonisolated static func processor() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }

    /// The calling thread's processor time.
    private nonisolated static func thread() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }
}

extension MapView.Coordinator {
    func mapViewDidFinishRenderingFrame(_ map: MLNMapView, fullyRendered: Bool, renderingStats stats: MLNRenderingStats) {
        Meter.shared.frame(encoding: stats.encodingTime, rendering: stats.renderingTime)
        Profile.drawn(isWhole: fullyRendered, profiledModel)
    }
}
#endif
