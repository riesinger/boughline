import CryptoKit
import Foundation
import Observation

extension HomeAssistantClient {
    func frontend() async throws
        -> (panels: [HomeAssistantPanel], user: HomeAssistantUser, settings: HomeAssistantFrontendSettings) {
        try await withWebSocket { socket in
            let panels = try await socket.request([String: HomeAssistantPanel].self, .init(type: "get_panels", id: 1))
            let user = try await socket.request(HomeAssistantUser.self, .init(type: "auth/current_user", id: 2))
            // Older releases lack some of these keys; their defaults match what the frontend assumes.
            var settings = HomeAssistantFrontendSettings()
            if let sidebar = try? await socket.request(StoredValue<SidebarData>.self,
                                                       .init(type: "frontend/get_user_data", id: 3, key: "sidebar")).value {
                settings.sidebar = HomeAssistantSidebar(panelOrder: sidebar.panelOrder ?? [], hiddenPanels: sidebar.hiddenPanels ?? [])
            }
            settings.userDefaultPanel = try? await socket.request(StoredValue<CoreData>.self,
                .init(type: "frontend/get_user_data", id: 4, key: "core")).value?.defaultPanel
            settings.systemDefaultPanel = try? await socket.request(StoredValue<CoreData>.self,
                .init(type: "frontend/get_system_data", id: 5, key: "core")).value?.defaultPanel
            return (panels.values.sorted { $0.urlPath < $1.urlPath }, user, settings)
        }
    }

    /// Returns nil for dashboards that Home Assistant generates, such as an untouched Overview.
    func dashboardConfig(urlPath: String) async throws -> JSONValue? {
        try await withWebSocket { socket in
            do {
                // The default dashboard has no URL path in the configuration API.
                return try await socket.request(JSONValue.self, .init(
                    type: "lovelace/config", id: 1, urlPath: urlPath == LovelaceStore.defaultDashboard ? nil : urlPath, force: false
                ))
            } catch HomeAssistantError.configNotFound {
                return nil
            }
        }
    }
}

private struct StoredValue<Value: Decodable>: Decodable {
    let value: Value?
}

private struct SidebarData: Decodable {
    let panelOrder: [String]?
    let hiddenPanels: [String]?
}

private struct CoreData: Decodable {
    let defaultPanel: String?

    private enum CodingKeys: String, CodingKey {
        case defaultPanel = "default_panel"
    }
}

/// Home Assistant's panels and dashboard configurations for the signed-in user.
@MainActor @Observable
final class LovelaceStore {
    nonisolated static let defaultDashboard = "lovelace"

    private(set) var panels: [HomeAssistantPanel] = []
    private(set) var user: HomeAssistantUser?
    private(set) var settings = HomeAssistantFrontendSettings()
    /// The signed-in user's person entity, for their name and picture.
    private(set) var person: Entity?
    private(set) var dashboards: [String: LovelaceDashboard] = [:]
    private(set) var dashboardErrors: [String: String] = [:]
    private(set) var frontendError: String?
    private(set) var selectedDashboard = LovelaceStore.defaultDashboard
    private(set) var selectedViews: [String: String] = [:]
    /// Changes when a configuration is replaced, so native tab hosts can be rebuilt.
    private(set) var revision = 0

    @ObservationIgnored private let model: HomeModel
    @ObservationIgnored private var session: UUID?
    @ObservationIgnored private var server: URL?
    @ObservationIgnored private var cache = Cache()
    @ObservationIgnored private var hasChosenDashboard = false

    init(model: HomeModel) {
        self.model = model
    }

    var dashboard: LovelaceDashboard? { dashboards[selectedDashboard] }

    /// The panel Home Assistant opens first: the user's or the system's default dashboard.
    var defaultPanel: String { settings.defaultPanel(in: panels) }

