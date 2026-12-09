import SwiftUI

@main
struct HousePanelApp: App {
    @State private var model = HomeModel()

    var body: some Scene {
        WindowGroup {
            DashboardView(model: model)
                .preferredColorScheme(.dark)
                .tint(Panel.amber)
        }
    }
}

enum Panel {
    static let ink = Color(red: 16 / 255, green: 28 / 255, blue: 36 / 255)
    static let surface = Color(red: 27 / 255, green: 43 / 255, blue: 52 / 255)
    static let text = Color(red: 237 / 255, green: 244 / 255, blue: 244 / 255)
    static let mist = Color(red: 173 / 255, green: 194 / 255, blue: 204 / 255)
    static let amber = Color(red: 245 / 255, green: 197 / 255, blue: 114 / 255)
    static let signal = Color(red: 129 / 255, green: 220 / 255, blue: 197 / 255)
}

private struct DashboardView: View {
    let model: HomeModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var sheet: Sheet?

    private enum Sheet: Hashable, Identifiable {
        case connection, editor, editTab(UUID)
        var id: Self { self }
    }

    private struct MonitorKey: Equatable {
        let active: Bool
        let session: UUID
    }

    var body: some View {
        Group {
            if let server = model.server, let tab = model.dashboard.selectedTab {
                dashboard(tab, server: server)
            } else {
                onboarding
            }
        }
        .background(Panel.ink.ignoresSafeArea())
        .foregroundStyle(Panel.text)
        .task(id: MonitorKey(active: scenePhase == .active, session: model.sessionID)) {
            guard scenePhase == .active, model.server != nil else { return }
            await model.monitor()
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .connection: ConnectionView(model: model)
            case .editor: DashboardEditor(model: model)
            case let .editTab(id): DashboardEditor(model: model, startTab: id)
            }
        }
        .alert("Command failed", isPresented: Binding(
            get: { model.commandError != nil },
            set: { if !$0 { model.commandError = nil } }
        )) {
            Button("OK", role: .cancel) { model.commandError = nil }
        } message: {
            Text(model.commandError ?? "")
        }
    }

    private var onboarding: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Image(systemName: "house.fill")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(Panel.amber)
                    .frame(width: 72, height: 72)
                    .background(Panel.surface, in: RoundedRectangle(cornerRadius: 22))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 10) {
                    eyebrow("HOUSE PANEL")
                    Text("Your home control panel")
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("Connect to Home Assistant, then build a dashboard with the rooms, devices, and readings you want close at hand.")
                        .foregroundStyle(Panel.mist)
                }
                Button("Connect to Home Assistant", systemImage: "link") { sheet = .connection }
                    .fontWeight(.semibold)
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(Panel.ink)
                if let error = model.startupError {
                    Text(error).font(.footnote).foregroundStyle(Panel.mist)
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .defaultScrollAnchor(.center, for: .alignment)
    }

    private func dashboard(_ tab: DashboardTab, server: URL) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header(tab, server: server)
                if let error = offlineReason {
                    Label(error + " Pull down to retry.", systemImage: "wifi.slash")
                        .font(.footnote)
                        .foregroundStyle(Panel.mist)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Panel.surface, in: RoundedRectangle(cornerRadius: 13))
                }
                if tab.badges.isEmpty && tab.controls.isEmpty {
                    emptyTab(tab)
                }
                if !tab.badges.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        eyebrow("AT A GLANCE").accessibilityAddTraits(.isHeader)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 290 : 142), spacing: 10)], spacing: 10) {
                            ForEach(tab.badges, id: \.self) { id in
                                EntityBadge(entity: model.entities[id], id: id)
                            }
                        }
                    }
                }
                if !tab.controls.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        eyebrow("CONTROLS").accessibilityAddTraits(.isHeader)
                        ForEach(tab.controls, id: \.self) { id in
                            if let entity = model.entities[id] {
                                EntityCard(entity: entity, online: model.isOnline, busy: model.pending.contains(id)) { action in
                                    Task { await model.send(action, to: id) }
                                }
                            } else {
                                ContentUnavailableView {
                                    Label(id, systemImage: "questionmark.circle")
                                } description: {
                                    Text(model.isOnline ? "Entity not found" : "Waiting for Home Assistant")
                                }
                                .frame(maxWidth: .infinity)
                                .background(Panel.surface, in: RoundedRectangle(cornerRadius: 18))
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .id(tab.id)
        .refreshable { await model.refresh() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            TabRail(tabs: model.dashboard.tabs, selection: tab.id, select: model.select)
        }
    }

    private func header(_ tab: DashboardTab, server: URL) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                eyebrow("HOUSE PANEL")
                Spacer()
                headerButton("Edit dashboard", icon: "slider.horizontal.3") { sheet = .editor }
                headerButton("Connection settings", icon: "gearshape") { sheet = .connection }
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(tab.name)
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 7) {
                    Circle().fill(model.isOnline ? Panel.signal : Panel.amber)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text(linkLabel)
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("connection-status")
                    Text("·")
                    Text(server.host() ?? server.absoluteString)
                        .lineLimit(1)
                }
                .font(.footnote)
                .foregroundStyle(Panel.mist)
            }
        }
    }

    private func headerButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .labelStyle(.iconOnly)
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44)
                .background(Panel.surface, in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func emptyTab(_ tab: DashboardTab) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "rectangle.grid.1x2")
                .font(.title2)
                .foregroundStyle(Panel.amber)
                .accessibilityHidden(true)
            Text("Make this tab yours").font(.title2.weight(.semibold))
            Text("Add device controls and badges for the readings you want to see here.")
                .foregroundStyle(Panel.mist)
            Button("Add controls or badges", systemImage: "plus") { sheet = .editTab(tab.id) }
                .buttonStyle(.bordered)
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(Panel.surface, in: RoundedRectangle(cornerRadius: 18))
    }

    private func eyebrow(_ title: String) -> some View {
        Text(title)
            .font(.system(.caption, design: .monospaced, weight: .semibold))
            .tracking(1.7)
            .foregroundStyle(Panel.mist)
    }

    private var linkLabel: String {
        switch model.link {
        case .online: "Connected"
        case .offline: "Offline"
        case .checking: "Connecting"
        }
    }

    private var offlineReason: String? {
        if case let .offline(reason) = model.link { return reason }
        return nil
    }
}

private struct TabRail: View {
    let tabs: [DashboardTab]
    let selection: DashboardTab.ID
    let select: (DashboardTab.ID) -> Void

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(tabs) { tab in
                        let active = tab.id == selection
                        Button { select(tab.id) } label: {
                            VStack(spacing: 5) {
                                Image(systemName: tab.icon.symbol).font(.body.weight(.medium))
                                Text(tab.name).font(.caption.weight(.semibold)).lineLimit(1)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(minWidth: 72, maxWidth: 200, minHeight: 52)
                            .foregroundStyle(active ? Panel.ink : Panel.mist)
                            .background(active ? Panel.amber : .clear, in: RoundedRectangle(cornerRadius: 14))
                            .contentShape(RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tab.name)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .accessibilityIdentifier("tab-\(tab.name)")
                        .id(tab.id)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollIndicators(.hidden)
            .onChange(of: selection, initial: true) { _, selected in
                reader.scrollTo(selected, anchor: .center)
            }
        }
        .background(Panel.surface)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Dashboard tabs")
    }
}
