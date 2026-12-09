import XCTest

extension HousePanelUITests {
    @MainActor
    func testETAProgressUsesStartTimeAndReachesDeadlineWithoutNewState() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        fillConnection(app, address: server.address, token: FixtureServer.token)
        app.buttons["Connect"].tap()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 4))
        dismissPasswordPrompt(in: app)

        press("Add sections or tiles", in: app)
        press("edit-section-Accessories", in: app)
        press("Add progress tile", in: app)
        press("Time remaining", in: app)
        press("progress-source", in: app)
        XCTAssertFalse(app.buttons["eta-entity-sensor.room_temperature"].exists)
        press("eta-entity-sensor.cycle_eta", in: app)
        press("progress-start-source", in: app)
        XCTAssertFalse(app.buttons["startTime-entity-sensor.cycle_eta"].exists)
        press("startTime-entity-sensor.cycle_started", in: app)
        press("save-tile", in: app)

        press("Add progress tile", in: app)
        press("Time remaining", in: app)
        press("progress-source", in: app)
        press("eta-entity-sensor.cycle_remaining", in: app)
        XCTAssertFalse(app.buttons["progress-start-source"].exists)
        press("save-tile", in: app)
        press("save-dashboard", in: app)

        let tiles = app.descendants(matching: .any).matching(identifier: "progress-tile")
        let eta = tiles.matching(NSPredicate(format: "label == %@", "Cycle ETA")).firstMatch
        let remaining = tiles.matching(NSPredicate(format: "label == %@", "Cycle remaining")).firstMatch
        assertValue(eta, contains: "No reading")
        assertValue(remaining, contains: "50%")

        let now = Date.now
        let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        server.setEntityState("sensor.cycle_started", iso.format(now.addingTimeInterval(-2_700)))
        server.setEntityState("sensor.cycle_eta", iso.format(now.addingTimeInterval(2_700)))
        assertValue(eta, contains: "50%")
        attachScreenshot(of: app, named: "ETA progress tiles")
        server.setEntityState("sensor.cycle_started", "unavailable")
        assertValue(eta, contains: "25%")

        server.setEntityState("sensor.cycle_eta", iso.format(Date.now.addingTimeInterval(12)))
        let counting = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value MATCHES %@", #".*\d+\s*(s|sec)\.? left,.*"#), object: eta)
        XCTAssertEqual(XCTWaiter.wait(for: [counting], timeout: 7), .completed, eta.debugDescription)
        let finished = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "ETA reached"), object: eta)
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 16), .completed, eta.debugDescription)
        assertValue(eta, contains: "100%")

        app.terminate()
        app.launch()
        assertValue(eta, contains: "ETA reached")
        assertValue(remaining, contains: "50%")
    }
}
