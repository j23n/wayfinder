import XCTest

/// Goes through the app the way a person does, and takes a picture of each screen.
final class TourTests: XCTestCase {
    private var app: XCUIApplication!

    @MainActor override func setUp() async throws {
        continueAfterFailure = false
        start(hasMaps: true)
    }

    /// Starts the app with the maps that come with the tests, or the way a new person sees it.
    @MainActor private func start(hasMaps: Bool) {
        app = XCUIApplication()
        app.launchArguments = ["-tour"]
        if let maps = ProcessInfo.processInfo.environment["WAYFINDER_MAPS"] { app.launchEnvironment["WAYFINDER_MAPS"] = maps }
        if hasMaps { app.launchEnvironment["WAYFINDER_PACKS"] = Bundle(for: Self.self).url(forResource: "TestMaps", withExtension: nil)?.path }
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
        // By its label only: the keyboard's own key also has the identifier "Done"
        let e = app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(e.waitForExistence(timeout: 10), "no button \(label)")
        e.tap()
    }

    @MainActor private func search(_ text: String) {
        let field = app.textFields["Search"]
        field.tap()
        field.typeText(text + "\n")
    }

    /// Shows another map, from the settings.
    @MainActor private func look(at map: String, in country: String = "Italy") {
        tap("Settings")
        button(startingWith: "Maps").tap()
        button(startingWith: country).tap()
        button(startingWith: map).tap()
        tap("Show on the map")
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10))
    }

    @MainActor private func button(startingWith label: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch }

    @MainActor func testFirstLaunch() {
        start(hasMaps: false)
        picture("00-first-launch", after: 3)
        search("Florence")
        picture("00-first-search", after: 2)
        tap("Clear search")
        tap("Choose a map")
        XCTAssertTrue(app.navigationBars["Offline maps"].waitForExistence(timeout: 5))
        picture("00-choose-a-map", after: 2)
        tap("Done")
        XCTAssertTrue(app.buttons["Choose a map"].waitForExistence(timeout: 5))
    }

    @MainActor func testSearchSaveAndPlace() {
        look(at: "Bologna")
        picture("01-home", after: 3)
        app.textFields["Search"].tap()
        picture("02-categories")
        tap("Restaurants")
        picture("03-restaurants", after: 3)
        tap("Clear search")
        search("Quiet café with a terrace")
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '1, '")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        picture("04-results", after: 3)
        first.tap()
        XCTAssertTrue(app.buttons["Directions"].waitForExistence(timeout: 5))
        tap("Save")
        picture("05-place")
        tap("Change")
        picture("06-saved-place")
        let name = app.textFields["Name"].firstMatch
        name.tap()
        name.typeText(" for writing")
        // The sheet goes up with the keyboard, and a tap meanwhile would miss
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        tap("New list")
        app.textFields["Name of the list"].firstMatch.typeText("Coffee")
        tap("Teal")
        picture("06-new-list")
        tap("Done")
        XCTAssertTrue(app.staticTexts["Saved place"].waitForExistence(timeout: 5))
        picture("06-in-the-new-list")
        tap("Done")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH ' for writing'")).firstMatch.waitForExistence(timeout: 5))
        picture("06-renamed-place")
        tap("Close")
        tap("Clear search")
        app.textFields["Search"].tap()
        XCTAssertTrue(app.buttons["Quiet café with a terrace"].waitForExistence(timeout: 5))
        picture("07-recent-and-saved")
        tap("Hide Want to go on the map")
        picture("08-hidden-list")
        app.buttons["Cancel"].firstMatch.tap()
        tap("Map layers")
        XCTAssertTrue(app.switches["Coffee"].waitForExistence(timeout: 5))
        picture("08-layers")
        // The lists are below the layers
        app.staticTexts["Map layers"].firstMatch.swipeUp()
        if !app.switches["Coffee"].isHittable { app.swipeUp() }
        XCTAssertEqual(app.switches["Want to go"].value as? String, "0")
        XCTAssertEqual(app.switches["Coffee"].value as? String, "1")
        picture("08-layers-lists")
        tap("Back")
        app.textFields["Search"].tap()
        button(startingWith: "Coffee").tap()
        XCTAssertTrue(app.buttons["Edit list"].waitForExistence(timeout: 5))
        picture("08-list")
        tap("Select")
        app.buttons.matching(NSPredicate(format: "label CONTAINS ' for writing'")).firstMatch.tap()
        picture("08-selecting")
        tap("Move")
        picture("08-moving")
        tap("Want to go")
        XCTAssertTrue(app.staticTexts["0 places"].waitForExistence(timeout: 5))
        // And back
        tap("Back")
        button(startingWith: "Want to go").tap()
        tap("Select")
        app.buttons.matching(NSPredicate(format: "label CONTAINS ' for writing'")).firstMatch.tap()
        tap("Move")
        tap("Coffee")
        XCTAssertTrue(app.staticTexts["0 places, hidden on the map"].waitForExistence(timeout: 5))
        tap("Back")
        button(startingWith: "Coffee").tap()
        tap("Edit list")
        tap("Violet")
        picture("08-edit-list")
        tap("Delete list")
        picture("08-delete-list")
        tap("Keep the places in Want to go")
        XCTAssertTrue(button(startingWith: "Want to go").waitForExistence(timeout: 5))
        picture("08-lists-after")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 5))
    }

    /// Reads the article about a church in two languages, and goes to another church that it names.
    @MainActor func testArticle() {
        look(at: "Bologna")
        search("Basilica di San Petronio")
        button(startingWith: "1, Basilica di San Petronio").tap()
        XCTAssertTrue(app.buttons["Read more"].waitForExistence(timeout: 10))
        picture("12-about")
        tap("Read more")
        XCTAssertTrue(app.buttons["View on Wikipedia"].waitForExistence(timeout: 10))
        picture("13-article")
        XCTAssertEqual(app.images["Picture of Basilica di San Petronio"].frame.minX, app.buttons["Back"].frame.minX, accuracy: 6)
        tap("Language")
        tap("Italiano")
        picture("14-article-italian")
        let link = app.links.matching(NSPredicate(format: "label CONTAINS 'San Pietro'")).firstMatch
        for _ in 0 ..< 8 where !link.isHittable { app.scrollViews.firstMatch.swipeUp(velocity: .slow) }
        link.tap()
        XCTAssertTrue(app.staticTexts["Cattedrale di San Pietro"].waitForExistence(timeout: 5))
        picture("15-linked-place")
        app.buttons["Back to Basilica di San Petronio"].tap()
        XCTAssertTrue(app.buttons["View on Wikipedia"].waitForExistence(timeout: 5))
        picture("16-back-in-the-article")
        XCTAssertEqual(app.images["Picture of Basilica di San Petronio"].frame.minX, app.buttons["Back"].frame.minX, accuracy: 6)
        tap("Contents")
        picture("17-contents")
        tap("La facciata")
        picture("18-section")
        XCTAssertTrue(app.staticTexts["La facciata"].isHittable)
        // From far down in the article and back to the same place
        let museum = app.links.matching(NSPredicate(format: "label CONTAINS 'Museo diocesano'")).firstMatch
        for _ in 0 ..< 8 where !museum.isHittable { app.scrollViews.firstMatch.swipeUp(velocity: .slow) }
        picture("19-far-down")
        let before = museum.frame.minY
        museum.tap()
        XCTAssertTrue(app.staticTexts["Museo di San Petronio"].waitForExistence(timeout: 5))
        app.buttons["Back to Basilica di San Petronio"].tap()
        XCTAssertTrue(app.buttons["View on Wikipedia"].waitForExistence(timeout: 5))
        picture("20-back-far-down")
        XCTAssertEqual(museum.frame.minY, before, accuracy: 3)
    }

    @MainActor func testTownWithoutAMap() {
        // Not look(at:), because the page with the maps already gets the list
        search("Florence")
        let town = button(startingWith: "1, Firenze")
        XCTAssertTrue(town.waitForExistence(timeout: 10))
        picture("08-town-results", after: 3)
        town.tap()
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Directions"].exists)
        picture("09-town-without-map", after: 3)
        tap("Look for a map")
        picture("10-map-to-download", after: 4)
    }

    @MainActor func testDirections() {
        look(at: "Bologna")
        search("Giardini Margherita")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Giardini Margherita'")).firstMatch.tap()
        tap("Directions")
        picture("09-without-a-location")
        tap("Choose a start")
        tap("Choose on the map")
        tap("Start here")
        for mode in ["Walk", "Bike", "Car", "Transit"] {
            let tab = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", mode)).firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 10))
            tab.tap()
            picture("10-directions-\(mode)", after: 3)
            if mode == "Transit" {
                tap("Leave now")
                XCTAssertTrue(app.datePickers.firstMatch.waitForExistence(timeout: 5))
                picture("10-directions-when-to-leave")
                tap("Done")
                XCTAssertTrue(app.buttons["Leave now instead"].waitForExistence(timeout: 5))
                picture("10-directions-later", after: 3)
                tap("Leave now instead")
                takeATrip()
                continue
            }
            guard app.buttons["Preview"].waitForExistence(timeout: 10) else { XCTFail("no way for \(mode)"); continue }
            tap("Preview")
            picture("11-guiding-\(mode)", after: 9)
            tap("End")
        }
    }

    /// Opens the first way by public transport, and goes through what the banner says on it.
    @MainActor private func takeATrip() {
        let way = app.buttons.matching(identifier: "way").firstMatch
        XCTAssertTrue(way.waitForExistence(timeout: 20))
        way.tap()
        XCTAssertTrue(app.buttons["Preview"].waitForExistence(timeout: 10))
        picture("12-trip", after: 3)
        app.swipeUp()
        picture("12-trip-steps")
        let stops = app.buttons.matching(NSPredicate(format: "label CONTAINS ' stops, '")).firstMatch
        if stops.exists { stops.tap(); picture("12-trip-stops") }
        app.swipeDown()
        app.swipeDown()
        tap("Preview")
        picture("13-transit-0", after: 2)
        let skip = app.buttons["Skip to the next step"]
        for i in 1 ..< 9 where skip.exists {
            skip.tap()
            picture("13-transit-\(i)", after: 1)
            guard i == 2, app.buttons["End"].exists else { continue }
            // Pulls up the panel. A swipe in the middle of the screen would move the map
            let left = app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' left, arrive '")).firstMatch
            left.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
            picture("13-transit-steps")
            left.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)))
        }
        if app.buttons["End"].exists { tap("End"); picture("14-trip-again") }
    }

    /// The end is on another map than the one on screen.
    @MainActor func testPlacesOnAnotherMap() {
        look(at: "Bologna")
        search("Giardini Margherita")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Giardini Margherita'")).firstMatch.tap()
        tap("Directions")
        tap("Choose a start")
        app.textFields["Start from"].typeText("Gordes")
        let gordes = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Gordes'")).firstMatch
        XCTAssertTrue(gordes.waitForExistence(timeout: 10))
        picture("14-start-on-another-map")
        gordes.tap()
        picture("14-across-maps", after: 4)
        app.buttons.matching(NSPredicate(format: "label ENDSWITH ': Gordes'")).firstMatch.tap()
        app.textFields["Start from"].typeText("Florence")
        let florence = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Firenze'")).firstMatch
        XCTAssertTrue(florence.waitForExistence(timeout: 10))
        florence.tap()
        // The page with the maps already looked for a list, and the tests have none
        XCTAssertTrue(app.buttons["Try again"].waitForExistence(timeout: 10))
        picture("14-a-map-is-missing")
    }

    @MainActor func testDepartures() {
        look(at: "Bologna")
        search("Bologna Centrale")
        button(startingWith: "1, ").tap()
        XCTAssertTrue(app.staticTexts["Next departures"].waitForExistence(timeout: 10))
        app.swipeUp()
        picture("12-departures")
        // A village with few buses, where the next one is often on another day
        tap("Close")
        tap("Clear search")
        tap("Cancel")
        look(at: "Gordes", in: "France")
        search("Gordes Gendarmerie")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Gordes - Gendarmerie' AND label CONTAINS 'Bus stop'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Next departures"].waitForExistence(timeout: 10))
        app.swipeUp()
        picture("13-departures-in-gordes")
        tap("Close")
        tap("Clear search")
        tap("Cancel")
        search("Cavaillon")
        button(startingWith: "1, ").tap()
        tap("Directions")
        tap("Choose a start")
        app.textFields["Start from"].typeText("Gordes Gendarmerie")
        let start = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Gordes - Gendarmerie'")).firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
        app.buttons.matching(NSPredicate(format: "label ENDSWITH 'Transit'")).firstMatch.tap()
        let way = app.buttons.matching(identifier: "way").firstMatch
        XCTAssertTrue(way.waitForExistence(timeout: 20))
        picture("14-directions-from-gordes", after: 3)
        way.tap()
        XCTAssertTrue(app.buttons["Preview"].waitForExistence(timeout: 10))
        picture("14-trip-from-gordes", after: 3)
    }

    /// Downloads a map that follows a region's borders, and looks at its frame. Only runs with a list of maps, as
    /// `pipeline/release.py molise --to <folder>` makes one: TEST_RUNNER_WAYFINDER_MAPS=file://<folder>/maps.json
    @MainActor func testRegion() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["WAYFINDER_MAPS"] == nil)
        start(hasMaps: false)
        tap("Choose a map")
        button(startingWith: "Italy").tap()
        tap("Download Molise")
        XCTAssertTrue(app.buttons["Delete Molise"].waitForExistence(timeout: 120))
        picture("30-region-downloaded")
        button(startingWith: "Molise").tap()
        tap("Show on the map")
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10))
        picture("31-region", after: 4)
        for _ in 0 ..< 5 { tap("Zoom out"); Thread.sleep(forTimeInterval: 0.4) }
        picture("32-region-frame", after: 4)
        search("Campobasso")
        picture("33-region-search", after: 3)
    }

    /// Out to the world and around the maps, and in again where there's no map.
    @MainActor func testWorld() {
        look(at: "Bologna")
        picture("40-map", after: 3)
        for (i, times) in [5, 1, 1, 1, 1, 1].enumerated() {
            for _ in 0 ..< times { tap("Zoom out"); Thread.sleep(forTimeInterval: 0.4) }
            picture("41-out-\(i)")
        }
        let map = app.windows.firstMatch
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).press(forDuration: 0.05, thenDragTo: map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
        picture("42-north")
        for i in 0 ..< 6 { tap("Zoom in"); picture("43-in-\(i)", after: 1.5) }
        tap("Get maps")
        XCTAssertTrue(app.navigationBars["Offline maps"].waitForExistence(timeout: 5))
        picture("44-get-maps", after: 1)
    }

    @MainActor func testStops() {
        look(at: "Bologna")
        search("Giardini Margherita")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Giardini Margherita'")).firstMatch.tap()
        tap("Directions")
        button(startingWith: "From: ").tap()
        picture("30-from")
        tap("Choose on the map")
        picture("31-on-the-map", after: 3)
        tap("Start here")
        tap("Add stop")
        picture("32-add-stop")
        button(startingWith: "☕️").tap()
        let near = app.buttons.matching(NSPredicate(format: "label CONTAINS 'your route'")).firstMatch
        XCTAssertTrue(near.waitForExistence(timeout: 10))
        picture("33-cafes-on-the-way")
        near.tap()
        XCTAssertTrue(button(startingWith: "Stop 1: ").waitForExistence(timeout: 5))
        tap("Add stop")
        app.textFields["Add a stop"].typeText("Basilica di San Domenico\n")
        XCTAssertTrue(near.waitForExistence(timeout: 10))
        XCTAssertTrue(near.label.hasPrefix("Basilica di San Domenico"), near.label)
        near.tap()
        XCTAssertTrue(button(startingWith: "Stop 2: ").waitForExistence(timeout: 5))
        picture("34-two-stops", after: 4)
        let first = button(startingWith: "Stop 1: ").label
        button(startingWith: "Reorder Stop 1").press(forDuration: 0.6, thenDragTo: button(startingWith: "Reorder Stop 2"), withVelocity: .slow, thenHoldForDuration: 0.5)
        picture("35-other-order", after: 3)
        XCTAssertNotEqual(first, button(startingWith: "Stop 1: ").label)
        app.swipeUp()
        picture("36-steps")
        app.swipeDown()
        tap("Preview")
        for _ in 0 ..< 40 where !app.buttons["Go on"].exists { app.buttons["Skip to the next step"].firstMatch.tap() }
        picture("37-at-stop")
        tap("Go on")
        picture("38-going-on", after: 3)
        tap("End")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove '")).element(boundBy: 1).tap()
        picture("39-one-stop", after: 3)
    }

    @MainActor func testTrails() {
        look(at: "Gordes", in: "France")
        app.textFields["Search"].tap()
        tap("Hiking and bike trails")
        tap("Hiking")
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '1, '")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        picture("50-trails", after: 3)
        first.tap()
        tap("Save")
        picture("51-trail", after: 3)
        app.swipeUp()
        picture("52-trail-details")
        app.swipeUp()
        picture("53-trail-facts")
        app.swipeDown()
        app.swipeDown()
        tap("Preview")
        picture("54-following", after: 8)
        // Pulls up the panel. A swipe in the middle of the screen would move the map
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' left, arrive '")).firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Height along the trail'")).firstMatch.waitForExistence(timeout: 5))
        picture("55-following-more", after: 2)
        tap("End")
        tap("Close")
        tap("Clear search")
        button(startingWith: "Want to go").tap()
        XCTAssertTrue(app.staticTexts["1 trail"].waitForExistence(timeout: 5))
        picture("56-list-with-a-trail", after: 2)
        tap("Back")
        tap("Cancel")
        tap("Map layers")
        app.switches["Hiking"].firstMatch.tap()
        app.switches["Cycling"].firstMatch.tap()
        tap("Back")
        picture("57-trails-on-the-map", after: 4)
    }

    @MainActor func testLayersAndSettings() {
        look(at: "Gordes", in: "France")
        picture("20-gordes", after: 3)
        tap("Map layers")
        app.switches["Cycling"].firstMatch.tap()
        app.switches["Hiking"].firstMatch.tap()
        picture("21-layers", after: 3)
        tap("Back")
        picture("22-hiking", after: 3)
        tap("Settings")
        picture("23-settings")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Maps'")).firstMatch.tap()
        picture("24-maps", after: 1)
        button(startingWith: "Italy").tap()
        picture("24-maps-of-italy", after: 1)
        tap("Delete Bologna")
        tap("Delete map")
        XCTAssertTrue(button(startingWith: "Bologna").waitForNonExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(button(startingWith: "France").waitForExistence(timeout: 5))
        XCTAssertFalse(button(startingWith: "Italy, 1 map, ").exists)
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sync'")).firstMatch.tap()
        picture("25-sync", after: 1)
    }
}
