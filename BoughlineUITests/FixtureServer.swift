import CryptoKit
import Foundation
import Network
import UIKit

/// Loopback Home Assistant endpoint. The app uses its normal URLSession client.
final class FixtureServer: Sendable {

    private let queue = DispatchQueue(label: "BoughlineUITests.fixture")
    private let listener: NWListener
    private let basePath = "/house"
    // All reads and writes take place on queue.
    private let state = State()

    private final class State: @unchecked Sendable {
        var dashboards: [String: Any] = ["lovelace": FixtureServer.defaultDashboard]
        var dashboardRequests: [String] = []
        var frontendRequests: [String] = []
        var includesHomePanel = false
        var sidebar: [String: Any]?
        var userDefaultPanel: String?
        var systemDefaultPanel: String?
        var translationRequests: [String] = []
        var serviceCalls: [String] = []
        var pictureRequests = 0
        var backgroundRequests: [String] = []
        var mapRequests: [String] = []
        var conditionSubscriptions: [String] = []
        var notifications: [String: [String: Any]] = [
            "login_attempt": ["notification_id": "login_attempt", "title": "Login attempt failed",
                              "message": "Login attempt or request with invalid authentication from **192.0.2.4**. See [the logs](/config/logs).",
                              "created_at": "2026-12-22T08:15:30.123456+00:00"],
            "discovered": ["notification_id": "discovered", "title": NSNull(),
                           "message": "New devices discovered", "created_at": "2026-12-21T19:00:00+00:00"]
        ]
        var notificationSubscribers: [ObjectIdentifier: (connection: NWConnection, id: Int)] = [:]
        var online = true
        var entities: [String: [String: Any]] = [:]
        var authorization: (challenge: String, state: String)?
        var signInRequests: [String] = []
        var wrongCallbackState = false
        var accessToken: String?
        var refreshToken: String?
        var exchanges = 0
        var refreshes = 0
        var revoked = false
        var failNextRoomLookup = false
        var roomMapping = ["kitchen": ["segment-11", "segment-12"], "living_room": ["segment-7"], "removed": ["segment-8"]]
        var roomCleaningRequests: [[String]] = []
        var lightColorRequests: [[Int]] = []
        var holdLightColorReply = false
        var heldLightColorReply: (() -> Void)?
        var lightTemperatureRequests: [Int] = []
        var allLightsOffRequests = 0
        var failNextAllLightsOff = false
        var vacuumFanSpeedRequests: [String] = []
        var vacuumModeRequests: [String] = []
        var activity: [String: [[String: Any]]] = [:]
        var deniedActivity: Set<String> = []
        var stateSubscribers: [ObjectIdentifier: StateSubscription] = [:]
        var stateSnapshots = 0
        var restStateReads = 0
        var blockRestStateReads = false
        var traffic: StateTraffic?
        init() {
            add("light.desk", "Desk lamp", "off", ["supported_color_modes": ["brightness"]])
            add("light.accent", "Accent light", "off", ["supported_color_modes": ["rgb", "color_temp"],
                "min_color_temp_kelvin": 2200, "max_color_temp_kelvin": 5000, "effect_list": ["Rainbow", "Candle"]])
            add("switch.fan", "Desk fan", "off")
            add("switch.unavailable", "Unplugged fan", "unavailable")
            add("fan.tower", "Tower fan", "off", ["supported_features": 49])
            add("vacuum.rover", "Rover", "docked", ["supported_features": 8192 + 4 + 8 + 16 + 32 + 16384,
                "fan_speed": "quiet", "fan_speed_list": ["quiet", "turbo_plus", "deep_clean", "HyperJet!"],
                "battery_level": 76])
            add("vacuum.basic", "Basic vacuum", "docked", ["supported_features": 8192])
            // Roborock-style map on the rover's device, and a Xiaomi map extractor camera with the robot's position.
            add("image.rover_map", "Rover Ground floor", "2026-12-23T09:00:00.000000+00:00",
                ["entity_picture": "/api/image_proxy/image.rover_map?token=t1"])
            add("image.rover_upstairs", "Rover Upstairs", "2026-12-20T09:00:00.000000+00:00",
                ["entity_picture": "/api/image_proxy/image.rover_upstairs?token=u1"])
            add("camera.basic_map", "Basic map", "idle", [
                "entity_picture": "/api/camera_proxy/camera.basic_map?token=c1",
                "vacuum_position": ["x": 25500, "y": 25500, "a": 90],
                "calibration_points": [
                    ["vacuum": ["x": 25500, "y": 25500], "map": ["x": 200, "y": 200]],
                    ["vacuum": ["x": 26500, "y": 25500], "map": ["x": 300, "y": 200]],
                    ["vacuum": ["x": 25500, "y": 26500], "map": ["x": 200, "y": 100]],
                ],
            ])
            add("select.rover_mode", "Rover cleaning mode", "vacuum", ["options": ["vacuum", "mop", "vac_and_mop"]])
            add("cover.roller", "Roller shade", "closed", ["device_class": "shade", "supported_features": 15, "current_position": 0])
            add("cover.garage", "Garage door", "closed", ["device_class": "garage", "supported_features": 3])
            add("sensor.room_temperature", "Room temperature", "21.5", ["device_class": "temperature", "unit_of_measurement": "°C"])
            add("sensor.cycle_progress", "Cycle progress", "25", ["unit_of_measurement": "%"])
            add("sensor.cycle_eta", "Cycle ETA", "unavailable", ["device_class": "timestamp"])
            add("sensor.cycle_started", "Cycle started", "unavailable", ["device_class": "timestamp"])
            add("sensor.cycle_remaining", "Cycle remaining", "30", ["device_class": "duration", "unit_of_measurement": "min"])
            add("person.alex", "Alex", "home", ["user_id": "test-user", "entity_picture": "/api/image/serve/alex/512x512"])
            add("climate.thermostat", "Thermostat", "heat", [
                "hvac_modes": ["off", "heat", "cool", "heat_cool"], "temperature": 21, "current_temperature": 20.5,
                "current_humidity": 45, "min_temp": 7, "max_temp": 30, "target_temp_step": 0.5, "hvac_action": "heating",
                "preset_mode": "home", "preset_modes": ["home", "eco", "away"], "supported_features": 1 + 16 + 128 + 256,
            ])
            add("input_select.house_mode", "House mode", "Home", ["options": ["Home", "Away", "Night"]])
            add("sensor.washer_phase", "Washer phase", "rinse", ["device_class": "enum"])
        }

        private func add(_ id: String, _ name: String, _ value: String, _ extra: [String: Any] = [:]) {
            var attributes = extra
            attributes["friendly_name"] = name
            entities[id] = ["entity_id": id, "state": value, "attributes": attributes]
        }
    }

    private struct StateSubscription {
        let connection: NWConnection
        let id: Int
        let ids: Set<String>
        let domains: Set<String>

        func contains(_ entity: String) -> Bool {
            ids.contains(entity) || domains.contains(String(entity.prefix(while: { $0 != "." })))
        }
    }

