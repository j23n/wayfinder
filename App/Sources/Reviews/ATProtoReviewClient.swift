import Foundation

/// Publishes place reviews to the user's ATProto account (Bluesky / Eurosky PDS),
/// following the pattern proven by cartes.app (https://cartes.app/avis) since
/// October 2025: a review is a custom record written into the user's own data
/// account, keyed to an OSM object. Users own and can move their reviews;
/// every app in the ATmosphere can read them.
///
/// The draft lexicon is in schemas/review.lexicon.json.
///
/// TODO(integration), in order:
///  1. NSID: replace the placeholder `app.wayfinder.place.review` with either
///     your own domain-based NSID, or — strongly preferred — cartes.app's
///     existing review lexicon so both apps share one review corpus from day one.
///     Coordinate via https://codeberg.org/cartes/web.
///  2. Auth: ATProto OAuth (the spec'd browser-based flow; there are Swift
///     community SDKs — search for "atproto swift" — or implement the OAuth
///     client per https://atproto.com/specs/oauth). Scopes needed:
///     repo:write for the review record type + transition:generic.
///  3. Publish: createRecord on the user's PDS:
///        POST {pds}/xrpc/com.atproto.repo.createRecord
///        { repo: <did>, collection: "app.wayfinder.place.review", record: {...} }
///  4. Read path (for the region snapshot builder): subscribe to the firehose /
///     Jetstream, filter records of the review collection, index by OSM ID into
///     reviews.sqlite. cartes.app's index may already serve this — ask them.
///  5. Moderation: Ozone labeling service for spam/abuse, or your own triage.
public final class ATProtoReviewClient {
    public struct Configuration {
        public var lexiconNSID: String = "app.wayfinder.place.review"
        public var pdsURL: URL?          // user's PDS, discovered after OAuth
        public var userDID: String?
        public init() {}
    }

    public var configuration = Configuration()
    private let session = URLSession(configuration: .ephemeral)

    public init() {}

    /// Publishes one review record to the user's PDS. Throws when offline or
    /// unauthenticated; the ReviewStore outbox retries later.
    public func publish(_ review: Review) async throws {
        guard let pds = configuration.pdsURL, let did = configuration.userDID else {
            throw ATProtoError.notAuthenticated
        }

        var record: [String: Any] = [
            "$type": configuration.lexiconNSID,
            "place": [
                "osmType": review.osmType,
                "osmId": review.osmID,
                "source": "openstreetmap"
            ],
            "rating": review.rating,
            "text": review.text,
            "createdAt": ISO8601DateFormatter().string(from: review.createdAt)
        ]
        _ = record // extend with photos (blobs) later

        var request = URLRequest(url: pds.appendingPathComponent("xrpc/com.atproto.repo.createRecord"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // TODO(integration): OAuth access token header.
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "repo": did,
            "collection": configuration.lexiconNSID,
            "record": record
        ])

        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ATProtoError.publishFailed
        }
    }

    public enum ATProtoError: LocalizedError {
        case notAuthenticated, publishFailed
        public var errorDescription: String? {
            switch self {
            case .notAuthenticated: return "Sign in with your Bluesky/Eurosky account to post reviews"
            case .publishFailed: return "The review could not be published; it stays in your outbox"
            }
        }
    }
}
