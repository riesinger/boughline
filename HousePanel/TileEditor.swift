import SwiftUI

struct TileEditor: View {
    let sourceName: String
    let model: HomeModel
    let save: (String?, TileVisibility?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var effect: TileVisibility.Effect?
    @State private var entityID: String
    @Environment(\.locale) private var locale
    @State private var comparison: TileVisibility.Comparison
    @State private var value: String

    init(sourceName: String, name: String?, model: HomeModel, rule: TileVisibility?, save: @escaping (String?, TileVisibility?) -> Void) {
        self.sourceName = sourceName
        _name = State(initialValue: name ?? "")
        self.model = model
        self.save = save
        _effect = State(initialValue: rule?.effect)
        _entityID = State(initialValue: rule?.entityID ?? "")
        _comparison = State(initialValue: rule?.comparison ?? .equals)
        _value = State(initialValue: rule?.value ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Tile name", text: $name, prompt: Text(sourceName))
                        .accessibilityIdentifier("tile-name")
                } header: {
                    Text("Tile name")
                } footer: {
                    Text("Leave blank to use the original name.")
                }
                Section("Visibility") {
                    Picker("Visibility", selection: $effect) {
                        Text("Always").tag(nil as TileVisibility.Effect?)
                        Text("Show when").tag(TileVisibility.Effect.showWhen as TileVisibility.Effect?)
                        Text("Hide when").tag(TileVisibility.Effect.hideWhen as TileVisibility.Effect?)
                    }
                    .pickerStyle(.segmented)
                }
                if effect != nil {
                    Section {
                        NavigationLink {
                            VisibilityEntityPicker(model: model, selected: entityID) { entity in
                                if entityID != entity.id { value = entity.state }
                                entityID = entity.id
                            }
                        } label: {
                            LabeledContent("Entity", value: entityName)
                        }
                        .accessibilityIdentifier("visibility-choose-entity")
                        Picker("State", selection: $comparison) {
                            ForEach(TileVisibility.Comparison.allCases, id: \.self) { operation in
                                Text(operation.title).tag(operation)
                            }
                        }
                        TextField("Value", text: $value)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("visibility-value")
                    } footer: {
                        if let current = model.entities[entityID] {
                            Text("Current state: \(current.state)")
                        } else {
                            Text("Choose the Home Assistant entity whose state controls this tile.")
                        }
                    }
                }
            }
            .navigationTitle("Edit tile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save tile", role: .confirm) {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        save(trimmed.isEmpty ? nil : trimmed, effect.map { TileVisibility(effect: $0, entityID: entityID, comparison: comparison, value: ruleValue) })
                        dismiss()
                    }
                    .disabled(effect != nil && (entityID.isEmpty || !comparison.accepts(ruleValue)))
                    .accessibilityIdentifier("save-tile")
                }
            }
        }
    }

    private var entityName: String {
        model.entities[entityID]?.name ?? (entityID.isEmpty ? String(localized: "Choose") : entityID)
    }

    private var ruleValue: String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard comparison == .greater || comparison == .less, let separator = locale.decimalSeparator,
              separator != ".", !trimmed.contains(".") else { return trimmed }
        return trimmed.replacingOccurrences(of: separator, with: ".")
    }
}

private struct VisibilityEntityPicker: View {
    let model: HomeModel
    let selected: String
    let choose: (Entity) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let entities = model.entities.values.lazy.filter {
            search.isEmpty || $0.name.localizedStandardContains(search) || $0.id.localizedStandardContains(search)
        }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        List(entities) { entity in
            Button {
                choose(entity)
                dismiss()
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entity.name).foregroundStyle(.primary)
                        Text(entity.id).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if selected == entity.id { Image(systemName: "checkmark") }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected == entity.id ? .isSelected : [])
            .accessibilityIdentifier("visibility-entity-\(entity.id)")
        }
        .overlay {
            if entities.isEmpty {
                if search.isEmpty { ContentUnavailableView("No entities available", systemImage: "rectangle.dashed") }
                else { ContentUnavailableView.search(text: search) }
            }
        }
        .searchable(text: $query, prompt: "Search entities")
        .navigationTitle("Choose entity")
        .navigationBarTitleDisplayMode(.inline)
    }
}
