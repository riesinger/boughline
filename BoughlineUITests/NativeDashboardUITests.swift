import XCTest

extension BoughlineUITests {
    @MainActor
    func testHomeAssistantDashboardRendersNativelyAndSurvivesOfflineRelaunch() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        signInToFixture(app, server: server)

        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.tabBars.buttons["Workshop"].exists)
        XCTAssertFalse(app.tabBars.buttons["Details"].exists, "Subviews are not tabs")
        XCTAssertTrue(app.staticTexts["Living room"].exists)
        assertLabel(app.descendants(matching: .any)["badge-sensor.room_temperature"].firstMatch, "Room temperature")
        assertValue(app.buttons["accessory-light.desk"], contains: "Off")
        XCTAssertTrue(app.buttons["power-light.desk"].exists)
        // The view's background is a media source, resolved to a signed URL like the frontend does.
        waitForFixture { server.backgroundRequests.contains("/media/local/backdrop.jpg?authSig=signed") }
        attachScreenshot(of: app, named: "Native sections view")

        let spare = app.buttons["accessory-switch.unavailable"]
        XCTAssertFalse(spare.exists, "The card is hidden until the fan is on")
        press("power-switch.fan", in: app)
        XCTAssertTrue(spare.waitForExistence(timeout: 6))
        XCTAssertEqual(server.entityState("switch.fan"), "on")
        attachScreenshot(of: app, named: "Active tile over the view background")
        let row = app.buttons["row-switch.fan"]
        reveal(row, in: app)
        assertLabel(row, "Ceiling fan")
        app.switches["toggle-switch.fan"].firstMatch.tap()
        XCTAssertTrue(spare.waitForNonExistence(timeout: 6))
        XCTAssertEqual(server.entityState("switch.fan"), "off")

        press("accessory-light.desk", in: app)
        assertLabel(app.staticTexts["detail-state-light.desk"], "Off")
        press("close-accessory", in: app)

        let unsupported = app.descendants(matching: .any)["unsupported-card"].firstMatch
        reveal(unsupported, in: app)
        XCTAssertTrue(app.staticTexts["custom:fixture-card"].exists)
        press("Details", in: app)
        XCTAssertTrue(app.staticTexts["Subview details"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.navigationBars["Details"].exists)
        app.navigationBars.buttons.firstMatch.tap()

        app.tabBars.buttons["Workshop"].tap()
        XCTAssertTrue(app.buttons["glance-sensor.cycle_progress"].waitForExistence(timeout: 4))
        assertLabel(app.descendants(matching: .any)["reading-sensor.cycle_remaining"].firstMatch, "Remaining")
        // A CSS background string from older dashboards.
        waitForFixture { server.backgroundRequests.contains("/local/workshop.jpg") }
        attachScreenshot(of: app, named: "Native masonry view")

        // The last configuration is cached, so the dashboard appears while Home Assistant is unreachable.
        app.terminate()
        server.failRequests()
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Workshop"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.tabBars.buttons["Workshop"].isSelected)
        XCTAssertTrue(app.buttons["glance-sensor.cycle_progress"].exists)
        // Tiles show the last known states, not placeholders.
        assertLabel(app.buttons["glance-sensor.cycle_progress"], "25")
        XCTAssertTrue(app.buttons["glance-sensor.cycle_progress"].isEnabled)
        attachScreenshot(of: app, named: "Cached states while offline")
    }

    @MainActor
    func testPersistentNotificationsFollowHomeAssistant() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        signInToFixture(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 8))

        let bell = app.buttons["toolbar-notifications"]
        assertValue(bell, contains: "2")
        bell.tap()
        XCTAssertTrue(app.staticTexts["Login attempt failed"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["New devices discovered"].exists)
        attachScreenshot(of: app, named: "Notifications")

        // New notifications arrive while the sheet is open.
        server.addNotification("repairs", title: "Repairs needed", message: "Open [repairs](/config/repairs) to fix it.")
        XCTAssertTrue(app.staticTexts["Repairs needed"].waitForExistence(timeout: 6))

        press("dismiss-login_attempt", in: app)
        XCTAssertTrue(app.staticTexts["Login attempt failed"].waitForNonExistence(timeout: 6))
        XCTAssertFalse(server.notificationIDs.contains("login_attempt"))
        XCTAssertTrue(server.serviceCalls.contains { $0.hasPrefix("persistent_notification/dismiss  notification_id=login_attempt") },
                      "\(server.serviceCalls)")

        // Links to frontend pages open in the authenticated web view.
        app.links["repairs"].firstMatch.tap()
        let signedIn = app.webViews.staticTexts["Frontend signed in: /house/config/repairs?external_auth=1"]
        XCTAssertTrue(signedIn.waitForExistence(timeout: 10), "\(server.frontendRequests)")
        app.navigationBars.buttons.firstMatch.tap()

        bell.tap()
        press("dismiss-all-notifications", in: app)
        XCTAssertTrue(app.staticTexts["No notifications"].waitForExistence(timeout: 6))
        XCTAssertTrue(server.notificationIDs.isEmpty)
        attachScreenshot(of: app, named: "No notifications")
    }

    @MainActor
    func testHomeAssistantPagesOpenInAuthenticatedWebView() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        signInToFixture(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 8))

        func expectFrontend(_ path: String, file: StaticString = #filePath, line: UInt = #line) {
            let signedIn = app.webViews.staticTexts["Frontend signed in: \(path)"]
            XCTAssertTrue(signedIn.waitForExistence(timeout: 10), "\(server.frontendRequests)", file: file, line: line)
        }

        // Home Assistant's Settings live in the Profile sheet, next to the options menu.
        XCTAssertTrue(app.buttons["toolbar-notifications"].exists)
        attachScreenshot(of: app, named: "Toolbar with Notifications and Profile")
        press("toolbar-profile", in: app)
        XCTAssertTrue(app.staticTexts["Alex"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Connection settings"].exists)
        attachScreenshot(of: app, named: "Profile")
        press("profile-settings", in: app)
        expectFrontend("/house/config?external_auth=1")
        XCTAssertTrue(app.webViews.staticTexts["App settings screen: true"].exists)
        XCTAssertFalse(app.tabBars.firstMatch.isHittable, "Web pages use the full height")
        attachScreenshot(of: app, named: "Settings in the web frontend")
        app.webViews.buttons["Open app settings"].tap()
        XCTAssertTrue(app.textFields["server-url"].waitForExistence(timeout: 4))
        app.buttons["Cancel"].tap()
        app.navigationBars.buttons.firstMatch.tap()

        press("Dashboard options", in: app)
        press("Edit dashboard", in: app)
        expectFrontend("/house/lovelace/home?edit=1&external_auth=1")
        app.navigationBars.buttons.firstMatch.tap()

        let unsupported = app.descendants(matching: .any)["unsupported-card"].firstMatch
        reveal(unsupported, in: app)
        unsupported.buttons["Open in Home Assistant"].tap()
        expectFrontend("/house/lovelace/home?external_auth=1")
        app.navigationBars.buttons.firstMatch.tap()

        // Strategy-generated dashboards have no saved configuration and use the web frontend.
        press("Dashboard options", in: app)
        press("Garden", in: app)
        XCTAssertTrue(app.tabBars.buttons["Garden"].waitForExistence(timeout: 6))
        expectFrontend("/house/dashboard-garden?external_auth=1")
        XCTAssertEqual(server.dashboardRequests.last, "dashboard-garden")

        press("Dashboard options", in: app)
        press("Overview", in: app)
        XCTAssertTrue(app.tabBars.buttons["Workshop"].waitForExistence(timeout: 6))
    }

    @MainActor
    func testGermanDashboardKeepsHomeAssistantNamesAndLocalizesStates() throws {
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
        let address = app.textFields["server-url"]
        XCTAssertTrue(address.waitForExistence(timeout: 4))
        address.tap()
        address.typeText(server.address)
        approveBrowserSignIn(app, server: server)

        // View and card names come from Home Assistant and stay untranslated.
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.tabBars.buttons["Suchen"].exists)
        assertLabel(app.descendants(matching: .any)["badge-sensor.room_temperature"].firstMatch, "Room temperature")
        assertValue(app.descendants(matching: .any)["badge-sensor.room_temperature"].firstMatch, contains: "21,5")
        assertValue(app.buttons["accessory-light.desk"], contains: "Aus")
        XCTAssertTrue(app.buttons["Benachrichtigungen"].exists)
        press("Profil", in: app)
        XCTAssertTrue(app.buttons["Verbindungseinstellungen"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Einstellungen"].exists)
        XCTAssertTrue(app.buttons["Profileinstellungen"].exists)
        attachScreenshot(of: app, named: "German profile")
        app.buttons["Verbindungseinstellungen"].tap()
        app.buttons["Abbrechen"].tap()
        app.buttons["Schließen"].firstMatch.tap()
        press("Benachrichtigungen", in: app)
        XCTAssertTrue(app.buttons["Alle verwerfen"].waitForExistence(timeout: 4))
        attachScreenshot(of: app, named: "German notifications")
        app.buttons["Schließen"].firstMatch.tap()

        // State names come from Home Assistant's own translations, including integration-specific ones.
        app.tabBars.buttons["Workshop"].tap()
        let person = app.buttons["row-person.alex"]
        reveal(person, in: app)
        assertLabel(person, "Alex")
        assertValue(person, contains: "Zuhause")
        assertValue(app.buttons["row-sensor.washer_phase"], contains: "Spülgang")
        attachScreenshot(of: app, named: "German states from Home Assistant")
        app.tabBars.buttons["Home"].tap()
        XCTAssertEqual(server.translationRequests.filter { $0.hasPrefix("entity_component") }, ["entity_component:de"],
                       "Domain-wide state names load once per session")
        XCTAssertTrue(server.translationRequests.contains("entity:de:fixture_washer"))

        press("accessory-vacuum.rover", in: app)
        XCTAssertTrue(app.navigationBars["Rover"].waitForExistence(timeout: 4))
        let pause = app.buttons["pause-vacuum.rover"]
        let dock = app.buttons["return_to_base-vacuum.rover"]
        assertLabel(pause, "Pausieren")
        assertLabel(dock, "Zur Ladestation")
        press("clean-rooms-vacuum.rover", in: app)
        assertLabel(app.buttons["start-room-cleaning-vacuum.rover"], "Reinigung starten")

        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let lamp = app.buttons["accessory-light.desk"]
        XCTAssertTrue(lamp.waitForExistence(timeout: 8))
        XCTAssertGreaterThan(lamp.frame.width, app.frame.width * 0.6, "Tiles use the full width at accessibility sizes")
        attachScreenshot(of: app, named: "German dashboard at accessibility size")
        press("accessory-vacuum.rover", in: app)
        assertLabel(pause, "Pausieren")
        XCTAssertGreaterThan(pause.frame.width, app.frame.width * 0.65)
    }

    @MainActor
    func testDefaultDashboardAndPickerFollowHomeAssistantSidebar() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        server.setDashboard([
            "views": [["title": "Ground floor", "path": "ground", "cards": [["type": "tile", "entity": "person.alex"]]]],
        ], urlPath: "dashboard-main")
        // The user's default wins over the system default, like in the web frontend.
        server.setFrontendSettings(homePanel: true, panelOrder: ["map"], hiddenPanels: ["dashboard-garden"],
                                   userDefaultPanel: "dashboard-main", systemDefaultPanel: "home")
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        signInToFixture(app, server: server)

        XCTAssertTrue(app.tabBars.buttons["Ground floor"].waitForExistence(timeout: 8))
        assertValue(app.buttons["accessory-person.alex"], contains: "Home")
        XCTAssertFalse(server.dashboardRequests.contains("lovelace"), "Only the default dashboard loads at launch")

        press("Dashboard options", in: app)
        XCTAssertTrue(app.buttons["Main floor"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Overview"].exists)
        XCTAssertFalse(app.buttons["Garden"].exists, "Dashboards hidden from the sidebar aren't offered")
        XCTAssertFalse(app.buttons["Attic"].exists, "Dashboards not shown in the sidebar aren't offered")
        XCTAssertTrue(app.buttons["Map"].exists, "Panels enabled in the sidebar order are offered")
        XCTAssertFalse(app.buttons["Settings"].exists, "Settings is in Profile, not also in the menu")
        attachScreenshot(of: app, named: "Dashboards from the sidebar")
        app.buttons["Map"].tap()
        let map = app.webViews.staticTexts["Frontend signed in: /house/map?external_auth=1"]
        XCTAssertTrue(map.waitForExistence(timeout: 10), "\(server.frontendRequests)")
        app.navigationBars.buttons.firstMatch.tap()

        // Without a user default, the system's default applies: the Home dashboard is shown by the web frontend.
        server.setFrontendSettings(homePanel: true, systemDefaultPanel: "home")
        app.terminate()
        app.launch()
        let home = app.webViews.staticTexts["Frontend signed in: /house/home?external_auth=1"]
        XCTAssertTrue(home.waitForExistence(timeout: 12), "\(server.frontendRequests)")
    }

    @MainActor
    func testVisibilityConditionsAndNamesFollowHomeAssistant() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        signInToFixture(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["More"].waitForExistence(timeout: 8))
        app.tabBars.buttons["More"].tap()

        // Entity pictures load with the session's token: the profile button and a tile that shows them.
        waitForFixture { server.pictureRequests > 0 }
        XCTAssertTrue(app.buttons["accessory-person.alex"].exists)
        attachScreenshot(of: app, named: "Entity pictures")

        // Names composed from Home Assistant's registries: the device's area, then the entity's own name.
        assertLabel(app.buttons["accessory-light.desk"], "Living room Lamp")
        assertLabel(app.buttons["accessory-light.accent"], "Mood light")

        let sun = app.buttons["Sun is up"]
        reveal(sun, in: app)
        XCTAssertTrue(app.buttons["Weekdays"].exists, "Time conditions are evaluated on the device")
        XCTAssertTrue(app.buttons["At home"].exists, "The signed-in user's person is home")
        XCTAssertTrue(app.buttons["While heating"].exists, "State conditions can check an attribute")
        XCTAssertTrue(app.buttons["Disabled rule"].exists, "Disabled conditions are skipped")
        XCTAssertFalse(app.buttons["Template says no"].exists, "Home Assistant evaluated the template as false")
        XCTAssertFalse(app.buttons["Huge screens"].exists)
        XCTAssertFalse(app.buttons["Someone else"].exists)
        XCTAssertEqual(Set(server.conditionSubscriptions), ["sun", "template"],
                       "Only core conditions are sent to Home Assistant")
        attachScreenshot(of: app, named: "Visibility conditions")

        server.setEntityState("climate.thermostat", "heat", attributes: ["hvac_action": "idle"])
        XCTAssertTrue(app.buttons["While heating"].waitForNonExistence(timeout: 6))
        server.setEntityState("person.alex", "not_home")
        XCTAssertTrue(app.buttons["At home"].waitForNonExistence(timeout: 6))
    }

    @MainActor
    func testMoreInfoControlsForClimateSelectLightAndVacuum() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        signInToFixture(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["More"].waitForExistence(timeout: 8))
        app.tabBars.buttons["More"].tap()

        press("accessory-climate.thermostat", in: app)
        let target = app.descendants(matching: .any)["climate-target"].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 4))
        assertValue(target, contains: "21")
        assertLabel(app.staticTexts["climate-readings"], "Heating")
        attachScreenshot(of: app, named: "Climate more-info")
        press("climate-target-increase", in: app)
        press("climate-target-increase", in: app)
        waitForFixture { server.serviceCalls.contains("climate/set_temperature climate.thermostat temperature=22") }
        XCTAssertEqual(server.serviceCalls.last { $0.hasPrefix("climate/set_temperature") },
                       "climate/set_temperature climate.thermostat temperature=22")
        assertValue(target, contains: "22")
        press("climate-mode-cool", in: app)
        waitForFixture { server.serviceCalls.contains("climate/set_hvac_mode climate.thermostat hvac_mode=cool") }
        XCTAssertTrue(app.buttons["climate-mode-cool"].waitForExistence(timeout: 4))
        press("climate-preset", in: app)
        press("Eco", in: app)
        waitForFixture { server.serviceCalls.contains("climate/set_preset_mode climate.thermostat preset_mode=eco") }
        press("close-accessory", in: app)

        press("accessory-input_select.house_mode", in: app)
        XCTAssertTrue(app.buttons["option-Home"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["option-Home"].isSelected)
        attachScreenshot(of: app, named: "Select more-info")
        press("option-Night", in: app)
        waitForFixture { server.serviceCalls.contains("input_select/select_option input_select.house_mode option=Night") }
        XCTAssertTrue(app.buttons["option-Night"].waitForSelection(timeout: 6))
        press("close-accessory", in: app)

        press("accessory-light.accent", in: app)
        press("light-effect", in: app)
        press("Candle", in: app)
        waitForFixture { server.serviceCalls.contains("light/turn_on light.accent effect=Candle") }
        press("close-accessory", in: app)

        app.tabBars.buttons["Home"].tap()
        press("accessory-vacuum.rover", in: app)
        assertValue(app.descendants(matching: .any)["vacuum-battery"].firstMatch, contains: "76")
        attachScreenshot(of: app, named: "Vacuum more-info")
    }

    @MainActor
    func testVacuumMoreInfoShowsTheCurrentMap() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        signInToFixture(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 8))

        // The rover's maps are image entities on its device. The most recently updated floor shows.
        press("accessory-vacuum.rover", in: app)
        waitForFixture { server.mapRequests.contains("/api/image_proxy/image.rover_map?token=t1") }
        let map = app.descendants(matching: .any)["vacuum-map"].firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["vacuum-map-picker"].exists, "Robots with several maps offer a choice")
        XCTAssertFalse(server.mapRequests.contains { $0.contains("rover_upstairs") })

        // While the sheet is open, the map entity streams with the vacuum, so a new map replaces the old one.
        server.setEntityState("image.rover_map", "2026-12-23T10:00:00.000000+00:00",
                              attributes: ["entity_picture": "/api/image_proxy/image.rover_map?token=t2"])
        waitForFixture { server.mapRequests.contains("/api/image_proxy/image.rover_map?token=t2") }
        attachScreenshot(of: app, named: "Vacuum map")
        press("close-accessory", in: app)

        // A dashboard card pairs the basic vacuum with a map extractor camera that reports the robot's position.
        press("accessory-vacuum.basic", in: app)
        waitForFixture { server.mapRequests.contains("/api/camera_proxy/camera.basic_map?token=c1") }
        XCTAssertTrue(app.descendants(matching: .any)["vacuum-position"].firstMatch.waitForExistence(timeout: 4))
        attachScreenshot(of: app, named: "Vacuum map with robot position")
    }
}

extension BoughlineUITests {
    @MainActor
    func waitForFixture(_ predicate: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed, file: file, line: line)
    }
}

private extension XCUIElement {
    func waitForSelection(timeout: TimeInterval) -> Bool {
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: self)
        return XCTWaiter.wait(for: [selected], timeout: timeout) == .completed
    }
}
