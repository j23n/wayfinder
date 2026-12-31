import CryptoKit
import Foundation
import os
import WayfinderKit

/// The person's AT Protocol account, such as a Bluesky one: signing in on their own server, and their records there.
///
/// This is OAuth as https://atproto.com/specs/oauth asks for it. Every request is signed with a key that never
/// leaves the device (DPoP), so a token that got lost is worth nothing.
actor ATProto {
    struct Session: Codable, Sendable {
        var did: String
        var handle: String
        var server: URL
        var issuer: String
        var tokenEndpoint: URL
        var access: String
        var refresh: String
        var key: Data
    }

    enum Problem: Error, Equatable {
        case noSuchHandle, noServer, refused(String), signedOut
        /// The server can't be reached, so it's worth trying again later.
        case offline
    }

    /// Where the app says who it is. The file is docs/client-metadata.json.
    static let client = "https://j23n.github.io/wayfinder/client-metadata.json"
    static let scheme = "io.github.j23n"
    private static let callback = scheme + ":/callback"
    private static let scope = "atproto repo:" + Review.collection
    private static let log = Logger(subsystem: "com.j23n.wayfinder", category: "atproto")

    private let keychain: Keychain
    private let web: URLSession
    private(set) var session: Session?
    /// The last number each server gave to sign with.
    private var nonces: [String: String] = [:]

    init(keychain: Keychain = Keychain(), web: URLSession = .shared) {
        self.keychain = keychain
        self.web = web
        session = keychain.read(Session.self, "atproto")
    }

    private func keep(_ new: Session?) {
        session = new
        keychain.write(new, "atproto")
    }

    // MARK: Who is who

    private struct Document: Decodable {
        struct Service: Decodable { var id: String; var type: String; var serviceEndpoint: String }
        var id: String
        var alsoKnownAs: [String]?
        var service: [Service]?
        var handle: String? { alsoKnownAs?.first { $0.hasPrefix("at://") }.map { String($0.dropFirst(5)) } }
        var server: URL? { service?.first { $0.id.hasSuffix("#atproto_pds") && $0.type == "AtprotoPersonalDataServer" }.flatMap { URL(string: $0.serviceEndpoint) }.flatMap { $0.scheme == "https" ? $0 : nil } }
    }

    private func get<T: Decodable>(_ type: T.Type, _ url: URL?) async throws -> T {
        guard let url else { throw Problem.noServer }
        let (data, response) = try await load(URLRequest(url: url))
        guard response.statusCode == 200, let value = try? JSONDecoder().decode(type, from: data) else { throw Problem.noServer }
        return value
    }

    private func load(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await web.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw Problem.noServer }
            return (data, response)
        } catch is URLError { throw Problem.offline }
    }

    private func url(_ base: String, _ path: String, _ items: [(String, String)] = []) -> URL? {
        var c = URLComponents(string: base)
        c?.path = path
        if !items.isEmpty { c?.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) } }
        // A "+" in a value would be read as a space
        if let query = c?.percentEncodedQuery { c?.percentEncodedQuery = query.replacingOccurrences(of: "+", with: "%2B") }
        return c?.url
    }

    private func did(of handle: String) async throws -> String {
        struct Answer: Decodable { var did: String }
        if let known = try? await get(Answer.self, url("https://public.api.bsky.app", "/xrpc/com.atproto.identity.resolveHandle", [("handle", handle)])) { return known.did }
        if let own = url("https://" + handle, "/.well-known/atproto-did"), let (data, response) = try? await load(URLRequest(url: own)), response.statusCode == 200 {
            let did = String(decoding: data.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if did.hasPrefix("did:") { return did }
        }
        throw Problem.noSuchHandle
    }

    private func document(of did: String) async throws -> Document {
        let found: Document
        if did.hasPrefix("did:plc:") { found = try await get(Document.self, URL(string: "https://plc.directory/" + did)) } else if did.hasPrefix("did:web:") {
            found = try await get(Document.self, url("https://" + did.dropFirst(8), "/.well-known/did.json"))
        } else { throw Problem.noServer }
        guard found.id == did else { throw Problem.noServer }
        return found
    }

    // MARK: Signing in

    /// - Parameter open: shows a page, and gives the parameters that it comes back with.
    /// - Returns: false when the person closed the page.
    func signIn(_ text: String, open: @Sendable (URL) async throws -> [String: String]?) async throws -> Bool {
        let handle = text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingPrefix("@").lowercased()
        let did = handle.hasPrefix("did:") ? handle : try await did(of: handle)
        let document = try await document(of: did)
        guard handle.hasPrefix("did:") || document.handle?.lowercased() == handle else { throw Problem.noSuchHandle }
        guard let server = document.server else { throw Problem.noServer }

        struct Resource: Decodable { var authorization_servers: [String] }
        struct Issuer: Decodable { var issuer: String; var authorization_endpoint: String; var token_endpoint: String; var pushed_authorization_request_endpoint: String }
        let resource = try await get(Resource.self, url(server.absoluteString, "/.well-known/oauth-protected-resource"))
        guard let issuer = resource.authorization_servers.first else { throw Problem.noServer }
        let ways = try await get(Issuer.self, url(issuer, "/.well-known/oauth-authorization-server"))
        guard ways.issuer == issuer, let push = URL(string: ways.pushed_authorization_request_endpoint), let token = URL(string: ways.token_endpoint), token.scheme == "https", push.scheme == "https" else { throw Problem.noServer }

        let key = P256.Signing.PrivateKey(), verifier = OAuth.random(), state = OAuth.random(16)
        struct Pushed: Decodable { var request_uri: String }
        let pushed = try await post(push, [("client_id", Self.client), ("response_type", "code"), ("code_challenge", OAuth.challenge(for: verifier)), ("code_challenge_method", "S256"),
                                           ("state", state), ("redirect_uri", Self.callback), ("scope", Self.scope), ("login_hint", handle)], key: key)
        guard let request = try? JSONDecoder().decode(Pushed.self, from: pushed), var page = URLComponents(string: ways.authorization_endpoint) else { throw Problem.noServer }
        page.queryItems = [URLQueryItem(name: "client_id", value: Self.client), URLQueryItem(name: "request_uri", value: request.request_uri)]
        guard let address = page.url, let back = try await open(address) else { return false }
        if back["error"] == "access_denied" { return false }
        guard back["state"] == state, back["iss"] == issuer, let code = back["code"] else { throw Problem.refused(back["error_description"] ?? back["error"] ?? "The sign-in wasn’t complete.") }

        let answer = try await post(token, [("grant_type", "authorization_code"), ("code", code), ("redirect_uri", Self.callback), ("client_id", Self.client), ("code_verifier", verifier)], key: key)
        // The page let the person pick any account, so it has to be the one that was asked for
        guard let tokens = try? JSONDecoder().decode(Tokens.self, from: answer), tokens.sub == did, tokens.token_type.lowercased() == "dpop", let refresh = tokens.refresh_token else { throw Problem.refused("That was a different account.") }
        keep(Session(did: did, handle: document.handle ?? handle, server: server, issuer: issuer, tokenEndpoint: token, access: tokens.access_token, refresh: refresh, key: key.rawRepresentation))
        return true
    }

    func signOut() { keep(nil) }

    private struct Tokens: Decodable { var access_token: String; var token_type: String; var refresh_token: String?; var sub: String }

    private func renew() async throws {
        guard var s = session, let key = try? P256.Signing.PrivateKey(rawRepresentation: s.key) else { throw Problem.signedOut }
        do {
            let answer = try await post(s.tokenEndpoint, [("grant_type", "refresh_token"), ("refresh_token", s.refresh), ("client_id", Self.client)], key: key)
            guard let tokens = try? JSONDecoder().decode(Tokens.self, from: answer), tokens.sub == s.did else { throw Problem.signedOut }
            s.access = tokens.access_token
            s.refresh = tokens.refresh_token ?? s.refresh
            keep(s)
        } catch Problem.refused(let why) {
            Self.log.notice("The sign-in has ended: \(why, privacy: .public)")
            keep(nil)
            throw Problem.signedOut
        }
    }

    // MARK: Signed requests

    private func post(_ url: URL, _ fields: [(String, String)], key: P256.Signing.PrivateKey) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = OAuth.form(fields)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await signed(request, key: key, token: nil)
        guard (200 ..< 300).contains(response.statusCode) else {
            if response.statusCode >= 500 { throw Problem.offline }
            struct Failure: Decodable { var error: String?; var error_description: String? }
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            throw Problem.refused(failure?.error_description ?? failure?.error ?? "Error \(response.statusCode)")
        }
        return data
    }

    /// Sends a request with its proof, and again when the server wants a newer number in it.
    private func signed(_ request: URLRequest, key: P256.Signing.PrivateKey, token: String?) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, let host = url.host() else { throw Problem.noServer }
        var request = request
        if let token { request.setValue("DPoP " + token, forHTTPHeaderField: "Authorization") }
        for isLast in [false, true] {
            let used = nonces[host]
            request.setValue(try Self.proof(method: request.httpMethod ?? "GET", url: url, key: key, nonce: used, token: token), forHTTPHeaderField: "DPoP")
            let (data, response) = try await load(request)
            let new = response.value(forHTTPHeaderField: "DPoP-Nonce")
            if let new { nonces[host] = new }
            let wantsNonce = (response.value(forHTTPHeaderField: "WWW-Authenticate") ?? "").contains("use_dpop_nonce") || String(decoding: data.prefix(400), as: UTF8.self).contains("use_dpop_nonce")
            if !isLast, wantsNonce, new != nil, new != used { continue }
            return (data, response)
        }
        throw Problem.noServer
    }

    static func proof(method: String, url: URL, key: P256.Signing.PrivateKey, nonce: String?, token: String?, now: Date = Date()) throws -> String {
        let point = key.publicKey.x963Representation.dropFirst()
        struct Head: Encodable {
            struct JWK: Encodable { var kty = "EC"; var crv = "P-256"; var x: String; var y: String }
            var typ = "dpop+jwt"; var alg = "ES256"; var jwk: JWK
        }
        struct Body: Encodable { var jti: String; var htm: String; var htu: String; var iat: Int; var nonce: String?; var ath: String? }
        var plain = URLComponents(url: url, resolvingAgainstBaseURL: false)
        plain?.query = nil
        plain?.fragment = nil
        let head = Head(jwk: .init(x: Data(point.prefix(32)).base64URL, y: Data(point.suffix(32)).base64URL))
        let body = Body(jti: OAuth.random(16), htm: method, htu: plain?.string ?? url.absoluteString, iat: Int(now.timeIntervalSince1970), nonce: nonce, ath: token.map { OAuth.challenge(for: $0) })
        let coder = JSONEncoder()
        coder.outputFormatting = .withoutEscapingSlashes
        let text = try coder.encode(head).base64URL + "." + coder.encode(body).base64URL
        return try text + "." + key.signature(for: Data(text.utf8)).rawRepresentation.base64URL
    }

    private func call(_ method: String, _ body: Data) async throws -> Data {
        for isLast in [false, true] {
            guard let s = session, let key = try? P256.Signing.PrivateKey(rawRepresentation: s.key), let url = url(s.server.absoluteString, "/xrpc/" + method) else { throw Problem.signedOut }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let (data, response) = try await signed(request, key: key, token: s.access)
            if (200 ..< 300).contains(response.statusCode) { return data }
            if response.statusCode == 401, !isLast { try await renew(); continue }
            if response.statusCode >= 500 || response.statusCode == 429 { throw Problem.offline }
            struct Failure: Decodable { var message: String?; var error: String? }
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            throw Problem.refused(failure?.message ?? failure?.error ?? "Error \(response.statusCode)")
        }
        throw Problem.signedOut
    }

    // MARK: Reviews

    /// Puts a review into the person's account.
    func post(_ review: Review) async throws -> Review {
        guard let s = session else { throw Problem.signedOut }
        let record = try JSONSerialization.jsonObject(with: review.record())
        let body = try JSONSerialization.data(withJSONObject: ["repo": s.did, "collection": Review.collection, "record": record])
        struct Answer: Decodable { var uri: String }
        let answer = try JSONDecoder().decode(Answer.self, from: try await call("com.atproto.repo.createRecord", body))
        var out = review
        (out.id, out.author, out.handle) = (answer.uri, s.did, s.handle)
        return out
    }

    func delete(_ review: Review) async throws {
        guard let s = session, review.author == s.did else { throw Problem.signedOut }
        _ = try await call("com.atproto.repo.deleteRecord", JSONSerialization.data(withJSONObject: ["repo": s.did, "collection": Review.collection, "rkey": review.key]))
    }

    private struct Records: Decodable {
        struct One: Decodable { var uri: String; var value: Raw }
        var records: [One]
    }

    /// Any JSON, kept as it is.
    private struct Raw: Decodable {
        let data: Data
        private indirect enum Value: Codable {
            case text(String), whole(Int), number(Double), yes(Bool), list([Value]), map([String: Value]), none
            init(from decoder: any Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let v = try? c.decode(Bool.self) { self = .yes(v) } else if let v = try? c.decode(Int.self) { self = .whole(v) } else if let v = try? c.decode(Double.self) { self = .number(v) } else if let v = try? c.decode(String.self) { self = .text(v) } else if let v = try? c.decode([String: Value].self) { self = .map(v) } else if let v = try? c.decode([Value].self) { self = .list(v) } else { self = .none }
            }
            func encode(to encoder: any Encoder) throws {
                var c = encoder.singleValueContainer()
                switch self {
                case .text(let v): try c.encode(v)
                case .whole(let v): try c.encode(v)
                case .number(let v): try c.encode(v)
                case .yes(let v): try c.encode(v)
                case .list(let v): try c.encode(v)
                case .map(let v): try c.encode(v)
                case .none: try c.encodeNil()
                }
            }
        }
        init(from decoder: any Decoder) throws { data = try JSONEncoder().encode(Value(from: decoder)) }
    }

    /// The person's own reviews.
    func own() async throws -> [Review] {
        guard let s = session else { return [] }
        let page = try await get(Records.self, url(s.server.absoluteString, "/xrpc/com.atproto.repo.listRecords", [("repo", s.did), ("collection", Review.collection), ("limit", "100")]))
        return page.records.compactMap { Review(id: $0.uri, record: $0.value.data, author: s.did, handle: s.handle) }
    }

    /// Everyone's reviews of a place, from the accounts they are in. Constellation, a public index of links between
    /// accounts, knows which accounts those are.
    func reviews(of place: String) async throws -> [Review] {
        guard let subject = Review.subject(place) else { return [] }
        struct Links: Decodable {
            struct One: Decodable { var did: String; var rkey: String }
            var linking_records: [One]
        }
        let links = try await get(Links.self, url("https://constellation.microcosm.blue", "/links", [("target", subject), ("collection", Review.collection), ("path", ".subject"), ("limit", "50")]))
        return await withTaskGroup(of: Review?.self) { group in
            for link in links.linking_records.prefix(50) { group.addTask { try? await self.review(link.did, link.rkey) } }
            var out: [Review] = []
            for await r in group { if let r, r.place == place { out.append(r) } }
            return out
        }
    }

    private func review(_ did: String, _ key: String) async throws -> Review? {
        let who = try await document(of: did)
        guard let server = who.server else { return nil }
        let one = try await get(Records.One.self, url(server.absoluteString, "/xrpc/com.atproto.repo.getRecord", [("repo", did), ("collection", Review.collection), ("rkey", key)]))
        return Review(id: "at://\(did)/\(Review.collection)/\(key)", record: one.value.data, author: did, handle: who.handle ?? did)
    }
}
