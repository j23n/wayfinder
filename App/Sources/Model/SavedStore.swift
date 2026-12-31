import Foundation
import Observation
import os
import WayfinderKit

/// The person's saved places, in a file on this device.
@MainActor @Observable
final class SavedStore {
    var saved: Saved { didSet { if saved != oldValue { write() } } }
    @ObservationIgnored private let file: URL
    private static let log = Logger(subsystem: "com.j23n.wayfinder", category: "saved")

    init(file: URL) {
        self.file = file
        saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    private func write() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { Self.log.error("Saved places can't be written: \(error.localizedDescription, privacy: .public)") }
    }
}
