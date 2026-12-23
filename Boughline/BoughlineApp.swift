import SwiftUI

@main
struct BoughlineApp: App {
    @State private var model: HomeModel
    @State private var store: LovelaceStore
    @State private var wallpaper = WallpaperStore()

    init() {
        let model = HomeModel()
        _model = State(initialValue: model)
        _store = State(initialValue: LovelaceStore(model: model))
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model, store: store)
                .environment(wallpaper)
        }
    }
}

/// A page pushed onto a tab: a dashboard subview or a Home Assistant page in the web frontend.
private enum PageRoute: Hashable {
    case subview(dashboard: String, view: String)
    case web(String)
}

private struct RootView: View {
    let model: HomeModel
    let store: LovelaceStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var wifi = HomeWiFiAccess()
    @Environment(WallpaperStore.self) private var wallpaper
    @State private var sheet: Sheet?
    @State private var page: PageRoute?
    @State private var isSearchTabSelected = false
    @State private var confirmation: PendingAction?

    private enum RootTab: Hashable {
        case view(String)
        case web
        case search
    }

    private enum Sheet: Hashable, Identifiable {
        case connection
        case profile
        case notifications
        case accessory(Entity.ID, name: String?, fromSearch: Bool)
        var id: Self { self }
    }

    private struct PendingAction: Identifiable {
        let id = UUID()
        let action: LovelaceAction
        let entity: Entity.ID?
        let name: String
    }

    private struct WiFiTaskKey: Equatable {
        let remoteAccess: RemoteAccess
        let hasPreciseAccess: Bool
    }

    private struct MonitorKey: Equatable {
        let active: Bool
        let session: UUID
        let endpointRevision: Int
        let scope: EntityScope
        let searchAccessory: Entity.ID?
    }

    private struct SessionTaskKey: Equatable {
        let active: Bool
        let session: UUID
        let endpointRevision: Int
    }

    private struct StateCacheKey: Equatable {
        let session: UUID
        let revision: Int
    }

    private struct TranslationTaskKey: Equatable {
        let configuration: SessionTaskKey
        let ids: Set<Entity.ID>
    }

    private struct VacuumMapKey: Equatable {
        let configuration: SessionTaskKey
        let accessory: Entity.ID?
    }

    private struct TabViewIdentity: Hashable {
        let session: UUID
        let revision: Int
        let dashboard: String
    }

    private var searchAccessoryID: Entity.ID? {
        if case let .accessory(id, _, true) = sheet { return id }
        return nil
    }

    private var visibleViews: [LovelaceView] {
        store.dashboard?.visibleViews(for: store.user).filter { !$0.isSubview } ?? []
    }

    private var selectedView: LovelaceView? {
        let views = visibleViews
        let id = store.selectedViews[store.selectedDashboard]
        return views.first { $0.id == id } ?? views.first
    }

    private var pagedView: LovelaceView? {
        if case let .subview(dashboard, id) = page, dashboard == store.selectedDashboard {
            return store.dashboard?.views.first { $0.id == id }
        }
        return nil
    }

    private var namedEntities: Set<Entity.ID> {
        guard !isSearchTabSelected, page == nil || pagedView != nil else { return [] }
        return (pagedView ?? selectedView)?.structuredNameEntities ?? []
    }

    private var accessoryID: Entity.ID? {
        if case let .accessory(id, _, _) = sheet { return id }
        return nil
    }

    /// Stream only the entities in the view on screen and the accessory opened from Search,
    /// plus the map of a vacuum whose sheet is open.
    private var liveScope: EntityScope {
        var scope: EntityScope
        if isSearchTabSelected {
            scope = EntityScope(ids: searchAccessoryID.map { [$0] } ?? [])
        } else if case .web = page {
            scope = EntityScope()
        } else {
            scope = (pagedView ?? selectedView)?.entityScope ?? EntityScope()
        }
        if let accessoryID, let maps = model.vacuumMaps[accessoryID] { scope.ids.formUnion(maps) }
        return scope
    }

