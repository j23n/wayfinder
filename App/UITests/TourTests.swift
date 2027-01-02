import XCTest

/// Goes through the app the way a person does, and takes a picture of each screen.
final class TourTests: XCTestCase {
    private var app: XCUIApplication!

    @MainActor override func setUp() async throws {
        continueAfterFailure = false
        start(hasMaps: true)
    }

    /// Starts the app with the maps that come with the tests or those in a folder, or the way a new person sees it.
    /// - Parameter place: where the person is, as latitude and longitude.
    /// - Parameter mapper: their name on OpenStreetMap, which the app can't reach in the tests.
    @MainActor private func start(hasMaps: Bool, in folder: String? = nil, at place: String? = nil, mapper: String? = nil) {
        app = XCUIApplication()
        app.launchArguments = ["-tour"]
        if let maps = ProcessInfo.processInfo.environment["WAYFINDER_MAPS"] { app.launchEnvironment["WAYFINDER_MAPS"] = maps }
        if hasMaps { app.launchEnvironment["WAYFINDER_PACKS"] = folder ?? Bundle(for: Self.self).url(forResource: "TestMaps", withExtension: nil)?.path }
        if let place { app.launchEnvironment["WAYFINDER_LOCATION"] = place }
        if let mapper { app.launchEnvironment["WAYFINDER_MAPPER"] = mapper }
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

    /// Whether the panel is at the side.
    @MainActor private var isWide: Bool { app.windows.firstMatch.frame.width > 620 }

    /// Pulls a place's card up to the rest of its page. A swipe in the middle of the screen would move the map. An iPad shows
    /// all of the page at the side.
    @MainActor private func pullUp() {
        let window = app.windows.firstMatch, top = app.buttons["Close"].firstMatch
        guard !isWide else { return }
        XCTAssertTrue(top.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.frame.midX, dy: top.frame.midY)).press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
        Thread.sleep(forTimeInterval: 1)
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

    /// The app offers the first map for where the person is. It needs a list with a map of Florence, such as the published one:
    /// TEST_RUNNER_WAYFINDER_MAPS=https://github.com/j23n/wayfinder/releases/download/maps/maps.json
    @MainActor func testFirstMapForMyLocation() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["WAYFINDER_MAPS"] == nil)
        start(hasMaps: false, at: "43.7698,11.2556")
        tap("My location")
        XCTAssertTrue(button(startingWith: "Download map Florence").waitForExistence(timeout: 30))
        picture("00-first-map-here", after: 3)
    }

    @MainActor func testAddAPlace() {
        start(hasMaps: true, at: "44.4920,11.3188", mapper: "volpe_bo")
        look(at: "Bologna")
        search("Forno della Volpe")
        let add = button(startingWith: "Add a missing place")
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        picture("80-nothing-found")
        add.tap()
        // A touch would stop the map on its way here
        Thread.sleep(forTimeInterval: 3)
        // Away from the dot for where the person is
        let map = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        map.press(forDuration: 0.1, thenDragTo: map.withOffset(CGVector(dx: 60, dy: -70)), withVelocity: .slow, thenHoldForDuration: 0.3)
        picture("81-put-the-pin", after: 3)
        tap("Next")
        picture("82-what-is-it")
        let types = app.textFields["Search, such as bakery or barber"]
        types.tap()
        types.typeText("bak")
        picture("83-what-is-it-search")
        tap("Bakery")
        XCTAssertTrue(app.buttons["How to write opening hours"].waitForExistence(timeout: 5))
        picture("84-new-bakery")
        tap("How to write opening hours")
        picture("85-opening-hours")
        button(startingWith: "Mo-Fr 08:00-12:00").tap()
        app.swipeUp()
        picture("86-new-bakery-end")
        tap("Add place")
        XCTAssertTrue(app.buttons["Don’t add it"].waitForExistence(timeout: 10))
        picture("87-waits-to-be-sent", after: 1)
        tap("Close")
        tap("Clear search")
        picture("88-on-the-map", after: 3)
        search("Briciole golose")
        button(startingWith: "1, ").tap()
        pullUp()
        tap("Fix information")
        tap("How to write opening hours")
        picture("89-fix-opening-hours")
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
        tap("Close")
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

    /// The part of the map that no card or button covers.
    @MainActor private func mapPicture() -> Data? {
        guard let all = XCUIScreen.main.screenshot().image.cgImage else { return nil }
        let part = CGRect(x: 0, y: all.height / 5, width: all.width * 3 / 4, height: all.height / 4)
        return all.cropping(to: part).flatMap { UIImage(cgImage: $0).pngData() }
    }

    /// Opens places on the map. It only moves for the one that the card would cover, and not when a card closes.
    @MainActor func testMapStaysStill() {
        look(at: "Bologna")
        let map = app.windows.firstMatch
        picture("60-map", after: 3)
        let before = mapPicture()
        for (name, at) in [("free", CGVector(dx: 0.6, dy: 0.35)), ("covered", isWide ? CGVector(dx: 0.2, dy: 0.5) : CGVector(dx: 0.4, dy: 0.86))] {
            map.coordinate(withNormalizedOffset: at).press(forDuration: 0.8)
            XCTAssertTrue(app.buttons["Directions"].waitForExistence(timeout: 5))
            picture("61-\(name)")
            pullUp()
            picture("62-\(name)-page")
            tap("Close")
            picture("63-\(name)-closed")
            if name == "free" { XCTAssertEqual(mapPicture(), before, "the map moved") } else { XCTAssertNotEqual(mapPicture(), before, "the card covers the place") }
        }
    }

    /// Reads the article about a church in two languages, and goes to another church that it names.
    @MainActor func testArticle() {
        look(at: "Bologna")
        search("Basilica di San Petronio")
        button(startingWith: "1, Basilica di San Petronio").tap()
        XCTAssertTrue(app.buttons["Read more"].waitForExistence(timeout: 10))
        pullUp()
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
        for i in 1 ..< 3 where skip.exists {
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
        type(in: "Start from", "Gordes")
        let gordes = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Gordes'")).firstMatch
        XCTAssertTrue(gordes.waitForExistence(timeout: 10))
        picture("14-start-on-another-map")
        gordes.tap()
        picture("14-across-maps", after: 4)
        app.buttons.matching(NSPredicate(format: "label ENDSWITH ': Gordes'")).firstMatch.tap()
        type(in: "Start from", "Florence")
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
        picture("12-station")
        pullUp()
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
        pullUp()
        app.swipeUp()
        picture("13-departures-in-gordes")
        tap("Close")
        tap("Clear search")
        tap("Cancel")
        search("Cavaillon")
        button(startingWith: "1, ").tap()
        tap("Directions")
        tap("Choose a start")
        type(in: "Start from", "Gordes Gendarmerie")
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

    /// Looks at Rome's metro, trams, trains and buses. Only runs with a folder that has Rome's map, as
    /// `pipeline/build.py lazio-rome` makes it: TEST_RUNNER_WAYFINDER_TRANSIT_PACKS=<clone>/Maps
    @MainActor func testTransitLayer() throws {
        guard let folder = ProcessInfo.processInfo.environment["WAYFINDER_TRANSIT_PACKS"] else { throw XCTSkip("It needs Rome's map") }
        start(hasMaps: true, in: folder)
        tap("Map layers")
        button(startingWith: "Public transport").tap()
        let buses = app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Bus lines'")).firstMatch
        XCTAssertTrue(buses.waitForExistence(timeout: 5))
        picture("50-layers")
        // The first time, the panel only gets larger
        let window = app.windows.firstMatch
        for _ in 0 ..< 4 where !buses.isHittable {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)))
            Thread.sleep(forTimeInterval: 1)
        }
        picture("50-layers-bus-lines")
        tap("Close")
        for i in 0 ... 3 {
            if i > 0 { tap("Zoom out") }
            picture("51-center-\(i)", after: 3)
        }

        // A station, and a line from there in both directions
        look(for: "Roma Termini", "Station")
        XCTAssertTrue(app.staticTexts["Next departures"].waitForExistence(timeout: 20))
        picture("52-station", after: 3)
        pullUp()
        app.swipeUp()
        picture("52-station-departures")
        app.swipeUp()
        picture("52-station-more-departures")
        app.swipeDown()
        app.swipeDown()
        tap("Metro A")
        let direction = button(startingWith: "To ")
        XCTAssertTrue(direction.waitForExistence(timeout: 10))
        picture("53-metro", after: 4)
        let end = direction.label
        direction.tap()
        XCTAssertTrue(app.buttons[end].waitForNonExistence(timeout: 10))
        picture("53-metro-back", after: 4)
        tap("Zoom in")
        tap("Zoom in")
        picture("53-metro-close", after: 3)
        app.swipeUp()
        picture("53-metro-stops")
        app.swipeDown()
        tap("Close")
        leaveSearch()
        picture("54-termini", after: 4)
        tap("Zoom in")
        picture("54-termini-close", after: 3)

        // A bus stop, and one of its lines
        look(for: "C.so Vittorio Emanuele/Argentina", "Bus stop")
        XCTAssertTrue(app.buttons["Bus 64"].waitForExistence(timeout: 20))
        picture("55-bus-stop", after: 4)
        pullUp()
        app.swipeUp()
        picture("55-bus-stop-departures")
        app.swipeDown()
        tap("Bus 64")
        XCTAssertTrue(direction.waitForExistence(timeout: 10))
        picture("56-bus", after: 4)
        tap("Zoom in")
        tap("Zoom in")
        picture("56-bus-close", after: 3)
        tap("Close")
        leaveSearch()

        // Where several trains share their tracks, north of this stop
        look(for: "Labicano/Porta Maggiore", "Bus stop")
        XCTAssertTrue(app.buttons["Directions"].waitForExistence(timeout: 10))
        leaveSearch()
        picture("57-shared-tracks", after: 4)
        let here = app.staticTexts["Lines here"]
        for y in stride(from: 0.27, to: 0.1, by: -0.012) where !here.exists {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)).tap()
            _ = here.waitForExistence(timeout: 1.5)
        }
        XCTAssertTrue(here.exists)
        picture("57-lines-here", after: 3)
        tap("Close")

        // And without the layer
        tap("Map layers")
        button(startingWith: "Public transport").tap()
        tap("Close")
        look(for: "Roma Termini", "Station")
        leaveSearch()
        picture("58-without-the-layer", after: 4)
    }

    /// Takes the pictures for the website (docs/index.html). Only runs with a folder that has the published map of Rome:
    /// TEST_RUNNER_WAYFINDER_SITE_PACKS=<folder>. It needs a connection, because it shows everyone's reviews.
    @MainActor func testWebsite() throws {
        guard let folder = ProcessInfo.processInfo.environment["WAYFINDER_SITE_PACKS"] else { throw XCTSkip("It needs Rome's map") }
        // In Trastevere, for the search and a place's page
        start(hasMaps: true, in: folder, at: "41.8880,12.4735")
        look(at: "Rome")
        tap("Map layers")
        button(startingWith: "Public transport").tap()
        tap("Close")
        // Far enough out for the metro
        for _ in 0 ..< 2 { tap("Zoom out"); Thread.sleep(forTimeInterval: 1) }
        picture("site-map", after: 4)
        search("Quiet café with a terrace")
        XCTAssertTrue(button(startingWith: "1, ").waitForExistence(timeout: 20))
        picture("site-search", after: 4)
        tap("Clear search")
        // A place with a review whose page names no person
        look(for: "Punto Fermo", "Bar,")
        pullUp()
        let review = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'I spent a wonderful evening'")).firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 60))
        picture("site-place", after: 2)
        // To the top, for the whole review
        app.swipeUp()
        picture("site-reviews")
        leaveSearch()
        look(for: "Roma Termini", "Station")
        pullUp()
        XCTAssertTrue(app.staticTexts["Next departures"].waitForExistence(timeout: 20))
        picture("site-station", after: 4)
        leaveSearch()
        look(for: "Pantheon")
        pullUp()
        XCTAssertTrue(app.buttons["Read more"].waitForExistence(timeout: 20))
        tap("Read more")
        XCTAssertTrue(app.buttons["View on Wikipedia"].waitForExistence(timeout: 10))
        picture("site-article", after: 2)
    }

    /// From one side of Rome to the other, without a position, so that it's a preview. As testWebsite.
    @MainActor func testWebsiteTrip() throws {
        guard let folder = ProcessInfo.processInfo.environment["WAYFINDER_SITE_PACKS"] else { throw XCTSkip("It needs Rome's map") }
        start(hasMaps: true, in: folder)
        look(at: "Rome")
        ask(from: "Piazza di Spagna", to: "Colosseo", "Transit")
        XCTAssertTrue(app.buttons.matching(identifier: "way").firstMatch.waitForExistence(timeout: 30))
        // By metro with a change, and not by bus, which is as fast at some times
        let way = app.buttons.matching(NSPredicate(format: "identifier == 'way' AND label CONTAINS 'from Spagna'")).firstMatch
        XCTAssertTrue(way.waitForExistence(timeout: 10), "no way by metro")
        picture("site-ways", after: 4)
        way.tap()
        XCTAssertTrue(app.buttons["Preview"].waitForExistence(timeout: 10))
        picture("site-trip", after: 4)
        tap("Preview")
        // The first ride, at several places between its stations
        tap("Skip to the next step")
        for i in 0 ..< 6 { picture("site-ride-\(i)", after: 0.5) }
        tap("End")
    }

    /// On foot, by bike and by car through Rome, as a preview. As testWebsite.
    @MainActor func testWebsiteTurns() throws {
        guard let folder = ProcessInfo.processInfo.environment["WAYFINDER_SITE_PACKS"] else { throw XCTSkip("It needs Rome's map") }
        // Each up to a turn that can be seen on the map, which the banner names, and for the car one with lanes and a speed limit
        for (mode, from, to, sign) in [("Walk", "Fontana di Trevi", "Pantheon", "Via dei Pastini"), ("Bike", "Piazza Navona", "Basilica di San Pietro", "Piazza di Ponte Umberto"), ("Car", "Piazza Navona", "Musei Vaticani", "Lanes")] {
            start(hasMaps: true, in: folder)
            look(at: "Rome")
            ask(from: from, to: to, mode)
            XCTAssertTrue(app.buttons["Preview"].waitForExistence(timeout: 20))
            tap("Preview")
            let turn = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", sign)).firstMatch
            for _ in 0 ..< 10 where !turn.exists { tap("Skip to the next step") }
            XCTAssertTrue(turn.exists, "no \(sign)")
            // At several places, to choose the best one
            for i in 0 ..< 12 { picture("site-\(mode.lowercased())-\(i)", after: 2) }
        }
    }

    /// The trail for the website. As testWebsite.
    @MainActor func testWebsiteTrail() throws {
        guard let folder = ProcessInfo.processInfo.environment["WAYFINDER_SITE_PACKS"] else { throw XCTSkip("It needs Rome's map") }
        start(hasMaps: true, in: folder)
        look(at: "Rome")
        // In the hills south of the city, with a climb
        look(for: "Circuito delle Faete")
        picture("site-trail", after: 4)
        app.swipeUp()
        picture("site-trail-details")
    }

    /// Types into a field whose page brings up the keyboard by itself, a moment after it came in.
    @MainActor private func type(in field: String, _ text: String) {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        app.textFields[field].typeText(text)
    }

    /// Asks for the way between two places, which a search finds.
    @MainActor private func ask(from start: String, to end: String, _ mode: String) {
        look(for: end)
        tap("Directions")
        tap("Choose a start")
        type(in: "Start from", start)
        let from = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", start)).firstMatch
        XCTAssertTrue(from.waitForExistence(timeout: 20))
        from.tap()
        app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", mode)).firstMatch.tap()
    }

    /// Opens what a search finds of a kind.
    @MainActor private func look(for name: String, _ kind: String = "") {
        search(name)
        // Nothing contains an empty text, so without a kind only the name counts
        let found = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", name, kind.isEmpty ? name : kind)).firstMatch
        XCTAssertTrue(found.waitForExistence(timeout: 20), "no \(name)")
        found.tap()
    }

    /// Closes the place that a search found, and the search. The map stays there.
    @MainActor private func leaveSearch() {
        tap("Close")
        tap("Clear search")
        app.buttons["Cancel"].firstMatch.tap()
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
        picture("44-map-of-this-area", after: 1)
        // With the published list, as in testFirstMapForMyLocation. The page with the maps already got it
        guard ProcessInfo.processInfo.environment["WAYFINDER_MAPS"] != nil else { return }
        XCTAssertTrue(button(startingWith: "Download map ").waitForExistence(timeout: 20))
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
        type(in: "Add a stop", "Basilica di San Domenico\n")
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
        tap("Close")
        picture("57-trails-on-the-map", after: 4)
    }

    @MainActor func testLayersAndSettings() {
        look(at: "Gordes", in: "France")
        picture("20-gordes", after: 3)
        tap("Map layers")
        app.switches["Cycling"].firstMatch.tap()
        app.switches["Hiking"].firstMatch.tap()
        picture("21-layers", after: 3)
        tap("Close")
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
