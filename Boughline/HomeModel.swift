import Foundation
import Observation

@MainActor @Observable
final class HomeModel {
    enum Link {
        case checking, online, offline(String)
    }

    private(set) var server: URL?
    private(set) var remoteAccess: RemoteAccess?
    private(set) var endpoint: URL?
    private(set) var endpointRevision = 0
    private(set) var entities: [String: Entity] = [:]
    private(set) var catalog: [Entity.ID: Entity]?
    private(set) var catalogError: String?
    private(set) var entityNames: [Entity.ID: String] = [:]
    @ObservationIgnored private var resolvedEntityNames: Set<Entity.ID> = []
    private(set) var hasStateSnapshot = false
    private(set) var recommendationSources: HomeRecommendationSources?
    private(set) var accessoryUsage: [Entity.ID: AccessoryUse] = [:]
    private(set) var dashboard = Dashboard()
    private(set) var layoutRevision = 0
    private(set) var link: Link = .checking
    private(set) var pending: Set<String> = []
    private(set) var lightEdits: [Entity.ID: LightEditQueue] = [:]
    private(set) var serviceCatalog: EntityServiceCatalog?
    private(set) var isTurningOffAllLights = false
    private(set) var sessionID = UUID()
    private(set) var startupError: String?
    var commandError: String?
    private(set) var dashboardSync: DashboardSyncState?
    private(set) var dashboardConflict: SyncedDashboard?
    private(set) var dashboardSyncError: String?
    private var dashboardSyncOperation: UUID?
    private var dashboardStorageID: UUID?

