import Foundation
@testable import WayfinderKit

/// The maps in TestMaps. The tests ask them real questions.
enum Packs {
    static func open(_ id: String) throws -> Pack {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try Pack(folder: root.appendingPathComponent("TestMaps/\(id)"))
    }

    static let gordes = Result { try open("gordes") }
    static let bologna = Result { try open("bologna") }
}

func date(_ text: String, _ zone: String = "Europe/Rome") -> Date {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: zone)
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f.date(from: text)!
}
