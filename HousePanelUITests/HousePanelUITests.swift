import XCTest

final class HousePanelUITests: XCTestCase {
    @MainActor
    func testDashboardControlsAndTabsSurviveRelaunch() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        fillConnection(app, address: server.address, token: FixtureServer.token)
        app.buttons["Connect"].tap()
        assertLabel(app.staticTexts["connection-status"], "Connected")
        dismissPasswordPrompt(in: app)

        let editDashboard = app.buttons["Edit dashboard"]
        editDashboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let addTab = app.buttons["Add tab"]
        XCTAssertTrue(addTab.waitForExistence(timeout: 4))
        addTab.tap()
        let tabName = app.textFields["tab-name"]
        XCTAssertTrue(tabName.waitForExistence(timeout: 4))
        tabName.tap()
        tabName.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "New tab".count) + "Studio")
        app.buttons["Add controls"].tap()
        let garage = app.buttons["pick-cover.garage"]
        XCTAssertFalse(garage.exists)
        for id in ["light.desk", "switch.fan", "vacuum.rover", "cover.roller", "switch.unavailable"] {
            let row = app.buttons["pick-\(id)"]
            reveal(row, in: app)
            row.tap()
        }
        app.buttons["add-selected"].tap()
        let addBadges = app.buttons["Add badges"]
        reveal(addBadges, in: app)
        addBadges.tap()
        let reading = app.buttons["pick-sensor.room_temperature"]
        reveal(reading, in: app)
        reading.tap()
        app.buttons["add-selected"].tap()
        app.buttons["save-dashboard"].tap()

        XCTAssertTrue(app.buttons["tab-Studio"].waitForExistence(timeout: 4))
        assertLabel(app.descendants(matching: .any)["badge-sensor.room_temperature"].firstMatch, "21.5")
        press("power-light.desk", in: app)
        assertLabel(app.staticTexts["state-light.desk"], "On")
        adjust("brightness-light.desk", to: 0.75, in: app)
        press("power-switch.fan", in: app)
        assertLabel(app.staticTexts["state-switch.fan"], "On")
        press("start-vacuum.rover", in: app)
        assertLabel(app.staticTexts["state-vacuum.rover"], "Cleaning")
        press("pause-vacuum.rover", in: app)
        assertLabel(app.staticTexts["state-vacuum.rover"], "Paused")
        press("return_to_base-vacuum.rover", in: app)
        assertLabel(app.staticTexts["state-vacuum.rover"], "Returning")
        XCTAssertFalse(app.buttons["stop-vacuum.rover"].exists)
        press("open_cover-cover.roller", in: app)
        assertLabel(app.staticTexts["state-cover.roller"], "Open")
        adjust("position-cover.roller", to: 0.25, in: app)
        let unavailable = app.buttons["power-switch.unavailable"]
        reveal(app.staticTexts["state-switch.unavailable"], in: app, above: tabRailTop(in: app))
        XCTAssertFalse(unavailable.isEnabled)

        app.buttons["tab-Home"].tap()
        XCTAssertTrue(app.staticTexts["Make this tab yours"].exists)
        app.buttons["tab-Studio"].tap()
        app.terminate()
        app.launch()
        assertLabel(app.staticTexts["connection-status"], "Connected")
        assertLabel(app.descendants(matching: .any)["badge-sensor.room_temperature"].firstMatch, "21.5")
        assertLabel(app.staticTexts["state-switch.fan"], "On")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Studio dashboard"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    func testConnectionRejectsRemoteHTTPAndInvalidToken() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        let error = app.staticTexts["connection-error"].firstMatch

        let remoteAddress = "http://example.com"
        fillConnection(app, address: remoteAddress, token: "wrong-token")
        app.buttons["Connect"].tap()
        assertLabel(error, "Use HTTPS")

        let url = app.textFields["server-url"]
        url.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        url.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: remoteAddress.count) + server.address)
        app.buttons["Connect"].tap()
        assertLabel(error, "Home Assistant refused access")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Connect to Home Assistant"].exists)
    }

    @MainActor
    private func launchWithoutConnection(_ app: XCUIApplication) {
        app.launch()
        let settings = app.buttons["Connection settings"]
        if settings.exists {
            settings.tap()
            app.buttons["Disconnect…"].tap()
            app.buttons["Disconnect"].tap()
        }
        XCTAssertTrue(app.buttons["Connect to Home Assistant"].waitForExistence(timeout: 4))
    }

    @MainActor
    private func fillConnection(_ app: XCUIApplication, address: String, token: String) {
        app.buttons["Connect to Home Assistant"].tap()
        let url = app.textFields["server-url"]
        XCTAssertTrue(url.waitForExistence(timeout: 4))
        url.tap()
        url.typeText(address)
        let field = app.secureTextFields["access-token"]
        field.tap()
        field.typeText(token)
    }

    @MainActor
    private func dismissPasswordPrompt(in app: XCUIApplication) {
        let later = app.buttons.matching(NSPredicate(format: "label IN %@", ["Später", "Not Now", "Later"])).firstMatch
        if later.waitForExistence(timeout: 3) {
            later.tap()
            XCTAssertTrue(later.waitForNonExistence(timeout: 4))
        }
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, above bottom: CGFloat = .infinity,
                        file: StaticString = #filePath, line: UInt = #line) {
        if !element.isHittable { dismissPasswordPrompt(in: app) }
        func visible() -> Bool { element.isHittable && element.frame.maxY < bottom }
        for _ in 0..<4 where !visible() { app.swipeUp() }
        XCTAssertTrue(visible(), "Not visible: \(element.debugDescription)", file: file, line: line)
    }

    @MainActor
    private func tabRailTop(in app: XCUIApplication) -> CGFloat {
        // XCTest may report a button as hittable even when the pinned tab rail covers it.
        app.buttons["tab-Home"].frame.minY - 8
    }

    @MainActor
    private func press(_ id: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[id]
        reveal(button, in: app, above: tabRailTop(in: app), file: file, line: line)
        button.tap()
    }

    @MainActor
    private func adjust(_ id: String, to position: CGFloat, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let slider = app.sliders[id]
        reveal(slider, in: app, above: tabRailTop(in: app), file: file, line: line)
        slider.adjust(toNormalizedSliderPosition: position)
        let target = Int(position * 100)
        let closeToTarget = NSPredicate { object, _ in
            guard let slider = object as? XCUIElement, let text = slider.value as? String,
                  let percent = Int(text.prefix(while: \.isNumber)) else { return false }
            return abs(percent - target) <= 8
        }
        let done = XCTNSPredicateExpectation(predicate: closeToTarget, object: slider)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 4), .completed, file: file, line: line)
    }

    @MainActor
    private func assertLabel(_ element: XCUIElement, _ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let predicate = NSPredicate(format: "exists == true AND label CONTAINS %@", text)
        let done = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 6), .completed, element.debugDescription, file: file, line: line)
    }
}
