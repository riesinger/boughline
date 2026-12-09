import Foundation
import Network
import Security

struct ServerCredentials: Codable, Equatable, Sendable {
    let url: URL
    let token: String
    var oauth: OAuthSession? = nil
    var dashboardStorageID: UUID? = nil
}

enum ServerAddress {
    static func parse(_ input: String) throws -> URL {
        guard var parts = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              (1...65535).contains(parts.port ?? 8123) else {
            throw HomeAssistantError.invalidAddress
        }
        if scheme == "http", !isLocal(host) { throw HomeAssistantError.httpsRequired }
        let path = parts.percentEncodedPath
        parts.percentEncodedPath = String(path.reversed().drop(while: { $0 == "/" }).reversed())
        parts.scheme = scheme
        parts.host = host
        if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
        guard let url = parts.url else { throw HomeAssistantError.invalidAddress }
        return url
    }

    private static func isLocal(_ host: String) -> Bool {
        if let address = IPv4Address(host) {
            let bytes = address.rawValue
            return bytes[0] == 10 || bytes[0] == 127 || (bytes[0] == 169 && bytes[1] == 254)
                || (bytes[0] == 172 && (16...31).contains(bytes[1])) || (bytes[0] == 192 && bytes[1] == 168)
        }
        let unbracketed = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if let address = IPv6Address(unbracketed) {
            let bytes = address.rawValue
            return address.isLoopback || address.isLinkLocal || bytes[0] & 0xFE == 0xFC
        }
        // Short LAN hostnames must not be alternate spellings of numeric IP addresses.
        if host.hasSuffix(".local") { return host.count > ".local".count }
        return host.wholeMatch(of: /[a-z][a-z0-9-]*/) != nil && !host.hasPrefix("0x")
    }
}

enum HomeAssistantError: LocalizedError {
    case invalidAddress, httpsRequired, missingToken, invalidAccessToken, unauthorized, redirect, unexpectedResponse
    case oauthUnsupported, invalidCallback, signInRejected, signInRequired
    case roomLookupFailed
    case actionUnavailable, invalidActionParameters, actionParameterRequired(String), invalidActionJSON(String)
    case server(Int), keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidAddress: String(localized: "Enter a Home Assistant URL that starts with http:// or https://. Don't include /api.")
        case .httpsRequired: String(localized: "Use HTTPS for addresses outside your local network.")
        case .missingToken: String(localized: "Enter a long-lived access token from your Home Assistant profile.")
        case .invalidAccessToken, .unauthorized: String(localized: "Home Assistant refused access. Check that the token is valid and has permission.")
        case .oauthUnsupported: String(localized: "This server doesn’t advertise secure browser sign-in. Update Home Assistant or use a long-lived access token.")
        case .invalidCallback: String(localized: "Home Assistant’s sign-in response didn’t match this request. Try signing in again.")
        case .signInRejected: String(localized: "Home Assistant didn’t complete sign-in. Try again, or use a long-lived access token.")
        case .signInRequired: String(localized: "Your Home Assistant session has ended. Sign in again to control your devices.")
        case .redirect: String(localized: "The server redirected the request. Enter the final Home Assistant URL and try again.")
        case .unexpectedResponse: String(localized: "The server didn't return Home Assistant data. Check the URL.")
        case .roomLookupFailed: String(localized: "Home Assistant couldn’t read the vacuum’s room mapping.")
        case .actionUnavailable: String(localized: "This action is no longer available for this entity.")
        case .invalidActionParameters: String(localized: "Parameters can’t select a different target.")
        case let .actionParameterRequired(field): String(localized: "Enter a value for \(field).")
        case let .invalidActionJSON(field): String(localized: "Enter a valid JSON value for \(field).")
        case let .server(status): String(localized: "Home Assistant returned HTTP \(status). Check the server address and try again.")
        case let .keychain(status): String(localized: "Couldn't access the saved connection in Keychain (\(status)).")
        }
    }
}

enum CredentialStore {
    private static var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.riesinger.housepanel.connection",
         kSecAttrAccount as String: "home-assistant"]
    }

    static func load() throws -> ServerCredentials? {
        var query = item
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw HomeAssistantError.keychain(status) }
        return try JSONDecoder().decode(ServerCredentials.self, from: data)
    }

    static func save(_ credentials: ServerCredentials) throws {
        let data = try JSONEncoder().encode(credentials)
        let values = [kSecValueData as String: data]
        let update = SecItemUpdate(item as CFDictionary, values as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw HomeAssistantError.keychain(update) }
        var newItem = item
        newItem[kSecValueData as String] = data
        newItem[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(newItem as CFDictionary, nil)
        guard status == errSecSuccess else { throw HomeAssistantError.keychain(status) }
    }

    static func remove() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw HomeAssistantError.keychain(status) }
    }
}

struct HomeAssistantClient: Sendable {
    let credentials: ServerCredentials

    func validateConnection() async throws {
        struct Status: Decodable { let message: String }
        let data = try await request(path: ["api"], directoryHint: .isDirectory)
        guard (try? JSONDecoder().decode(Status.self, from: data).message) == "API running." else {
            throw HomeAssistantError.unexpectedResponse
        }
    }

    func states() async throws -> [Entity] {
        try await changedStates(path: ["api", "states"])
    }

    func services() async throws -> EntityServiceCatalog {
        let data = try await request(path: ["api", "services"])
        return try EntityServiceCatalog(data: data)
    }

    func send(_ call: EntityServiceCall) async throws -> [Entity] {
        try await changedStates(path: ["api", "services", call.domain, call.service], body: call.body)
    }

    func send(_ action: DeviceAction, to entity: Entity) async throws -> [Entity] {
        var body: [String: Any] = ["entity_id": entity.id]
        if let (key, value) = action.parameter { body[key] = value }
        return try await changedStates(path: ["api", "services", entity.domain, action.service],
                                       body: JSONSerialization.data(withJSONObject: body))
    }

    func turnOffAllLights() async throws -> [Entity] {
        try await changedStates(path: ["api", "services", "light", "turn_off"],
                                body: JSONSerialization.data(withJSONObject: ["entity_id": "all"]))
    }

    private func changedStates(path: [String], body: Data? = nil) async throws -> [Entity] {
        let data = try await request(path: path, body: body)
        do { return try JSONDecoder().decode([Entity].self, from: data) }
        catch { throw HomeAssistantError.unexpectedResponse }
    }

    private func request(path: [String], body: Data? = nil, directoryHint: URL.DirectoryHint = .notDirectory) async throws -> Data {
        let base = path.dropLast().reduce(credentials.url) { $0.appending(path: $1, directoryHint: .isDirectory) }
        let url = base.appending(path: path.last!, directoryHint: directoryHint)
        var request = URLRequest(url: url)
        request.setValue("Bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, status) = try await HomeAssistantHTTP.send(request)
        try HomeAssistantHTTP.check(status)
        return data
    }
}

enum HomeAssistantHTTP {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private static let liveSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    static func webSocket(at url: URL, live: Bool) -> URLSessionWebSocketTask {
        (live ? liveSession : session).webSocketTask(with: url)
    }

    static func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw HomeAssistantError.unexpectedResponse }
        return (data, response.statusCode)
    }

    static func check(_ status: Int) throws {
        switch status {
        case 200...299: return
        case 300...399: throw HomeAssistantError.redirect
        case 401: throw HomeAssistantError.invalidAccessToken
        case 403: throw HomeAssistantError.unauthorized
        default: throw HomeAssistantError.server(status)
        }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