    var body: some View {
        let wifiTask = scenePhase == .active ? model.remoteAccess.map {
            WiFiTaskKey(remoteAccess: $0, hasPreciseAccess: wifi.hasPreciseAccess)
        } : nil
        let connectionActive = scenePhase == .active && model.endpoint != nil
        let endpointRevision = model.endpointRevision
        let monitor = MonitorKey(active: connectionActive, session: model.sessionID, endpointRevision: endpointRevision,
                                 scope: liveScope, searchAccessory: searchAccessoryID)
        let configuration = SessionTaskKey(active: connectionActive && !model.needsSignIn, session: model.sessionID,
                                           endpointRevision: endpointRevision)
        let discovery = SessionTaskKey(active: monitor.active && isSearchTabSelected,
                                       session: monitor.session, endpointRevision: endpointRevision)
        ZStack {
            if model.server == nil {
                onboarding
            } else if let dashboard = store.dashboard {
                tabs(dashboard)
            } else {
                loading
            }
        }
        .onChange(of: model.sessionID, initial: true) {
            store.activate()
            page = nil
            isSearchTabSelected = false
            // They show the previous session's user and notifications.
            if sheet == .profile || sheet == .notifications { sheet = nil }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.markStatesStale() }
            if phase != .active, model.remoteAccess != nil {
                model.setEndpoint(nil)
            }
        }
        .task(id: wifiTask) {
            guard let wifiTask, !Task.isCancelled else { return }
            guard wifiTask.hasPreciseAccess, !wifiTask.remoteAccess.homeWiFi.isEmpty else {
                model.setEndpoint(wifiTask.remoteAccess.preferRemoteWithoutWiFi == true ? wifiTask.remoteAccess.url : model.server)
                return
            }
            // Switching between Wi-Fi networks can leave the network path unchanged.
            while !Task.isCancelled {
                let name = await wifi.currentName()
                guard !Task.isCancelled, wifi.hasPreciseAccess,
                      model.remoteAccess == wifiTask.remoteAccess else { return }
                model.setEndpoint(name == wifiTask.remoteAccess.homeWiFi ? model.server : wifiTask.remoteAccess.url)
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
        .task(id: configuration) {
            if configuration.active { await store.refresh() }
        }
        .task(id: monitor) {
            guard monitor.active, model.server != nil else { return }
            await model.monitor(scope: monitor.scope, searchAccessory: monitor.searchAccessory)
        }
        .task(id: discovery) {
            if discovery.active { await model.discoverEntities() }
        }
        .task(id: TranslationTaskKey(configuration: configuration, ids: namedEntities)) {
            // Names composed from device, area or floor need Home Assistant's registries.
            if configuration.active, !namedEntities.isEmpty { await model.loadNameRegistry(for: namedEntities) }
        }
        .task(id: StateCacheKey(session: model.sessionID, revision: store.revision)) {
            // Forget cached states of entities that no dashboard shows anymore.
            guard !store.dashboards.isEmpty else { return }
            let ids = store.dashboards.values.reduce(into: Set<Entity.ID>()) { ids, dashboard in
                for view in dashboard.views { ids.formUnion(view.entityScope.ids) }
            }
            model.pruneStates(keeping: ids)
        }
        .task(id: TranslationTaskKey(configuration: configuration, ids: monitor.scope.ids)) {
            // Home Assistant's state names: once per session, plus integration-specific names for the entities on screen.
            if configuration.active { await model.loadStateTranslations(for: monitor.scope.ids) }
        }
        .task(id: VacuumMapKey(configuration: configuration, accessory: accessoryID)) {
            guard configuration.active, let id = accessoryID, id.hasPrefix("vacuum.") else { return }
            await model.loadVacuumMaps(for: id, hints: store.vacuumMapHints(for: id))
        }
        .onChange(of: model.needsSignIn, initial: true) { _, expired in
            if expired, sheet == nil { sheet = .connection }
        }
        .sheet(item: $sheet) { route in
            switch route {
            case .connection: ConnectionView(model: model, wifi: wifi)
            case .profile:
                ProfileView(model: model, store: store, wifi: wifi) { path in
                    sheet = nil
                    page = .web(path)
                }
            case .notifications:
                NotificationsView(model: model) { path in
                    sheet = nil
                    navigate(to: path)
                }
                .presentationDetents([.medium, .large])
                .commandErrorAlert(model)
            case let .accessory(id, name, fromSearch):
                AccessoryDetail(model: model, id: id, name: name, showsAllActions: fromSearch)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .commandErrorAlert(model)
            }
        }
        .alert(confirmation?.action.confirmation.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Are you sure?"),
               isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
               presenting: confirmation) { pending in
            Button("Cancel", role: .cancel) {}
            Button("Continue") { perform(pending.action, entity: pending.entity, name: pending.name) }
        }
        .commandErrorAlert(model, enabled: sheet == nil)
    }

    // MARK: Tabs

    private func tabs(_ dashboard: LovelaceDashboard) -> some View {
        let selected = selectedView
        return TabView(selection: Binding<RootTab>(
            get: {
                if isSearchTabSelected { return .search }
                if dashboard.isGenerated { return .web }
                return selected.map { .view($0.id) } ?? .web
            },
            set: { tab in
                page = nil
                switch tab {
                case .search: isSearchTabSelected = true
                case .web: isSearchTabSelected = false
                case let .view(id):
                    isSearchTabSelected = false
                    store.selectView(id)
                }
            }
        )) {
            if dashboard.isGenerated || visibleViews.isEmpty {
                Tab(store.dashboardTitle, systemImage: "house", value: RootTab.web) {
                    stack(isActive: !isSearchTabSelected) {
                        HomeAssistantWebPage(model: model, path: "/\(dashboard.urlPath)") { sheet = .connection }
                            .navigationTitle(store.dashboardTitle)
                            .navigationBarTitleDisplayMode(.inline)
                    }
                }
            } else {
                ForEach(Array(visibleViews.enumerated()), id: \.element.id) { offset, view in
                    let symbol = MaterialIcon.symbol(for: view.icon) ?? (offset == 0 ? "house" : "rectangle.grid.2x2")
                    Tab(view.displayTitle(dashboard: dashboard), systemImage: symbol, value: RootTab.view(view.id)) {
                        stack(isActive: !isSearchTabSelected && selected?.id == view.id) {
                            viewPage(view, in: dashboard)
                                .navigationTitle(view.displayTitle(dashboard: dashboard))
                                .navigationBarTitleDisplayMode(.large)
                        }
                    }
                }
            }
            Tab(value: RootTab.search, role: .search) {
                EntitySearchView(model: model) { id in
                    model.prepareSearchAccessory(id)
                    sheet = .accessory(id, name: nil, fromSearch: true)
                }
            }
        }
        .tabViewStyle(.tabBarOnly)
        .tabViewSearchActivation(.searchTabSelection)
        // Native tabs retain their page hosts. Recreate them when Home Assistant returns a new configuration.
        .id(TabViewIdentity(session: model.sessionID, revision: store.revision, dashboard: store.selectedDashboard))
    }

    /// Each tab has its own navigation stack. Only the visible one presents pushed pages.
    private func stack<Content: View>(isActive: Bool, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            content()
                .toolbar { toolbarItems }
                .navigationDestination(item: Binding(
                    get: { isActive ? page : nil },
                    set: { page = $0 }
                )) { route in
                    destination(route)
                }
        }
    }

