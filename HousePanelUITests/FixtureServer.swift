import CryptoKit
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
        var authorization: (challenge: String, state: String)?
        var signInRequests: [String] = []
        var wrongCallbackState = false
        var accessToken: String?
        var refreshToken: String?
        var exchanges = 0
        var refreshes = 0
        var revoked = false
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

    func mismatchNextCallback() { queue.sync { state.wrongCallbackState = true } }
    func expireAccessToken() { queue.sync { state.accessToken = nil } }
    var oauth: (exchanges: Int, refreshes: Int, revoked: Bool) {
        queue.sync { (state.exchanges, state.refreshes, state.revoked) }
    }

    var signInRequests: [String] { queue.sync { state.signInRequests } }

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
        send(status, body: payload, to: connection)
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
