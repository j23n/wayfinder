import Foundation
import Observation
import os
import WayfinderKit

/// A place or a trail that the person saves.
enum SavedItem: Identifiable, Hashable {
    case place(Place), trail(Trail)

    var id: String {
        switch self {
        case .place(let p): p.id
        case .trail(let t): t.id
        }
    }

    /// Its name on the map.
    var title: String {
        switch self {
        case .place(let p): p.title
        case .trail(let t): t.title
        }
    }
}

/// The person's saved places and trails, in a file on this device.
@MainActor @Observable
final class SavedStore {
    var saved: Saved {
        didSet {
            guard saved != oldValue else { return }
            write()
            onChange?()
        }
    }
    /// Called after each change.
    @ObservationIgnored var onChange: (() -> Void)?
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