    @ViewBuilder
    private func destination(_ route: PageRoute) -> some View {
        switch route {
        case let .subview(dashboardPath, id):
            if let dashboard = store.dashboards[dashboardPath], let view = dashboard.views.first(where: { $0.id == id }) {
                viewPage(view, in: dashboard)
                    .navigationTitle(view.displayTitle(dashboard: dashboard))
                    .navigationBarTitleDisplayMode(.inline)
            }
        case let .web(path):
            HomeAssistantWebPage(model: model, path: path) { sheet = .connection }
                .navigationTitle(webTitle(for: path))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(.hidden, for: .tabBar)
                // Edits in the frontend can change the dashboard configuration.
                .onDisappear { Task { await store.refresh() } }
        }
    }

    @ViewBuilder
    private func viewPage(_ view: LovelaceView, in dashboard: LovelaceDashboard) -> some View {
        let webPath = "/\(dashboard.urlPath)/\(view.path ?? String(view.index))"
        if view.isNative {
            LovelaceViewPage(view: view, model: model, user: store.user) { action, entity, name in
                run(action, entity: entity, name: name)
            } openInWeb: {
                page = .web(webPath)
            } refresh: {
                async let states: Void = model.refresh()
                async let configuration: Void = store.refresh()
                _ = await (states, configuration)
            }
        } else {
            HomeAssistantWebPage(model: model, path: webPath) { sheet = .connection }
        }
    }

    private func webTitle(for path: String) -> String {
        guard let route = HomeAssistantRoute(path: path) else { return "" }
        if let panel = store.panels.first(where: { $0.urlPath == route.panel }) { return panel.displayTitle }
        return ""
    }