    struct StateTraffic {
        var frames = 0
        var bytes = 0
        var unfilteredBytes = 0
    }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let started = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed: started.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: self.queue)
            self.receive(on: connection, buffer: Data())
        }
        listener.start(queue: queue)
        guard started.wait(timeout: .now() + 4) == .success, listener.port != nil else {
            listener.cancel()
            throw URLError(.cannotConnectToHost)
        }
    }

    deinit { listener.cancel() }

    var address: String { "http://127.0.0.1:\(listener.port!.rawValue)\(basePath)/" }

    /// A sections view, a masonry view, and a subview that cover the native card types.
    nonisolated(unsafe) static let defaultDashboard: [String: Any] = [
        "views": [
            [
                "title": "Home", "path": "home", "type": "sections",
                "background": ["image": ["media_content_id": "media-source://media_source/local/backdrop.jpg"], "opacity": 90],
                "badges": [["type": "entity", "entity": "sensor.room_temperature", "show_name": true]],
                "sections": [
                    ["type": "grid", "cards": [
                        ["type": "heading", "heading": "Living room"],
                        ["type": "tile", "entity": "light.desk"],
                        ["type": "tile", "entity": "light.accent"],
                        ["type": "tile", "entity": "switch.fan"],
                        ["type": "tile", "entity": "cover.roller"],
                        ["type": "tile", "entity": "vacuum.rover"],
                        ["type": "tile", "entity": "vacuum.basic"],
                        ["type": "tile", "entity": "switch.unavailable", "name": "Spare fan",
                         "visibility": [["condition": "state", "entity": "switch.fan", "state": "on"]]],
                    ]],
                    ["type": "grid", "cards": [
                        ["type": "heading", "heading": "Climate"],
                        ["type": "entities", "title": "Readings", "entities": [
                            "sensor.room_temperature", ["entity": "switch.fan", "name": "Ceiling fan"],
                        ]],
                        ["type": "custom:fixture-card"],
                        ["type": "button", "name": "Details", "icon": "mdi:information",
                         "tap_action": ["action": "navigate", "navigation_path": "/lovelace/details"]],
                    ]],
                ],
            ],
            [
                "title": "Workshop", "path": "workshop", "icon": "mdi:tools",
                "background": "center / cover no-repeat url('/local/workshop.jpg') fixed",
                "cards": [
                    ["type": "glance", "title": "Status", "entities": ["sensor.cycle_progress", "cover.garage"]],
                    ["type": "entity", "entity": "sensor.cycle_remaining", "name": "Remaining"],
                    ["type": "entities", "title": "Household", "entities": ["person.alex", "sensor.washer_phase"]],
                ],
            ],
            [
                "title": "More", "path": "more", "icon": "mdi:dots-grid", "type": "sections",
                "sections": [
                    ["type": "grid", "cards": [
                        ["type": "tile", "entity": "climate.thermostat"],
                        ["type": "tile", "entity": "input_select.house_mode"],
                        ["type": "tile", "entity": "light.desk", "name": [["type": "area"], ["type": "entity"]]],
                        ["type": "tile", "entity": "light.accent", "name": ["type": "text", "text": "Mood light"]],
                        ["type": "tile", "entity": "person.alex", "show_entity_picture": true],
                    ]],
                    ["type": "grid", "cards": [
                        ["type": "heading", "heading": "Conditions"],
                        ["type": "button", "name": "Weekdays", "visibility": [
                            ["condition": "time", "weekdays": ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]]]],
                        ["type": "button", "name": "Sun is up", "visibility": [["condition": "sun", "after": "sunrise"]]],
                        ["type": "button", "name": "Template says no",
                         "visibility": [["condition": "template", "value_template": "{{ false }}"]]],
                        ["type": "button", "name": "At home", "visibility": [["condition": "location", "locations": ["home"]]]],
                        ["type": "button", "name": "Huge screens", "visibility": [
                            ["condition": "screen", "media_query": "(min-width: 2000px)"]]],
                        ["type": "button", "name": "Someone else", "visibility": [["condition": "user", "users": ["other-user"]]]],
                        ["type": "button", "name": "While heating", "visibility": [
                            ["condition": "state", "entity": "climate.thermostat", "attribute": "hvac_action", "state": "heating"]]],
                        ["type": "button", "name": "Disabled rule", "visibility": [
                            ["condition": "or", "conditions": [["condition": "user", "users": ["other-user"], "enabled": false],
                                                               ["condition": "numeric_state", "entity": "sensor.room_temperature",
                                                                "above": 20]]]]],
                    ]],
                    ["type": "grid", "cards": [
                        ["type": "custom:xiaomi-vacuum-map-card", "entity": "vacuum.basic",
                         "map_source": ["camera": "camera.basic_map"]],
                    ]],
                ],
            ],
            [
                "title": "Details", "path": "details", "subview": true,
                "cards": [["type": "markdown", "content": "Subview **details**"]],
            ],
        ],
    ]

    func setDashboard(_ config: [String: Any]?, urlPath: String = "lovelace") {
        queue.sync { state.dashboards[urlPath] = config }
    }

    var dashboardRequests: [String] { queue.sync { state.dashboardRequests } }
    var translationRequests: [String] { queue.sync { state.translationRequests } }
    var serviceCalls: [String] { queue.sync { state.serviceCalls } }
    var pictureRequests: Int { queue.sync { state.pictureRequests } }
    var backgroundRequests: [String] { queue.sync { state.backgroundRequests } }
    var mapRequests: [String] { queue.sync { state.mapRequests } }

    /// A floor plan with three rooms, 400 × 300 pixels.
    static let vacuumMap: Data = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300),
                                                         format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).pngData { context in
        UIColor(white: 0.12, alpha: 1).setFill()
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        for (rect, color) in [(CGRect(x: 30, y: 30, width: 160, height: 120), UIColor.systemTeal),
                              (CGRect(x: 200, y: 30, width: 170, height: 240), UIColor.systemOrange),
                              (CGRect(x: 30, y: 160, width: 160, height: 110), UIColor.systemPurple)] {
            color.withAlphaComponent(0.7).setFill()
            context.fill(rect)
        }
    }

    /// A dusk scene with a lit house, so screenshots show how glass and text read over a photo.
    static let backdrop: Data = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 1800)).jpegData(withCompressionQuality: 0.9) { context in
        let cg = context.cgContext
        let sky = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                             colors: [UIColor(red: 0.16, green: 0.22, blue: 0.42, alpha: 1).cgColor,
                                      UIColor(red: 0.85, green: 0.55, blue: 0.45, alpha: 1).cgColor] as CFArray,
                             locations: [0, 1])!
        cg.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: 1100), options: [])
        UIColor(red: 0.15, green: 0.25, blue: 0.15, alpha: 1).setFill()
        cg.fill(CGRect(x: 0, y: 1100, width: 1200, height: 700))
        UIColor(red: 0.55, green: 0.5, blue: 0.45, alpha: 1).setFill()
        cg.fill(CGRect(x: 150, y: 700, width: 900, height: 500))
        UIColor(red: 0.25, green: 0.22, blue: 0.2, alpha: 1).setFill()
        cg.fill(CGRect(x: 100, y: 640, width: 1000, height: 70))
        UIColor(red: 1, green: 0.8, blue: 0.45, alpha: 1).setFill()
        for x in stride(from: 220, to: 1000, by: 200) { cg.fill(CGRect(x: x, y: 800, width: 120, height: 220)) }
    }

    /// A small green portrait, served only with a valid access token.
    static let profilePicture: Data = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).pngData { context in
        UIColor.systemGreen.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        UIColor.white.setFill()
        context.cgContext.fillEllipse(in: CGRect(x: 20, y: 10, width: 24, height: 24))
        context.cgContext.fillEllipse(in: CGRect(x: 10, y: 38, width: 44, height: 40))
    }
    var conditionSubscriptions: [String] { queue.sync { state.conditionSubscriptions } }

    /// Frontend settings as stored by Home Assistant: the sidebar customization and default dashboards.
    func setFrontendSettings(homePanel: Bool = false, panelOrder: [String]? = nil, hiddenPanels: [String]? = nil,
                             userDefaultPanel: String? = nil, systemDefaultPanel: String? = nil) {
        queue.sync {
            state.includesHomePanel = homePanel
            var sidebar: [String: Any] = [:]
            if let panelOrder { sidebar["panelOrder"] = panelOrder }
            if let hiddenPanels { sidebar["hiddenPanels"] = hiddenPanels }
            state.sidebar = sidebar.isEmpty ? nil : sidebar
            state.userDefaultPanel = userDefaultPanel
            state.systemDefaultPanel = systemDefaultPanel
        }
    }
    var frontendRequests: [String] { queue.sync { state.frontendRequests } }

    func failRequests() {
        queue.sync {
            state.online = false
            disconnectStateClients()
        }
    }

    func mismatchNextCallback() { queue.sync { state.wrongCallbackState = true } }
    func expireAccessToken() { queue.sync { state.accessToken = nil } }
    var oauth: (exchanges: Int, refreshes: Int, revoked: Bool) {
        queue.sync { (state.exchanges, state.refreshes, state.revoked) }
    }

    var signInRequests: [String] { queue.sync { state.signInRequests } }

    var stateUpdates: (connections: Int, snapshots: Int, restReads: Int) {
        queue.sync { (state.stateSubscribers.count, state.stateSnapshots, state.restStateReads) }
    }

    func setRestStateReadsBlocked(_ blocked: Bool) { queue.sync { state.blockRestStateReads = blocked } }

    var subscribedDomains: Set<String> { queue.sync { Set(state.stateSubscribers.values.flatMap(\.domains)) } }

    var subscribedEntityIDs: Set<String> { queue.sync { Set(state.stateSubscribers.values.flatMap(\.ids)) } }

    func startMeasuringStateTraffic() { queue.sync { state.traffic = StateTraffic() } }

    var stateTraffic: StateTraffic? { queue.sync { state.traffic } }

    func dropStateConnections() { queue.sync { disconnectStateClients() } }

    var notificationIDs: Set<String> { queue.sync { Set(state.notifications.keys) } }

    func addNotification(_ id: String, title: String?, message: String) {
        queue.sync {
            let notification: [String: Any] = ["notification_id": id, "title": title ?? NSNull(), "message": message,
                                               "created_at": Date.now.ISO8601Format()]
            state.notifications[id] = notification
            pushNotifications("added", [id: notification])
        }
    }

    private func removeNotifications(_ ids: [String]) {
        var removed: [String: Any] = [:]
        for id in ids { removed[id] = state.notifications.removeValue(forKey: id) }
        if !removed.isEmpty { pushNotifications("removed", removed) }
    }

    private func pushNotifications(_ type: String, _ notifications: [String: Any]) {
        for subscriber in state.notificationSubscribers.values {
            let connection = subscriber.connection
            let frame = socketFrame(["id": subscriber.id, "type": "event",
                                     "event": ["type": type, "notifications": notifications]])
            connection.send(content: frame, completion: .contentProcessed { [weak self] error in
                if error != nil { self?.closeSocket(connection) }
            })
        }
    }

    private func disconnectStateClients() {
        for subscriber in state.stateSubscribers.values { subscriber.connection.cancel() }
        state.stateSubscribers.removeAll()
        state.notificationSubscribers.removeAll()
    }

    func failNextRoomLookup() { queue.sync { state.failNextRoomLookup = true } }
    func setVacuumRoomMapping(_ mapping: [String: [String]]) { queue.sync { state.roomMapping = mapping } }
    var roomCleaningRequests: [[String]] { queue.sync { state.roomCleaningRequests } }
    var lightColorRequests: [[Int]] { queue.sync { state.lightColorRequests } }
    func holdNextLightColorReply() { queue.sync { state.holdLightColorReply = true } }
    func releaseLightColorReply() {
        queue.sync {
            let reply = state.heldLightColorReply
            state.heldLightColorReply = nil
            reply?()
        }
    }
    var lightTemperatureRequests: [Int] { queue.sync { state.lightTemperatureRequests } }
    var allLightsOffRequests: Int { queue.sync { state.allLightsOffRequests } }
    func failNextAllLightsOff() { queue.sync { state.failNextAllLightsOff = true } }
    var vacuumFanSpeedRequests: [String] { queue.sync { state.vacuumFanSpeedRequests } }
    var vacuumModeRequests: [String] { queue.sync { state.vacuumModeRequests } }

    func setActivity(_ records: [[String: Any]], for id: String) {
        queue.sync { state.activity[id] = records }
    }

    func denyActivity(for id: String, _ shouldDeny: Bool) {
        queue.sync {
            if shouldDeny { state.deniedActivity.insert(id) }
            else { state.deniedActivity.remove(id) }
        }
    }

    func addPerson(_ name: String, userID: String) {
        queue.sync {
            state.entities["person.test"] = ["entity_id": "person.test", "state": "home",
                                             "attributes": ["friendly_name": name, "user_id": userID]]
        }
    }

    func setEntityState(_ id: String, _ value: String, attributes: [String: Any] = [:]) {
        queue.sync {
            guard var entity = state.entities[id], var merged = entity["attributes"] as? [String: Any] else { return }
            merged.merge(attributes, uniquingKeysWith: { _, latest in latest })
            entity["state"] = value
            entity["attributes"] = merged
            updateEntity(id, state: entity)
        }
    }

    func setExternalEntity(id: String, name: String?) {
        queue.sync {
            let entity: [String: Any]? = name.map { ["entity_id": id, "state": "on", "attributes": ["friendly_name": $0]] }
            updateEntity(id, state: entity)
        }
    }

    private func updateEntity(_ id: String, state newState: [String: Any]?) {
        let previous = state.entities[id]
        state.entities[id] = newState
        guard !state.stateSubscribers.isEmpty else { return }
        let event: [String: Any]
        if let previous, let newState {
            let oldAttributes = previous["attributes"] as? [String: Any] ?? [:]
            let newAttributes = newState["attributes"] as? [String: Any] ?? [:]
            let added = newAttributes.filter { key, value in (oldAttributes[key] as? NSObject)?.isEqual(value) != true }
            let removed = oldAttributes.keys.filter { newAttributes[$0] == nil }
            var additions: [String: Any] = [:]
            if previous["state"] as? String != newState["state"] as? String {
                additions["s"] = newState["state"]
                additions["lc"] = Date.now.timeIntervalSince1970
            }
            if !added.isEmpty { additions["a"] = added }
            var change: [String: Any] = [:]
            if !additions.isEmpty { change["+"] = additions }
            if !removed.isEmpty { change["-"] = ["a": removed] }
            guard !change.isEmpty else { return }
            event = ["c": [id: change]]
        } else if let newState {
            event = ["a": [id: compactState(newState)]]
        } else {
            event = ["r": [id]]
        }
        if state.traffic != nil {
            let data: [String: Any] = ["entity_id": id, "old_state": previous.map { $0 as Any } ?? NSNull(),
                                       "new_state": newState.map { $0 as Any } ?? NSNull()]
            state.traffic?.unfilteredBytes += socketFrame(["type": "event", "id": 1,
                "event": ["event_type": "state_changed", "data": data]]).count
        }
        for subscriber in state.stateSubscribers.values where subscriber.contains(id) {
            let connection = subscriber.connection
            let frame = socketFrame(["type": "event", "id": subscriber.id, "event": event])
            state.traffic?.frames += 1
            state.traffic?.bytes += frame.count
            connection.send(content: frame, completion: .contentProcessed { [weak self] error in
                if error != nil { self?.closeSocket(connection) }
            })
        }
    }

    private func compactState(_ entity: [String: Any]) -> [String: Any] {
        ["s": entity["state"]!, "a": entity["attributes"]!, "lc": Date.now.timeIntervalSince1970, "c": "fixture"]
    }

    func entityState(_ id: String) -> String? { queue.sync { state.entities[id]?["state"] as? String } }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self, error == nil else { connection.cancel(); return }
            let buffer = buffer + (data ?? Data())
            // Safari may probe HTTPS before falling back to this HTTP-only fixture.
            if buffer.first == 0x16 {
                self.state.signInRequests.append("TLS probe")
                connection.cancel()
                return
            }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)),
               let header = String(data: buffer[..<end.lowerBound], encoding: .utf8) {
                let lines = header.components(separatedBy: "\r\n")
                let length = lines.lazy.first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
                if buffer.count >= end.upperBound + length {
                    self.respond(to: connection, headers: lines, body: buffer.suffix(from: end.upperBound))
                    return
                }
            }
            if done || buffer.count > 16_384 { connection.cancel() }
            else { self.receive(on: connection, buffer: buffer) }
        }
    }

    private func respond(to connection: NWConnection, headers: [String], body: Data) {
        let request = headers.first?.split(separator: " ") ?? []
        if request.count >= 2, request[0] == "GET", request[1] == "\(basePath)/api/websocket" {
            upgradeSocket(headers: headers, on: connection)
            return
        }
        if request.count >= 2, let target = URLComponents(string: String(request[1])),
           let reply = oauthResponse(method: request[0], target: target, body: body) {
            send(reply.status, body: reply.body, headers: reply.headers, to: connection)
            return
        }
        let isBackground = request.count >= 2 && request[0] == "GET"
            && (request[1] == "\(basePath)/local/workshop.jpg" || request[1].hasPrefix("\(basePath)/media/local/backdrop.jpg?authSig="))
        if request.count >= 2, request[0] == "GET", !isBackground, let target = URLComponents(string: String(request[1])),
           target.path.hasPrefix("\(basePath)/"), !target.path.hasPrefix("\(basePath)/api/") {
            state.frontendRequests.append(String(request[1]))
            send("200 OK", body: Data(frontendPage.utf8), headers: "Content-Type: text/html; charset=utf-8\r\n", to: connection)
            return
        }
        let authorized = headers.contains { line in
            guard let colon = line.firstIndex(of: ":") else { return false }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            return line[..<colon].lowercased() == "authorization"
                && state.accessToken.map { value == "Bearer \($0)" } == true
        }
        let status: String
        var reply: [[String: Any]] = []
        var holdReply = false
        if !authorized {
            status = "401 Unauthorized"
        } else if !state.online {
            status = "503 Service Unavailable"
        } else if request.count >= 2, request[0] == "GET",
                  ["/api/image_proxy/image.rover_map?token=", "/api/image_proxy/image.rover_upstairs?token=",
                   "/api/camera_proxy/camera.basic_map?token="].contains(where: { request[1].hasPrefix(basePath + $0) }) {
            state.mapRequests.append(String(request[1].dropFirst(basePath.count)))
            send("200 OK", body: Self.vacuumMap, headers: "Content-Type: image/png\r\n", to: connection)
            return
        } else if isBackground {
            state.backgroundRequests.append(String(request[1].dropFirst(basePath.count)))
            send("200 OK", body: Self.backdrop, headers: "Content-Type: image/jpeg\r\n", to: connection)
            return
        } else if request.count >= 2, request[0] == "GET", request[1] == "\(basePath)/api/image/serve/alex/512x512" {
            state.pictureRequests += 1
            send("200 OK", body: Self.profilePicture, headers: "Content-Type: image/png\r\n", to: connection)
            return
        } else if request.count >= 2, request[0] == "GET", request[1] == "\(basePath)/api/" {
            let reply = Reply.json(["message": "API running."])
            send(reply.status, body: reply.body, to: connection)
            return
        } else if request.count >= 2, request[0] == "GET", request[1] == "\(basePath)/api/states" {
            state.restStateReads += 1
            status = state.blockRestStateReads ? "503 Service Unavailable" : "200 OK"
            if !state.blockRestStateReads { reply = Array(state.entities.values) }
        } else if request.count >= 2, request[0] == "GET", request[1] == "\(basePath)/api/services" {
            status = "200 OK"
            func service(requiring feature: Int, domain: String = "fan", fields: [String: Any] = [:]) -> [String: Any] {
                let entity: [String: Any] = ["domain": [domain], "supported_features": [feature]]
                return ["fields": fields, "target": ["entity": [entity]]]
            }
            let percentage: [String: Any] = ["required": true, "selector": ["number": ["min": 0, "max": 100]]]
            reply = [["domain": "fan", "services": [
                "turn_on": service(requiring: 32), "turn_off": service(requiring: 16),
                "oscillate": service(requiring: 2), "set_percentage": service(requiring: 1, fields: ["percentage": percentage])
            ]]]
            reply.append(["domain": "vacuum", "services": [
                "pause": service(requiring: 4, domain: "vacuum"), "stop": service(requiring: 8, domain: "vacuum"),
                "return_to_base": service(requiring: 16, domain: "vacuum"),
                "locate": ["fields": [:], "target": ["entity": ["domain": ["vacuum"]]]]
            ]])
        } else if request.count >= 2, request[0] == "POST", request[1].hasPrefix("\(basePath)/api/services/"),
                  let data = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            let action = String(request[1].dropFirst(basePath.count + "/api/services/".count))
            let arguments = data.filter { $0.key != "entity_id" }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            state.serviceCalls.append("\(action) \(data["entity_id"] as? String ?? "") \(arguments.joined(separator: ","))")
            if action == "light/turn_off", data["entity_id"] as? String == "all" {
                if state.failNextAllLightsOff {
                    state.failNextAllLightsOff = false
                    status = "503 Service Unavailable"
                } else {
                    status = "200 OK"
                    state.allLightsOffRequests += 1
                    for id in state.entities.keys.filter({ $0.hasPrefix("light.") }) where state.entities[id]?["state"] as? String == "on" {
                        if var entity = state.entities[id] {
                            entity["state"] = "off"
                            updateEntity(id, state: entity)
                            reply.append(entity)
                        }
                    }
                }
            } else if action == "persistent_notification/dismiss", let id = data["notification_id"] as? String {
                status = "200 OK"
                removeNotifications([id])
            } else if action == "persistent_notification/dismiss_all" {
                status = "200 OK"
                removeNotifications(Array(state.notifications.keys))
            } else if let entity = perform(action, data: data) {
                status = "200 OK"
                reply = [entity]
                if data["entity_id"] as? String == "light.accent", data["rgb_color"] != nil, state.holdLightColorReply {
                    state.holdLightColorReply = false
                    holdReply = true
                }
            } else {
                status = "404 Not Found"
            }
        } else {
            status = "404 Not Found"
        }
        let payload = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data()
        if holdReply {
            state.heldLightColorReply = { [weak self] in self?.send(status, body: payload, to: connection) }
        } else {
            send(status, body: payload, to: connection)
        }
    }

    /// Stands in for the Home Assistant frontend. It requests a token over the external authentication bridge.
    private var frontendPage: String {
        """
        <!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Fixture frontend</title>
        <h1 id="status">Waiting for a token</h1>
        <p id="bus"></p>
        <button onclick="window.webkit.messageHandlers.externalBus.postMessage({id: 2, type: 'config_screen/show'})">Open app settings</button>
        <script>
        const show = (id, text) => { document.getElementById(id).textContent = text; };
        window.externalAuthSetToken = async (ok, data) => {
          if (!ok) { show('status', 'Token refused'); return; }
          const reply = await fetch('\(basePath)/api/', {headers: {Authorization: 'Bearer ' + data.access_token}});
          show('status', reply.ok ? 'Frontend signed in: ' + location.pathname + location.search : 'Token rejected');
        };
        window.externalBus = (message) => {
          if (message.type === 'result' && message.success) show('bus', 'App settings screen: ' + message.result.hasSettingsScreen);
        };
        if (location.search.includes('external_auth=1') && window.webkit) {
          window.webkit.messageHandlers.externalBus.postMessage({id: 1, type: 'config/get'});
          window.webkit.messageHandlers.getExternalAuth.postMessage({callback: 'externalAuthSetToken'});
        }
        </script>
        """
    }

    private struct Reply {
        let status: String
        var body = Data()
        var headers = "Content-Type: application/json\r\n"

        static func json(_ data: [String: Any], status: String = "200 OK") -> Self {
            Reply(status: status, body: try! JSONSerialization.data(withJSONObject: data))
        }
    }

    private func send(_ status: String, body: Data, headers: String = "Content-Type: application/json\r\n", to connection: NWConnection) {
        let header = "HTTP/1.1 \(status)\r\n\(headers)Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }

    private enum SocketPhase: Sendable { case auth, entityRegistry, areaRegistry, translations, stateStream, finished }

    private func upgradeSocket(headers: [String], on connection: NWConnection) {
        guard state.online else {
            send("503 Service Unavailable", body: Data(), to: connection)
            return
        }
        func header(_ name: String) -> String? {
            headers.first { $0.lowercased().hasPrefix("\(name):") }
                .map { $0.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces) }
        }
        guard header("upgrade")?.lowercased() == "websocket", let key = header("sec-websocket-key") else {
            send("400 Bad Request", body: Data(), to: connection)
            return
        }
        // RFC 6455 specifies SHA-1 for the handshake challenge.
        let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)))
            .base64EncodedString()
        let upgrade = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
        sendSocket(["type": "auth_required", "ha_version": "2026.12.0"], on: connection,
                   next: .auth, prefix: Data(upgrade.utf8))
    }

    private func closeSocket(_ connection: NWConnection) {
        state.stateSubscribers.removeValue(forKey: ObjectIdentifier(connection))
        state.notificationSubscribers.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }

    private func receiveSocket(on connection: NWConnection, phase: SocketPhase, buffer: Data) {
        if buffer.count >= 2 {
            let opcode = buffer[0]
            if opcode == 0x88 { closeSocket(connection); return }
            guard (opcode == 0x81 || opcode == 0x89), buffer[1] & 0x80 != 0, buffer[1] & 0x7F != 127 else {
                closeSocket(connection)
                return
            }
            let shortLength = Int(buffer[1] & 0x7F)
            let headerSize = shortLength == 126 ? 4 : 2
            if buffer.count >= headerSize {
                let length = shortLength == 126 ? Int(buffer[2]) * 256 + Int(buffer[3]) : shortLength
                let start = headerSize + 4
                guard length <= 16_384 else { closeSocket(connection); return }
                if buffer.count >= start + length {
                    let payload = Data(buffer[start..<(start + length)].enumerated().map {
                        $0.element ^ buffer[headerSize + $0.offset % 4]
                    })
                    let remainder = Data(buffer.dropFirst(start + length))
                    if opcode == 0x89 {
                        guard length < 126 else { closeSocket(connection); return }
                        connection.send(content: Data([0x8a, UInt8(length)]) + payload,
                                        completion: .contentProcessed { [weak self] error in
                            guard let self else { connection.cancel(); return }
                            guard error == nil else { self.closeSocket(connection); return }
                            self.receiveSocket(on: connection, phase: phase, buffer: remainder)
                        })
                        return
                    }
                    guard let message = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
                        closeSocket(connection)
                        return
                    }
                    respondToSocket(message, on: connection, phase: phase, remainder: remainder)
                    return
                }
            }
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self else { connection.cancel(); return }
            guard let data, !data.isEmpty, error == nil, !done else { self.closeSocket(connection); return }
            self.receiveSocket(on: connection, phase: phase, buffer: buffer + data)
        }
    }

    private func respondToSocket(_ request: [String: Any], on connection: NWConnection, phase: SocketPhase, remainder: Data) {
        let type = request["type"] as? String
        if phase != .auth, let id = request["id"] as? Int {
            let registry: Any? = switch type {
            case "config/device_registry/list":
                [["id": "dev_desk", "name": "Desk", "name_by_user": NSNull(), "area_id": "living_room", "via_device_id": NSNull()]]
            case "config/floor_registry/list": [["floor_id": "ground", "name": "Ground floor"]]
            case "config/area_registry/list" where phase != .areaRegistry:
                [["area_id": "kitchen", "name": "Kitchen", "floor_id": "ground"],
                 ["area_id": "living_room", "name": "Living room", "floor_id": "ground"]]
            default: nil
            }
            if let registry {
                sendSocket(["id": id, "type": "result", "success": true, "result": registry],
                           on: connection, next: phase, remainder: remainder)
                return
            }
        }
        if phase == .stateStream || phase == .entityRegistry, type == "persistent_notification/subscribe",
           let id = request["id"] as? Int {
            state.notificationSubscribers[ObjectIdentifier(connection)] = (connection, id)
            let ack = socketFrame(["id": id, "type": "result", "success": true, "result": NSNull()])
            sendSocket(["id": id, "type": "event", "event": ["type": "current", "notifications": state.notifications]],
                       on: connection, next: phase, remainder: remainder, prefix: ack)
            return
        }
        if phase == .stateStream || phase == .entityRegistry, type == "subscribe_condition",
           let id = request["id"] as? Int, let condition = request["condition"] as? [String: Any] {
            let kind = condition["condition"] as? String ?? ""
            state.conditionSubscriptions.append(kind)
            let result: Bool? = switch kind {
            case "sun": true
            case "template": false
            default: nil
            }
            let ack = socketFrame(["id": id, "type": "result", "success": result != nil, "result": NSNull()]
                .merging(result == nil ? ["error": ["code": "invalid_format", "message": "Unsupported"]] : [:]) { $1 })
            if let result {
                sendSocket(["id": id, "type": "event", "event": ["result": result]], on: connection, next: phase,
                           remainder: remainder, prefix: ack)
            } else {
                connection.send(content: ack, completion: .contentProcessed { [weak self] _ in
                    self?.receiveSocket(on: connection, phase: phase, buffer: remainder)
                })
            }
            return
        }
        switch phase {
        case .auth where type == "auth":
            let token = request["access_token"] as? String
            let valid = token != nil && token == state.accessToken
            sendSocket(["type": valid ? "auth_ok" : "auth_invalid", "ha_version": "2026.12.0"], on: connection,
                       next: valid ? .entityRegistry : nil, remainder: remainder)
        case .entityRegistry where type == "subscribe_entities":
            guard let id = request["id"] as? Int else { closeSocket(connection); return }
            let include = request["include"] as? [String: [String]]
            let ids = (request["entity_ids"] as? [String]) ?? include?["entities"] ?? []
            let domains = include?["domains"] ?? []
            // Treat a missing/empty filter as an error so tests catch accidental all-entity subscriptions.
            guard !ids.isEmpty || !domains.isEmpty else { closeSocket(connection); return }
            let subscriber = StateSubscription(connection: connection, id: id, ids: Set(ids), domains: Set(domains))
            state.stateSubscribers[ObjectIdentifier(connection)] = subscriber
            let states = state.entities.reduce(into: [String: [String: Any]]()) { result, pair in
                if subscriber.contains(pair.key) { result[pair.key] = compactState(pair.value) }
            }
            state.stateSnapshots += 1
            let ack = socketFrame(["id": id, "type": "result", "success": true, "result": NSNull()])
            sendSocket(["id": id, "type": "event", "event": ["a": states]],
                       on: connection, next: .stateStream, remainder: remainder, prefix: ack)
        case .entityRegistry where type == "logbook/get_events":
            guard let id = request["id"] as? Int, let entities = request["entity_ids"] as? [String],
                  entities.count == 1, let entity = entities.first, let start = request["start_time"] as? String,
                  let from = try? Date.ISO8601FormatStyle().parse(start),
                  abs(Date.now.timeIntervalSince(from) - 86_400) < 60 else {
                connection.cancel()
                return
            }
            if state.deniedActivity.contains(entity) {
                sendSocket(["id": id, "type": "result", "success": false, "error": ["code": "unauthorized"]],
                           on: connection, next: .finished, remainder: remainder)
            } else {
                sendSocket(["id": id, "type": "result", "success": true, "result": state.activity[entity] ?? []],
                           on: connection, next: .finished, remainder: remainder)
            }
        case .entityRegistry where type == "config/entity_registry/get":
            guard let id = request["id"] as? Int, request["entity_id"] as? String == "vacuum.rover" else {
                connection.cancel()
                return
            }
            if state.failNextRoomLookup {
                state.failNextRoomLookup = false
                sendSocket(["id": id, "type": "result", "success": false,
                            "error": ["code": "home_assistant_error", "message": "Fixture room lookup failed"]],
                           on: connection, next: .finished, remainder: remainder)
            } else {
                let entry: [String: Any] = ["options": ["vacuum": ["area_mapping": state.roomMapping]]]
                sendSocket(["id": id, "type": "result", "success": true, "result": entry],
                           on: connection, next: .areaRegistry, remainder: remainder)
            }
        case .entityRegistry where type == "config/entity_registry/get_entries":
            guard let id = request["id"] as? Int, let entities = request["entity_ids"] as? [String] else {
                connection.cancel()
                return
            }
            var entries: [String: Any] = [:]
            for entity in entities {
                switch entity {
                case "sensor.printer_print_status": entries[entity] = ["original_name": "Print status"]
                case "vacuum.rover": entries[entity] = ["platform": "fixture_robot", "translation_key": "rover"]
                case "select.rover_mode": entries[entity] = ["platform": "fixture_modes", "translation_key": "cleaning_mode"]
                case "sensor.washer_phase": entries[entity] = ["platform": "fixture_washer", "translation_key": "phase"]
                case "light.desk": entries[entity] = ["platform": "fixture_lights", "name": NSNull(), "original_name": "Lamp",
                                                      "device_id": "dev_desk", "area_id": NSNull()]
                default: entries[entity] = NSNull()
                }
            }
            sendSocket(["id": id, "type": "result", "success": true, "result": entries],
                       on: connection, next: .translations, remainder: remainder)
        case .translations where type == "frontend/get_translations":
            guard let id = request["id"] as? Int, let language = request["language"] as? String,
                  let integrations = request["integration"] as? [String], request["category"] as? String == "entity" else {
                connection.cancel()
                return
            }
            let german = language == "de"
            state.translationRequests.append("entity:\(language):\(integrations.sorted().joined(separator: ","))")
            var resources: [String: String] = [:]
            if integrations.contains("fixture_washer") {
                resources["component.fixture_washer.entity.sensor.phase.state.rinse"] = german ? "Spülgang" : "Rinse cycle"
            }
            if integrations.contains("fixture_robot") {
                resources["component.fixture_robot.entity.vacuum.rover.state_attributes.fan_speed.state.turbo_plus"] =
                    german ? "Kraftschub" : "Power boost"
            }
            if integrations.contains("fixture_modes") {
                let prefix = "component.fixture_modes.entity.select.cleaning_mode.state."
                resources[prefix + "vacuum"] = german ? "Boden saugen" : "Vacuum the floor"
                resources[prefix + "mop"] = german ? "Feucht wischen" : "Damp mop"
            }
            sendSocket(["id": id, "type": "result", "success": true, "result": ["resources": resources]],
                       on: connection, next: .finished, remainder: remainder)
        case .entityRegistry where type == "frontend/get_translations":
            // Domain-wide state names, requested once per session.
            guard let id = request["id"] as? Int, let language = request["language"] as? String,
                  request["category"] as? String == "entity_component", request["integration"] == nil else {
                closeSocket(connection)
                return
            }
            state.translationRequests.append("entity_component:\(language)")
            let german = language == "de"
            let resources: [String: String] = [
                "component.person.entity_component._.state.home": german ? "Zuhause" : "Home",
                "component.person.entity_component._.state.not_home": german ? "Abwesend" : "Away",
                "component.light.entity_component._.state.on": german ? "An" : "On",
                "component.light.entity_component._.state.off": german ? "Aus" : "Off",
                "component.switch.entity_component._.state.on": german ? "An" : "On",
                "component.switch.entity_component._.state.off": german ? "Aus" : "Off",
                "component.cover.entity_component.garage.state.closed": german ? "Geschlossen" : "Closed",
                "component.climate.entity_component._.state.heat": german ? "Heizen" : "Heat",
                "component.climate.entity_component._.state.cool": german ? "Kühlen" : "Cool",
                "component.climate.entity_component._.state.off": german ? "Aus" : "Off",
                "component.climate.entity_component._.state.heat_cool": german ? "Heizen/Kühlen" : "Heat/Cool",
                "component.climate.entity_component._.state_attributes.hvac_action.state.heating": german ? "Heizt" : "Heating",
                "component.climate.entity_component._.state_attributes.preset_mode.state.eco": german ? "Sparbetrieb" : "Eco",
                "component.climate.entity_component._.state_attributes.preset_mode.state.home": german ? "Zuhause" : "Home",
                "component.light.entity_component._.state_attributes.effect.name": german ? "Effekt" : "Effect",
            ]
            sendSocket(["id": id, "type": "result", "success": true, "result": ["resources": resources]],
                       on: connection, next: .finished, remainder: remainder)
        case .entityRegistry where type == "frontend/get_user_data" || type == "frontend/get_system_data":
            guard let id = request["id"] as? Int, let key = request["key"] as? String else { closeSocket(connection); return }
            let value: Any? = switch (type, key) {
            case ("frontend/get_user_data", "sidebar"): state.sidebar
            case ("frontend/get_user_data", "core"): state.userDefaultPanel.map { ["default_panel": $0] }
            case ("frontend/get_system_data", "core"): state.systemDefaultPanel.map { ["default_panel": $0] }
            default: nil
            }
            sendSocket(["id": id, "type": "result", "success": true, "result": ["value": value ?? NSNull()]],
                       on: connection, next: .entityRegistry, remainder: remainder)
        case .entityRegistry where type == "get_panels":
            guard let id = request["id"] as? Int else { closeSocket(connection); return }
            var panels: [String: Any] = [
                // Home Assistant migrates the legacy Overview to a stored dashboard titled in the server's language.
                "lovelace": ["component_name": "lovelace", "url_path": "lovelace", "title": "Overview", "icon": "mdi:view-dashboard",
                             "require_admin": false, "config": ["mode": "storage"]],
                "dashboard-garden": ["component_name": "lovelace", "url_path": "dashboard-garden", "title": "Garden",
                                     "icon": "mdi:flower", "require_admin": false, "config": ["mode": "storage"]],
                "energy": ["component_name": "energy", "url_path": "energy", "title": "energy", "icon": "mdi:lightning-bolt",
                           "require_admin": false],
                "config": ["component_name": "config", "url_path": "config", "title": "config", "icon": "mdi:cog",
                           "require_admin": true],
                "profile": ["component_name": "profile", "url_path": "profile", "title": NSNull(), "icon": NSNull(),
                            "require_admin": false],
                "notfound": ["component_name": "notfound", "url_path": "notfound", "title": NSNull(), "icon": NSNull()],
                "dashboard-main": ["component_name": "lovelace", "url_path": "dashboard-main", "title": "Main floor",
                                   "icon": "mdi:home-floor-1", "require_admin": false, "config": ["mode": "storage"]],
                "dashboard-attic": ["component_name": "lovelace", "url_path": "dashboard-attic", "title": "Attic",
                                    "icon": "mdi:home-roof", "require_admin": false, "show_in_sidebar": false,
                                    "config": ["mode": "storage"]],
                "map": ["component_name": "map", "url_path": "map", "title": "map", "icon": "mdi:map",
                        "require_admin": false, "default_visible": false],
            ]
            if state.includesHomePanel {
                panels["home"] = ["component_name": "home", "url_path": "home", "title": "home", "icon": "mdi:home",
                                  "require_admin": false, "show_in_sidebar": false, "default_visible": true]
            }
            sendSocket(["id": id, "type": "result", "success": true, "result": panels],
                       on: connection, next: .entityRegistry, remainder: remainder)
        case .entityRegistry where type == "config/entity_registry/list_for_display":
            guard let id = request["id"] as? Int else { closeSocket(connection); return }
            let entries: [[String: Any]] = [
                ["ei": "vacuum.rover", "di": "dev_rover"], ["ei": "image.rover_map", "di": "dev_rover"],
                ["ei": "image.rover_upstairs", "di": "dev_rover"], ["ei": "sensor.rover_battery", "di": "dev_rover"],
                ["ei": "vacuum.basic", "di": "dev_basic"], ["ei": "light.desk", "di": "dev_desk"],
            ]
            sendSocket(["id": id, "type": "result", "success": true, "result": ["entity_categories": [:], "entities": entries]],
                       on: connection, next: .finished, remainder: remainder)
        case .entityRegistry where type == "media_source/resolve_media":
            guard let id = request["id"] as? Int,
                  request["media_content_id"] as? String == "media-source://media_source/local/backdrop.jpg" else {
                closeSocket(connection)
                return
            }
            sendSocket(["id": id, "type": "result", "success": true,
                        "result": ["url": "/media/local/backdrop.jpg?authSig=signed", "mime_type": "image/jpeg"]],
                       on: connection, next: .finished, remainder: remainder)
        case .entityRegistry where type == "auth/current_user":
            guard let id = request["id"] as? Int else { closeSocket(connection); return }
            sendSocket(["id": id, "type": "result", "success": true,
                        "result": ["id": "test-user", "name": "Alex", "is_admin": true]],
                       on: connection, next: .entityRegistry, remainder: remainder)
        case .entityRegistry where type == "lovelace/config":
            guard let id = request["id"] as? Int else { closeSocket(connection); return }
            // The default dashboard has no URL path in Home Assistant's configuration API.
            let path = request["url_path"] as? String ?? "lovelace"
            state.dashboardRequests.append(path)
            if let config = state.dashboards[path] {
                sendSocket(["id": id, "type": "result", "success": true, "result": config],
                           on: connection, next: .finished, remainder: remainder)
            } else {
                sendSocket(["id": id, "type": "result", "success": false,
                            "error": ["code": "config_not_found", "message": "No config found."]],
                           on: connection, next: .finished, remainder: remainder)
            }
        case .areaRegistry where type == "config/area_registry/list":
            guard let id = request["id"] as? Int else { connection.cancel(); return }
            let areas = [
                ["area_id": "kitchen", "name": "Kitchen"],
                ["area_id": "living_room", "name": "Living room"],
                ["area_id": "garage", "name": "Garage"]
            ]
            sendSocket(["id": id, "type": "result", "success": true, "result": areas],
                       on: connection, next: .finished, remainder: remainder)
        default: closeSocket(connection)
        }
    }

    private func sendSocket(_ message: [String: Any], on connection: NWConnection, next: SocketPhase?,
                            remainder: Data = Data(), prefix: Data = Data()) {
        connection.send(content: prefix + socketFrame(message), completion: .contentProcessed { [weak self] error in
            guard let self else { connection.cancel(); return }
            guard let next, error == nil else { self.closeSocket(connection); return }
            self.receiveSocket(on: connection, phase: next, buffer: remainder)
        })
    }

    private func socketFrame(_ message: [String: Any]) -> Data {
        let payload = try! JSONSerialization.data(withJSONObject: message)
        var frame = Data()
        frame.append(0x81)
        if payload.count < 126 {
            frame.append(UInt8(payload.count))
        } else {
            frame.append(contentsOf: [126, UInt8(payload.count >> 8), UInt8(truncatingIfNeeded: payload.count)])
        }
        frame.append(payload)
        return frame
    }

    private func oauthResponse(method: Substring, target: URLComponents, body: Data) -> Reply? {
        if target.path.contains("/auth/") || target.path.contains("/.well-known/") {
            state.signInRequests.append("\(method) \(target.path)")
        }
        let clientID = "https://home-assistant.io/iOS"
        let code = "fixture+/code"
        switch (method, target.path) {
        case ("GET", "\(basePath)/.well-known/oauth-authorization-server"):
            return .json(["code_challenge_methods_supported": ["S256"]])
        case ("GET", "\(basePath)/auth/authorize"):
            func value(_ name: String) -> String? { target.queryItems?.first(where: { $0.name == name })?.value }
            guard value("client_id") == clientID, value("redirect_uri") == "homeassistant://auth-callback",
                  value("response_type") == "code", value("code_challenge_method") == "S256",
                  let challenge = value("code_challenge"), challenge.count == 43,
                  let nonce = value("state"), !nonce.isEmpty else { return Reply(status: "400 Bad Request") }
            state.authorization = (challenge, nonce)
            let html = """
            <!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">
            <h1>Home Assistant sign-in</h1>
            <form action="\(basePath)/auth/complete"><button type="submit">Approve sign-in</button></form>
            """
            return Reply(status: "200 OK", body: Data(html.utf8), headers: "Content-Type: text/html\r\n")
        case ("GET", "\(basePath)/auth/complete"):
            guard let authorization = state.authorization else { return Reply(status: "400 Bad Request") }
            var location = URLComponents(string: "homeassistant://auth-callback")!
            location.queryItems = [URLQueryItem(name: "code", value: code),
                                   URLQueryItem(name: "state", value: state.wrongCallbackState ? "wrong-state" : authorization.state)]
            state.wrongCallbackState = false
            return Reply(status: "302 Found", headers: "Location: \(location.string!)\r\n")
        case ("POST", "\(basePath)/auth/token"):
            let form = formParameters(body)
            guard form["client_id"] == clientID else { return .json(["error": "invalid_client"], status: "400 Bad Request") }
            switch form["grant_type"] {
            case "authorization_code":
                guard form["code"] == code, let verifier = form["code_verifier"], let expected = state.authorization,
                      Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
                        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                        .replacingOccurrences(of: "=", with: "") == expected.challenge else {
                    return .json(["error": "invalid_grant"], status: "400 Bad Request")
                }
                state.authorization = nil
                state.exchanges += 1
            case "refresh_token":
                guard let refresh = state.refreshToken, form["refresh_token"] == refresh else {
                    return .json(["error": "invalid_grant"], status: "400 Bad Request")
                }
                state.refreshes += 1
            default:
                return .json(["error": "unsupported_grant_type"], status: "400 Bad Request")
            }
            let access = UUID().uuidString
            let refresh = "refresh+" + UUID().uuidString
            state.accessToken = access
            state.refreshToken = refresh
            return .json(["access_token": access, "refresh_token": refresh, "token_type": "Bearer", "expires_in": 1800])
        case ("POST", "\(basePath)/auth/revoke"):
            if let refresh = state.refreshToken, formParameters(body)["token"] == refresh {
                state.refreshToken = nil
                state.accessToken = nil
                state.revoked = true
            }
            return Reply(status: "200 OK")
        default:
            return nil
        }
    }

    private func formParameters(_ body: Data) -> [String: String] {
        var form = URLComponents()
        form.percentEncodedQuery = String(decoding: body, as: UTF8.self).replacingOccurrences(of: "+", with: "%20")
        return Dictionary((form.queryItems ?? []).compactMap { item in item.value.map { (item.name, $0) } },
                          uniquingKeysWith: { first, _ in first })
    }

    private func perform(_ action: String, data: [String: Any]) -> [String: Any]? {
        guard let id = data["entity_id"] as? String, var entity = state.entities[id],
              var attributes = entity["attributes"] as? [String: Any] else { return nil }
        switch (id, action) {
        case ("switch.fan", "switch/turn_on"): entity["state"] = "on"
        case ("switch.fan", "switch/turn_off"): entity["state"] = "off"
        case ("fan.tower", "fan/turn_on"): entity["state"] = "on"
        case ("fan.tower", "fan/turn_off"): entity["state"] = "off"
        case ("fan.tower", "fan/set_percentage"):
            guard let percentage = data["percentage"] as? Int, (0...100).contains(percentage) else { return nil }
            attributes["percentage"] = percentage
            entity["state"] = percentage == 0 ? "off" : "on"
        case ("light.desk", "light/turn_off"): entity["state"] = "off"
        case ("light.desk", "light/turn_on"):
            entity["state"] = "on"
            let percent = data["brightness_pct"] as? Int ?? 40
            attributes["brightness"] = Int((Double(percent) * 2.55).rounded())
        case ("light.accent", "light/turn_on") where data["effect"] != nil:
            guard let effect = data["effect"] as? String, (attributes["effect_list"] as? [String])?.contains(effect) == true
            else { return nil }
            attributes["effect"] = effect
            entity["state"] = "on"
        case ("climate.thermostat", "climate/set_temperature"):
            guard let target = data["temperature"] as? Double ?? (data["temperature"] as? Int).map(Double.init),
                  (7...30).contains(target) else { return nil }
            attributes["temperature"] = target
        case ("climate.thermostat", "climate/set_hvac_mode"):
            guard let mode = data["hvac_mode"] as? String, (attributes["hvac_modes"] as? [String])?.contains(mode) == true
            else { return nil }
            entity["state"] = mode
            attributes["hvac_action"] = mode == "off" ? "off" : (mode == "cool" ? "cooling" : "heating")
        case ("climate.thermostat", "climate/set_preset_mode"):
            guard let preset = data["preset_mode"] as? String else { return nil }
            attributes["preset_mode"] = preset
        case ("input_select.house_mode", "input_select/select_option"):
            guard let option = data["option"] as? String, (attributes["options"] as? [String])?.contains(option) == true
            else { return nil }
            entity["state"] = option
        case ("light.accent", "light/turn_on"):
            if let rgb = data["rgb_color"] as? [Int], rgb.count == 3, rgb.allSatisfy({ (0...255).contains($0) }) {
                state.lightColorRequests.append(rgb)
                attributes["rgb_color"] = rgb
                attributes.removeValue(forKey: "color_temp_kelvin")
            } else if let kelvin = data["color_temp_kelvin"] as? Int, (2200...5000).contains(kelvin) {
                state.lightTemperatureRequests.append(kelvin)
                attributes["color_temp_kelvin"] = kelvin
                attributes.removeValue(forKey: "rgb_color")
            } else {
                return nil
            }
            entity["state"] = "on"
            attributes["brightness"] = 102
        case ("vacuum.rover", "vacuum/start"): entity["state"] = "cleaning"
        case ("vacuum.rover", "vacuum/pause"): entity["state"] = "paused"
        case ("vacuum.rover", "vacuum/stop"): entity["state"] = "idle"
        case ("vacuum.rover", "vacuum/return_to_base"): entity["state"] = "returning"
        case ("vacuum.rover", "vacuum/set_fan_speed"):
            guard let speed = data["fan_speed"] as? String,
                  (attributes["fan_speed_list"] as? [String])?.contains(speed) == true else { return nil }
            state.vacuumFanSpeedRequests.append(speed)
            attributes["fan_speed"] = speed
        case ("select.rover_mode", "select/select_option"):
            guard let mode = data["option"] as? String, (attributes["options"] as? [String])?.contains(mode) == true else { return nil }
            state.vacuumModeRequests.append(mode)
            entity["state"] = mode
        case ("vacuum.rover", "vacuum/clean_area"):
            guard let rooms = data["cleaning_area_id"] as? [String], !rooms.isEmpty,
                  rooms.allSatisfy({ state.roomMapping[$0]?.isEmpty == false }) else { return nil }
            state.roomCleaningRequests.append(rooms)
            entity["state"] = "cleaning"
        case ("cover.roller", "cover/open_cover"):
            entity["state"] = "open"
            attributes["current_position"] = 100
        case ("cover.roller", "cover/set_cover_position"):
            guard let percent = data["position"] as? Int else { return nil }
            entity["state"] = percent == 0 ? "closed" : "open"
            attributes["current_position"] = percent
        default: return nil
        }
        entity["attributes"] = attributes
        if let value = entity["state"] as? String, value != state.entities[id]?["state"] as? String {
            state.activity[id]?.append(["entity_id": id, "state": value, "when": Date.now.timeIntervalSince1970,
                                        "context_service": String(action.split(separator: "/").last ?? "")])
        }
        updateEntity(id, state: entity)
        return entity
    }
}
