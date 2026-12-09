import Foundation

struct VacuumRoom: Decodable, Identifiable, Sendable {
    let id: String
    let name: String

    private enum CodingKeys: String, CodingKey {
        case id = "area_id", name
    }
}

extension HomeAssistantClient {
    func vacuumRooms(for id: Entity.ID) async throws -> [VacuumRoom] {
        let httpURL = credentials.url.appending(path: "api/websocket", directoryHint: .notDirectory)
        var components = URLComponents(url: httpURL, resolvingAgainstBaseURL: false)
        components?.scheme = httpURL.scheme == "https" ? "wss" : "ws"
        guard let endpoint = components?.url else { throw HomeAssistantError.invalidAddress }
        let socket = HomeAssistantHTTP.webSocket(at: endpoint)

        return try await withThrowingTaskGroup(of: [VacuumRoom].self) { group in
            group.addTask {
                try await withTaskCancellationHandler {
                    try Task.checkCancellation()
                    socket.resume()
                    defer { socket.cancel(with: .normalClosure, reason: nil) }
                    return try await readVacuumRooms(for: id, on: socket, endpoint: endpoint)
                } onCancel: {
                    socket.cancel()
                }
            }
            // Bound the protocol exchange even if an upgraded connection goes silent.
            group.addTask {
                try await Task.sleep(for: .seconds(15))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    private func readVacuumRooms(for id: Entity.ID, on socket: URLSessionWebSocketTask, endpoint: URL) async throws -> [VacuumRoom] {
        let greeting = try await Self.receive(SocketGreeting.self, on: socket)
        guard greeting.type == "auth_required" else { throw HomeAssistantError.unexpectedResponse }
        // Never put credentials on the upgrade request. Check the connected origin before authentication.
        guard let connected = socket.currentRequest?.url, Self.sameOrigin(connected, as: endpoint),
              socket.response?.url.map({ Self.sameOrigin($0, as: endpoint) }) != false else {
            throw HomeAssistantError.redirect
        }
        try await Self.send(SocketRequest(type: "auth", accessToken: credentials.token), on: socket)
        switch try await Self.receive(SocketGreeting.self, on: socket).type {
        case "auth_ok": break
        case "auth_invalid": throw HomeAssistantError.invalidAccessToken
        default: throw HomeAssistantError.unexpectedResponse
        }

        let entry = try await Self.request(RegistryEntry.self, type: "config/entity_registry/get", sequence: 1,
                                           entityID: id, on: socket)
        guard let mapping = entry.options?.vacuum?.areaMapping, !mapping.isEmpty else { return [] }
        let rooms = try await Self.request([VacuumRoom].self, type: "config/area_registry/list", sequence: 2, on: socket)
        return rooms.filter { mapping[$0.id]?.isEmpty == false }
    }

    private static func sameOrigin(_ url: URL, as endpoint: URL) -> Bool {
        let secure = endpoint.scheme == "wss"
        let defaultPort = secure ? 443 : 80
        return (url.scheme == endpoint.scheme || url.scheme == (secure ? "https" : "http"))
            && url.host?.lowercased() == endpoint.host?.lowercased()
            && (url.port ?? defaultPort) == (endpoint.port ?? defaultPort)
    }

    private static func request<Result: Decodable>(_ result: Result.Type, type: String, sequence: Int,
                                                    entityID: Entity.ID? = nil, on socket: URLSessionWebSocketTask) async throws -> Result {
        try await send(SocketRequest(type: type, id: sequence, entityID: entityID), on: socket)
        let reply = try await receive(SocketResult<Result>.self, on: socket)
        guard reply.type == "result", reply.id == sequence else { throw HomeAssistantError.unexpectedResponse }
        guard reply.success else {
            if reply.error?.code == "unauthorized" { throw HomeAssistantError.unauthorized }
            throw HomeAssistantError.roomLookupFailed
        }
        guard let value = reply.result else { throw HomeAssistantError.unexpectedResponse }
        return value
    }

    private static func send(_ request: SocketRequest, on socket: URLSessionWebSocketTask) async throws {
        try Task.checkCancellation()
        let data = try JSONEncoder().encode(request)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private static func receive<Message: Decodable>(_ type: Message.Type, on socket: URLSessionWebSocketTask) async throws -> Message {
        let message = try await socket.receive()
        try Task.checkCancellation()
        let data: Data
        switch message {
        case let .string(text): data = Data(text.utf8)
        case let .data(bytes): data = bytes
        @unknown default: throw HomeAssistantError.unexpectedResponse
        }
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw HomeAssistantError.unexpectedResponse }
    }

    private struct SocketGreeting: Decodable {
        let type: String
    }

    private struct SocketRequest: Encodable {
        let type: String
        var id: Int?
        var entityID: Entity.ID?
        var accessToken: String?

        private enum CodingKeys: String, CodingKey {
            case type, id, entityID = "entity_id", accessToken = "access_token"
        }
    }

    private struct SocketResult<Result: Decodable>: Decodable {
        struct Failure: Decodable { let code: String }
        let type: String
        let id: Int
        let success: Bool
        let result: Result?
        let error: Failure?
    }

    private struct RegistryEntry: Decodable {
        struct Options: Decodable {
            struct Vacuum: Decodable {
                let areaMapping: [String: [String]]?

                private enum CodingKeys: String, CodingKey {
                    case areaMapping = "area_mapping"
                }
            }
            let vacuum: Vacuum?
        }
        let options: Options?
    }
}
