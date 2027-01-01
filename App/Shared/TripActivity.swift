import ActivityKit
import Foundation

/// The trip on the lock screen, in the Dynamic Island and in the watch's Smart Stack. The app and its widget extension both
/// compile this. The watch app's `WKSupportsLiveActivityLaunchAttributeTypes` has its name, so that a tap there opens that app.
struct TripActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        struct Line: Codable, Hashable {
            var sign: String
            var color: String
            /// Whether the sign needs dark letters.
            var isLight: Bool
        }

        var symbol: String
        /// Such as "320 m" or "3 stops".
        var main: String
        var title: String
        var line: Line?
        var note: String
        var arrive: String
    }

    /// Where it leads.
    var name: String
}
