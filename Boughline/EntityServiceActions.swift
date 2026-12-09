import SwiftUI

struct EntityServiceActions: View {
    let model: HomeModel
    let entity: Entity
    let curatedServices: Set<String>

    private static let builtInVacuumServices: Set<String> = [
        "start", "pause", "stop", "return_to_base", "set_fan_speed", "clean_area"
    ]

    var body: some View {
        let actions = model.serviceCatalog?.actions(for: entity).filter {
            if entity.kind == .vacuum, Self.builtInVacuumServices.contains($0.service) { return false }
            return !curatedServices.contains($0.service) || !$0.fields.isEmpty
        } ?? []
        if !actions.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Home Assistant actions")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("entity-actions-\(entity.id)")
                GlassEffectContainer(spacing: 8) {
                    VStack(spacing: 8) {
                        ForEach(actions) { action in
                            if action.needsParameters || curatedServices.contains(action.service) {
                                configurationLink(action, identifier: identifier(action)) {
                                    Label { action.title } icon: { Image(systemName: "slider.horizontal.3") }
                                        .frame(maxWidth: .infinity)
                                }
                            } else {
                                HStack(spacing: 8) {
                                    Button { run(action) } label: {
                                        action.title.frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.glass)
                                    .controlSize(.large)
                                    .accessibilityIdentifier(identifier(action))
                                    if !action.fields.isEmpty {
                                        configurationLink(action, identifier: "\(identifier(action))-parameters") {
                                            Label { Text("Configure \(action.title)") } icon: {
                                                Image(systemName: "slider.horizontal.3")
                                            }
                                            .labelStyle(.iconOnly)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .disabled(!model.isOnline || entity.state == "unavailable" || model.isCommandPending(for: entity.id))
            }
        }
    }

    private func identifier(_ action: EntityService) -> String { "service-\(action.id)-\(entity.id)" }

    private func configurationLink<Label: View>(_ action: EntityService, identifier: String,
                                                @ViewBuilder label: () -> Label) -> some View {
        NavigationLink {
            ServiceParametersForm(model: model, entityID: entity.id, action: action)
        } label: {
            label()
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .accessibilityIdentifier(identifier)
    }

    private func run(_ action: EntityService) {
        Task {
            do { _ = try await model.sendService(action.service, to: entity.id) }
            catch { model.commandError = String(localized: "\(entity.name): \(error.localizedDescription)") }
        }
    }
}

private struct ServiceParametersForm: View {
    let model: HomeModel
    let entityID: Entity.ID
    let action: EntityService
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]
    @State private var inputError: String? = nil

    var body: some View {
        Form {
            if let description = action.description {
                Section { Text(description) }
            }
            Section {
                ForEach(action.fields) { field in
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent {
                            if field.required { Text("Required").foregroundStyle(.secondary) }
                        } label: {
                            Text(field.name ?? field.id)
                        }
                        input(field)
                        if let description = field.description {
                            Text(description).font(.footnote).foregroundStyle(.secondary)
                        }
                        if let example = field.example {
                            Text("Example: \(example)")
                                .font(.footnote.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Parameters")
            } footer: {
                if action.fields.contains(where: { !$0.plainText }) {
                    Text("For JSON fields, put strings in double quotes. Use JSON arrays or objects for structured values.")
                }
            }
            if let inputError {
                Section {
                    Text(inputError).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(action.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Run action") { run() }
                    .disabled(!model.isOnline || model.isCommandPending(for: entityID)
                              || model.entities[entityID].map { $0.state != "unavailable" } != true)
            }
        }
    }

    private func input(_ field: EntityService.Field) -> some View {
        let binding = Binding {
            values[field.id, default: ""]
        } set: { updated in
            if updated.isEmpty && !field.required { values.removeValue(forKey: field.id) }
            else { values[field.id] = updated }
        }
        let placeholder: LocalizedStringKey = field.plainText ? "Value" : "JSON value"
        return TextField(placeholder, text: binding, axis: .vertical)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(!field.plainText)
            .font(field.plainText ? .body : .body.monospaced())
            .accessibilityLabel(Text(field.name ?? field.id))
            .accessibilityIdentifier("service-parameter-\(field.id)")
    }

    private func run() {
        inputError = nil
        var inputs = values
        for field in action.fields where field.plainText && field.required && inputs[field.id] == nil {
            inputs[field.id] = ""
        }
        Task {
            do {
                if try await model.sendService(action.service, to: entityID, values: inputs) { dismiss() }
            } catch {
                inputError = error.localizedDescription
            }
        }
    }
}

private extension EntityService {
    var title: Text {
        if let name { return Text(name) }
        switch service {
        case "turn_on": return Text("Turn on")
        case "turn_off": return Text("Turn off")
        case "toggle": return Text("Toggle")
        case "press": return Text("Press")
        default: return Text(service)
        }
    }
}
