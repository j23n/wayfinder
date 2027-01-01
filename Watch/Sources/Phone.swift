import Foundation
import os
import WatchConnectivity

/// The person's iPhone, which has the maps.
@MainActor
final class Phone: NSObject, WCSessionDelegate {
    /// It's too far away, or it's off.
    struct NotNear: Error {}

    var onKnown: ((Wrist.Known) -> Void)?
    private var starting: [CheckedContinuation<Void, Never>] = []
    private var isStarted = false
    private nonisolated static let log = Logger(subsystem: "com.j23n.wayfinder.watch", category: "phone")

    func start() {
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func ask(_ question: Wrist.Question) async throws -> Wrist.Answer {
        if !isStarted { await withCheckedContinuation { starting.append($0) } }
        return try await Wrist.ask(question, send: Self.send)
    }

    private nonisolated static func send(_ data: Data) async throws -> Data {
        try await withCheckedThrowingContinuation { done in
            WCSession.default.sendMessageData(data) { done.resume(returning: $0) } errorHandler: { error in
                log.info("The iPhone doesn't answer: \(error.localizedDescription, privacy: .public)")
                // A long way through several maps can take too long, and then the iPhone is still near
                let isLate = [.messageReplyTimedOut, .transferTimedOut].contains((error as? WCError)?.code)
                done.resume(throwing: isLate ? Wrist.Problem.broken : NotNear())
            }
        }
    }

    private func started(with context: Data?) {
        isStarted = true
        for waiting in starting { waiting.resume() }
        starting = []
        received(context)
    }

    private func received(_ context: Data?) {
        if let context, let known = try? Wrist.read(Wrist.Known.self, from: context) { onKnown?(known) }
    }

    // MARK: The system calls these away from the main thread

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) {
        let context = session.receivedApplicationContext["known"] as? Data
        Task { @MainActor in started(with: context) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let context = applicationContext["known"] as? Data
        Task { @MainActor in received(context) }
    }
}
