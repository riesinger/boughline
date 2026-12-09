import XCTest

extension HousePanelUITests {
    @MainActor
    func testRecentDeviceActivityUsesLogbookStateChangesAndContext() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let now = Date.now.timeIntervalSince1970
        func event(_ minutesAgo: Double, _ value: String, _ context: [String: String] = [:]) -> [String: Any] {
            var record: [String: Any] = ["when": now - minutesAgo * 60, "entity_id": "light.desk", "state": value]
            for (key, value) in context { record[key] = value }
            return record
        }
        server.addPerson("Alex", userID: "test-user")
        server.denyActivity(for: "switch.fan", true)
        server.setActivity([
            event(180, "on", ["context_name": "Too old to show"]),
            event(150, "off", ["context_domain": "script", "context_name": "Goodnight"]),
            event(120, "on"),
            event(90, "off", ["context_user_id": "test-user"]),
            event(60, "on", ["context_entity_id": "cover.roller", "context_state": "open"]),
            event(30, "off", ["context_domain": "automation", "context_name": "Morning routine"]),
            ["when": now - 60, "entity_id": "light.desk", "message": "Maintenance note"],
            ["when": now - 30, "entity_id": "light.accent", "state": "on"],
        ], for: "light.desk")

        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        fillConnection(app, address: server.address, token: FixtureServer.token)
        app.buttons["Connect"].tap()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 4))
        dismissPasswordPrompt(in: app)
        editCurrentTab(in: app)
        press("edit-section-Accessories", in: app)
        press("Add controls", in: app)
        press("pick-light.desk", in: app)
        press("pick-switch.fan", in: app)
        press("add-selected", in: app)
        press("save-dashboard", in: app)

        press("accessory-light.desk", in: app)
        let history = app.staticTexts["Recent activity"]
        let scroll = app.scrollViews.firstMatch
        scroll.swipeUp()
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        XCTAssertLessThan(app.sliders["brightness-light.desk"].frame.maxY, history.frame.minY)
        func row(_ index: Int) -> XCUIElement {
            app.descendants(matching: .any)["activity-row-\(index)"].firstMatch
        }
        func expectRow(_ index: Int, state: String, cause: String, timeout: TimeInterval = 5) {
            let matches = NSPredicate { object, _ in
                guard let element = object as? XCUIElement, element.exists else { return false }
                return element.label.hasPrefix(state) && element.label.contains(cause)
            }
            let ready = XCTNSPredicateExpectation(predicate: matches, object: row(index))
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: timeout), .completed, row(index).debugDescription)
        }
        expectRow(0, state: "Off", cause: "Automation: Morning routine")
        XCTAssertNotNil(row(0).label.range(of: #"\d{1,2}:\d{2}"#, options: .regularExpression))
        expectRow(1, state: "On", cause: "Triggered by Roller shade (Open)")
        expectRow(2, state: "Off", cause: "Changed by Alex")
        expectRow(3, state: "On", cause: "Source not recorded")
        expectRow(4, state: "Off", cause: "Script: Goodnight")
        XCTAssertFalse(row(5).exists)
        attachScreenshot(of: app, named: "Device activity after controls")

        let turnOn = app.buttons["turn_on-light.desk"]
        if !turnOn.isHittable { scroll.swipeDown() }
        turnOn.tap()
        expectRow(0, state: "On", cause: "Action: Turn on", timeout: 14)
        expectRow(1, state: "Off", cause: "Automation: Morning routine")
        press("close-accessory", in: app)

        press("accessory-switch.fan", in: app)
        XCTAssertTrue(app.staticTexts["Activity is unavailable."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["turn_on-switch.fan"].isEnabled)
        XCTAssertFalse(row(0).exists)
        server.denyActivity(for: "switch.fan", false)
        press("Retry", in: app)
        XCTAssertTrue(app.staticTexts["No activity recorded in the last 24 hours."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Activity is unavailable."].exists)
    }
}