    private var credentials: ServerCredentials?
    private var tokenRefresh: Task<ServerCredentials, Error>?
    private var refreshID: UUID?
    private var commandRevision = 0
    @ObservationIgnored private var serviceCatalogTask: Task<Void, Error>?
    @ObservationIgnored private var serviceCatalogLoadedAt: ContinuousClock.Instant?
    @ObservationIgnored private var lightEditTasks: [Entity.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var stateMonitorID: UUID?
    @ObservationIgnored private var hasLiveStates = false
    @ObservationIgnored private var liveStateRevision = 0
    @ObservationIgnored private var trackedScope: EntityScope?
    @ObservationIgnored private var discoveredAccessory: Entity.ID?
    @ObservationIgnored private var catalogTask: Task<Void, Never>?

    var discoverableEntities: [Entity.ID: Entity] { catalog ?? entities }

    init() {
        do {
            if let credentials = try CredentialStore.load() { activate(credentials) }
        } catch { startupError = error.localizedDescription }
    }

    var isOnline: Bool {
        if case .online = link { return true }
        return false
    }

    var lightsOnCount: Int {
        entities.values.reduce(into: 0) { count, entity in
            if entity.state == "on", entity.id.hasPrefix("light.") { count += 1 }
        }
    }

    var canTurnOffAllLights: Bool {
        isOnline && !isTurningOffAllLights && lightEdits.isEmpty && !pending.contains { $0.hasPrefix("light.") }
    }

    func isCommandPending(for id: Entity.ID) -> Bool {
        pending.contains(id) || lightEdits[id] != nil || (isTurningOffAllLights && id.hasPrefix("light."))
    }

    var needsSignIn: Bool { server != nil && credentials == nil }
    func connect(authorization: HomeAssistantAuthorization, callback: URL, home: URL, remoteAccess: RemoteAccess?) async throws {
        let granted = try await authorization.complete(callback: callback)
        do {
            try await saveConnection(granted, home: home, remoteAccess: remoteAccess)
        } catch {
            if let session = granted.oauth { try? await HomeAssistantAuthorization.revoke(server: granted.url, session: session) }
            throw error
        }
    }

    func saveRemoteAccess(address: String, homeWiFi: String) async throws {
        var updated = try RemoteAccess(address: address, homeWiFi: homeWiFi)
        updated?.preferRemoteWithoutWiFi = remoteAccess?.preferRemoteWithoutWiFi
        let session = sessionID
        if let tokenRefresh { _ = try? await tokenRefresh.value }
        try Task.checkCancellation()
        guard session == sessionID, var stored = credentials else { throw HomeAssistantError.signInRequired }
        guard stored.remoteAccess != updated else { return }
        stored.remoteAccess = updated
        try CredentialStore.save(stored)
        credentials = stored
        remoteAccess = updated
        setEndpoint(updated == nil ? server : nil)
    }

    func setEndpoint(_ url: URL?) {
        guard endpoint != url else { return }
        endpoint = url
        endpointRevision += 1
        catalogTask?.cancel()
        catalogTask = nil
        serviceCatalogTask?.cancel()
        serviceCatalogTask = nil
        stateMonitorID = nil
        refreshID = nil
        hasLiveStates = false
        hasStateSnapshot = false
        liveStateRevision += 1
        link = .checking
    }

    private func saveConnection(_ connection: ServerCredentials, home: URL, remoteAccess: RemoteAccess?) async throws {
        try await HomeAssistantClient(credentials: connection).validateConnection()
        if let tokenRefresh { _ = try? await tokenRefresh.value }
        var granted = connection
        granted.url = home
        granted.remoteAccess = remoteAccess
        if granted.url == server {
            if credentials?.token == connection.token {
                granted.dashboardStorageID = dashboardStorageID
            } else if let owner = dashboardSync?.owner,
                      let remote = try? await HomeAssistantClient(credentials: connection).syncedDashboard(),
                      remote.owner == owner {
                granted.dashboardStorageID = dashboardStorageID
            }
        }
        try Task.checkCancellation()
        try CredentialStore.save(granted)
        let previous = credentials
        let previousEndpoint = endpoint
        activate(granted)
        setEndpoint(connection.url)
        link = .online
        if let previous, let oauth = previous.oauth,
           previous.url != granted.url || oauth.refreshToken != granted.oauth?.refreshToken {
            // Replacement is already saved; an unreachable old server must not undo the sign-in.
            Task { try? await HomeAssistantAuthorization.revoke(server: previousEndpoint ?? previous.url, session: oauth) }
        }
    }

    func disconnect() async throws {
        // A refresh in flight may return a replacement refresh token to revoke instead.
        if let tokenRefresh { _ = try? await tokenRefresh.value }
        let previous = credentials
        let previousEndpoint = endpoint
        try CredentialStore.remove()
        sessionID = UUID()
        layoutRevision = 0
        resetServiceCatalog()
        resetLightEdits()
        credentials = nil
        dashboardStorageID = nil
        resetDashboardSync()
        startupError = nil
        server = nil
        remoteAccess = nil
        setEndpoint(nil)
        accessoryUsage = [:]
        resetEntityStates()
        pending = []
        isTurningOffAllLights = false
        refreshID = nil
        hasLiveStates = false
        link = .checking
        if let previous, let oauth = previous.oauth {
            let session = sessionID
            do { try await HomeAssistantAuthorization.revoke(server: previousEndpoint ?? previous.url, session: oauth) }
            catch {
                if sessionID == session {
                    startupError = String(localized: "Signed out on this device. To revoke the session on Home Assistant, remove it in your profile’s Security settings.")
                }
            }
        }
    }

    private func activate(_ credentials: ServerCredentials) {
        sessionID = UUID()
        layoutRevision = 0
        resetServiceCatalog()
        resetLightEdits()
        resetEntityStates()
        self.credentials = credentials.oauth == nil ? nil : credentials
        dashboardStorageID = credentials.dashboardStorageID
        tokenRefresh?.cancel()
        tokenRefresh = nil
        server = credentials.url
        remoteAccess = credentials.remoteAccess
        setEndpoint(remoteAccess == nil ? credentials.url : nil)
        startupError = nil
        refreshID = nil
        hasLiveStates = false
        pending = []
        isTurningOffAllLights = false
        let usageData = UserDefaults.standard.data(forKey: usageKey(credentials.url))
        accessoryUsage = usageData.flatMap { try? JSONDecoder().decode([Entity.ID: AccessoryUse].self, from: $0) } ?? [:]
        resetDashboardSync()
        if let key = scopedDashboardKey,
           let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode(DashboardSyncCache.self, from: data),
           !saved.dashboard.tabs.isEmpty {
            dashboard = saved.dashboard
            dashboardSync = saved.sync
            return
        }
        let data = UserDefaults.standard.data(forKey: dashboardKey(credentials.url))
        let saved = data.flatMap { try? JSONDecoder().decode(Dashboard.self, from: $0) }
        dashboard = if let saved, !saved.tabs.isEmpty { saved } else { Dashboard() }
    }

    private func resetServiceCatalog() {
        serviceCatalogTask?.cancel()
        serviceCatalogTask = nil
        serviceCatalogLoadedAt = nil
        serviceCatalog = nil
    }

    func loadServiceCatalog() async throws {
        guard credentials != nil else { return }
        if let serviceCatalogLoadedAt, ContinuousClock.now - serviceCatalogLoadedAt < .seconds(300) { return }
        if let serviceCatalogTask { return try await serviceCatalogTask.value }

        let session = sessionID
        let route = endpointRevision
        let task = Task {
            defer { if session == sessionID, route == endpointRevision { serviceCatalogTask = nil } }
            let catalog = try await withClient { try await $0.services() }
            guard session == sessionID, !Task.isCancelled else { return }
            serviceCatalog = catalog
            serviceCatalogLoadedAt = .now
        }
        serviceCatalogTask = task
        try await task.value
    }

    private func resetEntityStates() {
        catalogTask?.cancel()
        catalogTask = nil
        catalog = nil
        entityNames = [:]
        resolvedEntityNames = []
        recommendationSources = nil
        catalogError = nil
        entities = [:]
        trackedScope = nil
        discoveredAccessory = nil
        hasStateSnapshot = false
    }

    func discoverEntities() async {
        guard credentials != nil else { return }
        if let catalogTask { return await catalogTask.value }
        let session = sessionID
        let route = endpointRevision
        let task = Task {
            defer { if session == sessionID, route == endpointRevision { catalogTask = nil } }
            catalogError = nil
            do {
                let states = try await withClient { try await $0.states() }
                guard session == sessionID, !Task.isCancelled else { return }
                var result = Dictionary(states.lazy.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
                if hasStateSnapshot, let discoveredAccessory { result[discoveredAccessory] = entities[discoveredAccessory] }
                catalog = result
            } catch {
                guard session == sessionID, !Task.isCancelled else { return }
                catalogError = error.localizedDescription
            }
        }
        catalogTask = task
        await task.value
    }

    func loadEntityNames(for ids: Set<Entity.ID>) async {
        let missing = ids.subtracting(resolvedEntityNames)
        guard !missing.isEmpty, credentials != nil else { return }
        let session = sessionID
        guard let names = try? await withClient({ try await $0.entityNames(for: missing.sorted()) }),
              session == sessionID, !Task.isCancelled else { return }
        entityNames.merge(names) { _, latest in latest }
        resolvedEntityNames.formUnion(missing)
    }

    func tileName(for id: Entity.ID) -> String {
        entityNames[id] ?? entities[id]?.name ?? id
    }

    var dashboardScope: EntityScope {
        guard let tab = dashboard.selectedTab else { return EntityScope() }
        var scope = tab.entityScope
        if tab.isHome {
            scope.includesLights = true
            if let recommendationSources { scope.ids.formUnion(recommendationSources.ids) }
            let now = Date.now
            for (id, use) in accessoryUsage where use.count >= 2 && use.isRecent(at: now) && !scope.contains(id) {
                scope.ids.insert(id)
            }
        }
        return scope
    }

    func discoverRecommendationSources() async {
        guard credentials != nil else { return }
        let session = sessionID
        guard let states = try? await withClient({ try await $0.states() }),
              session == sessionID, !Task.isCancelled else { return }
        recommendationSources = HomeRecommendationSources(entities: states)
    }

    func recordAccessoryUse(_ id: Entity.ID) {
        guard let server, entities[id]?.isAvailable == true else { return }
        let now = Date.now
        var recent = accessoryUsage.filter { $0.value.isRecent(at: now) }
        var use = recent[id] ?? AccessoryUse()
        use.count = min(use.count + 1, 100)
        use.lastUsed = now
        recent[id] = use
        let mostRecent = recent.sorted { $0.value.lastUsed > $1.value.lastUsed }.prefix(32)
        accessoryUsage = Dictionary(uniqueKeysWithValues: mostRecent.map { ($0.key, $0.value) })
        if let data = try? JSONEncoder().encode(accessoryUsage) {
            UserDefaults.standard.set(data, forKey: usageKey(server))
        }
    }

    func prepareSearchAccessory(_ id: Entity.ID) {
        if entities[id] == nil { entities[id] = catalog?[id] }
    }

    private func apply(_ batch: CompactEntityBatch, in scope: EntityScope) {
        if let added = batch.added {
            for (id, state) in added where scope.contains(id) { putEntity(state.entity(id: id), for: id) }
        }
        if let removed = batch.removed {
            for id in removed where scope.contains(id) { putEntity(nil, for: id) }
        }
        if let changed = batch.changed {
            for (id, delta) in changed where scope.contains(id) {
                if let entity = entities[id], let next = delta.apply(to: entity) { putEntity(next, for: id) }
            }
        }
    }

    private func putEntity(_ value: Entity?, for id: Entity.ID) {
        entities[id] = value
        if id == discoveredAccessory { catalog?[id] = value }
    }

    private func replaceScopedStates(with states: [Entity.ID: Entity]) {
        entities = states
        if let discoveredAccessory { catalog?[discoveredAccessory] = states[discoveredAccessory] }
        hasStateSnapshot = true
    }

    func monitor(scope: EntityScope, searchAccessory: Entity.ID?) async {
        guard !Task.isCancelled, credentials != nil else { return }
        let session = sessionID
        let monitor = UUID()
        stateMonitorID = monitor
        if trackedScope != scope { hasStateSnapshot = false }
        trackedScope = scope
        discoveredAccessory = searchAccessory
        refreshID = nil
        hasLiveStates = false
        defer {
            if stateMonitorID == monitor {
                stateMonitorID = nil
                hasLiveStates = false
            }
        }

        var retryDelay = 1
        while !Task.isCancelled, session == sessionID, stateMonitorID == monitor, credentials != nil {
            do {
                try await withClient { client in
                    try await client.watchStates(in: scope) { [weak self] update in
                        guard let self, !Task.isCancelled, self.sessionID == session,
                              self.stateMonitorID == monitor else { return }
                        self.liveStateRevision += 1
                        switch update {
                        case let .snapshot(states):
                            self.refreshID = nil
                            self.hasLiveStates = true
                            self.replaceScopedStates(with: states)
                            self.link = .online
                        case let .changes(batch):
                            self.apply(batch, in: scope)
                        }
                    }
                }
                return
            } catch {
                guard !Task.isCancelled, session == sessionID, stateMonitorID == monitor else { return }
                if hasLiveStates { retryDelay = 1 }
                hasLiveStates = false
                // Keep REST-only connections usable if a proxy blocks WebSocket upgrades.
                await refresh()
                guard credentials != nil else { return }
                let pause = min(retryDelay, isOnline ? 5 : 20)
                do { try await Task.sleep(for: .seconds(pause)) } catch { return }
                retryDelay = min(retryDelay * 2, 20)
            }
        }
    }

    func refresh() async {
        guard credentials != nil, !hasLiveStates, refreshID == nil else { return }
        let requestID = UUID()
        let revision = commandRevision
        let scope = trackedScope ?? dashboardScope
        refreshID = requestID
        defer { if refreshID == requestID { refreshID = nil } }
        do {
            let states = try await withClient { client in
                if scope.isEmpty {
                    try await client.validateConnection()
                    return [Entity]()
                }
                return try await client.states()
            }
            guard refreshID == requestID, !Task.isCancelled else { return }
            // A snapshot started before a successful command may contain older states.
            if revision == commandRevision {
                let scoped = states.lazy.filter { scope.contains($0.id) }.map { ($0.id, $0) }
                replaceScopedStates(with: Dictionary(scoped, uniquingKeysWith: { _, latest in latest }))
            }
            link = .online
        } catch {
            guard refreshID == requestID, !Task.isCancelled, revision == commandRevision else { return }
            link = .offline(error.localizedDescription)
        }
    }

    func send(_ action: DeviceAction, to id: Entity.ID) async {
        guard let entity = entities[id], entity.isAvailable else { return }
        await runEntityCommand(for: entity) { try await $0.send(action, to: entity) }
    }

    func editLight(_ setting: LightEditQueue.Setting, for id: Entity.ID) {
        guard isOnline, entities[id]?.isAvailable == true,
              lightEdits[id] != nil || !isCommandPending(for: id) else { return }
        lightEdits[id, default: LightEditQueue()].enqueue(setting)
        if lightEditTasks[id] == nil {
            let session = sessionID
            lightEditTasks[id] = Task { await flushLightEdits(for: id, session: session) }
        }
    }

    private func flushLightEdits(for id: Entity.ID, session: UUID) async {
        defer {
            if session == sessionID {
                lightEdits.removeValue(forKey: id)
                lightEditTasks.removeValue(forKey: id)
            }
        }
        while !Task.isCancelled, session == sessionID, let edit = lightEdits[id]?.next {
            if ContinuousClock.now < edit.due {
                do { try await Task.sleep(until: edit.due, clock: .continuous) } catch { return }
                continue
            }
            guard isOnline, let entity = entities[id], entity.isAvailable else { return }
            lightEdits[id]?.begin(edit)
            let sent = await runCommand(named: entity.name, session: session) {
                try await $0.send(edit.setting.action, to: entity)
            }
            guard sent else { return }
            lightEdits[id]?.finish()
        }
    }

    private func resetLightEdits() {
        for task in lightEditTasks.values { task.cancel() }
        lightEditTasks.removeAll()
        lightEdits.removeAll()
    }

    func sendService(_ service: String, to id: Entity.ID, values: [String: String] = [:]) async throws -> Bool {
        // A button or scene that has never been used can legitimately have an unknown state.
        guard let entity = entities[id], isOnline, entity.state != "unavailable",
              !isCommandPending(for: id) else { return false }
        guard let action = serviceCatalog?.action(service, for: entity) else {
            throw HomeAssistantError.actionUnavailable
        }
        let call = try action.call(values: values)
        return await runEntityCommand(for: entity) { try await $0.send(call) }
    }

    @discardableResult
    private func runEntityCommand(for entity: Entity,
                                  _ operation: (HomeAssistantClient) async throws -> [Entity]) async -> Bool {
        let id = entity.id
        guard isOnline, !isCommandPending(for: id) else { return false }
        pending.insert(id)
        let session = sessionID
        defer { if session == sessionID { pending.remove(id) } }
        let sent = await runCommand(named: entity.name, session: session, operation)
        if sent { recordAccessoryUse(id) }
        return sent
    }

    func turnOffAllLights() async {
        guard canTurnOffAllLights else { return }
        isTurningOffAllLights = true
        let session = sessionID
        defer { if session == sessionID { isTurningOffAllLights = false } }
        await runCommand(named: String(localized: "Switch off all lights"), session: session) {
            try await $0.turnOffAllLights()
        }
    }

    @discardableResult
    private func runCommand(named name: String, session: UUID,
                            _ operation: (HomeAssistantClient) async throws -> [Entity]) async -> Bool {
        let route = endpointRevision
        do {
            let revision = liveStateRevision
            let changed = try await withClient(operation)
            guard session == sessionID else { return false }
            commandRevision += 1
            // While subscribed, the ordered stream is authoritative. A delayed HTTP
            // reply must not overwrite a newer event from another client.
            if !hasLiveStates, revision == liveStateRevision {
                for state in changed where trackedScope?.contains(state.id) != false {
                    putEntity(state, for: state.id)
                }
            }
            link = .online
            return true
        } catch is CancellationError {
            return false
        } catch {
            guard session == sessionID, route == endpointRevision, !needsSignIn else { return false }
            commandError = String(localized: "\(name): \(error.localizedDescription)")
            await refresh()
            return false
        }
    }

    private func withClient<T>(_ operation: (HomeAssistantClient) async throws -> T) async throws -> T {
        let session = sessionID
        guard let endpoint else { throw CancellationError() }
        let route = endpointRevision
        var original = try await authorizedCredentials()
        try Task.checkCancellation()
        guard session == sessionID, route == endpointRevision else { throw CancellationError() }
        original.url = endpoint
        do {
            let result = try await operation(HomeAssistantClient(credentials: original))
            guard session == sessionID, route == endpointRevision else { throw CancellationError() }
            return result
        } catch HomeAssistantError.invalidAccessToken where original.oauth != nil {
            // A 401 rejects the request before any device command can run. Don't retry a 403.
            guard session == sessionID, route == endpointRevision else { throw CancellationError() }
            try Task.checkCancellation()
            var fresh = try await authorizedCredentials(rejecting: original.token)
            try Task.checkCancellation()
            guard session == sessionID, route == endpointRevision else { throw CancellationError() }
            fresh.url = endpoint
            let result = try await operation(HomeAssistantClient(credentials: fresh))
            guard session == sessionID, route == endpointRevision else { throw CancellationError() }
            return result
        }
    }

    private func authorizedCredentials(rejecting token: String? = nil) async throws -> ServerCredentials {
        guard let stored = credentials else { throw HomeAssistantError.signInRequired }
        if let tokenRefresh { return try await tokenRefresh.value }
        guard let oauth = stored.oauth, oauth.expiresAt <= .now || token == stored.token else { return stored }

        let session = sessionID
        guard let endpoint else { throw CancellationError() }
        let route = endpointRevision
        let task = Task {
            defer { if session == sessionID { tokenRefresh = nil } }
            do {
                var updated = try await HomeAssistantAuthorization.refresh(server: endpoint, session: oauth)
                updated.url = stored.url
                updated.remoteAccess = stored.remoteAccess
                updated.dashboardStorageID = stored.dashboardStorageID
                guard session == sessionID else { throw CancellationError() }
                try CredentialStore.save(updated)
                credentials = updated
                return updated
            } catch HomeAssistantError.signInRequired {
                guard session == sessionID, route == endpointRevision else { throw CancellationError() }
                // A mistyped remote address may point to a different Home Assistant instance.
                guard endpoint == stored.url else { throw HomeAssistantError.signInRequired }
                try CredentialStore.remove()
                credentials = nil
                resetServiceCatalog()
                let error = HomeAssistantError.signInRequired
                link = .offline(error.localizedDescription)
                throw error
            }
        }
        tokenRefresh = task
        return try await task.value
    }

    func vacuumRooms(for id: Entity.ID) async throws -> [VacuumRoom] {
        try await withClient { try await $0.vacuumRooms(for: id) }
    }

    func vacuumOptionLabels(for entityIDs: [Entity.ID], language: String) async throws -> [Entity.ID: [String: String]] {
        try await withClient { try await $0.vacuumOptionLabels(for: entityIDs, language: language) }
    }

    func recentActivity(for id: Entity.ID) async throws -> [DeviceActivity] {
        try await withClient { try await $0.recentActivity(for: id) }
    }

    func select(_ id: DashboardTab.ID) {
        guard dashboard.selection != id else { return }
        dashboard.selection = id
        saveDashboard()
    }

    func updateDashboard(_ newValue: Dashboard) {
        guard !newValue.tabs.isEmpty else { return }
        dashboard = newValue
        commitLayoutChange()
    }

    func addEntity(_ id: Entity.ID, as placement: DashboardEntityPlacement, to destination: DashboardDestination) -> Bool {
        guard dashboard.addEntity(id, as: placement, to: destination) else { return false }
        commitLayoutChange()
        return true
    }

    private func commitLayoutChange() {
        dashboard.selection = dashboard.selectedTab?.id
        layoutRevision += 1
        if dashboardSync != nil { dashboardSync?.pending = DashboardSyncState.newRevision() }
        saveDashboard()
    }

    private func saveDashboard() {
        guard let server else { return }
        if let key = scopedDashboardKey, dashboardSync != nil || UserDefaults.standard.data(forKey: key) != nil {
            let cache = DashboardSyncCache(dashboard: dashboard, sync: dashboardSync)
            if let data = try? JSONEncoder().encode(cache) { UserDefaults.standard.set(data, forKey: key) }
        } else if let data = try? JSONEncoder().encode(dashboard) {
            UserDefaults.standard.set(data, forKey: dashboardKey(server))
        }
    }

    private func usageKey(_ url: URL) -> String { "accessoryUsage.\(url.absoluteString)" }

    private func dashboardKey(_ url: URL) -> String { "dashboard.\(url.absoluteString)" }
}

extension HomeModel {
    private var scopedDashboardKey: String? {
        dashboardStorageID.map { "dashboard.sync.\($0.uuidString)" }
    }

    private func resetDashboardSync() {
        dashboardSync = nil
        dashboardConflict = nil
        dashboardSyncError = nil
        dashboardSyncOperation = nil
    }

    func enableDashboardSync() async throws {
        let session = sessionID
        let remote = try await withClient { try await $0.syncedDashboard() }
        try checkDashboardSession(session)
        if let stored = credentials, stored.dashboardStorageID == nil {
            var updated = stored
            updated.dashboardStorageID = UUID()
            try CredentialStore.save(updated)
            credentials = updated
            dashboardStorageID = updated.dashboardStorageID
        }
        let hasLocalLayout = layoutRevision > 0 || server.map {
            UserDefaults.standard.data(forKey: dashboardKey($0)) != nil
        } == true || scopedDashboardKey.flatMap { UserDefaults.standard.data(forKey: $0) } != nil

        if remote.revision != nil, hasLocalLayout {
            _ = try remote.dashboard()
            dashboardSync = DashboardSyncState(owner: remote.owner, pending: DashboardSyncState.newRevision())
            dashboardConflict = remote
        } else if let revision = remote.revision {
            let layout = try remote.dashboard()
            dashboardSync = DashboardSyncState(owner: remote.owner, base: revision)
            applySyncedDashboard(layout)
        } else {
            dashboardSync = DashboardSyncState(owner: remote.owner, pending: DashboardSyncState.newRevision())
        }
        dashboardSyncError = nil
        saveDashboard()
    }

    func disableDashboardSync() {
        resetDashboardSync()
        saveDashboard()
    }

    func resolveDashboardConflict(keepLocal: Bool) throws {
        guard let remote = dashboardConflict, dashboardSync?.owner == remote.owner else { return }
        if keepLocal {
            dashboardSync?.base = remote.revision
            dashboardSync?.pending = DashboardSyncState.newRevision()
        } else {
            let layout = try remote.dashboard()
            dashboardSync?.base = remote.revision
            dashboardSync?.pending = nil
            applySyncedDashboard(layout)
        }
        dashboardConflict = nil
        saveDashboard()
    }

    func monitorDashboardSync() async {
        while !Task.isCancelled {
            let revision = layoutRevision
            await syncDashboard()
            // Check for local edits promptly and otherwise poll for remote changes every 20 seconds.
            for _ in 0..<20 {
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
                if revision != layoutRevision { break }
            }
        }
    }

    func syncDashboard() async {
        guard let state = dashboardSync, dashboardConflict == nil, dashboardSyncOperation == nil else { return }
        let session = sessionID
        let operation = UUID()
        dashboardSyncOperation = operation
        defer { if dashboardSyncOperation == operation { dashboardSyncOperation = nil } }
        do {
            let remote: SyncedDashboard
            if state.pending != nil {
                let layout = try encodedDashboardLayout()
                remote = try await withClient { try await $0.saveSyncedDashboard(layout, state: state) }
            } else {
                remote = try await withClient { try await $0.syncedDashboard(knownRevision: state.base) }
            }
            try checkDashboardSession(session)
            guard dashboardSyncOperation == operation else { return }
            guard remote.owner == state.owner else { throw DashboardSyncError.accountChanged }

            if let sent = state.pending, remote.revision == sent {
                dashboardSync?.base = sent
                if dashboardSync?.pending == sent { dashboardSync?.pending = nil }
            } else if remote.revision != state.base || state.pending != nil {
                if dashboardSync?.pending != nil {
                    if remote.revision != nil { _ = try remote.dashboard() }
                    dashboardConflict = remote
                } else if remote.revision != nil {
                    let layout = try remote.dashboard()
                    dashboardSync?.base = remote.revision
                    applySyncedDashboard(layout)
                } else {
                    dashboardSync?.base = nil
                    dashboardSync?.pending = DashboardSyncState.newRevision()
                }
            } else {
                dashboardSyncError = nil
                return
            }
            dashboardSyncError = nil
            saveDashboard()
        } catch {
            guard !Task.isCancelled, session == sessionID, dashboardSyncOperation == operation else { return }
            dashboardSyncError = error.localizedDescription
        }
    }

    func createDashboardShare() async throws -> String {
        let session = sessionID
        let layout = try encodedDashboardLayout()
        let code = try await withClient { try await $0.shareDashboard(layout) }
        try checkDashboardSession(session)
        return code
    }

    func importDashboardShare(_ code: String) async throws {
        let session = sessionID
        let layout = try await withClient { try await $0.redeemDashboard(code) }
        try checkDashboardSession(session)
        updateDashboard(layout)
    }

    private func encodedDashboardLayout() throws -> Data {
        var layout = dashboard
        layout.selection = nil
        return try JSONEncoder().encode(layout)
    }

    private func applySyncedDashboard(_ layout: Dashboard) {
        let selection = dashboard.selection
        dashboard = layout
        dashboard.selection = selection
        dashboard.selection = dashboard.selectedTab?.id
        layoutRevision += 1
    }

    private func checkDashboardSession(_ session: UUID) throws {
        try Task.checkCancellation()
        guard session == sessionID, credentials != nil else { throw CancellationError() }
    }
}
