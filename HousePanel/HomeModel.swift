import Foundation
import Observation

struct Dashboard: Codable {
    var tabs: [DashboardTab] = [DashboardTab(name: "Home", icon: .home)]
    var selection: DashboardTab.ID?

    var selectedTab: DashboardTab? { tabs.first { $0.id == selection } ?? tabs.first }
}

struct DashboardTab: Codable, Identifiable {
    var id = UUID()
    var name: String
    var icon: TabIcon = .rooms
    var badges: [String] = []
    var controls: [String] = []
}

enum TabIcon: String, Codable, CaseIterable, Identifiable {
    case home, rooms, living, bedroom, lights, cleaning, shades, outside, readings

    var id: Self { self }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .home: "house"
        case .rooms: "square.grid.2x2"
        case .living: "sofa"
        case .bedroom: "bed.double"
        case .lights: "lightbulb"
        case .cleaning: "robotic.vacuum"
        case .shades: "blinds.horizontal.closed"
        case .outside: "leaf"
        case .readings: "waveform.path"
        }
    }
}

@MainActor @Observable
final class HomeModel {
    enum Link {
        case checking, online, offline(String)
    }

    private(set) var server: URL?
    private(set) var entities: [String: Entity] = [:]
    private(set) var dashboard = Dashboard()
    private(set) var link: Link = .checking
    private(set) var pending: Set<String> = []
    private(set) var sessionID = UUID()
    private(set) var startupError: String?
    var commandError: String?

    private var client: HomeAssistantClient?
    private var refreshID: UUID?
    private var commandRevision = 0

    init() {
        do {
            if let credentials = try CredentialStore.load() { activate(credentials) }
        } catch { startupError = error.localizedDescription }
    }

    var isOnline: Bool {
        if case .online = link { return true }
        return false
    }

    func connect(address: String, token: String) async throws {
        let url = try ServerAddress.parse(address)
        var token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty, client?.credentials.url == url { token = client?.credentials.token ?? "" }
        guard !token.isEmpty else { throw HomeAssistantError.missingToken }
        let credentials = ServerCredentials(url: url, token: token)
        let states = try await HomeAssistantClient(credentials: credentials).states()
        try Task.checkCancellation()
        try CredentialStore.save(credentials)
        activate(credentials)
        replaceEntities(with: states)
        link = .online
    }

    func disconnect() throws {
        try CredentialStore.remove()
        sessionID = UUID()
        client = nil
        server = nil
        entities = [:]
        pending = []
        refreshID = nil
        link = .checking
    }

    private func activate(_ credentials: ServerCredentials) {
        sessionID = UUID()
        client = HomeAssistantClient(credentials: credentials)
        server = credentials.url
        startupError = nil
        refreshID = nil
        pending = []
        let data = UserDefaults.standard.data(forKey: dashboardKey(credentials.url))
        let saved = data.flatMap { try? JSONDecoder().decode(Dashboard.self, from: $0) }
        dashboard = if let saved, !saved.tabs.isEmpty { saved } else { Dashboard() }
    }

    private func replaceEntities(with states: [Entity]) {
        entities = Dictionary(states.lazy.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    }

    func monitor() async {
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(for: .seconds(5)) }
            catch { return }
        }
    }

    func refresh() async {
        guard let client, refreshID == nil else { return }
        let requestID = UUID()
        let revision = commandRevision
        refreshID = requestID
        defer { if refreshID == requestID { refreshID = nil } }
        do {
            let states = try await client.states()
            guard refreshID == requestID, !Task.isCancelled else { return }
            // A snapshot started before a successful command may contain older states.
            if revision == commandRevision { replaceEntities(with: states) }
            link = .online
        } catch {
            guard refreshID == requestID, !Task.isCancelled, revision == commandRevision else { return }
            link = .offline(error.localizedDescription)
        }
    }

    func send(_ action: DeviceAction, to id: Entity.ID) async {
        guard let client, let entity = entities[id], isOnline, entity.isAvailable,
              pending.insert(id).inserted else { return }
        let session = sessionID
        defer { if session == sessionID { pending.remove(id) } }
        do {
            let changed = try await client.send(action, to: entity)
            guard session == sessionID else { return }
            commandRevision += 1
            for state in changed { entities[state.id] = state }
            link = .online
        } catch {
            guard session == sessionID else { return }
            commandError = "\(entity.name): \(error.localizedDescription)"
            await refresh()
        }
    }

    func select(_ id: DashboardTab.ID) {
        guard dashboard.selection != id else { return }
        dashboard.selection = id
        saveDashboard()
    }

    func updateDashboard(_ newValue: Dashboard) {
        guard !newValue.tabs.isEmpty else { return }
        dashboard = newValue
        dashboard.selection = dashboard.selectedTab?.id
        saveDashboard()
    }

    private func saveDashboard() {
        guard let server, let data = try? JSONEncoder().encode(dashboard) else { return }
        UserDefaults.standard.set(data, forKey: dashboardKey(server))
    }

    private func dashboardKey(_ url: URL) -> String { "dashboard.\(url.absoluteString)" }
}
