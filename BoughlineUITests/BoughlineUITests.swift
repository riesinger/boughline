import XCTest

final class BoughlineUITests: XCTestCase {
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
        assertValue(app.buttons["accessory-light.desk"], contains: "Off")
        let refreshed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in server.oauth.refreshes == 1 }, object: nil)
        wait(for: [refreshed], timeout: 8)

        openConnectionSettings(app)
        app.buttons["Disconnect…"].tap()
        app.buttons["Disconnect"].tap()
        XCTAssertTrue(app.buttons["Connect to Home Assistant"].waitForExistence(timeout: 6))
        XCTAssertTrue(server.oauth.revoked)
    }

    @MainActor
    func approveBrowserSignIn(_ app: XCUIApplication, server: FixtureServer) {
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
    func testLightColorAndWhiteTemperatureReachHomeAssistant() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        signInToFixture(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 4))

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
    func testVacuumModesUseHomeAssistantOptions() throws {
        continueAfterFailure = false
        let server = try FixtureServer()
        let app = XCUIApplication()
        defer { app.terminate() }
        launchWithoutConnection(app)
        signInToFixture(app, server: server)
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 4))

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

        app.terminate()
        app.launch()
        press("accessory-vacuum.rover", in: app)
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
        XCTAssertFalse(linkedMode.exists)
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
        XCTAssertFalse(app.buttons["accessory-fan.tower"].exists)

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
        openConnectionSettings(app)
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

        openConnectionSettings(app)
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
        openConnectionSettings(app)
        app.buttons["Remote access"].tap()
        XCTAssertEqual(app.textFields["server-url"].value as? String,
                       server.address.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        XCTAssertEqual(remote.value as? String, remoteURL)
        XCTAssertEqual(wifi.value as? String, "Home WiFi")
        remote.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        remote.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: remoteURL.count))
        save.tap()
        XCTAssertTrue(app.buttons["Dashboard options"].waitForExistence(timeout: 8))

        openConnectionSettings(app)
        app.buttons["Remote access"].tap()
        XCTAssertFalse(wifi.exists)
    }

    @MainActor
    func launchWithoutConnection(_ app: XCUIApplication) {
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let connect = app.buttons["Connect to Home Assistant"]
        let options = app.buttons["toolbar-profile"]
        let settings = app.buttons["Connection settings"]
        let disconnect = app.buttons["Disconnect…"]
        // A previous fixture may be gone. The app then shows a cached dashboard, a loading error, or sign-in.
        let deadline = Date.now.addingTimeInterval(30)
        while Date.now < deadline, !connect.exists, !options.exists, !settings.exists, !disconnect.exists {
            _ = connect.waitForExistence(timeout: 1)
        }
        if !connect.exists {
            if !disconnect.exists {
                if options.exists { options.tap() }
                settings.firstMatch.tap()
            }
            disconnect.tap()
            app.buttons["Disconnect"].tap()
        }
        XCTAssertTrue(connect.waitForExistence(timeout: 4))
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
    func reveal(_ element: XCUIElement, in app: XCUIApplication,
                        file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<4 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.isHittable, "Not visible: \(element.debugDescription)", file: file, line: line)
    }

    /// Connection settings live in the Profile sheet.
    @MainActor
    func openConnectionSettings(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let profile = app.buttons["toolbar-profile"]
        XCTAssertTrue(profile.waitForExistence(timeout: 8), file: file, line: line)
        profile.tap()
        let settings = app.buttons["Connection settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 4), file: file, line: line)
        settings.tap()
    }

    @MainActor
    func press(_ id: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[id]
        reveal(button, in: app, file: file, line: line)
        button.tap()
    }

    @MainActor
    func assertLabel(_ element: XCUIElement, _ text: String, file: StaticString = #filePath, line: UInt = #line) {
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
