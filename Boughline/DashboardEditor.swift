import SwiftUI

private enum EditorRoute: Hashable {
    case tab(DashboardTab.ID)
    case section(DashboardTab.ID, DashboardSection.ID)
    case icon(DashboardTab.ID)
}

struct DashboardEditor: View {
    let model: HomeModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Dashboard
    @State private var path: [EditorRoute]

    init(model: HomeModel, startTab: DashboardTab.ID? = nil) {
        self.model = model
        _draft = State(initialValue: model.dashboard)
        _path = State(initialValue: startTab.map { [.tab($0)] } ?? [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(draft.tabs) { tab in
                        NavigationLink(value: EditorRoute.tab(tab.id)) {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(tab.name, systemImage: tab.icon)
                                Text("\(tab.sections.count) sections")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .deleteDisabled(draft.tabs.count == 1)
                    }
                    .onMove { draft.tabs.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { offsets in
                        guard offsets.count < draft.tabs.count else { return }
                        draft.tabs.remove(atOffsets: offsets)
                        draft.removeDanglingLinks()
                    }
                } header: {
                    Text("Bottom tabs")
                } footer: {
                    Text("Tap Edit to reorder or remove tabs. Removing a tab also removes links to it.")
                }
                Button("Add tab", systemImage: "plus", action: addTab)
            }
            .navigationTitle("Edit dashboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    if draft.tabs.count > 1 { EditButton() }
                }
                ToolbarItem(placement: .confirmationAction) { saveButton }
            }
            .navigationDestination(for: EditorRoute.self, destination: destination)
        }
        .interactiveDismissDisabled()
    }

    @ViewBuilder
    private func destination(_ route: EditorRoute) -> some View {
        switch route {
        case let .tab(id):
            if let index = draft.tabs.firstIndex(where: { $0.id == id }) {
                TabEditor(tab: $draft.tabs[index], model: model) {
                    draft.removeDanglingLinks()
                } addSection: {
                    let section = DashboardSection(defaultName: .newSection)
                    draft.tabs[index].sections.append(section)
                    path.append(.section(id, section.id))
                }
                .toolbar { ToolbarItem(placement: .confirmationAction) { saveButton } }
            }
        case let .section(tab, id):
            if let index = draft.tabs.firstIndex(where: { $0.id == tab }),
               let section = draft.tabs[index].sections.firstIndex(where: { $0.id == id }) {
                SectionEditor(section: $draft.tabs[index].sections[section], tabs: draft.tabs, model: model)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { saveButton } }
            }
        case let .icon(id):
            if let index = draft.tabs.firstIndex(where: { $0.id == id }) {
                TabIconPicker(selection: $draft.tabs[index].icon)
            }
        }
    }

    private var saveButton: some View {
        Button("Save dashboard", role: .confirm) {
            for index in draft.tabs.indices {
                draft.tabs[index].name = trimmed(draft.tabs[index].name)
                for section in draft.tabs[index].sections.indices {
                    draft.tabs[index].sections[section].name = trimmed(draft.tabs[index].sections[section].name)
                }
            }
            model.updateDashboard(draft)
            dismiss()
        }
        .disabled(draft.tabs.contains { tab in
            trimmed(tab.name).isEmpty || tab.sections.contains { trimmed($0.name).isEmpty }
        })
        .accessibilityIdentifier("save-dashboard")
    }

    private func trimmed(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func addTab() {
        let tab = DashboardTab(defaultName: .newTab)
        draft.tabs.append(tab)
        draft.selection = tab.id
        path.append(.tab(tab.id))
    }
}

private struct TabEditor: View {
    @Binding var tab: DashboardTab
    let model: HomeModel
    let pruneLinks: () -> Void
    let addSection: () -> Void
    @State private var editLightsOverview = false

