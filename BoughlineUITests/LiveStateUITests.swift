import XCTest

extension BoughlineUITests {
    @MainActor
    func testDashboardAndSearchFollowLiveHomeAssistantState() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        signInToFixture(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 4))

        func waitForServer(_ predicate: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 6), .completed, file: file, line: line)
        }
        let home: Set<String> = ["sensor.room_temperature", "light.desk", "light.accent", "switch.fan", "cover.roller",
                                 "vacuum.rover", "vacuum.basic", "switch.unavailable"]
        let lamp = app.buttons["accessory-light.desk"]
        assertValue(lamp, contains: "Off")
        waitForServer { server.stateUpdates.connections == 1 && server.subscribedEntityIDs == home }
        XCTAssertTrue(server.subscribedDomains.isEmpty)
        server.setRestStateReadsBlocked(true)
        let initial = server.stateUpdates
        server.startMeasuringStateTraffic()
        for value in 0..<200 {
            server.setEntityState("sensor.cycle_progress", String(value % 100))
        }

        server.setEntityState("light.desk", "on", attributes: ["brightness": 51])
        assertValue(lamp, contains: "20%")
        server.setEntityState("light.desk", "on", attributes: ["brightness": 204])
        assertValue(lamp, contains: "80%")
        let traffic = try XCTUnwrap(server.stateTraffic)
        XCTAssertEqual(traffic.frames, 2, "Unrelated sensor events should never reach the phone")
        XCTAssertLessThan(traffic.bytes, traffic.unfilteredBytes / 10)
        print("Fixture state burst: \(traffic.bytes) scoped WebSocket bytes vs \(traffic.unfilteredBytes) unfiltered bytes")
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

        app.tabBars.buttons["Workshop"].tap()
        waitForServer {
            server.stateUpdates.connections == 1
                && server.subscribedEntityIDs == ["sensor.cycle_progress", "cover.garage", "sensor.cycle_remaining",
                                                 "person.alex", "sensor.washer_phase"]
        }
        app.tabBars.buttons["Home"].tap()
        waitForServer { server.subscribedEntityIDs == home }

        server.setRestStateReadsBlocked(false)
        server.setExternalEntity(id: "switch.live_test", name: "Live test switch")
        let beforeSearch = server.stateUpdates.restReads
        app.tabBars.buttons["Search"].tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 4))
        search.tap()
        search.typeText("switch.live_test")
        let result = app.buttons["search-entity-switch.live_test"]
        XCTAssertTrue(result.waitForExistence(timeout: 4))
        waitForServer { server.stateUpdates.connections == 0 && server.stateUpdates.restReads > beforeSearch }
        assertValue(result, contains: "On")
        press("search-entity-switch.live_test", in: app)
        waitForServer { server.subscribedEntityIDs == ["switch.live_test"] }
        server.setEntityState("switch.live_test", "off")
        let off = app.staticTexts.matching(identifier: "detail-state-switch.live_test")
            .matching(NSPredicate(format: "label == %@", "Off")).firstMatch
        XCTAssertTrue(off.waitForExistence(timeout: 4))
        server.setExternalEntity(id: "switch.live_test", name: nil)
        XCTAssertTrue(app.staticTexts["Entity not found"].waitForExistence(timeout: 4))
        press("close-accessory", in: app)
        waitForServer { server.stateUpdates.connections == 0 }
        XCTAssertTrue(result.waitForNonExistence(timeout: 4))
    }
}
