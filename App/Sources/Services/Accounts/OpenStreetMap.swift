import Foundation
import WayfinderKit

/// The person's OpenStreetMap account, to correct what the map says about a place and to add missing ones.
actor OpenStreetMap {
    struct Session: Codable, Sendable { var user: String; var token: String }
    enum Problem: Error, Equatable {
        case offline, signedOut, refused(String), gone

        static let nonsense = Problem.refused("OpenStreetMap gave an answer that makes no sense.")
    }

    static let scheme = "com.j23n.wayfinder"
    private static let callback = scheme + ":/openstreetmap"
    private static let site = "https://www.openstreetmap.org", api = "https://api.openstreetmap.org/api/0.6"

    /// The app's ID there, from App/Config/Project.xcconfig. Without one, nobody can sign in.
    static let client: String? = (Bundle.main.object(forInfoDictionaryKey: "OSMClientID") as? String).flatMap { $0.isEmpty ? nil : $0 }

    private let keychain: any Secrets
    private let web: URLSession
    private let version: String
    private(set) var session: Session?

    init(keychain: any Secrets = Keychain(), web: URLSession = .shared, version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") {
        self.keychain = keychain
        self.web = web
        self.version = version
        session = keychain.read(Session.self, "openstreetmap")
    }

    func signIn(open: @Sendable (URL) async throws -> [String: String]?) async throws -> Bool {
        guard let client = Self.client, var page = URLComponents(string: Self.site + "/oauth2/authorize"), let exchange = URL(string: Self.site + "/oauth2/token") else { return false }
        let verifier = OAuth.random(), state = OAuth.random(16)
        page.queryItems = [("client_id", client), ("response_type", "code"), ("redirect_uri", Self.callback), ("scope", "read_prefs write_api write_notes"), ("state", state),
                           ("code_challenge", OAuth.challenge(for: verifier)), ("code_challenge_method", "S256")].map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = page.url, let back = try await open(url), back["error"] != "access_denied" else { return false }
        guard back["state"] == state, let code = back["code"] else { throw Problem.refused(back["error_description"] ?? "The sign-in wasn’t complete.") }
        var request = URLRequest(url: exchange)
        request.httpMethod = "POST"
        request.httpBody = OAuth.form([("grant_type", "authorization_code"), ("code", code), ("redirect_uri", Self.callback), ("client_id", client), ("code_verifier", verifier)])
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        struct Token: Decodable { var access_token: String }
        struct Me: Decodable { struct User: Decodable { var display_name: String }; var user: User }
        guard let token = try? JSONDecoder().decode(Token.self, from: try await load(request)).access_token else { throw Problem.refused("The sign-in wasn’t complete.") }
        let me = try JSONDecoder().decode(Me.self, from: try await call("GET", "/user/details.json", token: token))
        session = Session(user: me.user.display_name, token: token)
        keychain.write(session, "openstreetmap")
        return true
    }

    func signOut() {
        session = nil
        keychain.write(Session?.none, "openstreetmap")
    }

    /// Where a place such as n42 is, on the site and in the API: /node/42
    private static func path(_ place: String) -> String? {
        guard Review.canHave(place), let kind = ["n": "node", "w": "way", "r": "relation"][place.prefix(1)] else { return nil }
        return "/\(kind)/\(place.dropFirst())"
    }

    /// Changes the place, in a changeset of its own.
    func send(_ fix: Fix) async throws {
        guard let session else { throw Problem.signedOut }
        guard let path = Self.path(fix.place.id) else { throw Problem.gone }
        if fix.isClosed {
            var c = URLComponents()
            c.queryItems = [("lat", "\(fix.place.coordinate.lat)"), ("lon", "\(fix.place.coordinate.lon)"), ("text", fix.note + "\n" + Self.site + path)].map { URLQueryItem(name: $0.0, value: $0.1) }
            _ = try await call("POST", "/notes.json?" + (c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B"), token: session.token)
            return
        }
        let now = try await call("GET", path + ".json", token: session.token)
        guard fix.element(from: now, changeset: "0") != nil else { return }
        let changes = fix.tags.keys.sorted().joined(separator: ", ").replacingOccurrences(of: "_", with: " ")
        try await change("Update \(changes) of \(fix.place.title)", token: session.token) { id in
            guard let element = fix.element(from: now, changeset: id) else { throw Problem.nonsense }
            _ = try await call("PUT", path, body: element, token: session.token)
        }
    }

    /// Adds a place, in a changeset of its own.
    /// - Returns: its ID, such as n42. It's an older place's when this person already added it.
    func add(_ new: NewPlace) async throws -> String {
        guard let session else { throw Problem.signedOut }
        if let twin = new.twin(in: try await call("GET", "/map.json?bbox=" + new.around, token: session.token), of: session.user) {
            guard twin.isOwn else { throw Problem.refused("OpenStreetMap already has this place. Your map gets it with its next update.") }
            return twin.id
        }
        return try await change(new.comment, token: session.token) { id in
            let answer = String(decoding: try await call("POST", "/nodes", body: new.element(changeset: id), token: session.token), as: UTF8.self)
            guard let number = Int64(answer.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw Problem.nonsense }
            return "n\(number)"
        }
    }

    /// Opens a changeset, and closes it again whether the change worked or not.
    private func change<Result: Sendable>(_ comment: String, token: String, _ work: (String) async throws -> Result) async throws -> Result {
        let id = String(decoding: try await call("PUT", "/changeset/create", body: Fix.changeset(comment: comment, version: version), token: token), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard Int(id) != nil else { throw Problem.nonsense }
        do {
            let result = try await work(id)
            _ = try? await call("PUT", "/changeset/\(id)/close", token: token)
            return result
        } catch {
            _ = try? await call("PUT", "/changeset/\(id)/close", token: token)
            throw error
        }
    }

    private func call(_ method: String, _ path: String, body: String? = nil, token: String) async throws -> Data {
        guard let url = URL(string: Self.api + path) else { throw Problem.gone }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body.map { Data($0.utf8) }
        if body != nil { request.setValue("text/xml", forHTTPHeaderField: "Content-Type") }
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return try await load(request)
    }

    private func load(_ request: URLRequest) async throws -> Data {
        var request = request
        request.setValue("Wayfinder/\(version) (iOS)", forHTTPHeaderField: "User-Agent")
        let answer: (Data, URLResponse)
        do { answer = try await web.data(for: request) } catch is URLError { throw Problem.offline }
        switch (answer.1 as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200 ..< 300: return answer.0
        case 401: signOut(); throw Problem.signedOut
        case 404, 410: throw Problem.gone
        case 429, 500...: throw Problem.offline
        default: throw Problem.refused(String(decoding: answer.0.prefix(200), as: UTF8.self))
        }
    }
}
