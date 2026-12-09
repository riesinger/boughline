import XCTest

extension HousePanelUITests {
    @MainActor
    func testDashboardAndSearchFollowLiveHomeAssistantState() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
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
        press("add-selected", in: app)
        press("save-dashboard", in: app)
        let lamp = app.buttons["accessory-light.desk"]
        assertValue(lamp, contains: "Off")
        func waitForServer(_ predicate: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 6), .completed, file: file, line: line)
        }
        waitForServer { server.stateUpdates.snapshots > 0 }
        XCTAssertEqual(server.stateUpdates.connections, 1)
        server.blockRestStateReads()
        let initial = server.stateUpdates

        server.setEntityState("light.desk", "on", attributes: ["brightness": 51])
        assertValue(lamp, contains: "20%")
        server.setEntityState("light.desk", "on", attributes: ["brightness": 204])
        assertValue(lamp, contains: "80%")
        XCTAssertEqual(server.stateUpdates.restReads, initial.restReads)
        XCTAssertEqual(server.stateUpdates.snapshots, initial.snapshots)

        server.dropStateConnections()
        server.setEntityState("light.desk", "off")
        waitForServer { server.stateUpdates.snapshots > initial.snapshots }
        assertValue(lamp, contains: "Off")
        server.setEntityState("light.desk", "on", attributes: ["brightness": 102])
        assertValue(lamp, contains: "40%")

        let beforeBackgrounding = server.stateUpdates.snapshots
        XCUIDevice.shared.press(.home)
        waitForServer { server.stateUpdates.connections == 0 }
        server.setEntityState("light.desk", "off")
        app.activate()
        waitForServer { server.stateUpdates.snapshots > beforeBackgrounding }
        assertValue(lamp, contains: "Off")
        XCTAssertEqual(server.stateUpdates.connections, 1)

        app.tabBars.buttons["Search"].tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 4))
        search.tap()
        search.typeText("switch.live_test")
        let result = app.buttons["search-entity-switch.live_test"]
        XCTAssertFalse(result.exists)
        server.setExternalSwitch(id: "switch.live_test", name: "Live test switch")
        XCTAssertTrue(result.waitForExistence(timeout: 4))
        assertValue(result, contains: "On")
        server.setExternalSwitch(id: "switch.live_test", name: nil)
        XCTAssertTrue(result.waitForNonExistence(timeout: 4))
    }
}
