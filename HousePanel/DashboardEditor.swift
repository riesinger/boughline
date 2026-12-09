import SwiftUI

struct DashboardEditor: View {
    let model: HomeModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Dashboard
    @State private var path: [DashboardTab.ID]

    init(model: HomeModel, startTab: DashboardTab.ID? = nil) {
        self.model = model
        _draft = State(initialValue: model.dashboard)
        _path = State(initialValue: startTab.map { [$0] } ?? [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(draft.tabs) { tab in
                        NavigationLink(value: tab.id) {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(tab.name, systemImage: tab.icon.symbol)
                                Text("\(tab.controls.count) controls · \(tab.badges.count) badges")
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
                    }
                } header: {
                    Text("Bottom tabs")
                } footer: {
                    Text("Open a tab to change its name, icon, controls, or badges. Tap Edit to reorder or remove tabs.")
                }
                Button("Add tab", systemImage: "plus", action: addTab)
            }
            .navigationTitle("Edit dashboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if draft.tabs.count > 1 { EditButton() }
                    saveButton
                }
            }
            .navigationDestination(for: DashboardTab.ID.self) { id in
                if let index = draft.tabs.firstIndex(where: { $0.id == id }) {
                    TabEditor(tab: $draft.tabs[index], model: model)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { saveButton } }
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private var saveButton: some View {
        Button("Save dashboard", role: .confirm) {
            for index in draft.tabs.indices {
                draft.tabs[index].name = draft.tabs[index].name.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            model.updateDashboard(draft)
            dismiss()
        }
        .disabled(draft.tabs.contains { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        .accessibilityIdentifier("save-dashboard")
    }

    private func addTab() {
        let tab = DashboardTab(name: "New tab")
        draft.tabs.append(tab)
        draft.selection = tab.id
        path.append(tab.id)
    }
}

private enum TileLane: String, Identifiable {
    case controls, badges

    var id: Self { self }
    var title: String { rawValue.capitalized }
    var storage: WritableKeyPath<DashboardTab, [String]> {
        switch self {
        case .controls: \.controls
        case .badges: \.badges
        }
    }
}

private struct TabEditor: View {
    @Binding var tab: DashboardTab
    let model: HomeModel
    @State private var picker: TileLane?

    var body: some View {
        List {
            Section("Tab") {
                TextField("Tab name", text: $tab.name)
                    .accessibilityIdentifier("tab-name")
                Picker("Icon", selection: $tab.icon) {
                    ForEach(TabIcon.allCases) { icon in
                        Label(icon.title, systemImage: icon.symbol).tag(icon)
                    }
                }
            }
            tiles(.controls)
            tiles(.badges)
        }
        .navigationTitle("Edit tab")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .primaryAction) { EditButton() } }
        .sheet(item: $picker) { lane in
            EntityPicker(model: model, lane: lane, excluded: Set(tab[keyPath: lane.storage])) { ids in
                tab[keyPath: lane.storage].append(contentsOf: ids)
            }
        }
    }

    private func tiles(_ lane: TileLane) -> some View {
        Section(lane.title) {
            ForEach(tab[keyPath: lane.storage], id: \.self) { id in
                let entity = model.entities[id]
                Label(entity?.name ?? id, systemImage: entity.map { lane == .badges ? $0.badgeSymbol : $0.kind.symbol } ?? "questionmark.circle")
            }
            .onMove { tab[keyPath: lane.storage].move(fromOffsets: $0, toOffset: $1) }
            .onDelete { tab[keyPath: lane.storage].remove(atOffsets: $0) }
            Button("Add \(lane.rawValue)", systemImage: "plus") { picker = lane }
        }
    }
}

private struct EntityPicker: View {
    let model: HomeModel
    let lane: TileLane
    let excluded: Set<Entity.ID>
    let add: ([Entity.ID]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selection: [Entity.ID] = []

    private var entities: [Entity] {
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.entities.values.lazy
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
                            Text(lane == .badges ? entity.value + " · " + entity.id : entity.id)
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
                    if query.isEmpty {
                        ContentUnavailableView("No entities to add", systemImage: "rectangle.dashed",
                                               description: Text("Entities already on this tab won't appear here."))
                    } else {
                        ContentUnavailableView.search(text: query)
                    }
                }
            }
            .searchable(text: $query, prompt: "Search entities")
            .navigationTitle("Add \(lane.rawValue)")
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
