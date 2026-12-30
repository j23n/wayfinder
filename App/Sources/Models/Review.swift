import Foundation

/// A place review, following the ATProto pattern (see schemas/review.lexicon.json).
/// Reviews are append-only: local writes go to an outbox and sync to the user's
/// ATProto account (Bluesky / Eurosky PDS) when connectivity returns.
public struct Review: Codable, Identifiable, Hashable {
    public var id: UUID
    public var osmType: String
    public var osmID: Int64
    public var rating: Int          // 1...5
    public var text: String
    public var authorDID: String?  // ATProto did of the author (nil while pending)
    public var authorHandle: String?
    public var createdAt: Date
    public var syncedAt: Date?

    public init(id: UUID = UUID(), osmType: String, osmID: Int64, rating: Int,
                text: String, authorDID: String? = nil, authorHandle: String? = nil,
                createdAt: Date = Date(), syncedAt: Date? = nil) {
        self.id = id
        self.osmType = osmType
        self.osmID = osmID
        self.rating = rating
        self.text = text
        self.authorDID = authorDID
        self.authorHandle = authorHandle
        self.createdAt = createdAt
        self.syncedAt = syncedAt
    }
}

/// Aggregate shown on a place card.
public struct RatingSummary: Codable, Hashable {
    public var average: Double
    public var count: Int

    public init(average: Double, count: Int) {
        self.average = average
        self.count = count
    }
}

/// A review that has been written offline and is waiting to be published.
public struct PendingReview: Codable, Identifiable, Hashable {
    public var id: UUID { review.id }
    public var review: Review
    public var queuedAt: Date
    public var attempts: Int
    public var lastError: String?

    public init(review: Review, queuedAt: Date = Date(), attempts: Int = 0, lastError: String? = nil) {
        self.review = review
        self.queuedAt = queuedAt
        self.attempts = attempts
        self.lastError = lastError
    }
}
