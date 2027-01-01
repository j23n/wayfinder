import Foundation
import Network
import Observation
import os
import WayfinderKit

/// The three accounts, and what goes to them: reviews, corrections and new places. All wait on this device until there's a
/// connection.
@MainActor @Observable
final class Community {
    /// Something that wasn't accepted, and why.
    struct Rejected: Codable, Hashable { var title: String; var reason: String }

    private struct File: Codable {
        var drafts: [Review] = []
        var fixes: [Fix] = []
        var own: [Review] = []
        var rejected: [Rejected] = []
        /// Reviews that the person deleted, which everyone's list can still have for a day.
        var deleted: Set<String>?
        /// Places that the person added, until their map has them.
        var additions: [NewPlace]?
    }

    private(set) var handle: String?
    private(set) var server: String?
    private(set) var mapper: String?
    /// The name on the person's reviews on Mangrove, which can be empty. Nil without an account.
    private(set) var reviewer: String?
    private var file: File { didSet { write() } }
    private var sending: Task<Void, Never>?
    /// Whether something came while the rest was on its way.
    private var sendsAgain = false
    /// The new place that is on its way to OpenStreetMap.
    private var leaving: UUID?
    private var everyones = Reviews()

    @ObservationIgnored private let url: URL
    /// Everyone's reviews, as they came. It has the time when they did.
    @ObservationIgnored private let list: URL
    /// The pictures of reviews that aren't sent yet.
    @ObservationIgnored private let pictures: URL
    @ObservationIgnored private let web: URLSession
    @ObservationIgnored private let mangrove: MangroveAccount
    @ObservationIgnored private let atproto: ATProto
    @ObservationIgnored private let osm: OpenStreetMap
    @ObservationIgnored private let window = SignInWindow()
    @ObservationIgnored private let network = NWPathMonitor()
    private static let log = Logger(subsystem: "com.j23n.wayfinder", category: "community")

