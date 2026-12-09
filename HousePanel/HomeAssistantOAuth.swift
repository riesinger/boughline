import CryptoKit
import Foundation

struct OAuthSession: Codable, Equatable, Sendable {
    let refreshToken: String
    let expiresAt: Date
}

struct HomeAssistantAuthorization: Sendable {
    // Home Assistant recognizes this built-in native callback without a metadata host or relay.
    static let callbackScheme = "homeassistant"
    private static let callbackHost = "auth-callback"
    private static let clientID = "https://home-assistant.io/iOS"

    let url: URL
    private let server: URL
    private let state: String
    private let verifier: String

    static func prepare(address: String) async throws -> Self {
        let server = try ServerAddress.parse(address)
        let metadataURL = server.appending(path: ".well-known/oauth-authorization-server", directoryHint: .notDirectory)
        let (data, status) = try await HomeAssistantHTTP.send(URLRequest(url: metadataURL))
        if status != 404 { try HomeAssistantHTTP.check(status) }
        guard status != 404, let metadata = try? JSONDecoder().decode(Metadata.self, from: data),
              metadata.challengeMethods.contains("S256") else { throw HomeAssistantError.oauthUnsupported }
        return try Self(server: server)
    }

    private init(server: URL) throws {
        self.server = server
        state = Self.randomParameter()
        verifier = Self.randomParameter()
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        var parts = URLComponents(url: server.appending(path: "auth/authorize"), resolvingAgainstBaseURL: false)
        parts?.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: Self.clientID),
            URLQueryItem(name: "redirect_uri", value: "\(Self.callbackScheme)://\(Self.callbackHost)"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        guard let url = parts?.url else { throw HomeAssistantError.invalidAddress }
        self.url = url
    }

    func complete(callback: URL) async throws -> ServerCredentials {
        guard let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              parts.scheme == Self.callbackScheme, parts.host == Self.callbackHost, parts.path.isEmpty,
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              let items = parts.queryItems,
              items.filter({ $0.name == "state" }).map(\.value) == [state] else {
            throw HomeAssistantError.invalidCallback
        }
        if items.contains(where: { $0.name == "error" }) { throw HomeAssistantError.signInRejected }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes.first?.value, !code.isEmpty else {
            throw HomeAssistantError.invalidCallback
        }
        return try await Self.requestToken(server: server, fields: [
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "code_verifier", value: verifier),
        ])
    }

    static func refresh(server: URL, session: OAuthSession) async throws -> ServerCredentials {
        try await requestToken(server: server, fields: [
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: session.refreshToken),
        ], existing: session)
    }

    static func revoke(server: URL, session: OAuthSession) async throws {
        let (_, status) = try await submit(server: server, path: "auth/revoke", fields: [
            URLQueryItem(name: "token", value: session.refreshToken),
        ])
        try HomeAssistantHTTP.check(status)
    }

    private static func requestToken(server: URL, fields: [URLQueryItem], existing: OAuthSession? = nil) async throws -> ServerCredentials {
        let (data, status) = try await submit(server: server, path: "auth/token",
                                              fields: fields + [URLQueryItem(name: "client_id", value: clientID)])
        if status == 400 || status == 403, let failure = try? JSONDecoder().decode(TokenError.self, from: data) {
            if existing == nil { throw HomeAssistantError.signInRejected }
            if ["invalid_grant", "invalid_client", "access_denied"].contains(failure.error) {
                throw HomeAssistantError.signInRequired
            }
        }
        try HomeAssistantHTTP.check(status)
        guard let response = try? JSONDecoder().decode(TokenResponse.self, from: data),
              response.tokenType.lowercased() == "bearer", !response.accessToken.isEmpty, response.expiresIn > 0,
              let refreshToken = response.refreshToken ?? existing?.refreshToken, !refreshToken.isEmpty else {
            throw HomeAssistantError.unexpectedResponse
        }
        return ServerCredentials(url: server, token: response.accessToken,
                                 oauth: OAuthSession(refreshToken: refreshToken, expiresAt: .now + response.expiresIn))
    }

    private static func submit(server: URL, path: String, fields: [URLQueryItem]) async throws -> (Data, Int) {
        var form = URLComponents()
        form.queryItems = fields
        // A literal plus in URL query encoding is not equivalent to a plus in form encoding.
        guard let encoded = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B") else {
            throw HomeAssistantError.unexpectedResponse
        }
        var request = URLRequest(url: server.appending(path: path, directoryHint: .notDirectory))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(encoded.utf8)
        return try await HomeAssistantHTTP.send(request)
    }

    private static func randomParameter() -> String {
        base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
    }

    private static func base64URL(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private struct Metadata: Decodable {
        let challengeMethods: [String]
        enum CodingKeys: String, CodingKey { case challengeMethods = "code_challenge_methods_supported" }
    }

    private struct TokenError: Decodable { let error: String }

    private struct TokenResponse: Decodable {
        let accessToken: String
        let refreshToken: String?
        let tokenType: String
        let expiresIn: TimeInterval

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token", refreshToken = "refresh_token", tokenType = "token_type", expiresIn = "expires_in"
        }
    }
}
