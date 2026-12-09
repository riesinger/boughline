import SwiftUI

@main
struct HousePanelApp: App {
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
    @Environment(\.colorScheme) private var colorScheme
    @State private var sheet: Sheet?

    private enum Sheet: Hashable, Identifiable {
        case connection, editor, editTab(DashboardTab.ID), accessory(Entity.ID)
        var id: Self { self }
    }

    private struct MonitorKey: Equatable {
        let active: Bool
        let session: UUID
    }

    var body: some View {
        ZStack {
            if let server = model.server, let selected = model.dashboard.selectedTab {
                tabs(server: server, selected: selected.id)
            } else {
                onboarding
            }
        }
        .tint(colorScheme == .dark
              ? Color(red: 1, green: 0.72, blue: 0.35)
              : Color(red: 0.58, green: 0.28, blue: 0.04))
        .task(id: MonitorKey(active: scenePhase == .active, session: model.sessionID)) {
            guard scenePhase == .active, model.server != nil else { return }
            await model.monitor()
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .connection: ConnectionView(model: model)
            case .editor: DashboardEditor(model: model)
            case let .editTab(id): DashboardEditor(model: model, startTab: id)
            case let .accessory(id):
                AccessoryDetail(model: model, id: id)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .commandErrorAlert(model)
            }
        }
        .commandErrorAlert(model, enabled: sheet == nil)
    }

    private func tabs(server: URL, selected: DashboardTab.ID) -> some View {
        TabView(selection: Binding(
            get: { selected },
            set: { model.select($0) }
        )) {
            ForEach(model.dashboard.tabs) { tab in
                Tab(tab.name, systemImage: tab.icon.symbol, value: tab.id) {
                    NavigationStack {
                        DashboardPage(model: model, tab: tab, server: server) {
                            sheet = .editTab(tab.id)
                        } showAccessory: { id in
                            sheet = .accessory(id)
                        }
                        .navigationTitle(tab.name)
                        .navigationBarTitleDisplayMode(.large)
                        .toolbar {
                            ToolbarItemGroup(placement: .topBarTrailing) {
                                Button("Add controls or badges", systemImage: "plus") {
                                    sheet = .editTab(tab.id)
                                }
                                .labelStyle(.iconOnly)
                                Menu {
                                    Button("Edit dashboard", systemImage: "square.grid.2x2") { sheet = .editor }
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
        }
        .tabViewStyle(.tabBarOnly)
        .id(model.sessionID)
    }

    private var onboarding: some View {
        ScrollView {
            ContentUnavailableView {
                Label("House Panel", systemImage: "house.fill")
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tint)
            } description: {
                Text(model.startupError ?? "Connect to Home Assistant to put the devices and readings you use most in one place.")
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

private struct DashboardPage: View {
    let model: HomeModel
    let tab: DashboardTab
    let server: URL
    let editTab: () -> Void
    let showAccessory: (Entity.ID) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                connectionStatus
                if case let .offline(reason) = model.link {
                    Label(reason + " Pull down to retry.", systemImage: "wifi.slash")
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(.regularMaterial, in: .rect(cornerRadius: 16))
                }
                if tab.badges.isEmpty && tab.controls.isEmpty {
                    ContentUnavailableView {
                        Label("Make this tab yours", systemImage: "square.grid.2x2")
                    } description: {
                        Text("Add devices to control and readings to see at a glance.")
                    } actions: {
                        Button("Add controls or badges", systemImage: "plus", action: editTab)
                            .buttonStyle(.glass)
                    }
                }
                if !tab.badges.isEmpty {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 8) {
                            ForEach(tab.badges, id: \.self) { id in
                                EntityBadge(entity: model.entities[id], id: id)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .accessibilityLabel("Readings")
                }
                if !tab.controls.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Accessories")
                            .font(.title2.bold())
                            .accessibilityAddTraits(.isHeader)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 280 : 148), spacing: 10)], spacing: 10) {
                            ForEach(tab.controls, id: \.self) { id in
                                if let entity = model.entities[id] {
                                    AccessoryTile(entity: entity, online: model.isOnline, busy: model.pending.contains(id)) {
                                        showAccessory(id)
                                    } send: { action in
                                        Task { await model.send(action, to: id) }
                                    }
                                } else {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Label(id, systemImage: "questionmark.circle")
                                            .font(.subheadline.weight(.semibold))
                                        Text(model.isOnline ? "Entity not found" : "Waiting for Home Assistant")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(12)
                                    .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
                                    .background(.regularMaterial, in: .rect(cornerRadius: 22))
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 830)
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .refreshable { await model.refresh() }
        .background { HomeWallpaper() }
    }

    private var connectionStatus: some View {
        let (label, symbol, color): (String, String, Color) = switch model.link {
        case .online: ("Connected", "checkmark.circle.fill", .green)
        case .offline: ("Offline", "exclamationmark.circle.fill", .orange)
        case .checking: ("Connecting", "arrow.clockwise.circle.fill", .secondary)
        }
        return HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(label)
                .fontWeight(.semibold)
                .accessibilityIdentifier("connection-status")
            Text("·").accessibilityHidden(true)
            Text(server.host() ?? server.absoluteString).lineLimit(1)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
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
