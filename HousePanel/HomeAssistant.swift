import Foundation
import Network
import Security

struct ServerCredentials: Codable, Equatable, Sendable {
    let url: URL
    let token: String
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
    case invalidAddress, httpsRequired, missingToken, unauthorized, redirect, unexpectedResponse
    case server(Int), keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidAddress: "Enter a Home Assistant URL that starts with http:// or https://. Don't include /api."
        case .httpsRequired: "Use HTTPS for addresses outside your local network."
        case .missingToken: "Enter a long-lived access token from your Home Assistant profile."
        case .unauthorized: "Home Assistant refused access. Check that the token is valid and has permission."
        case .redirect: "The server redirected the request. Enter the final Home Assistant URL and try again."
        case .unexpectedResponse: "The server didn't return Home Assistant data. Check the URL."
        case let .server(status): "Home Assistant returned HTTP \(status). Check the server address and try again."
        case let .keychain(status): "Couldn't access the saved connection in Keychain (\(status))."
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

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    func states() async throws -> [Entity] {
        try await request(path: ["api", "states"])
    }

    func send(_ action: DeviceAction, to entity: Entity) async throws -> [Entity] {
        var body: [String: Any] = ["entity_id": entity.id]
        if let (key, value) = action.parameter { body[key] = value }
        return try await request(path: ["api", "services", entity.domain, action.service],
                                 body: JSONSerialization.data(withJSONObject: body))
    }

    private func request(path: [String], body: Data? = nil) async throws -> [Entity] {
        let url = path.reduce(credentials.url) { $0.appending(path: $1, directoryHint: .notDirectory) }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await Self.session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw HomeAssistantError.unexpectedResponse }
        switch response.statusCode {
        case 200...299:
            do { return try JSONDecoder().decode([Entity].self, from: data) }
            catch { throw HomeAssistantError.unexpectedResponse }
        case 300...399: throw HomeAssistantError.redirect
        case 401, 403: throw HomeAssistantError.unauthorized
        default: throw HomeAssistantError.server(response.statusCode)
        }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
