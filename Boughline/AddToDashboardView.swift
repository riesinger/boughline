import SwiftUI

struct AddToDashboardView: View {
    let model: HomeModel
    let entity: Entity
    let add: (DashboardDestination, DashboardEntityPlacement) -> Void
    @State private var placement: DashboardEntityPlacement

    init(model: HomeModel, entity: Entity, add: @escaping (DashboardDestination, DashboardEntityPlacement) -> Void) {
        self.model = model
        self.entity = entity
        self.add = add
        _placement = State(initialValue: Self.supportsControl(entity, model: model) ? .control : .badge)
    }

    var body: some View {
        let canAddControl = Self.supportsControl(entity, model: model)
        let selected = canAddControl ? placement : .badge
        List {
            if canAddControl {
                Section {
                    Picker("Add as", selection: $placement) {
                        Text("Control tile").tag(DashboardEntityPlacement.control)
                        Text("Badge").tag(DashboardEntityPlacement.badge)
                    }
                    .pickerStyle(.segmented)
                }
            }
            ForEach(model.dashboard.tabs) { tab in
                Section(tab.name) {
                    ForEach(tab.sections) { section in
                        let alreadyAdded = section.contains(entity.id, as: selected)
                        Button {
                            add(DashboardDestination(tabID: tab.id, sectionID: section.id), selected)
                        } label: {
                            HStack {
                                Label(section.name, systemImage: tab.icon)
                                Spacer(minLength: 8)
                                if alreadyAdded {
                                    Text("Already added").font(.subheadline).foregroundStyle(.secondary)
                                } else {
                                    Image(systemName: "plus").font(.subheadline.weight(.semibold))
                                }
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(section.name)
                            .accessibilityValue(alreadyAdded ? Text("Already added") : Text(tab.name))
                        }
                        .disabled(alreadyAdded)
                    }
                }
            }
        }
        .navigationTitle("Add to dashboard")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static func supportsControl(_ entity: Entity, model: HomeModel) -> Bool {
        entity.kind != .information || model.serviceCatalog?.actions(for: entity).isEmpty == false
    }
}
