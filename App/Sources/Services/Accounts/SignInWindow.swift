import AuthenticationServices
import CryptoKit
import UIKit

/// The system's window for signing in on a website, and the parts of OAuth that both accounts need.
@MainActor
final class SignInWindow {
    private var session: ASWebAuthenticationSession?

    /// Opens a page, and gives the parameters it comes back with. Nil when the person closed it.
    func open(_ url: URL, scheme: String) async throws -> [String: String]? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first.map(UIWindow.init(windowScene:)) else { return nil }
        let anchor = Anchor(window)
        let back: URL? = try await withCheckedThrowingContinuation { done in
            let session = ASWebAuthenticationSession(url: url, callback: .customScheme(scheme)) { url, error in
                if let error, (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin { done.resume(throwing: error) } else { done.resume(returning: url) }
            }
            session.presentationContextProvider = anchor
            self.session = session
            session.start()
        }
        session = nil
        // The session only keeps a weak reference.
        withExtendedLifetime(anchor) {}
        guard let back else { return nil }
        let items = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    }

    /// The window that the system's sheet shows over.
    private final class Anchor: NSObject, ASWebAuthenticationPresentationContextProviding {
        let window: UIWindow
        init(_ window: UIWindow) { self.window = window }
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }
    }
}

enum OAuth {
    static func random(_ bytes: Int = 32) -> String {
        Data(SymmetricKey(size: .init(bitCount: bytes * 8)).withUnsafeBytes { Array($0) }).base64URL
    }

    /// What proves that the app that gets the answer is the one that asked.
    static func challenge(for verifier: String) -> String { Data(SHA256.hash(data: Data(verifier.utf8))).base64URL }

    static func form(_ fields: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return Data(fields.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&").utf8)
    }
}

extension Data {
    var base64URL: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
}