    var body: some View {
        List {
            Section("Tab") {
                TextField("Tab name", text: $tab.name)
                    .accessibilityIdentifier("tab-name")
                NavigationLink(value: EditorRoute.icon(tab.id)) {
                    Label("Tab icon", systemImage: tab.icon)
                }
                .accessibilityIdentifier("tab-icon")
            }
            Section {
                ForEach(tab.sections) { section in
                    NavigationLink(section.name, value: EditorRoute.section(tab.id, section.id))
                        .accessibilityIdentifier("edit-section-\(section.name)")
                        .deleteDisabled(tab.sections.count == 1)
                }
                .onMove { tab.sections.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { offsets in
                    guard offsets.count < tab.sections.count else { return }
                    tab.sections.remove(atOffsets: offsets)
                    pruneLinks()
                }
                Button("Add section", systemImage: "plus", action: addSection)
            } header: {
                Text("Sections")
            } footer: {
                Text("Each section has its own heading, badges, accessory controls, and links.")
            }
            Section("Overview badges") {
                if let overview = tab.lightsOverview {
                    Button {
                        editLightsOverview = true
                    } label: {
                        Label(overview.name ?? LightsOverviewOptions.title, systemImage: "lightbulb")
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            tab.lightsOverview = nil
                        } label: {
                            Label("Remove", systemImage: "trash")
                        }
                    }
                } else {
                    Button("Add lights overview", systemImage: "plus") { tab.lightsOverview = LightsOverviewOptions() }
                }
            }
        }
        .navigationTitle("Edit tab")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .primaryAction) { EditButton() } }
        .sheet(isPresented: $editLightsOverview) {
            if let overview = tab.lightsOverview {
                TileEditor(sourceName: LightsOverviewOptions.title, name: overview.name, model: model, rule: overview.rule) { name, rule, _ in
                    tab.lightsOverview = LightsOverviewOptions(name: name, rule: rule)
                }
            }
        }
    }
}

private enum TileLane: Hashable {
    case controls, badges
}

private struct SectionEditor: View {
    @Binding var section: DashboardSection
    let tabs: [DashboardTab]
    let model: HomeModel
    @State private var picker: PickerRoute?

    private enum PickerRoute: Hashable, Identifiable {
        case entities(TileLane), link, tile(DashboardTileKey, sourceName: String)
        case newProgress(UUID)
        var id: Self { self }
    }

    var body: some View {
        List {
            Section("Heading") {
                TextField("Section heading", text: $section.name)
                    .accessibilityIdentifier("section-heading")
            }
            Section("Badges") {
                ForEach(section.badges, id: \.self) { id in
                    tileRow(model.discoverableEntities[id]?.name ?? id, symbol: model.discoverableEntities[id]?.badgeSymbol ?? "questionmark.circle", key: .badge(id))
                }
                .onMove { section.badges.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { offsets in
                    for index in offsets { section.removeSettings(for: .badge(section.badges[index])) }
                    section.badges.remove(atOffsets: offsets)
                }
                Button("Add badges", systemImage: "plus") { picker = .entities(.badges) }
            }
            Section("Tiles") {
                ForEach(section.tiles) { tile in
                    switch tile {
                    case let .entity(id):
                        tileRow(model.discoverableEntities[id]?.name ?? id, symbol: model.discoverableEntities[id]?.kind.symbol ?? "questionmark.circle", key: tile.id)
                    case let .link(destination):
                        if let target = destination.describe(in: tabs) {
                            tileRow(target.title, symbol: "arrow.up.right", key: tile.id)
                        }
                    case let .progress(progress):
                        tileRow(model.discoverableEntities[progress.entityID]?.name ?? progress.entityID, symbol: "chart.bar.xaxis", key: tile.id)
                    }
                }
                .onMove { section.tiles.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { offsets in
                    for index in offsets { section.removeSettings(for: section.tiles[index].id) }
                    section.tiles.remove(atOffsets: offsets)
                }
                Button("Add controls", systemImage: "plus") { picker = .entities(.controls) }
                Button("Add link", systemImage: "arrow.up.right") { picker = .link }
                Button("Add progress tile", systemImage: "chart.bar.xaxis") { picker = .newProgress(UUID()) }
            }
        }
        .navigationTitle("Edit section")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .primaryAction) { EditButton() } }
        .sheet(item: $picker) { picker in
            switch picker {
            case .entities(.controls):
                EntityPicker(model: model, lane: .controls, excluded: section.entityIDs) { ids in
                    section.tiles.append(contentsOf: ids.map(DashboardTile.entity))
                }
            case .entities(.badges):
                EntityPicker(model: model, lane: .badges, excluded: Set(section.badges)) { ids in
                    section.badges.append(contentsOf: ids)
                }
            case .link:
                LinkDestinationPicker(tabs: tabs, source: section.id, existing: Set(section.tiles)) {
                    section.tiles.append(.link($0))
                }
            case let .tile(key, sourceName):
                settings(key: key, sourceName: sourceName, configuration: configuration(for: key))
            case let .newProgress(id):
                settings(key: .progress(id), sourceName: String(localized: "Progress"), configuration: .progress(DashboardProgress(id: id)))
            }
        }
    }

    private func configuration(for key: DashboardTileKey) -> TileEditor.Configuration {
        switch key {
        case let .tile(.entity(id)) where id.hasPrefix("vacuum."):
            return .vacuum(section.vacuumModeSources?[id])
        case .progress:
            if case let .progress(progress)? = section.tiles.first(where: { $0.id == key }) {
                return .progress(progress)
            }
            return .basic
        default: return .basic
        }
    }

