import Foundation
import Testing
@testable import WayfinderKit

private let zone = TimeZone(identifier: "Europe/Rome")!

/// 2026-06-01 was a Monday.
private func at(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 6) -> Date {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = zone
    return c.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
}

@Test(arguments: [
    ("Mo-Fr 08:00-19:00", at(1, 9), "Open until 19:00"),
    ("Mo-Fr 08:00-12:00,14:00-19:00", at(1, 12, 30), "Closed, opens 14:00"),
    ("Mo-Fr 08:00-12:00, Sa 09:00-13:00", at(6, 10), "Open until 13:00"),
    ("Mo-Fr 08:00-19:00", at(5, 20), "Closed, opens Monday 8:00"),
    ("Mo-Su 18:00-02:00", at(2, 1), "Open until 2:00"),
    ("24/7", at(3, 3), "Open all day, every day"),
    ("Mo-Su 09:00-18:00; We off", at(3, 10), "Closed, opens tomorrow 9:00"),
    ("Apr-Oct: Mo-Su 10:00-18:00", at(1, 11), "Open until 18:00"),
    ("Apr-Oct Mo-Su 10:00-18:00", at(1, 11, month: 12), "Closed"),
    ("Jul 14-Aug 31 10:00-18:00", at(20, 11, month: 7), "Open until 18:00"),
    ("Tu-Su 12:00-15:00,19:00-23:00; PH off", at(1, 12), "Closed, opens tomorrow 12:00"),
    ("Mo-Sa 07:30+", at(1, 9), "Open until 0:00"),
    ("Mo,We,Fr 09:00-12:00", at(2, 9), "Closed, opens tomorrow 9:00"),
    ("Fr-Mo 10:00-12:00", at(7, 11), "Open until 12:00"),
])
func readsOpeningHours(_ text: String, _ now: Date, _ expected: String) throws {
    let hours = try #require(OpeningHours(text))
    #expect(hours.summary(at: now, in: zone) == expected)
}

@Test(arguments: ["by appointment", "Mo-Fr", "week 1-20 Mo 10:00-12:00", "Su[1] 10:00-12:00", ""])
func leavesTheRestAlone(_ text: String) {
    if text == "Mo-Fr" { #expect(OpeningHours(text)?.isOpen(at: at(1, 3), in: zone) == true) } else { #expect(OpeningHours(text) == nil) }
}

@Test func writesOutTheWeek() throws {
    let week = try #require(OpeningHours("Mo-Fr 08:00-12:00,14:00-19:00; Sa 09:00-12:00")).week(of: at(3, 9), in: zone)
    #expect(week.map(\.hours) == Array(repeating: "8:00 to 12:00, 14:00 to 19:00", count: 5) + ["9:00 to 12:00", "Closed"])
}
