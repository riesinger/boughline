import Foundation
import UIKit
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
    /// Live states for the scope on screen.
    private(set) var entities: [String: Entity] = [:]
    /// The last known state of every entity shown before: live states merged over the ones cached at the last launch.
    /// Dashboards render these so tiles appear immediately; ``isAssumed(_:)`` tells whether one is confirmed live.
    private(set) var states: [String: Entity] = [:]
    /// Entities whose state arrived live while the app has been in the foreground and connected.
    private var confirmed: Set<Entity.ID> = []
    /// Home Assistant's latest results for core visibility conditions, also cached for the next launch.
    private(set) var conditionResults: [JSONValue: Bool] = [:]
    private(set) var catalog: [Entity.ID: Entity]?
    private(set) var catalogError: String?
    private(set) var hasStateSnapshot = false
    private(set) var link: Link = .checking
    private(set) var pending: Set<String> = []
    private(set) var lightEdits: [Entity.ID: LightEditQueue] = [:]
    private(set) var serviceCatalog: EntityServiceCatalog?
    private(set) var sessionID = UUID()
    private(set) var startupError: String?
    private(set) var stateTranslations = StateTranslations()
    /// Registry names for entities whose cards compose their name from device, area or floor.
    private(set) var nameRegistry: NameRegistry?
    /// Home Assistant's persistent notifications by ID, streamed while the app is in the foreground.
    private(set) var notifications: [String: PersistentNotification] = [:]
    /// Map entities of the vacuums opened this session, most likely first.
    private(set) var vacuumMaps: [Entity.ID: [Entity.ID]] = [:]
    /// View background images loaded this session, so pages show them from their first frame.
    var viewBackgrounds: [LovelaceBackground: UIImage] = [:]
    var commandError: String?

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
    @ObservationIgnored private var translatedEntities: Set<Entity.ID> = []
    @ObservationIgnored private var stateCacheTask: Task<Void, Never>?
    @ObservationIgnored private var hasComponentTranslations = false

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

    func isCommandPending(for id: Entity.ID) -> Bool {
        pending.contains(id) || lightEdits[id] != nil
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
        resetServiceCatalog()
        resetLightEdits()
        credentials = nil
        startupError = nil
        server = nil
        remoteAccess = nil
        setEndpoint(nil)
        resetEntityStates()
        StateCache.removeAll()
        Task { await PictureCache.shared.removeAll() }
        pending = []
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
        resetServiceCatalog()
        resetLightEdits()
        resetEntityStates()
        self.credentials = credentials.oauth == nil ? nil : credentials
        tokenRefresh?.cancel()
        tokenRefresh = nil
        server = credentials.url
        let cached = StateCache.load(for: credentials.url)
        states = cached.states
        conditionResults = cached.conditions
        remoteAccess = credentials.remoteAccess
        setEndpoint(remoteAccess == nil ? credentials.url : nil)
        startupError = nil
        refreshID = nil
        hasLiveStates = false
        pending = []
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
        catalogError = nil
        entities = [:]
        states = [:]
        confirmed = []
        conditionResults = [:]
        stateCacheTask?.cancel()
        stateCacheTask = nil
        trackedScope = nil
        discoveredAccessory = nil
        hasStateSnapshot = false
        stateTranslations = StateTranslations()
        nameRegistry = nil
        notifications = [:]
        vacuumMaps = [:]
        viewBackgrounds = [:]
        translatedEntities = []
        hasComponentTranslations = false
    }

    /// Loads registry names for the entities on screen. Devices, areas and floors load once per session.
    func loadNameRegistry(for ids: Set<Entity.ID>) async {
        guard credentials != nil else { return }
        let missing = ids.filter { nameRegistry?.entities[$0] == nil }.sorted()
        guard !missing.isEmpty else { return }
        let session = sessionID
        let includeContext = nameRegistry == nil
        guard let loaded = try? await withClient({ try await $0.nameRegistry(for: missing, includeContext: includeContext) }),
              session == sessionID, !Task.isCancelled else { return }
        var registry = nameRegistry ?? loaded
        if nameRegistry != nil { registry.entities.merge(loaded.entities) { _, new in new } }
        nameRegistry = registry
    }

    /// Loads Home Assistant’s state names once per session, plus integration-specific names for new entities.
    func loadStateTranslations(for ids: Set<Entity.ID>) async {
        guard credentials != nil else { return }
        let session = sessionID
        let language = Self.translationLanguage
        if !hasComponentTranslations {
            if let components = try? await withClient({ try await $0.componentStateTranslations(language: language) }),
               session == sessionID, !Task.isCancelled {
                hasComponentTranslations = true
                stateTranslations.merge(components: components)
            }
        }
        let missing = ids.subtracting(translatedEntities).sorted()
        guard !missing.isEmpty, session == sessionID, !Task.isCancelled,
              let result = try? await withClient({ try await $0.entityStateTranslations(for: missing, language: language) }),
              session == sessionID, !Task.isCancelled else { return }
        translatedEntities.formUnion(missing)
        stateTranslations.merge(keys: result.keys, labels: result.labels)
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
        if states[id] != value { states[id] = value }
        if value != nil, !confirmed.contains(id) { confirmed.insert(id) }
        if id == discoveredAccessory { catalog?[id] = value }
        saveStatesLater()
    }

    private func replaceScopedStates(with snapshot: [Entity.ID: Entity]) {
        entities = snapshot
        if let discoveredAccessory { catalog?[discoveredAccessory] = snapshot[discoveredAccessory] }
        // Entities in scope that are missing from the snapshot no longer exist.
        let scope = trackedScope ?? EntityScope()
        var merged = states.filter { !scope.contains($0.key) }
        merged.merge(snapshot) { _, live in live }
        if merged != states { states = merged }
        let live = Set(snapshot.keys)
        if !live.isSubset(of: confirmed) { confirmed.formUnion(live) }
        hasStateSnapshot = true
        saveStatesLater()
    }

    /// Whether a state shown for this entity is cached rather than received live since the app came to the foreground.
    /// States from another tab stay confirmed: they were live moments ago and refresh as soon as that tab shows.
    func isAssumed(_ id: Entity.ID) -> Bool { !confirmed.contains(id) }

    /// The entity a command acts on: live, or confirmed moments ago on another tab while this one's snapshot loads.
    private func commandTarget(_ id: Entity.ID) -> Entity? {
        entities[id] ?? (confirmed.contains(id) ? states[id] : nil)
    }

    /// States may have changed while the app was in the background or offline.
    func markStatesStale() {
        if !confirmed.isEmpty { confirmed = [] }
    }

    /// Keeps cached states only for entities that a dashboard still shows.
    func pruneStates(keeping ids: Set<Entity.ID>) {
        let kept = states.filter { ids.contains($0.key) || entities[$0.key] != nil }
        guard kept.count != states.count else { return }
        states = kept
        saveStatesLater()
    }

    private func saveStatesLater() {
        guard stateCacheTask == nil, let server else { return }
        let session = sessionID
        // Coalesce bursts of updates into one write.
        stateCacheTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled, session == self.sessionID else { return }
            self.stateCacheTask = nil
            let snapshot = StateCache.Snapshot(states: self.states, conditions: self.conditionResults)
            await Task.detached(priority: .utility) { StateCache.save(snapshot, for: server) }.value
        }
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
                        case let .condition(condition, result):
                            // Without an answer, keep content visible as Boughline did before Home Assistant could tell.
                            let value = result ?? true
                            if self.conditionResults[condition] != value {
                                self.conditionResults[condition] = value
                                self.saveStatesLater()
                            }
                        case let .notifications(update):
                            self.apply(update)
                        }
                    }
                }
                return
            } catch {
                guard !Task.isCancelled, session == sessionID, stateMonitorID == monitor else { return }
                if hasLiveStates { retryDelay = 1 }
                hasLiveStates = false
                markStatesStale()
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
        let scope = trackedScope ?? EntityScope()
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
        guard let entity = commandTarget(id), entity.isAvailable else { return }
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
        guard let entity = commandTarget(id), isOnline, entity.state != "unavailable",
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
        return await runCommand(named: entity.name, session: session, operation)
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

    func withClient<T>(_ operation: (HomeAssistantClient) async throws -> T) async throws -> T {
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

    /// A short-lived access token for the Home Assistant frontend. The refresh token never leaves the app.
    func webAccessToken(force: Bool) async throws -> (token: String, expiresIn: Int) {
        let rejected = force ? credentials?.token : nil
        let fresh = try await authorizedCredentials(rejecting: rejected)
        let lifetime = fresh.oauth.map { Int(max(0, $0.expiresAt.timeIntervalSinceNow)) } ?? 0
        return (fresh.token, lifetime)
    }

    /// Toggles an entity the way Home Assistant's frontend does for tap actions.
    func toggle(_ id: Entity.ID) async {
        guard let entity = commandTarget(id), entity.isAvailable || ["button", "scene", "script"].contains(entity.domain) else { return }
        let service: String
        switch entity.domain {
        case "light", "switch":
            await send(entity.isOn ? .turnOff : .turnOn, to: id)
            return
        case "scene", "script": service = "\(entity.domain).turn_on"
        case "button", "input_button": service = "\(entity.domain).press"
        case "lock": service = entity.state == "locked" ? "lock.unlock" : "lock.lock"
        default: service = "homeassistant.toggle"
        }
        guard let call = try? EntityServiceCall(action: service, data: [:], target: ["entity_id": .string(id)]) else { return }
        await runEntityCommand(for: entity) { try await $0.send(call) }
    }

    /// Calls a service of the entity's own domain, such as `climate.set_temperature`, from the more-info sheet.
    func callService(_ service: String, data: [String: JSONValue] = [:], on id: Entity.ID) async {
        guard let entity = commandTarget(id), entity.state != "unavailable",
              let call = try? EntityServiceCall(action: "\(entity.domain).\(service)", data: data,
                                                target: ["entity_id": .string(id)]) else { return }
        await runEntityCommand(for: entity) { try await $0.send(call) }
    }

    private func apply(_ update: PersistentNotificationUpdate) {
        switch update.type {
        case "current": notifications = update.notifications
        case "removed": for id in update.notifications.keys { notifications[id] = nil }
        default: notifications.merge(update.notifications) { _, latest in latest }
        }
    }

    /// Finds a vacuum's map entities: those dashboard cards pair with it, otherwise image and camera entities on its device.
    func loadVacuumMaps(for id: Entity.ID, hints: [Entity.ID]) async {
        guard vacuumMaps[id] == nil else { return }
        if !hints.isEmpty {
            vacuumMaps[id] = hints
            return
        }
        let session = sessionID
        guard let candidates = try? await withClient({ try await $0.vacuumMapCandidates(for: id) }),
              session == sessionID, !Task.isCancelled else { return }
        vacuumMaps[id] = candidates
    }

    func dismissNotification(_ id: String) async {
        await dismissNotifications(action: "persistent_notification.dismiss", data: ["notification_id": .string(id)],
                                   ids: [id])
    }

    func dismissAllNotifications() async {
        await dismissNotifications(action: "persistent_notification.dismiss_all", data: [:], ids: Array(notifications.keys))
    }

    private func dismissNotifications(action: String, data: [String: JSONValue], ids: [String]) async {
        guard let call = try? EntityServiceCall(action: action, data: data, target: [:]) else { return }
        let session = sessionID
        guard await runCommand(named: String(localized: "Notifications"), session: session, { try await $0.send(call) }),
              session == sessionID else { return }
        // The stream reports the removal too; without it, don't keep showing dismissed notifications.
        for id in ids { notifications[id] = nil }
    }

    /// Runs an action configured on a dashboard card.
    func perform(_ action: String, data: [String: JSONValue], target: [String: JSONValue], name: String) async {
        let call: EntityServiceCall
        do { call = try EntityServiceCall(action: action, data: data, target: target) }
        catch {
            commandError = String(localized: "\(name): \(error.localizedDescription)")
            return
        }
        await runCommand(named: name, session: sessionID) { try await $0.send(call) }
    }
}
