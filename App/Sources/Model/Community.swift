import Foundation
import Network
import Observation
import os
import WayfinderKit

/// The two accounts, and what goes to them: reviews and corrections. Both wait on this device until there's a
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
    }

    private(set) var handle: String?
    private(set) var server: String?
    private(set) var mapper: String?
    private var file: File { didSet { write() } }
    private var isSending = false
    /// Everyone's reviews, by place.
    private var everyones: [String: [Review]] = [:]

    @ObservationIgnored private let url: URL
    /// Everyone's reviews, as they came. It has the time when they did.
    @ObservationIgnored private let list: URL
    @ObservationIgnored private let atproto: ATProto
    @ObservationIgnored private let osm: OpenStreetMap
    @ObservationIgnored private let window = SignInWindow()
    @ObservationIgnored private let network = NWPathMonitor()
    private static let log = Logger(subsystem: "com.j23n.wayfinder", category: "community")

    init(file url: URL, atproto: ATProto = ATProto(), osm: OpenStreetMap = OpenStreetMap()) {
        self.url = url
        list = url.deletingLastPathComponent().appending(path: "reviews.json")
        self.atproto = atproto
        self.osm = osm
        file = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(File.self, from: $0) } ?? File()
        everyones = (try? Data(contentsOf: list)).flatMap { try? Review.all(in: $0) } ?? [:]
        Task { await readAccounts() }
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
        file.drafts = []
        file.own = []
        await readAccounts()
    }

    func signInToMap() async -> String? {
        let window = window
        do {
            _ = try await osm.signIn { try await window.open($0, scheme: OpenStreetMap.scheme) }
            await readAccounts()
            return nil
        } catch OpenStreetMap.Problem.offline { return "No connection." } catch OpenStreetMap.Problem.refused(let why) { return why } catch { return "OpenStreetMap didn’t answer as expected." }
    }

    func signOutOfMap() async {
        await osm.signOut()
        file.fixes = []
        await readAccounts()
    }

    // MARK: Reviews

    var ownReviews: [Review] { file.drafts + file.own }
    var fixes: [Fix] { file.fixes }
    var rejected: [Rejected] { file.rejected }

    func isWaiting(_ review: Review) -> Bool { review.id.isEmpty }

    /// Newest first, the person's own on top.
    func reviews(of place: Place) -> [Review] {
        let mine = ownReviews.filter { $0.place == place.id }
        return mine + (everyones[place.id] ?? []).filter { r in !mine.contains { $0.id == r.id } && file.deleted?.contains(r.id) != true }
    }

    /// Gets everyone's reviews again when they are a day old.
    func refresh() async {
        let age = (try? FileManager.default.attributesOfItem(atPath: list.path)[.modificationDate] as? Date).map { Date().timeIntervalSince($0) } ?? .infinity
        guard age > 86400 || age < 0, let new = try? await atproto.everyonesReviews(), let all = try? Review.all(in: new) else { return }
        everyones = all
        do { try new.write(to: list, options: .atomic) } catch { Self.log.error("Reviews can't be kept: \(error.localizedDescription, privacy: .public)") }
    }

    func post(_ text: String, about place: Place) async -> Bool {
        file.drafts.append(Review(handle: handle ?? "", place: place, text: text))
        await send()
        return !file.drafts.contains { $0.place == place.id }
    }

    func delete(_ review: Review) async -> Bool {
        if isWaiting(review) { file.drafts.removeAll { $0 == review }; return true }
        do { try await atproto.delete(review) } catch { return false }
        file.own.removeAll { $0.id == review.id }
        file.deleted = (file.deleted ?? []).union([review.id])
        return true
    }

    private func readOwn() async { if let own = try? await atproto.own() { file.own = own.sorted { $0.date > $1.date } } }

    // MARK: Corrections

    /// The place with the person's corrections that aren't on the map yet.
    func fixed(_ place: Place) -> Place { file.fixes.filter { $0.place.id == place.id }.reduce(place) { $1.applied(to: $0) } }

    func send(_ fix: Fix) async -> Bool {
        file.fixes.append(fix)
        await send()
        return !file.fixes.contains { $0.id == fix.id }
    }

    // MARK: Sending

    func send() async {
        guard !isSending else { return }
        isSending = true
        defer { isSending = false }
        if handle != nil {
            for draft in file.drafts {
                do {
                    let posted = try await atproto.post(draft)
                    file.drafts.removeAll { $0 == draft }
                    file.own.insert(posted, at: 0)
                } catch ATProto.Problem.refused(let why) {
                    file.drafts.removeAll { $0 == draft }
                    file.rejected.append(Rejected(title: draft.placeName, reason: why))
                } catch { break }
            }
        }
        if mapper != nil {
            for fix in file.fixes {
                do {
                    try await osm.send(fix)
                    file.fixes.removeAll { $0.id == fix.id }
                } catch OpenStreetMap.Problem.refused(let why) { reject(fix, why) } catch OpenStreetMap.Problem.gone { reject(fix, "It’s no longer on OpenStreetMap.") } catch { break }
            }
        }
        await readAccounts()
    }

    private func reject(_ fix: Fix, _ why: String) {
        file.fixes.removeAll { $0.id == fix.id }
        file.rejected.append(Rejected(title: fix.place.title, reason: why))
    }

    func forgetRejected() { file.rejected = [] }
}
