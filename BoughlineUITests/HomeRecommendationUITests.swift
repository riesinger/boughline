import XCTest

extension BoughlineUITests {
    @MainActor
    func testHomeRecommendsLiveActivitiesAndRemembersFrequentAccessories() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        server.setExternalEntity(id: "sensor.printer_print_status", name: "3D Printer Print status")
        server.setExternalEntity(id: "sensor.printer_end_time", name: "Printer end time")
        server.setExternalEntity(id: "calendar.trash_collection", name: "Trash Collection")
        server.setExternalEntity(id: "switch.workbench", name: "Workbench")
        server.setEntityState("sensor.printer_print_status", "idle")
        server.setEntityState("sensor.printer_end_time", Date.now.addingTimeInterval(3_600).ISO8601Format())
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: .now))
        let collection = Calendar.current.startOfDay(for: tomorrow).addingTimeInterval(12 * 3_600)
        server.setEntityState("calendar.trash_collection", "off",
                              attributes: ["start_time": collection.ISO8601Format()])

        launchWithoutConnection(app)
        fillConnection(app, address: server.address, token: FixtureServer.token)
        app.buttons["Connect"].tap()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 4))
        dismissPasswordPrompt(in: app)

        let printer = app.buttons["accessory-sensor.printer_print_status"]
        let waste = app.buttons["accessory-calendar.trash_collection"]
        let light = app.buttons["accessory-light.desk"]
        assertValue(waste, contains: "Collection tomorrow")
        XCTAssertFalse(printer.exists)
        server.setEntityState("sensor.printer_print_status", "printing")
        assertValue(printer, contains: "Printing · ETA")
        let shortName = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Print status"), object: printer)
        XCTAssertEqual(XCTWaiter.wait(for: [shortName], timeout: 5), .completed)
        server.setEntityState("light.desk", "on")
        assertValue(light, contains: "On")
        let power = app.buttons["power-light.desk"]
        XCTAssertTrue(power.isHittable)
        power.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(light.waitForNonExistence(timeout: 4))
        server.setEntityState("sensor.printer_print_status", "idle")
        XCTAssertTrue(printer.waitForNonExistence(timeout: 4))
        server.setEntityState("calendar.trash_collection", "off",
                              attributes: ["start_time": collection.addingTimeInterval(4 * 86_400).ISO8601Format()])
        XCTAssertTrue(waste.waitForNonExistence(timeout: 4))

        app.tabBars.buttons["Search"].tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 4))
        search.tap()
        search.typeText("Workbench")
        for _ in 0..<2 {
            press("search-entity-switch.workbench", in: app)
            press("close-accessory", in: app)
        }
        let closeSearch = app.buttons["Close"]
        if closeSearch.exists { closeSearch.tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        app.tabBars.buttons["Home"].tap()
        let workbench = app.buttons["accessory-switch.workbench"]
        assertValue(workbench, contains: "On")
        app.terminate()
        app.launch()
        assertValue(workbench, contains: "On")

        app.terminate()
        let dateOnly = String(collection.ISO8601Format().prefix(10))
        server.setEntityState("calendar.trash_collection", "off", attributes: ["start_time": dateOnly])
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Empfohlen"].waitForExistence(timeout: 4))
        assertValue(waste, contains: "Abholung morgen")
        attachScreenshot(of: app, named: "Recommended tiles in German at accessibility size")
    }
}
