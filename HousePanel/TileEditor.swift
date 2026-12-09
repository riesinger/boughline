import SwiftUI

struct TileEditor: View {
    let sourceName: String
    let model: HomeModel
    let save: (String?, TileVisibility?, Configuration) -> Void

    enum Configuration {
        case basic
        case progress(DashboardProgress)
        case vacuum(Entity.ID?)
    }

    private let configuration: Configuration
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var effect: TileVisibility.Effect?
    @State private var entityID: String
    @Environment(\.locale) private var locale
    @State private var comparison: TileVisibility.Comparison
    @State private var value: String
    @State private var progressSource: Entity.ID
    @State private var minimum: String
    @State private var maximum: String
    @State private var modeSource: Entity.ID

    init(sourceName: String, name: String?, model: HomeModel, rule: TileVisibility?, configuration: Configuration = .basic,
         save: @escaping (String?, TileVisibility?, Configuration) -> Void) {
        self.sourceName = sourceName
        _name = State(initialValue: name ?? "")
        self.model = model
        self.save = save
        _effect = State(initialValue: rule?.effect)
        _entityID = State(initialValue: rule?.entityID ?? "")
        _comparison = State(initialValue: rule?.comparison ?? .equals)
        _value = State(initialValue: rule?.value ?? "")
        self.configuration = configuration
        if case let .progress(progress) = configuration {
            _progressSource = State(initialValue: progress.entityID)
            _minimum = State(initialValue: Self.boundText(progress.minimum))
            _maximum = State(initialValue: Self.boundText(progress.maximum))
        } else {
            _progressSource = State(initialValue: "")
            _minimum = State(initialValue: "")
            _maximum = State(initialValue: "")
        }
        if case let .vacuum(source) = configuration {
            _modeSource = State(initialValue: source ?? "")
        } else {
            _modeSource = State(initialValue: "")
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if case .progress = configuration { progressSection }
                Section {
                    TextField("Tile name", text: $name, prompt: Text(defaultName))
                        .accessibilityIdentifier("tile-name")
                } header: {
                    Text("Tile name")
                } footer: {
                    Text("Leave blank to use the original name.")
                }
                if case .vacuum = configuration { vacuumSection }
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
                            TileEntityPicker(model: model, kind: .visibility, selected: entityID) { selection in
                                guard let entity = selection else { return }
                                if entityID != entity.id { value = entity.state }
                                entityID = entity.id
                            }
                        } label: {
                            LabeledContent("Entity", value: entityName(entityID))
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
                        guard let resolvedConfiguration else { return }
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let rule = effect.map { TileVisibility(effect: $0, entityID: entityID, comparison: comparison, value: ruleValue) }
                        save(trimmed.isEmpty ? nil : trimmed, rule, resolvedConfiguration)
                        dismiss()
                    }
                    .disabled(resolvedConfiguration == nil || (effect != nil && (entityID.isEmpty || !comparison.accepts(ruleValue))))
                    .accessibilityIdentifier("save-tile")
                }
            }
        }
    }

    private var progressSection: some View {
        Section {
            NavigationLink {
                TileEntityPicker(model: model, kind: .progress, selected: progressSource) { selection in
                    if let selection { progressSource = selection.id }
                }
            } label: {
                LabeledContent("Numeric entity", value: entityName(progressSource))
            }
            .accessibilityIdentifier("progress-source")
            LabeledContent("Minimum") {
                TextField("Minimum", text: $minimum)
                    .keyboardType(.numbersAndPunctuation)
                    .multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("progress-minimum")
            }
            LabeledContent("Maximum") {
                TextField("Maximum", text: $maximum)
                    .keyboardType(.numbersAndPunctuation)
                    .multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("progress-maximum")
            }
        } header: {
            Text("Progress range")
        } footer: {
            Text("The minimum is 0% and the maximum is 100%.")
        }
    }

    private var vacuumSection: some View {
        Section {
            NavigationLink {
                TileEntityPicker(model: model, kind: .mode, selected: modeSource) { modeSource = $0?.id ?? "" }
            } label: {
                LabeledContent("Mode selector", value: modeSource.isEmpty ? String(localized: "None") : entityName(modeSource))
            }
            .accessibilityIdentifier("vacuum-mode-source")
        } footer: {
            Text("Link a Home Assistant select entity if this vacuum has separate modes such as vacuuming and mopping.")
        }
    }

    private var resolvedConfiguration: Configuration? {
        switch configuration {
        case .basic: return .basic
        case .vacuum: return .vacuum(modeSource.isEmpty ? nil : modeSource)
        case let .progress(progress):
            guard !progressSource.isEmpty, let lower = Double(normalizeNumber(minimum)),
                  let upper = Double(normalizeNumber(maximum)), DashboardProgress.validRange(lower, upper) else { return nil }
            return .progress(DashboardProgress(id: progress.id, entityID: progressSource, minimum: lower, maximum: upper))
        }
    }

    private var defaultName: String {
        if case .progress = configuration, !progressSource.isEmpty { return entityName(progressSource) }
        return sourceName
    }

    private func entityName(_ id: String) -> String {
        model.entities[id]?.name ?? (id.isEmpty ? String(localized: "Choose") : id)
    }

    private var ruleValue: String {
        if comparison == .greater || comparison == .less { return normalizeNumber(value) }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func normalizeNumber(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let separator = locale.decimalSeparator, separator != ".", !trimmed.contains(".") else { return trimmed }
        return trimmed.replacingOccurrences(of: separator, with: ".")
    }

    private static func boundText(_ value: Double) -> String {
        let text = String(value)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }
}

private struct TileEntityPicker: View {
    enum Kind: String {
        case visibility, progress, mode

        func accepts(_ entity: Entity) -> Bool {
            switch self {
            case .visibility: return true
            case .mode: return entity.domain == "select"
            case .progress:
                if Double(entity.state)?.isFinite == true { return true }
                return !entity.isAvailable && ["sensor", "number", "input_number", "counter"].contains(entity.domain)
            }
        }
    }

    let model: HomeModel
    let kind: Kind
    let selected: String
    let choose: (Entity?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let entities = model.entities.values.lazy.filter {
            kind.accepts($0) && (search.isEmpty || $0.name.localizedStandardContains(search) || $0.id.localizedStandardContains(search))
        }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        List {
            if kind == .mode, search.isEmpty {
                Button("None") {
                    choose(nil)
                    dismiss()
                }
            }
            ForEach(entities) { entity in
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
                .accessibilityIdentifier("\(kind.rawValue)-entity-\(entity.id)")
            }
        }
        .overlay {
            if entities.isEmpty, kind != .mode || !search.isEmpty {
                if search.isEmpty { ContentUnavailableView("No entities available", systemImage: "rectangle.dashed") }
                else { ContentUnavailableView.search(text: search) }
            }
        }
        .searchable(text: $query, prompt: "Search entities")
        .navigationTitle("Choose entity")
        .navigationBarTitleDisplayMode(.inline)
    }
}
