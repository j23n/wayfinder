import CryptoKit
import Foundation
import Testing
@testable import Wayfinder

@Suite struct AccountTests {
    @Test func signsRequests() throws {
        let key = P256.Signing.PrivateKey(), url = try #require(URL(string: "https://pds.example/xrpc/com.atproto.repo.createRecord?x=1"))
        let parts = try ATProto.proof(method: "POST", url: url, key: key, nonce: "n1", token: "abc").split(separator: ".").map(String.init)
        try #require(parts.count == 3)
        func bytes(_ s: String) throws -> Data {
            let t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            return try #require(Data(base64Encoded: t + String(repeating: "=", count: (4 - t.count % 4) % 4)))
        }
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: bytes(parts[2]))
        #expect(key.publicKey.isValidSignature(signature, for: Data((parts[0] + "." + parts[1]).utf8)))
        let body = try #require(try JSONSerialization.jsonObject(with: bytes(parts[1])) as? [String: Any])
        #expect(body["htu"] as? String == "https://pds.example/xrpc/com.atproto.repo.createRecord" && body["nonce"] as? String == "n1")
        // RFC 9449: the hash of the token
        #expect(body["ath"] as? String == "ungWv48Bz-pBQUDeXa4iI7ADYaOWF3qctBD_YfIAFa0")
    }

    @Test func challengesAsInTheStandard() {
        // RFC 7636, appendix B
        #expect(OAuth.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect(String(decoding: OAuth.form([("a", "x y+z"), ("b", "at://é")]), as: UTF8.self) == "a=x%20y%2Bz&b=at%3A%2F%2F%C3%A9")
    }

    @Test func theAppSaysWhoItIs() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = try #require(try? Data(contentsOf: root.appending(path: "docs/client-metadata.json")), "the tests need the repository")
        let all = try #require(try JSONSerialization.jsonObject(with: file) as? [String: Any])
        #expect(all["client_id"] as? String == ATProto.client && all["redirect_uris"] as? [String] == [ATProto.scheme + ":/callback"])
        #expect(all["scope"] as? String == "atproto repo:com.j23n.wayfinder.review")
    }
}
