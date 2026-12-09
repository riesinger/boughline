import CryptoKit
import Foundation
import Network

/// Loopback Home Assistant endpoint. The app uses its normal URLSession client.
final class FixtureServer: Sendable {
    static let token = "fixture-token"

    private let queue = DispatchQueue(label: "BoughlineUITests.fixture")
    private let listener: NWListener
    private let basePath = "/house"
    // All reads and writes take place on queue.
    private let state = State()

    private final class State: @unchecked Sendable {
        var dashboardRevision: String?
        var dashboardLayout: String?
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
                "min_color_temp_kelvin": 2200, "max_color_temp_kelvin": 5000])
            add("switch.fan", "Desk fan", "off")
            add("switch.unavailable", "Unplugged fan", "unavailable")
            add("fan.tower", "Tower fan", "off", ["supported_features": 49])
            add("vacuum.rover", "Rover", "docked", ["supported_features": 8192 + 4 + 8 + 16 + 32 + 16384,
                "fan_speed": "quiet", "fan_speed_list": ["quiet", "turbo_plus", "deep_clean", "HyperJet!"]])
            add("vacuum.basic", "Basic vacuum", "docked", ["supported_features": 8192])
            add("select.rover_mode", "Rover cleaning mode", "vacuum", ["options": ["vacuum", "mop", "vac_and_mop"]])
            add("cover.roller", "Roller shade", "closed", ["device_class": "shade", "supported_features": 15, "current_position": 0])
            add("cover.garage", "Garage door", "closed", ["device_class": "garage", "supported_features": 3])
            add("sensor.room_temperature", "Room temperature", "21.5", ["device_class": "temperature", "unit_of_measurement": "°C"])
            add("sensor.cycle_progress", "Cycle progress", "25", ["unit_of_measurement": "%"])
            add("sensor.cycle_eta", "Cycle ETA", "unavailable", ["device_class": "timestamp"])
            add("sensor.cycle_started", "Cycle started", "unavailable", ["device_class": "timestamp"])
            add("sensor.cycle_remaining", "Cycle remaining", "30", ["device_class": "duration", "unit_of_measurement": "min"])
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

    var syncedDashboard: String? { queue.sync { state.dashboardLayout } }

    func replaceSyncedDashboard(tab: String) {
        queue.sync {
            let remoteTab: [String: Any] = ["id": UUID().uuidString, "name": tab, "icon": "house", "sections": []]
            let data = try! JSONSerialization.data(withJSONObject: ["tabs": [remoteTab]])
            state.dashboardRevision = UUID().uuidString.lowercased()
            state.dashboardLayout = data.base64EncodedString()
        }
    }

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

    private func disconnectStateClients() {
        for subscriber in state.stateSubscribers.values { subscriber.connection.cancel() }
        state.stateSubscribers.removeAll()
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
        let authorized = headers.contains { line in
            guard let colon = line.firstIndex(of: ":") else { return false }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            return line[..<colon].lowercased() == "authorization"
                && (value == "Bearer \(Self.token)" || state.accessToken.map { value == "Bearer \($0)" } == true)
        }
        let status: String
        var reply: [[String: Any]] = []
        var holdReply = false
        if !authorized {
            status = "401 Unauthorized"
        } else if !state.online {
            status = "503 Service Unavailable"
        } else if request.count >= 2, let target = URLComponents(string: String(request[1])),
                  target.path == "\(basePath)/api/boughline/v1/dashboard" {
            let reply = dashboardResponse(method: request[0], target: target, body: body)
            send(reply.status, body: reply.body, to: connection)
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

    private func dashboardResponse(method: Substring, target: URLComponents, body: Data) -> Reply {
        var snapshot: [String: Any] = ["owner": "fixture-user"]
        snapshot["revision"] = state.dashboardRevision
        snapshot["layout"] = state.dashboardLayout
        if method == "GET" {
            if target.queryItems?.first(where: { $0.name == "revision" })?.value == state.dashboardRevision {
                snapshot["layout"] = nil
            }
            return .json(snapshot)
        }
        let write = (try? JSONSerialization.jsonObject(with: body)) as? [String: String] ?? [:]
        switch write["action"] {
        case "save":
            guard write["owner"] == "fixture-user" else { return .json([:], status: "403 Forbidden") }
            guard write["base"] == state.dashboardRevision else { return .json(snapshot, status: "409 Conflict") }
            state.dashboardRevision = write["revision"]
            state.dashboardLayout = write["layout"]
            snapshot["revision"] = state.dashboardRevision
            snapshot["layout"] = nil
            return .json(snapshot)
        default:
            return .json([:], status: "400 Bad Request")
        }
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
        switch phase {
        case .auth where type == "auth":
            let token = request["access_token"] as? String
            let valid = token == Self.token || (token != nil && token == state.accessToken)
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
            var resources: [String: String] = [:]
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
