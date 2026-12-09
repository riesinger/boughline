import XCTest

extension HousePanelUITests {
    @MainActor
    func testPinSearchResultsToSelectedDashboardSections() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        fillConnection(app, address: server.address, token: FixtureServer.token)
        app.buttons["Connect"].tap()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 4))
        dismissPasswordPrompt(in: app)

        press("Dashboard options", in: app)
        press("Edit dashboard", in: app)
        press("Add tab", in: app)
        press("Add section", in: app)
        press("save-dashboard", in: app)
        app.tabBars.buttons["Home"].tap()

        func openSearchResult(_ id: String) {
            app.tabBars.buttons["Search"].tap()
            let search = app.searchFields.firstMatch
            XCTAssertTrue(search.waitForExistence(timeout: 4))
            search.tap()
            let clear = search.buttons["Clear text"]
            if clear.exists { clear.tap() }
            search.typeText(id)
            press("search-entity-\(id)", in: app)
        }

        let accessory = app.buttons["accessory-light.desk"]
        let homeAccessories = app.buttons.matching(NSPredicate(format: "label == %@ AND value == %@", "Accessories", "Home")).firstMatch
        openSearchResult("light.desk")
        attachScreenshot(of: app, named: "Search sheet with Add to dashboard")
        press("add-to-dashboard", in: app)
        XCTAssertTrue(app.buttons["Control tile"].isSelected)
        attachScreenshot(of: app, named: "Add to dashboard destinations")
        press("New section", in: app)
        XCTAssertTrue(app.navigationBars["Add to dashboard"].waitForNonExistence(timeout: 6))
        XCTAssertTrue(accessory.waitForExistence(timeout: 4))
        XCTAssertTrue(app.tabBars.buttons["New tab"].isSelected)
        press("accessory-light.desk", in: app)
        XCTAssertFalse(app.buttons["add-to-dashboard"].exists)
        press("close-accessory", in: app)

        openSearchResult("sensor.room_temperature")
        press("add-to-dashboard", in: app)
        XCTAssertFalse(app.buttons["Control tile"].exists)
        XCTAssertTrue(homeAccessories.waitForExistence(timeout: 4))
        homeAccessories.tap()
        XCTAssertTrue(app.navigationBars["Add to dashboard"].waitForNonExistence(timeout: 6))
        let badge = app.descendants(matching: .any)["badge-sensor.room_temperature"].firstMatch
        XCTAssertTrue(badge.waitForExistence(timeout: 4))
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)
        XCTAssertFalse(accessory.exists)

        openSearchResult("fan.tower")
        XCTAssertTrue(app.staticTexts["entity-actions-fan.tower"].waitForExistence(timeout: 4))
        press("add-to-dashboard", in: app)
        XCTAssertTrue(app.buttons["Control tile"].isSelected)
        homeAccessories.tap()
        XCTAssertTrue(app.navigationBars["Add to dashboard"].waitForNonExistence(timeout: 6))
        press("accessory-fan.tower", in: app)
        press("service-fan.turn_on-fan.tower", in: app)
        let fanOn = app.staticTexts.matching(identifier: "detail-state-fan.tower")
            .matching(NSPredicate(format: "label == %@", "On")).firstMatch
        XCTAssertTrue(fanOn.waitForExistence(timeout: 4))
        XCTAssertEqual(server.entityState("fan.tower"), "on")
        press("close-accessory", in: app)

        openSearchResult("light.desk")
        press("add-to-dashboard", in: app)
        let duplicate = app.buttons["New section"]
        XCTAssertFalse(duplicate.isEnabled)
        assertValue(duplicate, contains: "Already added")
        XCTAssertTrue(homeAccessories.isEnabled)

        app.terminate()
        app.launch()
        XCTAssertTrue(badge.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["accessory-fan.tower"].exists)
        app.tabBars.buttons["New tab"].tap()
        XCTAssertTrue(accessory.waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons.matching(identifier: "accessory-light.desk").count, 1)
    }
}
