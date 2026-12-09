import Foundation

enum LiveStateUpdate: Sendable {
    case snapshot([Entity])
    case change(Entity.ID, Entity?)
}

extension HomeAssistantClient {
    func withWebSocket<Result: Sendable>(
        _ operation: @escaping @Sendable (HomeAssistantSocket) async throws -> Result
    ) async throws -> Result {
        let socket = try webSocket(live: false)
        return try await socket.connected {
            try await socket.withDeadline(.seconds(15)) {
                try await socket.authenticate(token: credentials.token)
                return try await operation(socket)
            }
        }
    }

    func watchStates(_ update: @escaping @MainActor @Sendable (LiveStateUpdate) -> Void) async throws {
        let socket = try webSocket(live: true)
        try await socket.connected {
            let states = try await socket.withDeadline(.seconds(15)) {
                try await socket.authenticate(token: credentials.token)
                return try await socket.subscribeToStateChanges()
            }
            await update(.snapshot(states))
            try await socket.streamStateChanges(update)
        }
    }

    private func webSocket(live: Bool) throws -> HomeAssistantSocket {
        let httpURL = credentials.url.appending(path: "api/websocket", directoryHint: .notDirectory)
        var components = URLComponents(url: httpURL, resolvingAgainstBaseURL: false)
        components?.scheme = httpURL.scheme == "https" ? "wss" : "ws"
        guard let endpoint = components?.url else { throw HomeAssistantError.invalidAddress }
        let task = HomeAssistantHTTP.webSocket(at: endpoint, live: live)
        if live { task.maximumMessageSize = 16 * 1024 * 1024 }
        return HomeAssistantSocket(task: task, endpoint: endpoint)
    }
}

struct HomeAssistantSocket: Sendable {
    fileprivate let task: URLSessionWebSocketTask
    fileprivate let endpoint: URL

    struct Request: Encodable, Sendable {
        let type: String
        var id: Int?
        var entityID: Entity.ID?
        var entityIDs: [Entity.ID]?
        var eventType: String?
        var startTime: String?
        var language: String?
        var category: String?
        var integration: [String]?
        var accessToken: String?

        private enum CodingKeys: String, CodingKey {
            case type, id, entityID = "entity_id", entityIDs = "entity_ids"
            case eventType = "event_type"
            case startTime = "start_time"
            case language, category, integration, accessToken = "access_token"
        }
    }

    func request<Result: Decodable>(_ type: Result.Type, _ request: Request,
                                   failure: HomeAssistantError = .unexpectedResponse) async throws -> Result {
        try await send(request)
        let reply = try await receive(Reply<Result>.self)
        guard reply.type == "result", reply.id == request.id else { throw HomeAssistantError.unexpectedResponse }
        guard reply.success else {
            if reply.error?.code == "unauthorized" { throw HomeAssistantError.unauthorized }
            throw failure
        }
        guard let value = reply.result else { throw HomeAssistantError.unexpectedResponse }
        return value
    }

