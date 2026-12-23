import Foundation

enum LiveStateUpdate: Sendable {
    case snapshot([Entity.ID: Entity])
    case changes(CompactEntityBatch)
    /// Home Assistant's result for a core visibility condition. Nil if it couldn't evaluate it.
    case condition(JSONValue, Bool?)
    /// A change to Home Assistant's persistent notifications. `current` replaces the whole list.
    case notifications(PersistentNotificationUpdate)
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

    /// The current states in a scope, without staying subscribed.
    func states(in scope: EntityScope) async throws -> [Entity.ID: Entity] {
        try await withWebSocket { socket in try await socket.subscribeToStateChanges(in: scope) }
    }

    func watchStates(in scope: EntityScope, _ update: @escaping @MainActor @Sendable (LiveStateUpdate) -> Void) async throws {
        let socket = try webSocket(live: true)
        try await socket.connected {
            let states = try await socket.withDeadline(.seconds(15)) {
                try await socket.authenticate(token: credentials.token)
                return try await socket.subscribeToStateChanges(in: scope)
            }
            await update(.snapshot(states))
            try await socket.subscribeToNotifications()
            try await socket.subscribeToConditions(scope.conditions)
            try await socket.streamStateChanges(conditions: scope.conditions, update)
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
        struct Inclusion: Encodable, Sendable {
            let domains: [String]
            let entities: [Entity.ID]
        }

        let type: String
        var id: Int?
        var entityID: Entity.ID?
        var entityIDs: [Entity.ID]?
        var include: Inclusion?
        var startTime: String?
        var language: String?
        var category: String?
        var integration: [String]?
        var accessToken: String?
        var urlPath: String?
        var force: Bool?
        var key: String?
        var condition: JSONValue?
        var mediaContentID: String?

        private enum CodingKeys: String, CodingKey {
            case type, id, entityID = "entity_id", entityIDs = "entity_ids"
            case include
            case startTime = "start_time"
            case language, category, integration, accessToken = "access_token"
            case urlPath = "url_path", force, key, condition, mediaContentID = "media_content_id"
        }
    }

    func request<Result: Decodable>(_ type: Result.Type, _ request: Request,
                                   failure: HomeAssistantError = .unexpectedResponse) async throws -> Result {
        try await send(request)
        let reply = try await receive(Reply<Result>.self)
        guard reply.type == "result", reply.id == request.id else { throw HomeAssistantError.unexpectedResponse }
        guard reply.success else {
            if reply.error?.code == "unauthorized" { throw HomeAssistantError.unauthorized }
            if reply.error?.code == "config_not_found" { throw HomeAssistantError.configNotFound }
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

    fileprivate func subscribeToStateChanges(in scope: EntityScope) async throws -> [Entity.ID: Entity] {
        // Home Assistant treats an empty filter as all entities. Stay connected, but don't subscribe.
        guard scope.hasEntities else { return [:] }
        let ids = scope.ids.sorted()
        let request = if scope.domains.isEmpty {
            Request(type: "subscribe_entities", id: 1, entityIDs: ids)
        } else {
            Request(type: "subscribe_entities", id: 1, include: .init(domains: scope.domains.sorted(), entities: ids))
        }
        try await send(request)
        let subscription = try await receive(StateFrame.self)
        guard subscription.type == "result", subscription.id == 1, subscription.success == true else {
            if subscription.error?.code == "unauthorized" { throw HomeAssistantError.unauthorized }
            throw HomeAssistantError.unexpectedResponse
        }
        // The first event is an atomic snapshot for this subscription, even if no IDs currently exist.
        let initial = try await receive(StateFrame.self)
        guard initial.type == "event", initial.id == 1, let states = initial.event?.added else {
            throw HomeAssistantError.unexpectedResponse
        }
        var entities: [Entity.ID: Entity] = [:]
        entities.reserveCapacity(states.count)
        for (id, state) in states where scope.contains(id) { entities[id] = state.entity(id: id) }
        return entities
    }

    /// Subscription 2 is persistent notifications; its replies arrive with the state stream.
    fileprivate func subscribeToNotifications() async throws {
        try await send(Request(type: "persistent_notification/subscribe", id: Self.notificationSubscription))
    }

    /// Subscriptions 3… are visibility conditions; their replies arrive with the state stream.
    fileprivate func subscribeToConditions(_ conditions: [JSONValue]) async throws {
        for (offset, condition) in conditions.enumerated() {
            try await send(Request(type: "subscribe_condition", id: offset + Self.firstConditionSubscription,
                                   condition: condition))
        }
    }

    private static let notificationSubscription = 2
    private static let firstConditionSubscription = 3

    fileprivate func streamStateChanges(
        conditions: [JSONValue], _ update: @escaping @MainActor @Sendable (LiveStateUpdate) -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                while true {
                    let data = try await receiveData()
                    let header = try decode(FrameHeader.self, from: data)
                    if header.id == 1 {
                        let frame = try decode(StateFrame.self, from: data)
                        guard frame.type == "event", let batch = frame.event else { throw HomeAssistantError.unexpectedResponse }
                        await update(.changes(batch))
                        continue
                    }
                    if header.id == Self.notificationSubscription {
                        switch header.type {
                        case "result" where header.error?.code == "unauthorized": throw HomeAssistantError.unauthorized
                        // Other failures leave the list empty.
                        case "result": continue
                        case "event": await update(.notifications(try decode(NotificationFrame.self, from: data).event))
                        default: throw HomeAssistantError.unexpectedResponse
                        }
                        continue
                    }
                    let index = header.id - Self.firstConditionSubscription
                    guard conditions.indices.contains(index) else { throw HomeAssistantError.unexpectedResponse }
                    let condition = conditions[index]
                    switch header.type {
                    case "result" where header.success == false:
                        if header.error?.code == "unauthorized" { throw HomeAssistantError.unauthorized }
                        // Releases without `subscribe_condition`, or an invalid condition.
                        await update(.condition(condition, nil))
                    case "result":
                        continue
                    case "event":
                        let event = try decode(ConditionFrame.self, from: data).event
                        await update(.condition(condition, event.error == nil ? event.result : nil))
                    default:
                        throw HomeAssistantError.unexpectedResponse
                    }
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
        try decode(type, from: try await receiveData())
    }

    private func receiveData() async throws -> Data {
        let message = try await task.receive()
        try Task.checkCancellation()
        switch message {
        case let .string(text): return Data(text.utf8)
        case let .data(bytes): return bytes
        @unknown default: throw HomeAssistantError.unexpectedResponse
        }
    }

    private func decode<Message: Decodable>(_ type: Message.Type, from data: Data) throws -> Message {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw HomeAssistantError.unexpectedResponse }
    }

    private struct FrameHeader: Decodable {
        let type: String
        let id: Int
        let success: Bool?
        let error: Reply<Bool>.Failure?
    }

    private struct ConditionFrame: Decodable {
        struct Event: Decodable {
            let result: Bool?
            let error: JSONValue?
        }
        let event: Event
    }

    private struct NotificationFrame: Decodable {
        let event: PersistentNotificationUpdate
    }

    private struct StateFrame: Decodable {
        let event: CompactEntityBatch?
        let type: String
        let id: Int
        let success: Bool?
        let error: Reply<Bool>.Failure?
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
