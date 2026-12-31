import XCTest

/// Goes through the app the way a person does, and takes a picture of each screen.
final class TourTests: XCTestCase {
    private var app: XCUIApplication!

    @MainActor override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-tour"]
        if let maps = ProcessInfo.processInfo.environment["WAYFINDER_MAPS"] { app.launchEnvironment["WAYFINDER_MAPS"] = maps }
        app.launch()
        XCTAssertTrue(app.textFields["Search"].waitForExistence(timeout: 20))
    }

    @MainActor private func picture(_ name: String, after seconds: Double = 2) {
        Thread.sleep(forTimeInterval: seconds)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor private func tap(_ label: String) {
        let e = app.buttons[label].firstMatch
        XCTAssertTrue(e.waitForExistence(timeout: 10), "no button \(label)")
        e.tap()
    }

    @MainActor private func search(_ text: String) {
        let field = app.textFields["Search"]
        field.tap()
        field.typeText(text + "\n")
    }

    @MainActor func testSearchSaveAndPlace() {
        tap("Bologna")
        picture("01-home", after: 4)
        search("Quiet café with a terrace")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'min walk'")).firstMatch.waitForExistence(timeout: 10))
        picture("02-results", after: 3)
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'min walk'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Directions"].waitForExistence(timeout: 5))
        tap("Save")
        picture("03-place")
        tap("Change")
        picture("04-lists")
        tap("Cancel")
        tap("Close")
        tap("Clear search")
        picture("05-home-saved")
    }

    @MainActor func testDirections() {
        tap("Bologna")
        search("Giardini Margherita")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Giardini Margherita'")).firstMatch.tap()
        tap("Directions")
        for mode in ["Walk", "Bike", "Car", "Transit"] {
            let tab = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", mode)).firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 10))
            tab.tap()
            picture("10-directions-\(mode)", after: 3)
            guard app.buttons["Preview"].waitForExistence(timeout: 10) else { XCTFail("no way for \(mode)"); continue }
            tap("Preview")
            picture("11-guiding-\(mode)", after: 9)
            tap("End")
        }
    }

    /// Out to the world and around the maps, and in again where there's no map.
    @MainActor func testWorld() {
        tap("Bologna")
        picture("30-map", after: 3)
        for (i, times) in [5, 1, 1, 1, 1, 1].enumerated() {
            for _ in 0 ..< times { tap("Zoom out"); Thread.sleep(forTimeInterval: 0.4) }
            picture("31-out-\(i)")
        }
        let map = app.windows.firstMatch
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).press(forDuration: 0.05, thenDragTo: map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
        picture("32-north")
        for i in 0 ..< 6 { tap("Zoom in"); picture("33-in-\(i)", after: 1.5) }
        tap("Get maps")
        XCTAssertTrue(app.navigationBars["Offline maps"].waitForExistence(timeout: 5))
        picture("34-get-maps", after: 1)
    }

    @MainActor func testGordesLayersAndSettings() {
        // It's the map that shows first, so its row also says so.
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Gordes and the Luberon'")).firstMatch.tap()
        picture("20-gordes", after: 4)
        tap("Map layers")
        app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Cycling'")).firstMatch.switches.firstMatch.tap()
        picture("21-layers", after: 3)
        tap("Back")
        tap("Settings")
        picture("22-settings")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Maps'")).firstMatch.tap()
        picture("23-maps", after: 1)
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sync'")).firstMatch.tap()
        picture("24-sync", after: 1)
    }
}
