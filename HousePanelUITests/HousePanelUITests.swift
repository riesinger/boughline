import XCTest

final class HousePanelUITests: XCTestCase {
    @MainActor
    func testBrowserSignInRejectsWrongStateRefreshesAndRevokes() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        fillServerAddress(app, address: server.address)

        server.mismatchNextCallback()
        approveBrowserSignIn(app, server: server)
        assertLabel(app.staticTexts["connection-error"].firstMatch, "didn’t match this request")
        XCTAssertEqual(server.oauth.exchanges, 0)

        approveBrowserSignIn(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 8))
        XCTAssertEqual(server.oauth.exchanges, 1)

        app.terminate()
        server.expireAccessToken()
        app.launch()
        let add = app.buttons.matching(NSPredicate(format: "label == %@", "Add controls or badges")).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 6))
        add.tap()
        app.buttons["Add controls"].tap()
        XCTAssertTrue(app.buttons["pick-light.desk"].waitForExistence(timeout: 8))
        XCTAssertEqual(server.oauth.refreshes, 1)
        app.buttons["Cancel"].tap()
        app.buttons["save-dashboard"].tap()

        app.buttons["Dashboard options"].tap()
        app.buttons["Connection settings"].tap()
        app.buttons["Disconnect…"].tap()
        app.buttons["Disconnect"].tap()
        XCTAssertTrue(app.buttons["Connect to Home Assistant"].waitForExistence(timeout: 6))
        XCTAssertTrue(server.oauth.revoked)
    }

    @MainActor
    private func approveBrowserSignIn(_ app: XCUIApplication, server: FixtureServer) {
        app.buttons["sign-in"].tap()
        let browser = XCUIApplication(bundleIdentifier: "com.apple.SafariViewService")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let continueLabel = NSPredicate(format: "label IN %@", ["Continue", "Fortfahren"])
        let consent = browser.buttons.matching(continueLabel).firstMatch
        if consent.waitForExistence(timeout: 3) {
            consent.tap()
        } else {
            let systemConsent = springboard.buttons.matching(continueLabel).firstMatch
            if systemConsent.exists { systemConsent.tap() }
        }
        let approve = browser.webViews.buttons["Approve sign-in"].firstMatch
        XCTAssertTrue(approve.waitForExistence(timeout: 20), "\(server.signInRequests)\n\(browser.debugDescription)")
        approve.tap()
    }

    @MainActor
    func testDashboardControlsAndTabsSurviveRelaunch() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        fillConnection(app, address: server.address, token: FixtureServer.token)
        app.buttons["Connect"].tap()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 4))
        dismissPasswordPrompt(in: app)

        app.buttons["Dashboard options"].tap()
        app.buttons["Edit dashboard"].tap()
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

        XCTAssertTrue(app.tabBars.buttons["Studio"].waitForExistence(timeout: 4))
        assertLabel(app.descendants(matching: .any)["badge-sensor.room_temperature"].firstMatch, "21.5")
        press("power-light.desk", in: app)
        assertValue(app.buttons["accessory-light.desk"], contains: "On")
        press("accessory-light.desk", in: app)
        adjust("brightness-light.desk", to: 0.75, in: app)
        press("close-accessory", in: app)

        press("power-switch.fan", in: app)
        assertValue(app.buttons["accessory-switch.fan"], contains: "On")
        press("accessory-vacuum.rover", in: app)
        press("start-vacuum.rover", in: app)
        assertLabel(app.staticTexts["detail-state-vacuum.rover"], "Cleaning")
        press("pause-vacuum.rover", in: app)
        assertLabel(app.staticTexts["detail-state-vacuum.rover"], "Paused")
        press("return_to_base-vacuum.rover", in: app)
        assertLabel(app.staticTexts["detail-state-vacuum.rover"], "Returning")
        XCTAssertFalse(app.buttons["stop-vacuum.rover"].exists)
        press("close-accessory", in: app)

        press("accessory-cover.roller", in: app)
        press("open_cover-cover.roller", in: app)
        assertLabel(app.staticTexts["detail-state-cover.roller"], "Open")
        adjust("position-cover.roller", to: 0.25, in: app)
        attachScreenshot(of: app, named: "Shade controls")
        press("close-accessory", in: app)

        let unavailable = app.buttons["power-switch.unavailable"]
        XCTAssertTrue(unavailable.exists)
        XCTAssertFalse(unavailable.isEnabled)

        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(app.staticTexts["Make this tab yours"].exists)
        app.tabBars.buttons["Studio"].tap()
        app.terminate()
        app.launch()
        assertLabel(app.descendants(matching: .any)["badge-sensor.room_temperature"].firstMatch, "21.5")
        assertValue(app.buttons["accessory-switch.fan"], contains: "On")
        attachScreenshot(of: app, named: "Studio dashboard")
        XCTAssertFalse(app.staticTexts["Connected"].exists)
        XCTAssertFalse(app.staticTexts["127.0.0.1"].exists)

        server.failRequests()
        let power = app.buttons["power-switch.fan"]
        let offline = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == false"), object: power)
        XCTAssertEqual(XCTWaiter.wait(for: [offline], timeout: 12), .completed)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "HTTP 503")).firstMatch.exists)
        app.buttons["Dashboard options"].tap()
        app.buttons["Connection settings"].tap()
        assertLabel(app.staticTexts["connection-error"].firstMatch, "HTTP 503")
    }

    @MainActor
    private func attachScreenshot(of app: XCUIApplication, named name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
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
        let options = app.buttons["Dashboard options"]
        if options.exists {
            options.tap()
            app.buttons["Connection settings"].tap()
            app.buttons["Disconnect…"].tap()
            app.buttons["Disconnect"].tap()
        }
        XCTAssertTrue(app.buttons["Connect to Home Assistant"].waitForExistence(timeout: 4))
    }

    @MainActor
    private func fillConnection(_ app: XCUIApplication, address: String, token: String) {
        fillServerAddress(app, address: address)
        app.buttons["Use an access token"].tap()
        let field = app.secureTextFields["access-token"]
        field.tap()
        field.typeText(token)
    }

    @MainActor
    private func fillServerAddress(_ app: XCUIApplication, address: String) {
        app.buttons["Connect to Home Assistant"].tap()
        let url = app.textFields["server-url"]
        XCTAssertTrue(url.waitForExistence(timeout: 4))
        url.tap()
        url.typeText(address)
    }

    @MainActor
    private func dismissPasswordPrompt(in app: XCUIApplication) {
        let later = app.buttons.matching(NSPredicate(format: "label IN %@", ["Später", "Not Now", "Later"])).firstMatch
        for _ in 0..<3 {
            guard later.waitForExistence(timeout: 3) else { return }
            later.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if later.waitForNonExistence(timeout: 2) { return }
        }
        XCTFail("The system password save prompt is still covering House Panel")
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication,
                        file: StaticString = #filePath, line: UInt = #line) {
        if !element.isHittable { dismissPasswordPrompt(in: app) }
        for _ in 0..<4 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.isHittable, "Not visible: \(element.debugDescription)", file: file, line: line)
    }

    @MainActor
    private func press(_ id: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[id]
        reveal(button, in: app, file: file, line: line)
        button.tap()
    }

    @MainActor
    private func adjust(_ id: String, to position: CGFloat, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let slider = app.sliders[id]
        reveal(slider, in: app, file: file, line: line)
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

    @MainActor
    private func assertValue(_ element: XCUIElement, contains text: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        let predicate = NSPredicate(format: "exists == true AND value CONTAINS %@", text)
        let done = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 6), .completed, element.debugDescription, file: file, line: line)
    }
}
