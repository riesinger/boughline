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
    @State private var useETA: Bool
    @State private var windowMinutes: String
    @State private var startSource: Entity.ID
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
            _useETA = State(initialValue: progress.eta != nil)
            _windowMinutes = State(initialValue: Self.boundText(progress.eta?.windowMinutes ?? DashboardProgress.ETA().windowMinutes))
            _startSource = State(initialValue: progress.eta?.startEntityID ?? "")
        } else {
            _progressSource = State(initialValue: "")
            _minimum = State(initialValue: "")
            _maximum = State(initialValue: "")
            _useETA = State(initialValue: false)
            _windowMinutes = State(initialValue: "")
            _startSource = State(initialValue: "")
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
                        if let current = model.entities[entityID] ?? model.discoverableEntities[entityID] {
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
            Picker("Progress type", selection: $useETA) {
                Text("Numeric").tag(false)
                Text("Time remaining").tag(true)
            }
            .pickerStyle(.segmented)
            .onChange(of: useETA) { _, _ in
                if let entity = model.discoverableEntities[progressSource], !progressSourceKind.accepts(entity) {
                    progressSource = ""
                }
            }
            NavigationLink {
                TileEntityPicker(model: model, kind: progressSourceKind, selected: progressSource) { selection in
                    if let selection {
                        progressSource = selection.id
                        if !TileEntityPicker.Kind.startTime.accepts(selection) { startSource = "" }
                        if startSource == selection.id { startSource = "" }
                    }
                }
            } label: {
                let title: LocalizedStringKey = useETA ? "ETA entity" : "Numeric entity"
                LabeledContent(title, value: entityName(progressSource))
            }
            .accessibilityIdentifier("progress-source")
            if useETA {
                if let source = model.discoverableEntities[progressSource], TileEntityPicker.Kind.startTime.accepts(source) {
                    NavigationLink {
                        TileEntityPicker(model: model, kind: .startTime, selected: startSource, excluding: progressSource) {
                            startSource = $0?.id ?? ""
                        }
                    } label: {
                        LabeledContent("Start time", value: startSource.isEmpty ? String(localized: "None") : entityName(startSource))
                    }
                    .accessibilityIdentifier("progress-start-source")
                }
                boundField("Window (minutes)", text: $windowMinutes, id: "progress-window")
            } else {
                boundField("Minimum", text: $minimum, id: "progress-minimum")
                boundField("Maximum", text: $maximum, id: "progress-maximum")
            }
        } header: {
            Text("Progress range")
        } footer: {
            if useETA {
                Text("Use a timestamp or a duration sensor. The bar uses the start time if available; otherwise it fills over the last minutes before the ETA.")
            } else {
                Text("The minimum is 0% and the maximum is 100%.")
            }
        }
    }

    private var progressSourceKind: TileEntityPicker.Kind { useETA ? .eta : .progress }

    private func boundField(_ title: LocalizedStringKey, text: Binding<String>, id: String) -> some View {
        LabeledContent(title) {
            TextField(title, text: text)
                .keyboardType(.numbersAndPunctuation)
                .multilineTextAlignment(.trailing)
                .accessibilityIdentifier(id)
        }
    }

    private var vacuumSection: some View {
        Section {
            NavigationLink {
                TileEntityPicker(model: model, kind: .mode, selected: modeSource) { modeSource = $0?.id ?? "" }
            } label: {
                LabeledContent("Cleaning mode entity", value: modeSource.isEmpty ? String(localized: "None") : entityName(modeSource))
            }
            .accessibilityIdentifier("vacuum-mode-source")
        } footer: {
            Text("Choose the Home Assistant select entity for vacuuming, mopping, or both. Suction power is set separately.")
        }
    }

    private var resolvedConfiguration: Configuration? {
        switch configuration {
        case .basic: return .basic
        case .vacuum: return .vacuum(modeSource.isEmpty ? nil : modeSource)
        case let .progress(progress):
            guard !progressSource.isEmpty else { return nil }
            var updated = progress
            updated.entityID = progressSource
            if useETA {
                guard let window = Double(normalizeNumber(windowMinutes)), DashboardProgress.ETA.validWindow(window) else { return nil }
                updated.eta = .init(windowMinutes: window, startEntityID: startSource.isEmpty ? nil : startSource)
            } else {
                guard let lower = Double(normalizeNumber(minimum)),
                      let upper = Double(normalizeNumber(maximum)), DashboardProgress.validRange(lower, upper) else { return nil }
                updated.minimum = lower
                updated.maximum = upper
                updated.eta = nil
            }
            return .progress(updated)
        }
    }

    private var defaultName: String {
        if case .progress = configuration, !progressSource.isEmpty { return entityName(progressSource) }
        return sourceName
    }

    private func entityName(_ id: String) -> String {
        model.discoverableEntities[id]?.name ?? (id.isEmpty ? String(localized: "Choose") : id)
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
        case visibility, progress, mode, eta, startTime

        var clearsSelection: Bool { self == .mode || self == .startTime }

        func accepts(_ entity: Entity) -> Bool {
            switch self {
            case .visibility: return true
            case .mode: return entity.domain == "select"
            case .startTime:
                return entity.attributes.deviceClass == "timestamp" || DashboardProgress.ETA.timestamp(entity.state) != nil
            case .eta:
                return Self.startTime.accepts(entity) || DashboardProgress.ETA.secondsPerUnit(entity.attributes.unit) != nil
            case .progress:
                if Double(entity.state)?.isFinite == true { return true }
                return !entity.isAvailable && ["sensor", "number", "input_number", "counter"].contains(entity.domain)
            }
        }
    }

    let model: HomeModel
    let kind: Kind
    let selected: String
    var excluding: String? = nil
    let choose: (Entity?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let entities = model.discoverableEntities.values.lazy.filter {
            $0.id != excluding && kind.accepts($0)
                && (search.isEmpty || $0.name.localizedStandardContains(search) || $0.id.localizedStandardContains(search))
        }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        List {
            if kind.clearsSelection, search.isEmpty {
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
            if entities.isEmpty, model.catalog == nil {
                EntityCatalogStatus(model: model)
            } else if entities.isEmpty, !kind.clearsSelection || !search.isEmpty {
                if search.isEmpty { ContentUnavailableView("No entities available", systemImage: "rectangle.dashed") }
                else { ContentUnavailableView.search(text: search) }
            }
        }
        .searchable(text: $query, prompt: "Search entities")
        .navigationTitle("Choose entity")
        .navigationBarTitleDisplayMode(.inline)
    }
}
