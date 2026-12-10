import SwiftUI

@main
struct BoughlineApp: App {
    @State private var model = HomeModel()

    var body: some Scene {
        WindowGroup {
            DashboardView(model: model)
        }
    }
}

private struct DashboardView: View {
    let model: HomeModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var wifi = HomeWiFiAccess()
    @State private var sheet: Sheet?
    @State private var jump: DashboardJump?
    @State private var isSearchTabSelected = false
    @State private var pendingPlacement: (id: Entity.ID, placement: DashboardEntityPlacement, destination: DashboardDestination)?

    private enum RootTab: Hashable {
        case dashboard(DashboardTab.ID)
        case search
    }

    private enum Sheet: Hashable, Identifiable {
        case connection, sync, editor, editTab(DashboardTab.ID)
        case accessory(Entity.ID, name: String?, modeEntityID: Entity.ID?, fromSearch: Bool)
        var id: Self { self }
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

    private struct TabViewIdentity: Hashable {
        let session: UUID
        let layout: Int
    }

    private var searchAccessoryID: Entity.ID? {
        if case let .accessory(id, _, _, true) = sheet { return id }
        return nil
    }

    private var liveScope: EntityScope {
        if isSearchTabSelected { return EntityScope(ids: searchAccessoryID.map { [$0] } ?? []) }
        return model.dashboardScope
    }

    private var isEditingDashboard: Bool {
        switch sheet {
        case .editor, .editTab: true
        default: false
        }
    }

    var body: some View {
        let wifiTask = scenePhase == .active ? model.remoteAccess.map {
            WiFiTaskKey(remoteAccess: $0, hasPreciseAccess: wifi.hasPreciseAccess)
        } : nil
        let connectionActive = scenePhase == .active && model.endpoint != nil
        let endpointRevision = model.endpointRevision
        let homeActive = connectionActive && !isSearchTabSelected && model.dashboard.selectedTab?.isHome == true
        let recommendationDiscovery = SessionTaskKey(active: homeActive, session: model.sessionID,
                                                      endpointRevision: endpointRevision)
        let monitor = MonitorKey(active: connectionActive,
                                 session: model.sessionID, endpointRevision: endpointRevision,
                                 scope: liveScope, searchAccessory: searchAccessoryID)
        let nameIDs = monitor.active && !isSearchTabSelected && model.hasStateSnapshot
            ? Set(model.entities.keys.filter { monitor.scope.contains($0) }) : []
        let discovery = SessionTaskKey(active: monitor.active && (isEditingDashboard || isSearchTabSelected),
                                       session: monitor.session, endpointRevision: endpointRevision)
        let sync = SessionTaskKey(
            active: monitor.active && model.dashboardSync != nil && !model.needsSignIn && !isEditingDashboard,
            session: monitor.session, endpointRevision: endpointRevision
        )
        ZStack {
            if model.server != nil, let selected = model.dashboard.selectedTab {
                tabs(selected: selected.id)
            } else {
                onboarding
            }
        }
        .onChange(of: scenePhase) { _, phase in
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
        .task(id: monitor) {
            guard monitor.active, model.server != nil else { return }
            await model.monitor(scope: monitor.scope, searchAccessory: monitor.searchAccessory)
        }
        .task(id: nameIDs) {
            await model.loadEntityNames(for: nameIDs)
        }
        .task(id: recommendationDiscovery) {
            if recommendationDiscovery.active, model.recommendationSources == nil {
                await model.discoverRecommendationSources()
            }
        }
        .task(id: sync) {
            if sync.active { await model.monitorDashboardSync() }
        }
        .task(id: discovery) {
            if discovery.active { await model.discoverEntities() }
        }
        .onChange(of: model.needsSignIn, initial: true) { _, expired in
            if expired, sheet == nil { sheet = .connection }
        }
        .onChange(of: model.sessionID) {
            jump = nil
            isSearchTabSelected = false
            pendingPlacement = nil
        }
        .sheet(item: $sheet, onDismiss: placePendingEntity) { route in
            switch route {
            case .connection: ConnectionView(model: model, wifi: wifi)
            case .sync: DashboardSyncView(model: model)
            case .editor: DashboardEditor(model: model)
            case let .editTab(id): DashboardEditor(model: model, startTab: id)
            case let .accessory(id, name, modeEntityID, fromSearch):
                AccessoryDetail(model: model, id: id, name: name, modeEntityID: modeEntityID,
                                addToDashboard: fromSearch ? { destination, placement in
                                    pendingPlacement = (id, placement, destination)
                                    sheet = nil
                                } : nil)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .commandErrorAlert(model)
            }
        }
        .commandErrorAlert(model, enabled: sheet == nil)
    }

    private func tabs(selected: DashboardTab.ID) -> some View {
        TabView(selection: Binding<RootTab>(
            get: { isSearchTabSelected ? .search : .dashboard(selected) },
            set: { tab in
                switch tab {
                case .search:
                    isSearchTabSelected = true
                    jump = nil
                case let .dashboard(id):
                    isSearchTabSelected = false
                    if model.dashboard.selectedTab?.id != id { jump = nil }
                    model.select(id)
                }
            }
        )) {
            ForEach(model.dashboard.tabs) { tab in
                Tab(tab.name, systemImage: tab.icon, value: RootTab.dashboard(tab.id)) {
                    NavigationStack {
                        DashboardPage(model: model, tabID: tab.id, jump: $jump,
                                      recommendationsActive: scenePhase == .active && !isSearchTabSelected && selected == tab.id) {
                            sheet = .editTab(tab.id)
                        } showAccessory: { id, name, modeEntityID in
                            model.recordAccessoryUse(id)
                            sheet = .accessory(id, name: name, modeEntityID: modeEntityID, fromSearch: false)
                        } openLink: { destination in
                            jump = DashboardJump(destination: destination)
                            model.select(destination.tabID)
                        }
                        .navigationBarTitleDisplayMode(.large)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Menu {
                                    Button("Edit this tab", systemImage: "square.and.pencil") { sheet = .editTab(tab.id) }
                                    Button("Edit dashboard", systemImage: "square.grid.2x2") { sheet = .editor }
                                    Button {
                                        sheet = .sync
                                    } label: {
                                        Label("Dashboard sync", systemImage: model.dashboardConflict == nil
                                              ? "arrow.trianglehead.clockwise" : "exclamationmark.triangle")
                                    }
                                    Button("Connection settings", systemImage: "gearshape") { sheet = .connection }
                                } label: {
                                    Label("Dashboard options", systemImage: "ellipsis")
                                        .labelStyle(.iconOnly)
                                }
                            }
                        }
                    }
                }
            }
            Tab(value: RootTab.search, role: .search) {
                EntitySearchView(model: model) { id in
                    model.prepareSearchAccessory(id)
                    model.recordAccessoryUse(id)
                    sheet = .accessory(id, name: nil, modeEntityID: nil, fromSearch: true)
                }
            }
        }
        .tabViewStyle(.tabBarOnly)
        .tabViewSearchActivation(.searchTabSelection)
        // Native tabs retain their page hosts. Recreate them after a layout commit, not a state refresh.
        .id(TabViewIdentity(session: model.sessionID, layout: model.layoutRevision))
    }

