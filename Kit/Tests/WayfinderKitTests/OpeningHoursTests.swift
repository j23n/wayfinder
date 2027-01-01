import Foundation
import Testing
@testable import WayfinderKit

private let zone = TimeZone(identifier: "Europe/Rome")!

private let bologna = Coordinate(lat: 44.4938, lon: 11.3429)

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
    ("Tu-Su 12:00-15:00,19:00-23:00; PH off", at(1, 12), "Closed, opens Wednesday 12:00"),  // June 2 is a holiday
    ("Mo-Su 09:00-18:00", at(2, 10), "Open until 18:00"),
    ("Fr 18:00-02:00; Sa 18:00-03:00", at(6, 1), "Open until 2:00"),
    ("Fr 18:00-02:00; Sa 18:00-03:00", at(7, 1), "Open until 3:00"),
    ("Mo, We 09:00-12:00", at(3, 9), "Open until 12:00"),
    ("Mo-Su 09:00-18:00", at(25, 8, month: 10), "Closed, opens 9:00"),  // The clock goes back
    ("Mo-Sa 07:30+", at(1, 9), "Open until 0:00"),
    ("Mo,We,Fr 09:00-12:00", at(2, 9), "Closed, opens tomorrow 9:00"),
    ("Fr-Mo 10:00-12:00", at(7, 11), "Open until 12:00"),
    ("Mo-Fr 09:00-18:00; Sa \"by appointment\"", at(6, 10), "Closed, opens Monday 9:00"),
])
func readsOpeningHours(_ text: String, _ now: Date, _ expected: String) throws {
    let hours = try #require(OpeningHours(text, at: bologna))
    #expect(hours.summary(at: now, in: zone) == expected)
}

@Test(arguments: ["by appointment", "call us", "Mo-Fr 25", "10-12 Mo", "", "\"variabile\"", "Su \"reservation required\""])
func leavesTheRestAlone(_ text: String) {
    #expect(OpeningHours(text, at: bologna) == nil)
}

/// Holidays are those of the place's country: July 14 is one in France.
@Test func knowsTheCountry() throws {
    let text = "Mo-Su 09:00-18:00; PH off"
    #expect(try #require(OpeningHours(text, at: bologna)).isOpen(at: at(14, 10, month: 7), in: zone))
    #expect(try !#require(OpeningHours(text, at: Coordinate(lat: 43.911, lon: 5.2))).isOpen(at: at(14, 10, month: 7), in: zone))
}

@Test func writesOutTheWeek() throws {
    let week = try #require(OpeningHours("Mo-Fr 08:00-12:00,14:00-19:00; Sa 09:00-12:00", at: bologna)).week(of: at(10, 9), in: zone)
    #expect(week.map(\.hours) == Array(repeating: "8:00 to 12:00, 14:00 to 19:00", count: 5) + ["9:00 to 12:00", "Closed"])
}
