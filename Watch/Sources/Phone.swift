import Foundation
import os
import Synchronization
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
        // Without this, the system tries for a minute. It takes a moment to notice an iPhone that is near.
        for _ in 0 ..< 10 where !WCSession.default.isReachable { try await Task.sleep(for: .milliseconds(300)) }
        guard WCSession.default.isReachable else { throw NotNear() }
        return try await Wrist.ask(question, send: Self.send)
    }

    private nonisolated static func send(_ data: Data) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let reply = Reply(continuation)
            WCSession.default.sendMessageData(data) { reply.end(.success($0)) } errorHandler: { error in
                log.info("The iPhone doesn't answer: \(error.localizedDescription, privacy: .public)")
                // A long way through several maps can take too long, and then the iPhone is still near
                reply.end(.failure((error as? WCError)?.code == .messageReplyTimedOut ? Wrist.Problem.broken : NotNear()))
            }
            // The system itself waits for five minutes
            Task {
                try? await Task.sleep(for: .seconds(60))
                reply.end(.failure(Wrist.Problem.broken))
            }
        }
    }

    /// Takes the first of an answer, an error and the end of the wait.
    private final class Reply: Sendable {
        private let continuation: Mutex<CheckedContinuation<Data, any Error>?>

        init(_ continuation: CheckedContinuation<Data, any Error>) { self.continuation = Mutex(continuation) }

        func end(_ result: Result<Data, any Error>) {
            let waiting = continuation.withLock { waiting in
                defer { waiting = nil }
                return waiting
            }
            waiting?.resume(with: result)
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