    /// Notifications and Profile, which the web sidebar pins to its footer, sit beside the options menu.
    /// Home Assistant's Settings live in Profile.
    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        let unread = model.notifications.count
        ToolbarItem(placement: .topBarTrailing) {
            Button("Notifications", systemImage: "bell") { sheet = .notifications }
                .badge(unread)
                .accessibilityIdentifier("toolbar-notifications")
                .accessibilityValue(unread > 0 ? Text("\(unread) notifications") : Text(verbatim: ""))
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            Button { sheet = .profile } label: {
                // The user's own picture, as in the frontend's sidebar.
                EntityPicture(model: model, path: store.person?.picturePath, size: 30) {
                    Image(systemName: "person.crop.circle")
                }
            }
            .accessibilityLabel(Text("Profile"))
            .accessibilityIdentifier("toolbar-profile")
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) { optionsMenu }
    }

    private var optionsMenu: some View {
        Menu {
            if store.dashboardPanels.count > 1 {
                Picker("Dashboard", selection: Binding(
                    get: { store.selectedDashboard },
                    set: { path in
                        page = nil
                        Task { await store.selectDashboard(path) }
                    }
                )) {
                    ForEach(store.dashboardPanels) { panel in
                        Label(panel.displayTitle, systemImage: panel.symbol).tag(panel.urlPath)
                    }
                }
                .pickerStyle(.inline)
            }
            Section {
                ForEach(store.otherPanels.filter { !["config", "profile"].contains($0.urlPath) }) { panel in
                    Button(panel.displayTitle, systemImage: panel.symbol) { page = .web("/\(panel.urlPath)") }
                }
            }
            Section {
                if store.user?.isAdmin == true, store.dashboard?.isGenerated == false {
                    Button("Edit dashboard", systemImage: "square.and.pencil") {
                        let view = (pagedView ?? selectedView).map { $0.path ?? String($0.index) } ?? ""
                        page = .web("/\(store.selectedDashboard)/\(view)?edit=1")
                    }
                }
            }
        } label: {
            Label("Dashboard options", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
        }
    }

    // MARK: Actions

    private func run(_ action: LovelaceAction, entity: Entity.ID?, name: String) {
        if action.confirmation != nil {
            confirmation = PendingAction(action: action, entity: entity, name: name)
        } else {
            perform(action, entity: entity, name: name)
        }
    }

    private func perform(_ action: LovelaceAction, entity: Entity.ID?, name: String) {
        switch action.kind {
        case let .moreInfo(target):
            if let id = target ?? entity { sheet = .accessory(id, name: target == nil ? name : nil, fromSearch: false) }
        case .toggle:
            if let entity { Task { await model.toggle(entity) } }
        case let .navigate(path):
            navigate(to: path)
        case let .url(address):
            if address.hasPrefix("/") { navigate(to: address) }
            else if let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? "") { openURL(url) }
        case let .perform(service, data, target):
            Task { await model.perform(service, data: data, target: target, name: name) }
        case .none, .unsupported:
            break
        }
    }

    private func navigate(to path: String) {
        guard let route = HomeAssistantRoute(path: path) else { return }
        let isDashboard = route.panel == store.selectedDashboard
            || store.panels.contains { $0.urlPath == route.panel && $0.isDashboard }
        guard isDashboard, !route.path.contains("?") else {
            page = .web(route.path)
            return
        }
        Task {
            await store.selectDashboard(route.panel)
            guard let dashboard = store.dashboards[route.panel] else {
                page = .web(route.path)
                return
            }
            guard let view = dashboard.view(matching: route.subpath) else { return }
            if view.isSubview {
                page = .subview(dashboard: route.panel, view: view.id)
            } else {
                page = nil
                isSearchTabSelected = false
                store.selectView(view.id)
            }
        }
    }

    // MARK: Startup

    private var loading: some View {
        Group {
            if let error = store.dashboardErrors[store.selectedDashboard] {
                ContentUnavailableView {
                    Label("Couldn’t load the dashboard", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: error)
                } actions: {
                    Button("Retry") { Task { await store.refresh() } }
                        .buttonStyle(.glassProminent)
                    Button("Connection settings") { sheet = .connection }
                        .buttonStyle(.glass)
                }
            } else {
                ProgressView("Loading dashboard…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { DashboardBackdrop(image: wallpaper.image) }
        .onPhotoBackdrop(wallpaper.image != nil)
    }

    private var onboarding: some View {
        ScrollView {
            ContentUnavailableView {
                Label {
                    Text(verbatim: "Boughline")
                } icon: {
                    Image(.welcomeMark)
                        .resizable()
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .accessibilityHidden(true)
                }
            } description: {
                if let error = model.startupError {
                    Text(error)
                } else {
                    Text("Connect to Home Assistant to use your dashboards natively.")
                }
            } actions: {
                Button("Connect to Home Assistant", systemImage: "link") { sheet = .connection }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
            }
            .padding(.vertical, 40)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .background { HomeWallpaper() }
    }
}

private extension View {
    @MainActor
    func commandErrorAlert(_ model: HomeModel, enabled: Bool = true) -> some View {
        alert("Command failed", isPresented: Binding(
            get: { enabled && model.commandError != nil },
            set: { if !$0 { model.commandError = nil } }
        )) {
            Button("OK", role: .cancel) { model.commandError = nil }
        } message: {
            Text(model.commandError ?? "")
        }
    }
}