    init(file url: URL, atproto: ATProto = ATProto(), mangrove: MangroveAccount = MangroveAccount(), osm: OpenStreetMap = OpenStreetMap(), web: URLSession = .shared) {
        self.url = url
        list = url.deletingLastPathComponent().appending(path: "reviews.json.gz")
        pictures = url.deletingLastPathComponent().appending(path: "pictures")
        self.web = web
        self.mangrove = mangrove
        self.atproto = atproto
        self.osm = osm
        file = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(File.self, from: $0) } ?? File()
        Task { await readAccounts() }
        Task { await readList() }
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in await self?.send() }
        }
        network.start(queue: .global(qos: .utility))
    }

    private func write() {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(file).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { Self.log.error("Can't be written: \(error.localizedDescription, privacy: .public)") }
    }

    private func readAccounts() async {
        let s = await atproto.session
        handle = s?.handle
        server = s?.server.host()
        mapper = await osm.session?.user
        await mangrove.readAgain()
        reviewer = await mangrove.session?.name
    }

    // MARK: Accounts

    static var canFix: Bool { OpenStreetMap.client != nil }

    /// - Returns: what went wrong, or nil.
    func signIn(_ name: String) async -> String? {
        let window = window
        do {
            _ = try await atproto.signIn(name) { try await window.open($0, scheme: ATProto.scheme) }
            await readAccounts()
            await readOwn()
            return nil
        } catch ATProto.Problem.noSuchHandle { return "There’s no account with this handle." } catch ATProto.Problem.offline { return "No connection." } catch ATProto.Problem.refused(let why) { return why } catch {
            Self.log.error("Sign-in failed: \(String(describing: error), privacy: .public)")
            return "This account’s server didn’t answer as expected."
        }
    }

    func signOut() async {
        await atproto.signOut()
        forget(.cartes)
        await readAccounts()
    }

    /// Mangrove needs no sign-up: a new key is a new account.
    /// - Returns: false when this device couldn't keep the key.
    func createReviewer(_ name: String) async -> Bool {
        let isKept = await mangrove.create(name: name.trimmingCharacters(in: .whitespacesAndNewlines))
        await readAccounts()
        return isKept
    }

    /// - Returns: what went wrong, or nil.
    func useReviewer(key: String) async -> String? {
        do { try await mangrove.use(key) } catch { return "This isn’t the key of a Mangrove account." }
        await readAccounts()
        await readOwn()
        return nil
    }

    func renameReviewer(_ name: String) async {
        await mangrove.rename(name.trimmingCharacters(in: .whitespacesAndNewlines))
        await readAccounts()
    }

    func reviewerKey() async -> String? { await mangrove.copy }

    func signOutReviewer() async {
        await mangrove.signOut()
        forget(.mangrove)
        await readAccounts()
    }

    private func forget(_ source: Review.Source) {
        for draft in file.drafts where draft.source == source { drop(draft) }
        file.own.removeAll { $0.source == source }
    }

    func signInToMap() async -> String? {
        let window = window
        do {
            _ = try await osm.signIn { try await window.open($0, scheme: OpenStreetMap.scheme) }
            await readAccounts()
            // What waited since the last sign-in ended
            Task { await send() }
            return nil
        } catch OpenStreetMap.Problem.offline { return "No connection." } catch OpenStreetMap.Problem.refused(let why) { return why } catch { return "OpenStreetMap didn’t answer as expected." }
    }

    func signOutOfMap() async {
        await osm.signOut()
        file.fixes = []
        // What OpenStreetMap has is there for everyone, with or without the account
        file.additions?.removeAll { !$0.isSent }
        await readAccounts()
    }

    // MARK: Reviews

    var ownReviews: [Review] { file.drafts + file.own }
    var fixes: [Fix] { file.fixes }
    var rejected: [Rejected] { file.rejected }

    func isWaiting(_ review: Review) -> Bool { review.id.isEmpty }

    /// Newest first, the person's own on top.
    func reviews(of place: Place) -> [Review] {
        guard place.isOnOpenStreetMap else { return [] }
        let mine = ownReviews.filter { $0.isAbout(place) }
        return mine + everyones.about(place).filter { r in !mine.contains { $0.listID == r.listID } && file.deleted?.contains(r.listID) != true }
    }

    /// The list that pipeline/reviews.py makes once a day.
    private static let everyonesList = URL(string: "https://github.com/j23n/wayfinder/releases/download/reviews/reviews.json.gz")

    /// It has tens of thousands of reviews, so the main thread doesn't read it.
    @concurrent private static func read(_ data: Data) async throws -> Reviews { try Reviews(list: data) }

    func readList() async {
        guard let data = try? Data(contentsOf: list), let all = try? await Self.read(data) else { return }
        everyones = all
    }

    /// Gets everyone's reviews again when they are a day old. Asking for all of them tells nobody which place the person
    /// looks at.
    func refresh() async {
        let age = (try? FileManager.default.attributesOfItem(atPath: list.path)[.modificationDate] as? Date).map { Date().timeIntervalSince($0) } ?? .infinity
        guard age > 86400 || age < 0, let url = Self.everyonesList, let (new, response) = try? await web.data(for: URLRequest(url: url, cachePolicy: .reloadRevalidatingCacheData)),
              (response as? HTTPURLResponse)?.statusCode == 200, let all = try? await Self.read(new) else { return }
        everyones = all
        do { try new.write(to: list, options: .atomic) } catch { Self.log.error("Reviews can't be kept: \(error.localizedDescription, privacy: .public)") }
    }

    /// - Parameter pictures: JPEG files, for Mangrove.
    /// - Returns: whether it's sent, and not only waiting.
    func post(_ text: String, stars: Int?, pictures new: [Data], about place: Place, to sources: Set<Review.Source>) async -> Bool {
        var drafts: [Review] = []
        if sources.contains(.mangrove) { drafts.append(Review(source: .mangrove, handle: reviewer ?? "", place: place, stars: stars, text: text, pictures: new.compactMap(keep))) }
        if sources.contains(.cartes) { drafts.append(Review(handle: handle ?? "", place: place, text: text)) }
        file.drafts += drafts
        await send()
        return !file.drafts.contains { drafts.contains($0) }
    }

    func delete(_ review: Review) async -> Bool {
        if isWaiting(review) { drop(review); return true }
        do {
            switch review.source {
            case .cartes: try await atproto.delete(review)
            case .mangrove: try await mangrove.delete(review)
            }
        } catch { return false }
        file.own.removeAll { $0.id == review.id }
        file.deleted = (file.deleted ?? []).union([review.listID])
        return true
    }

    /// The person can have written some on another device or in another app.
    func readOwn() async {
        if handle != nil, let new = try? await atproto.own() { file.own = (file.own.filter { $0.source != .cartes } + new).sorted { $0.date > $1.date } }
        if reviewer != nil, let new = try? await mangrove.own() { file.own = (file.own.filter { $0.source != .mangrove } + new).sorted { $0.date > $1.date } }
    }

    // MARK: Pictures that wait

    private func keep(_ picture: Data) -> URL? {
        let url = pictures.appending(path: UUID().uuidString + ".jpg")
        do {
            try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
            try picture.write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
            return url
        } catch {
            Self.log.error("A picture can't be kept: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Where a waiting review's picture is now. An update of the app moves its folder.
    func stored(_ picture: URL) -> URL { picture.isFileURL ? pictures.appending(path: picture.lastPathComponent) : picture }

    /// Forgets a waiting review and its pictures.
    private func drop(_ draft: Review) {
        file.drafts.removeAll { $0 == draft }
        for picture in draft.pictures { try? FileManager.default.removeItem(at: stored(picture)) }
    }

    // MARK: Corrections

    /// The place with the person's corrections that aren't on the map yet.
    func fixed(_ place: Place) -> Place { file.fixes.filter { $0.place.id == place.id }.reduce(addition(of: place)?.place ?? place) { $1.applied(to: $0) } }

    func send(_ fix: Fix) async -> Bool {
        file.fixes.append(fix)
        await send()
        return !file.fixes.contains { $0.id == fix.id }
    }

    // MARK: New places

    enum Added: Equatable { case sent(NewPlace), waiting, refused(String) }

    /// The places that the person added and their map doesn't have yet, the newest last.
    var additions: [NewPlace] { file.additions ?? [] }

    /// What the person added, for the place on a page. That may still have the ID from before OpenStreetMap had it.
    func addition(of place: Place) -> NewPlace? { additions.first { $0.place.id == place.id || Place.point($0.place.coordinate).id == place.id } }

    func add(_ new: NewPlace) async -> Added {
        file.additions = additions + [new]
        await send()
        if let now = additions.first(where: { $0.id == new.id }) { return now.isSent ? .sent(now) : .waiting }
        // The form is still open, and says why itself
        guard let last = file.rejected.last, last.title == new.place.title else { return .waiting }
        file.rejected.removeLast()
        return .refused(last.reason)
    }

    /// Forgets a place that waits.
    /// - Returns: false when it's too late for that.
    func withdraw(_ new: NewPlace) -> Bool {
        guard leaving != new.id, additions.contains(where: { $0.id == new.id && !$0.isSent }) else { return false }
        file.additions?.removeAll { $0.id == new.id }
        return true
    }

    /// Forgets the places that the maps have by now.
    func forgetAdditions(on maps: [Pack]) {
        let left = additions.filter { new in
            !new.isSent || !maps.contains { $0.info.contains(new.place.coordinate) && (new.isOlder(thanMapOf: $0.info.date) || $0.places.place(new.place.id) != nil) }
        }
        if left.count != additions.count { file.additions = left }
    }

    private func sendAdditions() async {
        for new in additions where !new.isSent {
            leaving = new.id
            defer { leaving = nil }
            do {
                let id = try await osm.add(new)
                if let i = file.additions?.firstIndex(where: { $0.id == new.id }) { file.additions?[i].sent(as: id) }
            } catch OpenStreetMap.Problem.refused(let why) { reject(new, why) } catch OpenStreetMap.Problem.gone { reject(new, "OpenStreetMap didn’t answer as expected.") } catch { return }
        }
    }

    // MARK: Sending

    /// Sends all that waits. Returns once it was tried, also when something else was being sent before.
    func send() async {
        if let sending {
            sendsAgain = true
            return await sending.value
        }
        let now = Task {
            repeat {
                sendsAgain = false
                await sendAll()
            } while sendsAgain
            sending = nil
        }
        sending = now
        await now.value
    }

    private func sendAll() async {
        // One server that can't be reached doesn't hold up the other
        var ready: Set<Review.Source> = []
        if handle != nil { ready.insert(.cartes) }
        if reviewer != nil { ready.insert(.mangrove) }
        for draft in file.drafts where ready.contains(draft.source) {
            do {
                let posted = switch draft.source {
                case .cartes: try await atproto.post(draft)
                case .mangrove: try await mangrove.post(draft, pictures: draft.pictures.compactMap { try? Data(contentsOf: stored($0)) })
                }
                drop(draft)
                file.own.insert(posted, at: 0)
            } catch ATProto.Problem.refused(let why) { reject(draft, why) } catch MangroveAccount.Problem.refused(let why) { reject(draft, why) } catch { ready.remove(draft.source) }
        }
        if mapper != nil {
            for fix in file.fixes {
                do {
                    try await osm.send(fix)
                    file.fixes.removeAll { $0.id == fix.id }
                    if let i = file.additions?.firstIndex(where: { $0.place.id == fix.place.id }) { file.additions?[i].apply(fix) }
                } catch OpenStreetMap.Problem.refused(let why) { reject(fix, why) } catch OpenStreetMap.Problem.gone {
                    reject(fix, "It’s no longer on OpenStreetMap.")
                    file.additions?.removeAll { $0.place.id == fix.place.id }
                } catch { break }
            }
            await sendAdditions()
        }
        await readAccounts()
    }

    private func reject(_ draft: Review, _ why: String) {
        drop(draft)
        file.rejected.append(Rejected(title: draft.placeName, reason: why))
    }

    private func reject(_ fix: Fix, _ why: String) {
        file.fixes.removeAll { $0.id == fix.id }
        file.rejected.append(Rejected(title: fix.place.title, reason: why))
    }

    private func reject(_ new: NewPlace, _ why: String) {
        file.additions?.removeAll { $0.id == new.id }
        file.rejected.append(Rejected(title: new.place.title, reason: why))
    }

    func forgetRejected() { file.rejected = [] }
}