    /// Dashboards the sidebar shows, with the default first and then in the user's sidebar order.
    var dashboardPanels: [HomeAssistantPanel] {
        let defaultPanel = defaultPanel
        return panels.filter { panel in
            (panel.isDashboard || panel.urlPath == defaultPanel) && panel.isInSidebar(settings.sidebar, defaultPanel: defaultPanel)
        }.sorted { sidebarOrder($0, $1, defaultPanel: defaultPanel) }
    }

    var otherPanels: [HomeAssistantPanel] {
        let defaultPanel = defaultPanel
        let fixed = ["config": 1, "profile": 2]
        return panels.filter { panel in
            guard !panel.isDashboard, panel.urlPath != defaultPanel, panel.urlPath != "notfound" else { return false }
            // Settings and Profile are fixed at the end of the sidebar.
            return fixed[panel.urlPath] != nil || panel.isInSidebar(settings.sidebar, defaultPanel: defaultPanel)
        }.sorted { lhs, rhs in
            let lhsRank = fixed[lhs.urlPath] ?? 0
            let rhsRank = fixed[rhs.urlPath] ?? 0
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            return sidebarOrder(lhs, rhs, defaultPanel: defaultPanel)
        }
    }

    private func sidebarOrder(_ lhs: HomeAssistantPanel, _ rhs: HomeAssistantPanel, defaultPanel: String) -> Bool {
        if lhs.urlPath == defaultPanel { return rhs.urlPath != defaultPanel }
        if rhs.urlPath == defaultPanel { return false }
        let order = settings.sidebar.panelOrder
        switch (order.firstIndex(of: lhs.urlPath), order.firstIndex(of: rhs.urlPath)) {
        case let (lhsIndex?, rhsIndex?): return lhsIndex < rhsIndex
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): break
        }
        if lhs.isDashboard != rhs.isDashboard { return lhs.isDashboard }
        return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
    }

    var dashboardTitle: String {
        panels.first { $0.urlPath == selectedDashboard }?.displayTitle ?? dashboard?.title ?? String(localized: "Overview")
    }

    var hasDashboard: Bool { dashboard != nil }

    /// Restores the last known configuration so the dashboard appears before Home Assistant answers.
    func activate() {
        guard session != model.sessionID else { return }
        session = model.sessionID
        server = model.server
        panels = []
        user = nil
        settings = HomeAssistantFrontendSettings()
        person = nil
        dashboards = [:]
        dashboardErrors = [:]
        frontendError = nil
        selectedDashboard = Self.defaultDashboard
        hasChosenDashboard = false
        selectedViews = [:]
        revision += 1
        guard let server else {
            Cache.removeAll()
            cache = Cache()
            return
        }
        cache = Cache.load(for: server) ?? Cache()
        panels = cache.panels
        user = cache.user
        settings = cache.settings ?? HomeAssistantFrontendSettings()
        person = cache.person
        // Like the web frontend, every launch starts on Home Assistant's default dashboard.
        selectedDashboard = defaultPanel
        selectedViews = cache.selectedViews
        for (path, config) in cache.dashboards {
            dashboards[path] = LovelaceDashboard(urlPath: path, config: config.value)
        }
    }

    func refresh() async {
        activate()
        guard model.server != nil, !model.needsSignIn else { return }
        let session = model.sessionID
        // Without cached panels, the default dashboard is only known once Home Assistant answers.
        let loadsEarly = !panels.isEmpty
        let early = selectedDashboard
        async let frontend: Void = loadFrontend(session: session)
        async let dashboard: Void = loadsEarly ? loadDashboard(early, session: session) : ()
        _ = await (frontend, dashboard)
        guard session == model.sessionID, !Task.isCancelled else { return }
        if !hasChosenDashboard { selectedDashboard = defaultPanel }
        if !loadsEarly || selectedDashboard != early { await loadDashboard(selectedDashboard, session: session) }
    }

    func selectDashboard(_ path: String) async {
        guard path != selectedDashboard else { return }
        selectedDashboard = path
        hasChosenDashboard = true
        if dashboards[path] == nil { await loadDashboard(path, session: model.sessionID) }
    }

    func selectView(_ id: String) {
        guard selectedViews[selectedDashboard] != id else { return }
        selectedViews[selectedDashboard] = id
        cache.selectedViews = selectedViews
        save()
    }

    private func loadFrontend(session: UUID) async {
        do {
            let frontend = try await model.withClient { try await $0.frontend() }
            guard session == model.sessionID, !Task.isCancelled else { return }
            if panels != frontend.panels { panels = frontend.panels }
            if user != frontend.user { user = frontend.user }
            if settings != frontend.settings { settings = frontend.settings }
            frontendError = nil
            cache.panels = frontend.panels
            cache.user = frontend.user
            cache.settings = frontend.settings
            save()
            await loadPerson(for: frontend.user, session: session)
        } catch {
            guard session == model.sessionID, !Task.isCancelled else { return }
            frontendError = error.localizedDescription
        }
    }

    /// Person entities are only linked to users by an attribute, so read them once instead of streaming them.
    private func loadPerson(for user: HomeAssistantUser, session: UUID) async {
        guard let people = try? await model.withClient({ try await $0.states(in: EntityScope(domains: ["person"])) }),
              session == model.sessionID, !Task.isCancelled else { return }
        let match = people.values.first { $0.attributes.userID == user.id }
        if person != match { person = match }
        cache.person = match
        save()
    }

    private func loadDashboard(_ path: String, session: UUID) async {
        // Panels that aren't Lovelace dashboards, such as the Home dashboard, are shown by the web frontend.
        if let panel = panels.first(where: { $0.urlPath == path }), !panel.isDashboard {
            dashboardErrors[path] = nil
            guard dashboards[path] == nil else { return }
            dashboards[path] = LovelaceDashboard(urlPath: path, config: nil)
            revision += 1
            return
        }
        do {
            let config = try await model.withClient { try await $0.dashboardConfig(urlPath: path) }
            guard session == model.sessionID, !Task.isCancelled else { return }
            dashboardErrors[path] = nil
            // Avoid rebuilding tab hosts when a refresh returns the same configuration.
            guard cache.dashboards[path] != CachedConfig(value: config) || dashboards[path] == nil else { return }
            dashboards[path] = LovelaceDashboard(urlPath: path, config: config)
            revision += 1
            cache.dashboards[path] = CachedConfig(value: config)
            save()
        } catch {
            guard session == model.sessionID, !Task.isCancelled else { return }
            dashboardErrors[path] = error.localizedDescription
        }
    }

    private func save() {
        guard let server, session == model.sessionID else { return }
        cache.save(for: server)
    }

    private struct CachedConfig: Codable, Equatable {
        let value: JSONValue?
    }

    private struct Cache: Codable {
        var panels: [HomeAssistantPanel] = []
        var user: HomeAssistantUser?
        var dashboards: [String: CachedConfig] = [:]
        var settings: HomeAssistantFrontendSettings?
        var person: Entity?
        var selectedViews: [String: String] = [:]

        private static var directory: URL {
            URL.cachesDirectory.appending(path: "Lovelace", directoryHint: .isDirectory)
        }

        private static func file(for server: URL) -> URL {
            let digest = SHA256.hash(data: Data(server.absoluteString.utf8))
            let name = digest.map { String(format: "%02x", $0) }.joined()
            return directory.appending(path: "\(name).json", directoryHint: .notDirectory)
        }

        static func load(for server: URL) -> Cache? {
            guard let data = try? Data(contentsOf: file(for: server)) else { return nil }
            return try? JSONDecoder().decode(Cache.self, from: data)
        }

        func save(for server: URL) {
            guard let data = try? JSONEncoder().encode(self) else { return }
            try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            try? data.write(to: Self.file(for: server), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }

        static func removeAll() {
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
