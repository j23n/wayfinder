import CryptoKit
import Foundation
import os
import WayfinderKit

/// The person's Mangrove account. It's only a key: what it signs is theirs, and there's nothing to sign in to.
actor MangroveAccount {
    struct Session: Codable, Sendable {
        var name: String
        var key: Data
    }

    enum Problem: Error, Equatable {
        case notAKey, signedOut, refused(String)
        /// The server can't be reached, so it's worth trying again later.
        case offline
    }

    private static let uploads = "https://upload.mangrove.reviews"
    private static let log = Logger(subsystem: "com.j23n.wayfinder", category: "mangrove")

    private let keychain: any Secrets
    private let web: URLSession
    private(set) var session: Session?

    init(keychain: any Secrets = Keychain(isShared: true), web: URLSession = .shared) {
        self.keychain = keychain
        self.web = web
        session = keychain.read(Session.self, "mangrove")
    }

    /// Without a place to keep its key, there's no account: its reviews could never be deleted again.
    @discardableResult
    private func keep(_ new: Session?) -> Bool {
        let isKept = keychain.write(new, "mangrove")
        session = isKept ? new : nil
        return isKept
    }

    // MARK: The account

    /// The key can come from the person's other device in the meantime.
    func readAgain() { if session == nil { session = keychain.read(Session.self, "mangrove") } }

    func create(name: String) -> Bool { keep(Session(name: name, key: P256.Signing.PrivateKey().rawRepresentation)) }

    /// Takes the key of an account from somewhere else. Its name is the one on its last review.
    func use(_ text: String) async throws {
        guard let key = Mangrove.Key(text), let own = try? P256.Signing.PrivateKey(rawRepresentation: key.d), own.publicKey.rawRepresentation == key.x + key.y else { throw Problem.notAKey }
        guard keep(Session(name: "", key: key.d)) else { throw Problem.signedOut }
        if let name = try? await self.own().first(where: { !$0.handle.isEmpty })?.handle { rename(name) }
    }

    func rename(_ name: String) {
        guard var s = session else { return }
        s.name = name
        keep(s)
    }

    func signOut() { keep(nil) }

    /// The key as Mangrove's website reads it.
    var copy: String? {
        guard let key = try? key() else { return nil }
        let point = key.publicKey.rawRepresentation
        return Mangrove.Key(x: point.prefix(32), y: point.suffix(32), d: key.rawRepresentation).text
    }

    private func key() throws -> P256.Signing.PrivateKey {
        guard let session, let key = try? P256.Signing.PrivateKey(rawRepresentation: session.key) else { throw Problem.signedOut }
        return key
    }

    // MARK: Reviews

    private func load(_ request: URLRequest, body: Data? = nil) async throws -> Data {
        do {
            let (data, response) = if let body { try await web.upload(for: request, from: body) } else { try await web.data(for: request) }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200 ..< 300).contains(status) { return data }
            Self.log.notice("Mangrove answered \(status)")
            if status >= 500 || status == 429 || status == 0 { throw Problem.offline }
            throw Problem.refused("Mangrove didn’t take it: " + String(decoding: data.prefix(200), as: UTF8.self))
        } catch is URLError { throw Problem.offline }
    }

    private func submit(_ token: String, _ key: P256.Signing.PrivateKey) async throws -> String {
        guard let url = URL(string: Mangrove.host + "/submit") else { throw Problem.offline }
        let signature = try key.signature(for: Data(token.utf8)).rawRepresentation.base64URL
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        _ = try await load(request, body: Data((token + "." + signature).utf8))
        return signature
    }

    /// - Parameter pictures: JPEG files without a position in them.
    func post(_ review: Review, pictures: [Data]) async throws -> Review {
        let key = try key()
        var out = review
        out.handle = session?.name ?? ""
        out.date = Date()
        out.pictures = try await upload(pictures)
        out.id = try await submit(Mangrove.token(for: out, key: key.publicKey.derRepresentation), key)
        return out
    }

    func delete(_ review: Review) async throws {
        let key = try key()
        _ = try await submit(Mangrove.token(deleting: review, key: key.publicKey.derRepresentation), key)
    }

    /// The person's own reviews.
    func own() async throws -> [Review] {
        var c = URLComponents(string: Mangrove.host + "/reviews")
        let kid = "-----BEGIN PUBLIC KEY-----" + (try key()).publicKey.derRepresentation.base64EncodedString() + "-----END PUBLIC KEY-----"
        c?.queryItems = [URLQueryItem(name: "kid", value: kid)]
        // A "+" in a value would be read as a space
        let query = c?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        c?.percentEncodedQuery = query
        guard let url = c?.url else { return [] }
        return try Mangrove.reviews(in: await load(URLRequest(url: url)))
    }

    private func upload(_ pictures: [Data]) async throws -> [URL] {
        guard !pictures.isEmpty, let url = URL(string: Self.uploads) else { return [] }
        let boundary = UUID().uuidString
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
        let hashes = try JSONDecoder().decode([String].self, from: await load(request, body: Mangrove.form(pictures, boundary: boundary)))
        // A review only names pictures that arrived as they are here
        guard hashes == pictures.map({ Data(SHA256.hash(data: $0)).base64URL }) else { throw Problem.offline }
        return hashes.compactMap(Mangrove.picture)
    }
}