    private func placePendingEntity() {
        guard let pending = pendingPlacement else { return }
        pendingPlacement = nil
        // A layout commit replaces the native tabs. Wait for the Search sheet to finish dismissing first.
        guard model.addEntity(pending.id, as: pending.placement, to: pending.destination) else { return }
        jump = DashboardJump(destination: pending.destination)
        isSearchTabSelected = false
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
                    Text("Connect to Home Assistant to put the devices and readings you use most in one place.")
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

private struct DashboardJump: Identifiable {
    let id = UUID()
    let destination: DashboardDestination
}

private struct DashboardPage: View {
    let model: HomeModel
    let tabID: DashboardTab.ID
    @Binding var jump: DashboardJump?
    let recommendationsActive: Bool
    let editTab: () -> Void
    let showAccessory: (Entity.ID, String?, Entity.ID?) -> Void
    let openLink: (DashboardDestination) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let tab = model.dashboard.tabs.first(where: { $0.id == tabID }) {
            page(tab).navigationTitle(tab.name)
        }
    }

    private var activeJump: DashboardJump? {
        guard model.dashboard.selectedTab?.id == tabID, jump?.destination.tabID == tabID else { return nil }
        return jump
    }

    private func page(_ tab: DashboardTab) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if let overview = tab.lightsOverview,
                       overview.rule.map({ $0.isVisible(state: model.entities[$0.entityID]?.state) }) ?? true {
                        LightsOverviewBadge(model: model, name: overview.name ?? LightsOverviewOptions.title)
                    }
                    if tab.isHome, recommendationsActive, model.hasStateSnapshot {
                        TimelineView(.periodic(from: .now, by: 60)) { context in
                            recommendations(tab: tab, sources: model.recommendationSources ?? HomeRecommendationSources(),
                                            now: context.date)
                        }
                    }
                    if tab.lightsOverview == nil, tab.sections.count == 1, let section = tab.sections.first, section.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            heading(section.name)
                            ContentUnavailableView {
                                Label("Make this tab yours", systemImage: "square.grid.2x2")
                            } description: {
                                Text("Add sections to organize your devices, readings, and links.")
                            } actions: {
                                Button("Add sections or tiles", systemImage: "plus", action: editTab)
                                    .buttonStyle(.glass)
                            }
                        }
                        .id(section.id)
                    } else {
                        ForEach(tab.sections) { section in
                            group(section, showTimelyStatus: tab.isHome && recommendationsActive).id(section.id)
                        }
                    }
                }
                .frame(maxWidth: 830)
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
                .id(tab.id)
            }
            .task(id: activeJump?.id) {
                guard let jump = activeJump else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                    reader.scrollTo(jump.destination.sectionID ?? tab.id, anchor: .top)
                }
            }
        }
        .refreshable {
            await model.refresh()
            if tab.isHome, recommendationsActive { await model.discoverRecommendationSources() }
        }
        .background { HomeWallpaper() }
    }

    @ViewBuilder
    private func recommendations(tab: DashboardTab, sources: HomeRecommendationSources, now: Date) -> some View {
        let tiles = HomeRecommendation.ranked(entities: model.entities, sources: sources,
                                             usage: model.accessoryUsage, tab: tab, now: now)
        if !tiles.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                heading(String(localized: "Recommended"))
                LazyVGrid(columns: tileColumns, spacing: 10) {
                    ForEach(tiles) { tile in
                        if let entity = model.entities[tile.id] {
                            accessory(tile.id, name: nil, modeEntityID: nil,
                                      subtitle: tile.subtitle(for: entity, locale: locale))
                        }
                    }
                }
            }
        }
    }

    private var tileColumns: [GridItem] {
        [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 280 : 148), spacing: 10)]
    }

    private func group(_ section: DashboardSection, showTimelyStatus: Bool) -> some View {
        let entities = model.entities
        func isVisible(_ target: DashboardTileKey) -> Bool {
            guard let rule = section.visibility?[target] else { return true }
            return rule.isVisible(state: entities[rule.entityID]?.state)
        }
        let badges = section.visibility?.isEmpty == false ? section.badges.filter { isVisible(.badge($0)) } : section.badges
        let tiles = section.visibility?.isEmpty == false ? section.tiles.filter { isVisible($0.id) } : section.tiles

        return VStack(alignment: .leading, spacing: 12) {
            heading(section.name)
            if !badges.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 8) {
                        ForEach(badges, id: \.self) { id in
                            let entity = entities[id]
                            EntityBadge(entity: entity, id: id, name: section.tileNames?[.badge(id)] ?? model.tileName(for: id))
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .accessibilityLabel("Readings")
            }
            if !tiles.isEmpty {
                LazyVGrid(columns: tileColumns, spacing: 10) {
                    ForEach(tiles) { tile in
                        let name = section.tileNames?[tile.id]
                        switch tile {
                        case let .entity(id):
                            let mode = section.vacuumModeSources?[id]
                            if showTimelyStatus, let entity = entities[id], let sources = model.recommendationSources,
                               sources.printers[id] != nil || sources.waste.contains(id) {
                                TimelineView(.periodic(from: .now, by: 60)) { context in
                                    let subtitle = HomeRecommendation.timely(for: entity, entities: entities,
                                        sources: sources, now: context.date)?.subtitle(for: entity, locale: locale)
                                    accessory(id, name: name, modeEntityID: mode, subtitle: subtitle)
                                }
                            } else {
                                accessory(id, name: name, modeEntityID: mode)
                            }
                        case let .link(destination):
                            if let target = destination.describe(in: model.dashboard.tabs) {
                                linkTile(title: name ?? target.title, subtitle: target.subtitle, symbol: target.symbol) { openLink(destination) }
                            }
                        case let .progress(progress):
                            let entity = entities[progress.entityID]
                            let start = progress.eta?.startEntityID.flatMap { entities[$0]?.state }
                            let reading = entity.flatMap { progress.reading(for: $0.state, unit: $0.attributes.unit, startState: start) }
                            ProgressTile(name: name ?? model.tileName(for: progress.entityID), reading: reading, isETA: progress.eta != nil)
                        }
                    }
                }
            }
            if section.isEmpty {
                Text("No tiles yet").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func accessory(_ id: Entity.ID, name: String?, modeEntityID: Entity.ID?, subtitle: String? = nil) -> some View {
        if let entity = model.entities[id] {
            AccessoryTile(entity: entity, name: name ?? model.tileName(for: id), online: model.isOnline, busy: model.isCommandPending(for: id), subtitle: subtitle) {
                showAccessory(id, name, modeEntityID)
            } send: { action in
                Task { await model.send(action, to: id) }
            }
        } else {
            VStack(alignment: .leading, spacing: 3) {
                Label(name ?? id, systemImage: "questionmark.circle")
                    .font(.subheadline.weight(.semibold))
                let message: LocalizedStringKey = model.isOnline && model.hasStateSnapshot
                    ? "Entity not found" : "Waiting for Home Assistant"
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
            .background(.regularMaterial, in: .rect(cornerRadius: 22))
        }
    }

    private func linkTile(title: String, subtitle: String, symbol: String, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.body.weight(.medium))
                    .frame(width: 38, height: 38)
                    .foregroundStyle(.tint)
                    .background(Color.accentColor.opacity(0.10), in: .circle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
            .background(.regularMaterial, in: .rect(cornerRadius: 22))
            .contentShape(.rect(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open \(title)")
        .accessibilityValue(subtitle)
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