    fileprivate func connected<Result>(_ operation: () async throws -> Result) async throws -> Result {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            task.resume()
            defer { task.cancel(with: .normalClosure, reason: nil) }
            return try await operation()
        } onCancel: {
            task.cancel()
        }
    }

    fileprivate func withDeadline<Result: Sendable>(
        _ duration: Duration, _ operation: @escaping @Sendable () async throws -> Result
    ) async throws -> Result {
        try await withThrowingTaskGroup(of: Result.self) { group in
            group.addTask(operation: operation)
            group.addTask {
                try await Task.sleep(for: duration)
                task.cancel()
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    fileprivate func authenticate(token: String) async throws {
        let greeting = try await receive(Greeting.self)
        guard greeting.type == "auth_required" else { throw HomeAssistantError.unexpectedResponse }
        // Never put credentials on the upgrade request. Check the connected origin before authentication.
        guard let connected = task.currentRequest?.url, Self.sameOrigin(connected, as: endpoint),
              task.response?.url.map({ Self.sameOrigin($0, as: endpoint) }) != false else {
            throw HomeAssistantError.redirect
        }
        try await send(Request(type: "auth", accessToken: token))
        switch try await receive(Greeting.self).type {
        case "auth_ok": break
        case "auth_invalid": throw HomeAssistantError.invalidAccessToken
        default: throw HomeAssistantError.unexpectedResponse
        }
    }

    fileprivate func subscribeToStateChanges() async throws -> [Entity] {
        try await send(Request(type: "subscribe_events", id: 1, eventType: "state_changed"))
        let subscription = try await receive(StateFrame.self)
        try subscription.requireSuccess(id: 1)

        // The socket delivers events and query results in order. Events preceding this
        // result are already reflected in the snapshot; subsequent events are applied live.
        try await send(Request(type: "get_states", id: 2))
        while true {
            let frame = try await receive(StateFrame.self)
            if frame.type == "event", frame.id == 1 { continue }
            try frame.requireSuccess(id: 2)
            guard let states = frame.result else { throw HomeAssistantError.unexpectedResponse }
            return states
        }
    }

    fileprivate func streamStateChanges(
        _ update: @escaping @MainActor @Sendable (LiveStateUpdate) -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                while true {
                    let frame = try await receive(StateFrame.self)
                    guard frame.type == "event", frame.id == 1, let change = frame.event?.data else {
                        throw HomeAssistantError.unexpectedResponse
                    }
                    await update(.change(change.entityID, change.state))
                }
            }
            group.addTask {
                while true {
                    try await Task.sleep(for: .seconds(20))
                    try await withDeadline(.seconds(10)) { try await ping() }
                }
            }
            defer {
                group.cancelAll()
                task.cancel()
            }
            try await group.next()
        }
    }

    private func ping() async throws {
        let (pongs, callback) = AsyncStream<Bool>.makeStream()
        task.sendPing { error in
            callback.yield(error == nil)
            callback.finish()
        }
        var responses = pongs.makeAsyncIterator()
        guard await responses.next() == true else { throw URLError(.networkConnectionLost) }
    }

    private static func sameOrigin(_ url: URL, as endpoint: URL) -> Bool {
        let secure = endpoint.scheme == "wss"
        let defaultPort = secure ? 443 : 80
        return (url.scheme == endpoint.scheme || url.scheme == (secure ? "https" : "http"))
            && url.host?.lowercased() == endpoint.host?.lowercased()
            && (url.port ?? defaultPort) == (endpoint.port ?? defaultPort)
    }

    private func send(_ request: Request) async throws {
        try Task.checkCancellation()
        let data = try JSONEncoder().encode(request)
        try await task.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private func receive<Message: Decodable>(_ type: Message.Type) async throws -> Message {
        let message = try await task.receive()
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

    private struct StateFrame: Decodable {
        struct Event: Decodable {
            struct Change: Decodable {
                let entityID: Entity.ID
                let state: Entity?

                private enum CodingKeys: String, CodingKey {
                    case entityID = "entity_id", state = "new_state"
                }
            }
            let data: Change
        }

        let type: String
        let id: Int
        let success: Bool?
        let result: [Entity]?
        let event: Event?
        let error: Reply<[Entity]>.Failure?

        func requireSuccess(id: Int) throws {
            guard type == "result", self.id == id else { throw HomeAssistantError.unexpectedResponse }
            guard success == true else {
                if error?.code == "unauthorized" { throw HomeAssistantError.unauthorized }
                throw HomeAssistantError.unexpectedResponse
            }
        }
    }

    private struct Greeting: Decodable { let type: String }

    private struct Reply<Result: Decodable>: Decodable {
        struct Failure: Decodable { let code: String }
        let type: String
        let id: Int
        let success: Bool
        let result: Result?
        let error: Failure?
    }
}
