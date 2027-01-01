import Foundation
import Observation
import os
import UIKit
import WatchConnectivity
import WayfinderKit

/// Answers the watch, also while the app isn't open: the system starts it for a question. Only the person's own watch can ask.
@MainActor
final class WatchLink: NSObject, WCSessionDelegate {
    private let model: AppModel
    private var outbox = Wrist.Outbox()
    private var sent: (known: Wrist.Known, leading: Wrist.Leading?, ended: UUID?)?
    private static let log = Logger(subsystem: "com.j23n.wayfinder", category: "watch")

    init(_ model: AppModel) { self.model = model }

    func start() {
        // An iPad has no watch
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
        keepSending()
    }

    /// Sends the last places again each time they change, and the trip that the iPhone follows.
    private func keepSending() {
        withObservationTracking { _ = (model.known, model.leading) } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.send()
                self?.keepSending()
            }
        }
    }

    private func send() {
        let known = model.known, leading = model.leading, ended = model.ended, session = WCSession.default
        guard sent.map({ $0 != (known, leading, ended) }) ?? true, session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        do {
            var context = ["known": try Wrist.data(known)]
            if let leading { context["leading"] = try Wrist.data(leading) }
            if let ended { context["ended"] = try Wrist.data([ended]) }
            try session.updateApplicationContext(context)
            sent = (known, leading, ended)
        } catch { Self.log.error("The watch doesn't get the last places: \(error.localizedDescription, privacy: .public)") }
    }

    private func sendAgain() {
        sent = nil
        send()
    }

    private func reply(to data: Data) async -> Data {
        do {
            let question = try Wrist.read(Wrist.Question.self, from: data)
            if case .more(let answer, let i) = question { return outbox.piece(i, of: answer) ?? Data() }
            return try outbox.add(await model.answer(question))
        } catch {
            Self.log.error("No answer for the watch: \(error.localizedDescription, privacy: .public)")
            return (try? outbox.add(.problem(.broken))) ?? Data()
        }
    }

    // MARK: The system calls these away from the main thread

    nonisolated func session(_ session: WCSession, didReceiveMessageData messageData: Data, replyHandler: @escaping (Data) -> Void) {
        // The system lets any thread call it
        nonisolated(unsafe) let replyHandler = replyHandler
        Task { @MainActor in
            // A long way takes a while, and the app may not be on screen
            let time = BackgroundTime()
            let data = await reply(to: messageData)
            replyHandler(data)
            time.end()
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) { Task { @MainActor in sendAgain() } }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) { Task { @MainActor in sendAgain() } }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    /// The person went on to another watch.
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}

/// Keeps the app running in the background for as long as the system allows. The system stops an app that doesn't end it.
@MainActor
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() { id = UIApplication.shared.beginBackgroundTask(withName: "watch") { [weak self] in self?.end() } }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
