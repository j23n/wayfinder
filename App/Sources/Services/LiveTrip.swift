import ActivityKit
import Foundation
import os
import WayfinderKit

/// Shows the trip outside the app, as a Live Activity. The system also shows that in the Smart Stack of the person's watch.
@MainActor
final class LiveTrip {
    private nonisolated static let log = Logger(subsystem: "com.j23n.wayfinder", category: "live")
    /// Tests and the tour have none.
    private let isLive: Bool
    private var activity: Activity<TripActivity>?
    private var shown: (state: TripActivity.ContentState, at: Date)?
    /// The last change. The next one waits for it, or an old one could come last.
    private var working: Task<Void, Never>?

    init(isLive: Bool) {
        self.isLive = isLive
        guard isLive else { return }
        // From before the system or the person stopped the app
        for old in Activity<TripActivity>.activities {
            // The system lets any thread change one
            nonisolated(unsafe) let old = old
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// Only an app on screen can start one.
    func start(_ glance: Glance, to name: String) {
        end()
        guard isLive, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = TripActivity.ContentState(glance)
        do {
            activity = try Activity.request(attributes: TripActivity(name: name), content: content(state))
            shown = (state, Date())
        } catch { Self.log.error("No Live Activity: \(error.localizedDescription, privacy: .public)") }
    }

    func show(_ glance: Glance) {
        guard let activity else { return }
        let state = TripActivity.ContentState(glance), age = shown.map { -$0.at.timeIntervalSinceNow } ?? .infinity
        // The meters change all the time, and the watch gets each change by radio
        guard state != shown?.state ? state.title != shown?.state.title || age >= 5 : age > 300 else { return }
        shown = (state, Date())
        let content = content(state), before = working
        nonisolated(unsafe) let sent = activity
        working = Task {
            await before?.value
            await sent.update(content)
        }
    }

    func end() {
        guard let activity else { return }
        let before = working
        nonisolated(unsafe) let ended = activity
        working = Task {
            await before?.value
            await ended.end(nil, dismissalPolicy: .immediate)
        }
        (self.activity, shown) = (nil, nil)
    }

    private func content(_ state: TripActivity.ContentState) -> ActivityContent<TripActivity.ContentState> { ActivityContent(state: state, staleDate: Date().addingTimeInterval(900)) }
}

extension TripActivity.ContentState {
    init(_ glance: Glance) {
        let line = glance.line.map { line in
            let color = LineColor.hex(line)
            return Line(sign: line.sign, color: color, isLight: LineColor.isLight(color))
        }
        self.init(symbol: glance.symbol, main: glance.main, title: glance.title, line: line, note: glance.note, arrive: glance.arrive)
    }
}