    private func settings(key: DashboardTileKey, sourceName: String, configuration: TileEditor.Configuration) -> some View {
        TileEditor(sourceName: sourceName, name: section.tileNames?[key], model: model, rule: section.visibility?[key],
                   configuration: configuration) { name, rule, updated in
            if name != nil, section.tileNames == nil { section.tileNames = [:] }
            section.tileNames?[key] = name
            if rule != nil, section.visibility == nil { section.visibility = [:] }
            section.visibility?[key] = rule
            switch updated {
            case let .progress(progress):
                let tile = DashboardTile.progress(progress)
                if let index = section.tiles.firstIndex(where: { $0.id == key }) {
                    section.tiles[index] = tile
                } else {
                    section.tiles.append(tile)
                }
            case let .vacuum(source):
                if case let .tile(.entity(id)) = key {
                    if source != nil, section.vacuumModeSources == nil { section.vacuumModeSources = [:] }
                    section.vacuumModeSources?[id] = source
                }
            case .basic: break
            }
        }
    }

    private func tileRow(_ sourceName: String, symbol: String, key: DashboardTileKey) -> some View {
        let name = section.tileNames?[key] ?? sourceName
        let effect = section.visibility?[key]?.effect
        let summary: LocalizedStringKey = effect == .showWhen ? "Show when" : effect == .hideWhen ? "Hide when" : "Always"
        return Button {
            picker = .tile(key, sourceName: sourceName)
        } label: {
            HStack {
                Label(name, systemImage: symbol).foregroundStyle(.primary)
                Spacer()
                Text(summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Edit tile: \(name)")
        .accessibilityValue(summary)
    }
}

private struct LinkDestinationPicker: View {
    let tabs: [DashboardTab]
    let source: DashboardSection.ID
    let existing: Set<DashboardTile>
    let select: (DashboardDestination) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(tabs) { tab in
                    Section(tab.name) {
                        destination(Text("Open \(tab.name) tab"), symbol: tab.icon, target: DashboardDestination(tabID: tab.id))
                        ForEach(tab.sections.filter { $0.id != source }) { section in
                            destination(Text(section.name), symbol: "rectangle.grid.1x2",
                                        target: DashboardDestination(tabID: tab.id, sectionID: section.id))
                        }
                    }
                }
            }
            .navigationTitle("Link to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
            }
        }
    }

    private func destination(_ title: Text, symbol: String, target: DashboardDestination) -> some View {
        Button {
            select(target)
            dismiss()
        } label: {
            Label { title } icon: { Image(systemName: symbol) }
        }
        .disabled(existing.contains(.link(target)))
    }
}

private struct EntityPicker: View {
    let model: HomeModel
    let lane: TileLane
    let excluded: Set<Entity.ID>
    let add: ([Entity.ID]) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var query = ""
    @State private var selection: [Entity.ID] = []

    private var entities: [Entity] {
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.discoverableEntities.values.lazy
            .filter { !excluded.contains($0.id) && (lane == .badges || $0.kind != .information) }
            .filter { filter.isEmpty || $0.name.localizedStandardContains(filter) || $0.id.localizedStandardContains(filter) }
            .sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }

    var body: some View {
        let results = entities
        NavigationStack {
            List(results) { entity in
                let selected = selection.contains(entity.id)
                Button {
                    if let index = selection.firstIndex(of: entity.id) { selection.remove(at: index) }
                    else { selection.append(entity.id) }
                } label: {
                    HStack {
                        Image(systemName: lane == .badges ? entity.badgeSymbol : entity.kind.symbol)
                            .foregroundStyle(.secondary).frame(width: 26)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entity.name).foregroundStyle(.primary)
                            Text(lane == .badges ? entity.value(locale: locale) + " · " + entity.id : entity.id)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("pick-\(entity.id)")
            }
            .overlay {
                if results.isEmpty {
                    if model.catalog == nil {
                        EntityCatalogStatus(model: model)
                    } else if query.isEmpty {
                        ContentUnavailableView("No entities to add", systemImage: "rectangle.dashed",
                                               description: Text("Entities already in this section won't appear here."))
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                }
            }
            .searchable(text: $query, prompt: "Search entities")
            .navigationTitle(lane == .badges ? "Add badges" : "Add controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add selected", role: .confirm) {
                        add(selection)
                        dismiss()
                    }
                    .disabled(selection.isEmpty)
                    .accessibilityIdentifier("add-selected")
                }
            }
        }
    }
}
