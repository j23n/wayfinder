import Foundation

/// The format of Mangrove, https://mangrove.reviews: a review is a JSON web token that its author's key signs, and the
/// signature is its ID.
public enum Mangrove {
    public static let host = "https://api.mangrove.reviews"
    static let files = "https://files.mangrove.reviews/"
    static let client = "https://j23n.github.io/wayfinder/"
    public static let mostPictures = 5
    public static let longestName = 50

    /// Where a picture is. Its name there is the hash of its bytes.
    public static func picture(_ hash: String) -> URL? {
        hash.count == 43 && hash.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) } ? URL(string: files + hash) : nil
    }

    // MARK: What gets signed

    private struct Head: Encodable { var alg = "ES256"; var kid: String; var typ = "JWT" }

    private struct Body: Codable {
        struct Picture: Codable { var src: String }
        struct About: Codable { var client_id: String?; var nickname: String?; var osm_id: String? }
        var iat: Int
        var sub: String
        var action: String?
        var rating: Int?
        var opinion: String?
        var images: [Picture]?
        var metadata: About?
    }

    /// The token without its signature.
    /// - Parameter key: the public key, in DER.
    private static func token(_ body: Body, key: Data) throws -> String {
        let coder = JSONEncoder()
        coder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        // On one line, as Mangrove writes it: this text is who the author is
        let head = Head(kid: "-----BEGIN PUBLIC KEY-----" + key.base64EncodedString() + "-----END PUBLIC KEY-----")
        return try coder.encode(head).base64URL + "." + coder.encode(body).base64URL
    }

    /// Mangrove counts bytes.
    private static func cut(_ text: String, to most: Int) -> String {
        var out = text
        while out.utf8.count > most { out.removeLast() }
        return out
    }

    public static func token(for review: Review, key: Data) throws -> String {
        guard let c = review.coordinate, !review.placeName.isEmpty else { throw Review.Problem.notAPlace }
        guard review.stars != nil || !review.text.isEmpty else { throw Review.Problem.nothingInIt }
        var plain = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: "\u{0}" ... "\u{7F}"))
        plain.insert(charactersIn: "-._~")
        let name = cut(review.placeName, to: 100).addingPercentEncoding(withAllowedCharacters: plain) ?? ""
        let place = String(format: "geo:%.6f,%.6f?q=", c.lat, c.lon) + name + "&u=\(Int(review.within))"
        let kinds = ["n": "node", "w": "way", "r": "relation"]
        let osm = Review.canHave(review.place) ? kinds[String(review.place.prefix(1))].map { $0 + "/" + review.place.dropFirst() } : nil
        let about = Body.About(client_id: client, nickname: review.handle.isEmpty ? nil : cut(review.handle, to: longestName), osm_id: osm)
        return try token(Body(iat: Int(review.date.timeIntervalSince1970), sub: place, rating: review.stars.map { ($0 - 1) * 25 }, opinion: review.text.isEmpty ? nil : review.text,
                              images: review.pictures.isEmpty ? nil : review.pictures.map { .init(src: $0.absoluteString) }, metadata: about), key: key)
    }

    /// What takes a review back.
    public static func token(deleting review: Review, key: Data, date: Date = Date()) throws -> String {
        try token(Body(iat: Int(date.timeIntervalSince1970), sub: "urn:maresi:" + review.id, action: "delete", metadata: .init(client_id: client)), key: key)
    }

    // MARK: What comes back

    /// An author's reviews of places, newest first, as Mangrove's server answers.
    public static func reviews(in answer: Data) throws -> [Review] {
        struct Answer: Decodable {
            struct One: Decodable { var signature: String; var payload: Body; var original_sub: String? }
            var reviews: [One]
        }
        return try JSONDecoder().decode(Answer.self, from: answer).reviews.compactMap { one -> Review? in
            let p = one.payload
            guard p.action == nil || p.action == "edit", let (c, name, within) = position(one.original_sub ?? p.sub) else { return nil }
            // A correction has an ID of its own, but it's still the first one that can be deleted
            let id = p.action == "edit" ? String(p.sub.dropFirst("urn:maresi:".count)) : one.signature
            let osm = (p.metadata?.osm_id ?? "").split(separator: "/"), place = osm.count > 1 ? String(osm[0].prefix(1) + osm[1]) : ""
            var r = Review(source: .mangrove, id: id, handle: p.metadata?.nickname ?? "", place: Review.canHave(place) ? place : "", text: p.opinion ?? "", date: Date(timeIntervalSince1970: Double(p.iat)))
            (r.placeName, r.coordinate, r.within) = (name, c, within)
            r.stars = p.rating.map { 1 + Int((Double(min(100, max(0, $0))) / 25).rounded()) }
            r.pictures = (p.images ?? []).compactMap { $0.src.hasPrefix(files) ? picture(String($0.src.dropFirst(files.count))) : nil }
            return r
        }.sorted { $0.date > $1.date }
    }

    /// geo:44.49381,11.33871?q=Caff%C3%A8&u=30
    private static func position(_ sub: String) -> (Coordinate, String, Double)? {
        guard sub.hasPrefix("geo:") else { return nil }
        let halves = sub.dropFirst(4).split(separator: "?", maxSplits: 1), numbers = halves.first?.split(separator: ",").compactMap { Double($0) } ?? []
        guard halves.count == 2, numbers.count == 2 else { return nil }
        let items = Dictionary(halves[1].split(separator: "&").map { $0.split(separator: "=", maxSplits: 1).map(String.init) }.filter { $0.count == 2 }.map { ($0[0], $0[1]) }, uniquingKeysWith: { a, _ in a })
        guard let name = items["q"]?.removingPercentEncoding else { return nil }
        return (Coordinate(lat: numbers[0], lon: numbers[1]), name, items["u"].flatMap(Double.init) ?? 30)
    }

    // MARK: Pictures

    /// The body of a request that uploads pictures.
    public static func form(_ pictures: [Data], boundary: String) -> Data {
        var out = Data()
        for (i, picture) in pictures.enumerated() {
            out += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"files\"; filename=\"\(i + 1).jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
            out += picture + Data("\r\n".utf8)
        }
        return out + Data("--\(boundary)--\r\n".utf8)
    }

    // MARK: The key

    /// An account's key as Mangrove's website saves and reads it, which calls it the account's password.
    public struct Key: Sendable, Equatable {
        /// The point that is the public key, and the number that is the private one. 32 bytes each.
        public var x: Data, y: Data, d: Data
        public init(x: Data, y: Data, d: Data) { (self.x, self.y, self.d) = (x, y, d) }

        private struct JWK: Codable { var crv, d, kty, x, y: String; var ext: Bool?; var key_ops: [String]?; var metadata: String? }
        private static let note = "Mangrove private key"

        public init?(_ text: String) {
            var data = Data(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
            // It can be JSON within a JSON string
            if let inner = try? JSONDecoder().decode(String.self, from: data) { data = Data(inner.utf8) }
            guard let k = try? JSONDecoder().decode(JWK.self, from: data), k.metadata == Self.note, k.kty == "EC", k.crv == "P-256",
                  let x = Data(base64URL: k.x), let y = Data(base64URL: k.y), let d = Data(base64URL: k.d), x.count == 32, y.count == 32, d.count == 32 else { return nil }
            self.init(x: x, y: y, d: d)
        }

        public var text: String {
            let coder = JSONEncoder()
            coder.outputFormatting = .sortedKeys
            let jwk = JWK(crv: "P-256", d: d.base64URL, kty: "EC", x: x.base64URL, y: y.base64URL, ext: true, key_ops: ["sign"], metadata: Self.note)
            return (try? coder.encode(jwk)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
    }
}

extension Data {
    /// Base64 as web tokens write it.
    public var base64URL: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }

    public init?(base64URL text: String) {
        let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
    }
}
