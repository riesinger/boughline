import Foundation
import Network

/// Loopback HTTP endpoint in the UI test runner. The app uses its normal URLSession client.
final class FixtureServer: Sendable {
    static let token = "fixture-token"

    private let queue = DispatchQueue(label: "HousePanelUITests.fixture")
    private let listener: NWListener
    private let basePath = "/house"
    // All reads and writes take place on queue.
    private let state = State()

    private final class State: @unchecked Sendable {
        var online = true
        var entities: [String: [String: Any]] = [:]
        init() {
            add("light.desk", "Desk lamp", "off", ["supported_color_modes": ["brightness"]])
            add("switch.fan", "Desk fan", "off")
            add("switch.unavailable", "Unplugged fan", "unavailable")
            add("vacuum.rover", "Rover", "docked", ["supported_features": 8192 + 4 + 16])
            add("cover.roller", "Roller shade", "closed", ["device_class": "shade", "supported_features": 15, "current_position": 0])
            add("cover.garage", "Garage door", "closed", ["device_class": "garage", "supported_features": 3])
            add("sensor.room_temperature", "Room temperature", "21.5", ["device_class": "temperature", "unit_of_measurement": "°C"])
        }

        private func add(_ id: String, _ name: String, _ value: String, _ extra: [String: Any] = [:]) {
            var attributes = extra
            attributes["friendly_name"] = name
            entities[id] = ["entity_id": id, "state": value, "attributes": attributes]
        }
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

    func failRequests() {
        queue.sync { state.online = false }
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self, error == nil else { connection.cancel(); return }
            let buffer = buffer + (data ?? Data())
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
        let authorized = headers.contains { line in
            guard let colon = line.firstIndex(of: ":") else { return false }
            return line[..<colon].lowercased() == "authorization"
                && line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces) == "Bearer \(Self.token)"
        }
        let status: String
        var reply: [[String: Any]] = []
        if !authorized {
            status = "401 Unauthorized"
        } else if !state.online {
            status = "503 Service Unavailable"
        } else if request.count >= 2, request[0] == "GET", request[1] == "\(basePath)/api/states" {
            status = "200 OK"
            reply = Array(state.entities.values)
        } else if request.count >= 2, request[0] == "POST", request[1].hasPrefix("\(basePath)/api/services/"),
                  let data = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let entity = perform(String(request[1].dropFirst(basePath.count + "/api/services/".count)), data: data) {
            status = "200 OK"
            reply = [entity]
        } else {
            status = "404 Not Found"
        }
        let payload = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data()
        let header = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(header.utf8) + payload, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func perform(_ action: String, data: [String: Any]) -> [String: Any]? {
        guard let id = data["entity_id"] as? String, var entity = state.entities[id],
              var attributes = entity["attributes"] as? [String: Any] else { return nil }
        switch (id, action) {
        case ("switch.fan", "switch/turn_on"): entity["state"] = "on"
        case ("light.desk", "light/turn_on"):
            entity["state"] = "on"
            let percent = data["brightness_pct"] as? Int ?? 40
            attributes["brightness"] = Int((Double(percent) * 2.55).rounded())
        case ("vacuum.rover", "vacuum/start"): entity["state"] = "cleaning"
        case ("vacuum.rover", "vacuum/pause"): entity["state"] = "paused"
        case ("vacuum.rover", "vacuum/return_to_base"): entity["state"] = "returning"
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
        state.entities[id] = entity
        return entity
    }
}
