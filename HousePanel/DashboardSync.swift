import Foundation

struct DashboardSyncState: Codable {
    let owner: String
    var base: String?
    var pending: String?

    static func newRevision() -> String { UUID().uuidString.lowercased() }
}

struct DashboardSyncCache: Codable {
    let dashboard: Dashboard
    let sync: DashboardSyncState?
}

struct SyncedDashboard: Decodable {
    let owner: String
    let revision: String?
    let layout: Data?

    func dashboard() throws -> Dashboard {
        guard let layout, var dashboard = try? JSONDecoder().decode(Dashboard.self, from: layout),
              !dashboard.tabs.isEmpty,
              Set(dashboard.tabs.map(\.id)).count == dashboard.tabs.count,
              dashboard.tabs.allSatisfy({ Set($0.sections.map(\.id)).count == $0.sections.count }) else {
            throw DashboardSyncError.invalidLayout
        }
        dashboard.removeDanglingLinks()
        return dashboard
    }
}

enum DashboardSyncError: LocalizedError {
    case unavailable, invalidCode, invalidLayout, accountChanged, tooLarge

    var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "Install the House Panel integration on this Home Assistant server.")
        case .invalidCode: String(localized: "This dashboard code is invalid, expired, or already claimed.")
        case .invalidLayout: String(localized: "This dashboard layout could not be read.")
        case .accountChanged: String(localized: "The Home Assistant account for dashboard sync has changed.")
        case .tooLarge: String(localized: "This dashboard is too large to upload.")
        }
    }
}

extension HomeAssistantClient {
    private struct DashboardWrite: Encodable {
        let action: String
        var owner: String?
        var base: String?
        var revision: String?
        var layout: Data?
        var code: String?
    }

    private struct ShareReply: Decodable { let code: String }
    private struct RedeemReply: Decodable { let layout: Data }

    func syncedDashboard(knownRevision: String? = nil) async throws -> SyncedDashboard {
        try await dashboardRequest(knownRevision: knownRevision)
    }

    func saveSyncedDashboard(_ layout: Data, state: DashboardSyncState) async throws -> SyncedDashboard {
        try await dashboardRequest(write: DashboardWrite(action: "save", owner: state.owner,
            base: state.base, revision: state.pending, layout: layout))
    }

    func shareDashboard(_ layout: Data) async throws -> String {
        let reply: ShareReply = try await dashboardRequest(write: DashboardWrite(action: "share", layout: layout))
        return reply.code
    }

    func redeemDashboard(_ code: String) async throws -> Dashboard {
        let reply: RedeemReply = try await dashboardRequest(write: DashboardWrite(action: "redeem", code: code))
        return try SyncedDashboard(owner: "", revision: nil, layout: reply.layout).dashboard()
    }

    private func dashboardRequest<Result: Decodable>(
        knownRevision: String? = nil, write: DashboardWrite? = nil
    ) async throws -> Result {
        let endpoint = credentials.url.appending(path: "api/house_panel/v1/dashboard", directoryHint: .notDirectory)
        guard var url = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw HomeAssistantError.invalidAddress
        }
        if let knownRevision { url.queryItems = [URLQueryItem(name: "revision", value: knownRevision)] }
        guard let endpoint = url.url else { throw HomeAssistantError.invalidAddress }
        var request = URLRequest(url: endpoint)
        request.setValue("Bearer \(credentials.token)", forHTTPHeaderField: "Authorization")
        if let write {
            let body = try JSONEncoder().encode(write)
            guard body.count <= 512 * 1024 else { throw DashboardSyncError.tooLarge }
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, status) = try await HomeAssistantHTTP.send(request)
        if status == 404 { throw DashboardSyncError.unavailable }
        if status == 410, write?.action == "redeem" { throw DashboardSyncError.invalidCode }
        if status == 403, write?.action == "save" { throw DashboardSyncError.accountChanged }
        if status != 409 || write?.action != "save" { try HomeAssistantHTTP.check(status) }
        return try JSONDecoder().decode(Result.self, from: data)
    }
}
