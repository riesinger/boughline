import XCTest

final class BoughlineUITests: XCTestCase {
    @MainActor
    func testDashboardSyncKeepsLocalChangesUntilConflictIsResolved() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        signInToFixture(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 8))

        app.buttons["Dashboard options"].tap()
        app.buttons["Dashboard sync"].tap()
        app.buttons["Enable sync"].tap()
        let uploaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in server.syncedDashboard != nil }, object: nil)
        wait(for: [uploaded], timeout: 8)
        app.buttons["Done"].tap()

        app.buttons["Dashboard options"].tap()
        app.buttons["Edit dashboard"].tap()
        app.buttons["Add tab"].tap()
        XCTAssertTrue(app.textFields["tab-name"].waitForExistence(timeout: 8))
        server.replaceSyncedDashboard(tab: "Remote")
        app.buttons["save-dashboard"].firstMatch.tap()

        app.buttons["Dashboard options"].tap()
        app.buttons["Dashboard sync"].tap()
        let useRemote = app.buttons["Use the layout from Home Assistant"]
        XCTAssertTrue(useRemote.waitForExistence(timeout: 8))
        useRemote.tap()
        app.buttons["Replace dashboard"].tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(app.tabBars.buttons["Remote"].waitForExistence(timeout: 8))

        app.terminate()
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Remote"].waitForExistence(timeout: 8))
    }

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
        editCurrentTab(in: app)
        press("edit-section-Accessories", in: app)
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
        signInToFixture(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 4))

        app.buttons["Dashboard options"].tap()
        app.buttons["Edit dashboard"].tap()
        let addTab = app.buttons["Add tab"]
        XCTAssertTrue(addTab.waitForExistence(timeout: 4))
        addTab.tap()
        let tabName = app.textFields["tab-name"]
        XCTAssertTrue(tabName.waitForExistence(timeout: 4))
        tabName.tap()
        tabName.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "New tab".count) + "Studio")
        press("tab-icon", in: app)
        let symbolSearch = app.searchFields.firstMatch
        reveal(symbolSearch, in: app)
        symbolSearch.tap()
        symbolSearch.typeText("airplane")
        press("symbol-airplane", in: app)
        press("use-symbol", in: app)
        press("edit-section-Accessories", in: app)
        app.buttons["Add controls"].tap()
        let garage = app.buttons["pick-cover.garage"]
        XCTAssertFalse(garage.exists)
        for id in ["light.desk", "switch.fan", "vacuum.rover", "cover.roller", "switch.unavailable", "vacuum.basic"] {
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
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        press("Add section", in: app)
        let heading = app.textFields["section-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 4))
        heading.tap()
        heading.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "New section".count) + "Cleaning")
        press("Add link", in: app)
        press("Open Home tab", in: app)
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
        XCTAssertFalse(app.buttons["start-vacuum.rover"].exists)
        press("pause-vacuum.rover", in: app)
        assertLabel(app.staticTexts["detail-state-vacuum.rover"], "Paused")
        press("return_to_base-vacuum.rover", in: app)
        assertLabel(app.staticTexts["detail-state-vacuum.rover"], "Returning")
        XCTAssertFalse(app.buttons["return_to_base-vacuum.rover"].exists)
        XCTAssertTrue(app.buttons["stop-vacuum.rover"].exists)
        server.failNextRoomLookup()
        press("clean-rooms-vacuum.rover", in: app)
        press("retry-vacuum-rooms", in: app)
        press("vacuum-room-kitchen", in: app)
        XCTAssertFalse(app.buttons["vacuum-room-garage"].exists)
        XCTAssertFalse(app.buttons["vacuum-room-removed"].exists)
        press("vacuum-room-living_room", in: app)
        press("start-room-cleaning-vacuum.rover", in: app)
        assertLabel(app.staticTexts["detail-state-vacuum.rover"], "Cleaning")
        XCTAssertEqual(server.roomCleaningRequests, [["kitchen", "living_room"]])
        press("close-accessory", in: app)

        press("accessory-cover.roller", in: app)
        press("open_cover-cover.roller", in: app)
        assertLabel(app.staticTexts["detail-state-cover.roller"], "Open")
        adjust("position-cover.roller", to: 0.25, in: app)
        attachScreenshot(of: app, named: "Shade controls")
        press("close-accessory", in: app)
        press("accessory-vacuum.basic", in: app)
        XCTAssertFalse(app.buttons["clean-rooms-vacuum.basic"].exists)
        press("close-accessory", in: app)

        let unavailable = app.buttons["power-switch.unavailable"]
        XCTAssertTrue(unavailable.exists)
        XCTAssertFalse(unavailable.isEnabled)

        XCTAssertTrue(app.staticTexts["Accessories"].exists)
        XCTAssertTrue(app.staticTexts["Cleaning"].exists)
        press("Open Home", in: app)
        XCTAssertTrue(app.staticTexts["Make this tab yours"].waitForExistence(timeout: 4))
        editCurrentTab(in: app)
        press("edit-section-Accessories", in: app)
        press("Add link", in: app)
        press("Cleaning", in: app)
        app.buttons["save-dashboard"].tap()
        press("Open Cleaning", in: app)
        XCTAssertTrue(app.buttons["Open Home"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.tabBars.buttons["Studio"].isSelected)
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
    func testTileVisibilityFollowsEntityStateAndSurvivesRelaunch() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        signInToFixture(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 4))

        press("Dashboard options", in: app)
        press("Edit dashboard", in: app)
        press("Add tab", in: app)
        press("edit-section-Accessories", in: app)
        press("Add controls", in: app)
        press("pick-light.desk", in: app)
        press("pick-switch.fan", in: app)
        press("add-selected", in: app)
        press("Add badges", in: app)
        press("pick-sensor.room_temperature", in: app)
        press("add-selected", in: app)
        press("Add link", in: app)
        press("Open Home tab", in: app)

        for (tile, effect, value) in [
            ("Desk lamp", "Hide when", "off"),
            ("Room temperature", "Show when", "on"),
            ("Home", "Hide when", "on"),
        ] {
            press("Edit tile: \(tile)", in: app)
            app.buttons[effect].tap()
            press("visibility-choose-entity", in: app)
            press("visibility-entity-switch.fan", in: app)
            if value == "on" {
                let state = app.textFields["visibility-value"]
                state.tap()
                state.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "off".count) + value)
            }
            if tile == "Room temperature" { attachScreenshot(of: app, named: "Tile visibility rule") }
            press("save-tile", in: app)
        }
        press("save-dashboard", in: app)

        let lamp = app.buttons["accessory-light.desk"]
        let badge = app.descendants(matching: .any)["badge-sensor.room_temperature"].firstMatch
        let link = app.buttons["Open Home"]
        XCTAssertTrue(link.waitForExistence(timeout: 4))
        XCTAssertFalse(lamp.exists)
        XCTAssertFalse(badge.exists)
        press("power-switch.fan", in: app)
        XCTAssertTrue(lamp.waitForExistence(timeout: 6))
        assertLabel(badge, "21.5")
        XCTAssertFalse(link.exists)

        app.terminate()
        app.launch()
        XCTAssertTrue(lamp.waitForExistence(timeout: 6))
        assertLabel(badge, "21.5")
        XCTAssertFalse(link.exists)
        press("power-switch.fan", in: app)
        XCTAssertTrue(link.waitForExistence(timeout: 6))
        XCTAssertFalse(lamp.exists)
        XCTAssertFalse(badge.exists)
    }

    @MainActor
    func testGermanVacuumActionsAndTileNamesSurviveLanguageSwitch() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        server.setEntityState("vacuum.rover", "cleaning")
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        app.launch()

        press("Mit Home Assistant verbinden", in: app)
        XCTAssertTrue(app.buttons["Mit Home Assistant anmelden"].waitForExistence(timeout: 4))
        let address = app.textFields["server-url"]
        address.tap()
        address.typeText(server.address)
        approveBrowserSignIn(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["Zuhause"].waitForExistence(timeout: 4))
        press("Dashboard-Optionen", in: app)
        press("Dashboard bearbeiten", in: app)
        XCTAssertTrue(app.staticTexts["1 Abschnitt"].exists)
        press("Tab hinzufügen", in: app)
        let name = app.textFields["tab-name"]
        XCTAssertEqual(name.value as? String, "Neuer Tab")
        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Neuer Tab".count) + "Studio")
        press("edit-section-Zubehör", in: app)
        press("Steuerungen hinzufügen", in: app)
        press("pick-light.desk", in: app)
        press("pick-vacuum.rover", in: app)
        press("add-selected", in: app)
        press("Kurzinfos hinzufügen", in: app)
        press("pick-sensor.room_temperature", in: app)
        press("add-selected", in: app)
        press("Link hinzufügen", in: app)
        press("Tab „Zuhause“ öffnen", in: app)
        for (original, renamed) in [("Rover", " Saugroboter "), ("Room temperature", "Klima"), ("Zuhause", "Startseite")] {
            press("Kachel bearbeiten: \(original)", in: app)
            let field = app.textFields["tile-name"]
            XCTAssertEqual(field.placeholderValue, original)
            field.tap()
            field.typeText(renamed)
            press("save-tile", in: app)
        }
        if app.buttons["save-dashboard"].exists {
            press("save-dashboard", in: app)
        } else {
            press("TopOverflowBarButtonItem", in: app)
            app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "save-dashboard", "Dashboard sichern"))
                .firstMatch.tap()
        }

        let badge = app.descendants(matching: .any)["badge-sensor.room_temperature"].firstMatch
        let lamp = app.buttons["accessory-light.desk"]
        let vacuum = app.buttons["accessory-vacuum.rover"]
        assertLabel(badge, "Klima")
        assertLabel(badge, "21,5")
        assertLabel(lamp, "Desk lamp")
        assertValue(lamp, contains: "Aus")
        XCTAssertEqual(vacuum.label, "Saugroboter")
        attachScreenshot(of: app, named: "German dashboard")
        press("accessory-vacuum.rover", in: app)
        XCTAssertTrue(app.navigationBars["Saugroboter"].exists)
        let pause = app.buttons["pause-vacuum.rover"]
        let dock = app.buttons["return_to_base-vacuum.rover"]
        assertLabel(pause, "Pausieren")
        assertLabel(dock, "Zur Ladestation")
        XCTAssertLessThanOrEqual(dock.frame.height, pause.frame.height + 4)
        attachScreenshot(of: app, named: "German vacuum actions")
        press("clean-rooms-vacuum.rover", in: app)
        XCTAssertTrue(app.buttons["vacuum-room-kitchen"].waitForExistence(timeout: 4))
        assertLabel(app.buttons["vacuum-room-kitchen"], "Kitchen")
        assertLabel(app.buttons["start-room-cleaning-vacuum.rover"], "Reinigung starten")

        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.tabBars.buttons["Studio"].isSelected)
        XCTAssertTrue(app.staticTexts["Accessories"].exists)
        assertLabel(badge, "21.5")
        assertValue(lamp, contains: "Off")
        XCTAssertEqual(vacuum.label, "Saugroboter")
        assertLabel(badge, "Klima")
        press("Open Startseite", in: app)
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)

        press("Studio", in: app)
        editCurrentTab(in: app)
        press("edit-section-Accessories", in: app)
        press("Edit tile: Saugroboter", in: app)
        let field = app.textFields["tile-name"]
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Saugroboter".count))
        press("save-tile", in: app)
        press("save-dashboard", in: app)
        assertLabel(vacuum, "Rover")

        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        press("accessory-vacuum.rover", in: app)
        assertLabel(pause, "Pausieren")
        XCTAssertGreaterThan(pause.frame.width, app.frame.width * 0.65)
    }

    @MainActor
    func testLightColorAndWhiteTemperatureReachHomeAssistant() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        signInToFixture(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 4))
        editCurrentTab(in: app)
        press("edit-section-Accessories", in: app)
        press("Add controls", in: app)
        press("pick-light.accent", in: app)
        press("pick-light.desk", in: app)
        press("add-selected", in: app)
        press("save-dashboard", in: app)

        press("accessory-light.desk", in: app)
        XCTAssertTrue(app.sliders["brightness-light.desk"].exists)
        XCTAssertFalse(app.buttons["light-swatch-blue"].exists)
        XCTAssertFalse(app.sliders["light-temperature"].exists)
        press("close-accessory", in: app)

        press("accessory-light.accent", in: app)
        assertLabel(app.staticTexts["detail-state-light.accent"], "Off")
        XCTAssertFalse(app.buttons["apply-light-color"].exists)
        XCTAssertFalse(app.buttons["apply-light-temperature"].exists)
        XCTAssertTrue(server.lightColorRequests.isEmpty)
        func waitForLight(_ predicate: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
            let event = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [event], timeout: 5), .completed, file: file, line: line)
        }
        server.holdNextLightColorReply()
        defer { server.releaseLightColorReply() }
        press("light-swatch-red", in: app)
        waitForLight { server.lightColorRequests == [[255, 56, 60]] }
        press("light-swatch-blue", in: app)
        XCTAssertTrue(app.buttons["light-swatch-blue"].isSelected)
        XCTAssertEqual(server.lightColorRequests, [[255, 56, 60]], "Color updates must not overtake an in-flight command")
        server.releaseLightColorReply()
        waitForLight { server.lightColorRequests == [[255, 56, 60], [45, 125, 255]] }
        assertLabel(app.staticTexts["detail-state-light.accent"], "On")
        XCTAssertTrue(app.buttons["light-swatch-blue"].isSelected)
        attachScreenshot(of: app, named: "Live light settings")

        press("light-warmest", in: app)
        waitForLight { server.lightTemperatureRequests == [2200] }
        assertValue(app.sliders["light-temperature"], contains: "2,200")
        let temperature = app.sliders["light-temperature"]
        temperature.adjust(toNormalizedSliderPosition: 0.5)
        waitForLight { server.lightTemperatureRequests.last.map { (3100...4100).contains($0) } == true }
        press("light-coolest", in: app)
        waitForLight { server.lightTemperatureRequests.last == 5000 }
        assertValue(temperature, contains: "5,000")
        XCTAssertEqual(server.lightColorRequests, [[255, 56, 60], [45, 125, 255]])

        server.holdNextLightColorReply()
        press("light-swatch-red", in: app)
        waitForLight { server.lightColorRequests.count == 3 }
        server.setEntityState("light.accent", "off")
        assertLabel(app.staticTexts["detail-state-light.accent"], "Off")
        server.releaseLightColorReply()
        let power = app.buttons["turn_on-light.accent"]
        let commandFinished = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"), object: power)
        XCTAssertEqual(XCTWaiter.wait(for: [commandFinished], timeout: 5), .completed,
                       "A delayed service reply must not overwrite the newer external state")
    }

    @MainActor
    func testOverviewTurnsOffUnlistedLightsAndProgressTracksSensor() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        server.setEntityState("light.desk", "on")
        server.setEntityState("light.accent", "on")
        server.setEntityState("switch.fan", "on")
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        signInToFixture(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 4))
        editCurrentTab(in: app)
        press("Add lights overview", in: app)
        press("edit-section-Accessories", in: app)
        press("Add progress tile", in: app)
        XCTAssertFalse(app.buttons["save-tile"].isEnabled)
        press("progress-source", in: app)
        XCTAssertFalse(app.buttons["progress-entity-switch.fan"].exists)
        press("progress-entity-sensor.cycle_progress", in: app)

        let maximum = app.textFields["progress-maximum"]
        maximum.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        let clearDefault = String(repeating: XCUIKeyboardKey.delete.rawValue, count: "100".count)
        maximum.typeText(clearDefault + "0")
        XCTAssertEqual(maximum.value as? String, "0")
        XCTAssertFalse(app.buttons["save-tile"].isEnabled)
        maximum.typeText(XCUIKeyboardKey.delete.rawValue + "50")
        press("save-tile", in: app)
        press("save-dashboard", in: app)

        let overview = app.buttons["lights-overview"]
        let progress = app.descendants(matching: .any)["progress-tile"].firstMatch
        assertValue(overview, contains: "2 lights on")
        assertLabel(progress, "Cycle progress")
        assertValue(progress, contains: "50%")
        attachScreenshot(of: app, named: "Overview badge and progress")
        server.setExternalEntity(id: "light.new_unlisted", name: "New unlisted light")
        assertValue(overview, contains: "3 lights on")
        server.setExternalEntity(id: "light.new_unlisted", name: nil)
        assertValue(overview, contains: "2 lights on")

        server.failNextAllLightsOff()
        press("lights-overview", in: app)
        let alert = app.alerts["Command failed"]
        XCTAssertTrue(alert.waitForExistence(timeout: 6))
        alert.buttons["OK"].tap()
        assertValue(overview, contains: "2 lights on")
        XCTAssertEqual(server.entityState("light.accent"), "on")
        press("lights-overview", in: app)
        assertValue(overview, contains: "0 lights on")
        XCTAssertEqual(server.allLightsOffRequests, 1)
        XCTAssertEqual(server.entityState("light.desk"), "off")
        XCTAssertEqual(server.entityState("light.accent"), "off")
        XCTAssertEqual(server.entityState("switch.fan"), "on")

        server.setEntityState("sensor.cycle_progress", "37.5")
        assertValue(progress, contains: "75%")
        server.setEntityState("sensor.cycle_progress", "120")
        assertValue(progress, contains: "100%")
        server.setEntityState("sensor.cycle_progress", "unavailable")
        assertValue(progress, contains: "No reading")
        server.setEntityState("sensor.cycle_progress", "25")
        server.setEntityState("light.desk", "on")
        app.terminate()
        app.launch()
        assertValue(overview, contains: "1 light on")
        assertValue(progress, contains: "50%")

        press("Dashboard options", in: app)
        press("Edit dashboard", in: app)
        press("Add tab", in: app)
        press("save-dashboard", in: app)
        XCTAssertTrue(app.tabBars.buttons["New tab"].isSelected)
        XCTAssertFalse(overview.exists)
        app.tabBars.buttons["Home"].tap()
        assertValue(overview, contains: "1 light on")
    }

    @MainActor
    func testVacuumModesUseNativeAndLinkedHomeAssistantOptions() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        signInToFixture(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 4))
        editCurrentTab(in: app)
        press("edit-section-Accessories", in: app)
        press("Add controls", in: app)
        press("pick-vacuum.rover", in: app)
        press("pick-vacuum.basic", in: app)
        press("add-selected", in: app)
        press("save-dashboard", in: app)

        press("accessory-vacuum.basic", in: app)
        XCTAssertFalse(app.buttons["vacuum-mode"].exists)
        XCTAssertFalse(app.buttons["vacuum-select-mode"].exists)
        press("close-accessory", in: app)

        let nativeMode = app.buttons["vacuum-mode"]
        let linkedMode = app.buttons["vacuum-select-mode"]
        press("accessory-vacuum.rover", in: app)
        assertLabel(nativeMode, "Suction power")
        XCTAssertFalse(linkedMode.exists)
        XCTAssertFalse(app.buttons["pause-vacuum.rover"].exists)
        XCTAssertFalse(app.buttons["stop-vacuum.rover"].exists)
        XCTAssertFalse(app.buttons["return_to_base-vacuum.rover"].exists)
        assertValue(nativeMode, contains: "Quiet")
        press("vacuum-mode", in: app)
        assertLabel(app.buttons["vacuum-mode-option-deep_clean"], "Deep clean")
        assertLabel(app.buttons["vacuum-mode-option-HyperJet!"], "HyperJet!")
        press("vacuum-mode-option-deep_clean", in: app)
        assertValue(nativeMode, contains: "Deep clean")
        press("vacuum-mode", in: app)
        press("vacuum-mode-option-turbo_plus", in: app)
        assertValue(nativeMode, contains: "Power boost")
        XCTAssertEqual(server.vacuumFanSpeedRequests, ["deep_clean", "turbo_plus"])
        press("close-accessory", in: app)

        editCurrentTab(in: app)
        press("edit-section-Accessories", in: app)
        press("Edit tile: Rover", in: app)
        press("vacuum-mode-source", in: app)
        press("mode-entity-select.rover_mode", in: app)
        press("save-tile", in: app)
        press("save-dashboard", in: app)

        press("accessory-vacuum.rover", in: app)
        assertLabel(linkedMode, "Cleaning mode")
        assertValue(linkedMode, contains: "Vacuum the floor")
        assertLabel(nativeMode, "Suction power")
        attachScreenshot(of: app, named: "Vacuum mode dropdowns")
        press("vacuum-select-mode", in: app)
        assertLabel(app.buttons["vacuum-select-mode-option-mop"], "Damp mop")
        press("vacuum-select-mode-option-mop", in: app)
        assertValue(linkedMode, contains: "Damp mop")
        press("vacuum-select-mode", in: app)
        press("vacuum-select-mode-option-vac_and_mop", in: app)
        assertValue(linkedMode, contains: "Vacuum and mop")
        XCTAssertEqual(server.vacuumModeRequests, ["mop", "vac_and_mop"])
        XCTAssertEqual(server.vacuumFanSpeedRequests, ["deep_clean", "turbo_plus"])
        app.terminate()
        app.launch()
        press("accessory-vacuum.rover", in: app)
        assertValue(linkedMode, contains: "Vacuum and mop")
        assertValue(nativeMode, contains: "Power boost")
        press("start-vacuum.rover", in: app)
        assertLabel(app.staticTexts["detail-state-vacuum.rover"], "Cleaning")
        XCTAssertTrue(app.buttons["pause-vacuum.rover"].exists)
        press("stop-vacuum.rover", in: app)
        assertLabel(app.staticTexts["detail-state-vacuum.rover"], "Idle")
        XCTAssertTrue(app.buttons["return_to_base-vacuum.rover"].exists)
        XCTAssertFalse(app.buttons["pause-vacuum.rover"].exists)
        XCTAssertFalse(app.buttons["stop-vacuum.rover"].exists)
        press("close-accessory", in: app)

        app.tabBars.buttons["Search"].tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        field.tap()
        field.typeText("vacuum.rover")
        press("search-entity-vacuum.rover", in: app)
        XCTAssertTrue(app.buttons["service-vacuum.locate-vacuum.rover"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["service-vacuum.pause-vacuum.rover"].exists)
        XCTAssertFalse(app.buttons["service-vacuum.stop-vacuum.rover"].exists)

        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        app.launch()
        press("accessory-vacuum.rover", in: app)
        assertLabel(linkedMode, "Reinigungsmodus")
        assertValue(linkedMode, contains: "Saugen und wischen")
        assertLabel(nativeMode, "Saugkraft")
        assertValue(nativeMode, contains: "Kraftschub")
        attachScreenshot(of: app, named: "Localized vacuum options in German")
    }

    @MainActor
    func testSearchControlsUnpinnedEntitiesAndShowsReadOnlyStates() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        signInToFixture(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["accessory-light.desk"].exists)

        app.tabBars.buttons["Search"].tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["search-entity-light.accent"].waitForExistence(timeout: 4))

        field.tap()
        field.typeText("DESK LAMP")
        let light = app.buttons["search-entity-light.desk"]
        assertLabel(light, "Desk lamp")
        assertValue(light, contains: "light.desk")
        assertValue(light, contains: "Off")
        attachScreenshot(of: app, named: "Bottom entity search")
        light.tap()
        assertLabel(app.staticTexts["detail-state-light.desk"], "Off")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.sliders["brightness-light.desk"].exists)
        press("turn_on-light.desk", in: app)
        assertLabel(app.staticTexts["detail-state-light.desk"], "On")
        XCTAssertEqual(server.entityState("light.desk"), "on")
        press("close-accessory", in: app)
        assertValue(field, contains: "DESK LAMP")
        assertValue(light, contains: "On")

        field.tap()
        field.buttons["Clear text"].tap()
        field.typeText("sensor.room_temperature")
        let sensor = app.buttons["search-entity-sensor.room_temperature"]
        assertLabel(sensor, "Room temperature")
        assertValue(sensor, contains: "21.5")
        sensor.tap()
        assertLabel(app.staticTexts["detail-state-sensor.room_temperature"], "21.5")
        XCTAssertFalse(app.descendants(matching: .any)["entity-actions-sensor.room_temperature"].firstMatch.exists)
        press("close-accessory", in: app)

        field.tap()
        field.buttons["Clear text"].tap()
        field.typeText("fan.tower")
        press("search-entity-fan.tower", in: app)
        assertLabel(app.staticTexts["detail-state-fan.tower"], "Off")
        press("service-fan.turn_on-fan.tower", in: app)
        assertLabel(app.staticTexts["detail-state-fan.tower"], "On")
        XCTAssertEqual(server.entityState("fan.tower"), "on")
        press("service-fan.turn_off-fan.tower", in: app)
        assertLabel(app.staticTexts["detail-state-fan.tower"], "Off")
        XCTAssertEqual(server.entityState("fan.tower"), "off")
        XCTAssertFalse(app.buttons["service-fan.oscillate-fan.tower"].exists)
        press("service-fan.set_percentage-fan.tower", in: app)
        let percentage = app.descendants(matching: .any)["service-parameter-percentage"].firstMatch
        XCTAssertTrue(percentage.waitForExistence(timeout: 4))
        percentage.tap()
        percentage.typeText("35")
        press("Run action", in: app)
        assertLabel(app.staticTexts["detail-state-fan.tower"], "On")
        XCTAssertEqual(server.entityState("fan.tower"), "on")
        press("close-accessory", in: app)
    }

    @MainActor
    func attachScreenshot(of app: XCUIApplication, named name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    func testManualRemoteSignInDuringSetupUsesEnteredHTTPSAddress() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        fillServerAddress(app, address: server.address)
        XCTAssertFalse(app.buttons["Use an access token"].exists)

        app.buttons["Remote access"].tap()
        let remote = app.textFields["remote-url"]
        remote.tap()
        let insecureAddress = "http://example.com"
        remote.typeText(insecureAddress)
        let remoteSignIn = app.buttons["remote-sign-in"]
        remoteSignIn.tap()
        let error = app.staticTexts["connection-error"].firstMatch
        assertLabel(error, "Use HTTPS")

        let secureAddress = server.address.replacingOccurrences(of: "http://", with: "https://")
        remote.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        remote.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: insecureAddress.count) + secureAddress)
        remoteSignIn.tap()
        XCTAssertTrue(error.waitForExistence(timeout: 8))
        XCTAssertFalse(server.signInRequests.isEmpty)
        XCTAssertTrue(server.signInRequests.allSatisfy { $0 == "TLS probe" })

        approveBrowserSignIn(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 8))
        app.buttons["Dashboard options"].tap()
        app.buttons["Connection settings"].tap()
        app.buttons["Remote access"].tap()
        XCTAssertEqual(remote.value as? String, secureAddress.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    }

    @MainActor
    func testRemoteAccessCanBeAddedAfterSetupAndClearedAfterRelaunch() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        signInToFixture(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 8))

        app.buttons["Dashboard options"].tap()
        app.buttons["Connection settings"].tap()
        app.buttons["Remote access"].tap()
        let remote = app.textFields["remote-url"]
        remote.tap()
        let remoteURL = "https://home.example.com"
        remote.typeText(remoteURL)
        let save = app.buttons["Save remote access"]
        let wifi = app.textFields["home-wifi-name"]
        wifi.tap()
        wifi.typeText("Home WiFi")
        save.tap()
        XCTAssertTrue(app.buttons["Dashboard options"].waitForExistence(timeout: 8))

        app.terminate()
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 8))
        app.buttons["Dashboard options"].tap()
        app.buttons["Connection settings"].tap()
        app.buttons["Remote access"].tap()
        XCTAssertEqual(app.textFields["server-url"].value as? String,
                       server.address.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        XCTAssertEqual(remote.value as? String, remoteURL)
        XCTAssertEqual(wifi.value as? String, "Home WiFi")
        remote.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        remote.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: remoteURL.count))
        save.tap()
        XCTAssertTrue(app.buttons["Dashboard options"].waitForExistence(timeout: 8))

        app.buttons["Dashboard options"].tap()
        app.buttons["Connection settings"].tap()
        app.buttons["Remote access"].tap()
        XCTAssertFalse(wifi.exists)
    }

    @MainActor
    func launchWithoutConnection(_ app: XCUIApplication) {
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let options = app.buttons["Dashboard options"]
        if options.exists {
            let disconnect = app.buttons["Disconnect…"]
            if !disconnect.exists {
                options.tap()
                app.buttons["Connection settings"].tap()
            }
            disconnect.tap()
            app.buttons["Disconnect"].tap()
        }
        XCTAssertTrue(app.buttons["Connect to Home Assistant"].waitForExistence(timeout: 4))
    }

    @MainActor
    func signInToFixture(_ app: XCUIApplication, server: FixtureServer) {
        fillServerAddress(app, address: server.address)
        approveBrowserSignIn(app, server: server)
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
    private func reveal(_ element: XCUIElement, in app: XCUIApplication,
                        file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<4 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.isHittable, "Not visible: \(element.debugDescription)", file: file, line: line)
    }

    @MainActor
    func press(_ id: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[id]
        reveal(button, in: app, file: file, line: line)
        button.tap()
    }

    @MainActor
    func editCurrentTab(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        press("Dashboard options", in: app, file: file, line: line)
        press("Edit this tab", in: app, file: file, line: line)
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
    func assertValue(_ element: XCUIElement, contains text: String,
                     file: StaticString = #filePath, line: UInt = #line) {
        let predicate = NSPredicate(format: "exists == true AND value CONTAINS %@", text)
        let done = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 6), .completed, element.debugDescription, file: file, line: line)
    }
}
