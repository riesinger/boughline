import SwiftUI

struct AccessoryIcon: View {
    let symbol: String
    let active: Bool
    let busy: Bool
    var color: Color = .accentColor

    var body: some View {
        Group {
            if busy {
                ProgressView()
                    .controlSize(.small)
                    .tint(active ? .white : .accentColor)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(active ? .white : .primary)
            }
        }
        .frame(width: 44, height: 44)
        .background(active ? AnyShapeStyle(color.gradient) : AnyShapeStyle(Color.primary.opacity(0.1)), in: .circle)
        .accessibilityHidden(true)
    }
}

struct AccessoryDetail: View {
    let model: HomeModel
    let id: Entity.ID
    let name: String?
    var modeEntityID: Entity.ID? = nil
    /// Search shows every Home Assistant action, since the entity has no curated dashboard controls.
    var showsAllActions = false
    @State private var serviceCatalogError: String? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    var body: some View {
        // Opened from a cached tile, the sheet shows the last known state until Home Assistant answers.
        let entity = model.entities[id] ?? model.states[id]
        NavigationStack {
            ScrollView {
                if let entity {
                    detail(entity)
                } else {
                    ContentUnavailableView("Entity not found", systemImage: "questionmark.circle")
                }
            }
            .task(id: model.isOnline ? model.sessionID : nil) {
                if model.isOnline, showsAllActions || entity?.kind == .information { await loadServiceCatalog() }
            }
            .navigationTitle(name ?? entity?.name ?? id)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Label("Close", systemImage: "xmark")
                            .labelStyle(.iconOnly)
                    }
                    .accessibilityIdentifier("close-accessory")
                }
            }
        }
    }

    private func detail(_ entity: Entity) -> some View {
        let busy = model.isCommandPending(for: id)
        let edits = model.lightEdits[id]
        let actions = if entity.kind == .light || entity.kind == .switch {
            [entity.isOn ? DeviceAction.turnOff : .turnOn]
        } else {
            entity.actions
        }
        return VStack(spacing: 18) {
            VStack(spacing: 8) {
                EntityPicture(model: model, path: busy ? nil : entity.picturePath, size: 88) {
                    AccessoryIcon(symbol: entity.symbol(icon: nil), active: entity.isActive && model.isOnline, busy: busy)
                }
                Text(entity.value(locale: locale, translations: model.stateTranslations))
                    .font(.title3.weight(.semibold))
                    .assumedState(model.isAssumed(id))
                    .accessibilityIdentifier("detail-state-\(id)")
                if entity.kind == .vacuum { VacuumStatus(model: model, entity: entity) }
            }
            if entity.kind == .vacuum { VacuumMapView(model: model, vacuum: entity) }
            if entity.kind == .light, let brightness = entity.brightnessPercent {
                BrightnessControl(value: edits?.brightnessValue ?? brightness, tint: entity.lightColor?.color ?? .yellow,
                                  identifier: "brightness-\(id)") {
                    model.editLight(.brightness($0), for: id)
                }
                .disabled(!model.isOnline || !entity.isAvailable || model.isAssumed(id) || (busy && edits == nil))
            }
            if entity.domain == "climate" {
                ClimateControls(model: model, entity: entity)
            }
            if entity.domain == "input_select" || entity.domain == "select" {
                SelectControls(model: model, entity: entity)
            }
            VStack(spacing: 16) {
                if !actions.isEmpty {
                    GlassEffectContainer(spacing: 8) {
                        ViewThatFits(in: .horizontal) {
                            if actions.count > 1 {
                                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                                    ForEach(0..<((actions.count + 1) / 2), id: \.self) { row in
                                        GridRow {
                                            actionButton(actions[2 * row], singleLine: true)
                                            if 2 * row + 1 < actions.count {
                                                actionButton(actions[2 * row + 1], singleLine: true)
                                            } else {
                                                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                                            }
                                        }
                                    }
                                }
                            }
                            VStack(spacing: 8) {
                                ForEach(actions, id: \.self) { action in
                                    actionButton(action)
                                }
                            }
                        }
                    }
                    .disabled(busy)
                }
                if entity.supportsRoomCleaning {
                    NavigationLink {
                        VacuumRoomPicker(model: model, id: id)
                    } label: {
                        Label("Clean rooms", systemImage: "square.grid.2x2")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .accessibilityIdentifier("clean-rooms-\(id)")
                    .disabled(busy)
                }
                if entity.supportsLightColor || entity.colorTemperatureRange != nil {
                    LightAppearanceControls(entity: entity, appearance: edits?.appearanceValue) {
                        model.editLight($0, for: id)
                    }
                    .disabled(busy && edits == nil)
                }
                if entity.kind == .light { LightEffectMenu(model: model, entity: entity) }
                if let position = entity.shadePosition {
                    PercentControl(title: "Open position", value: position, identifier: "position-\(id)") {
                        send(.position($0))
                    }
                    .disabled(busy)
                }
            }
            .disabled(!model.isOnline || !entity.isAvailable || model.isAssumed(id))
            if entity.kind == .vacuum, entity.supportsVacuumFanSpeed || modeEntityID != nil {
                VacuumModeControls(model: model, vacuum: entity, modeEntityID: modeEntityID)
            }
            if showsAllActions || entity.kind == .information {
                EntityServiceActions(model: model, entity: entity, curatedServices: Set(actions.map(\.service)))
                if let serviceCatalogError {
                    VStack(spacing: 8) {
                        Text("Couldn’t load Home Assistant actions.")
                            .font(.subheadline)
                        Text(serviceCatalogError)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button("Retry") { Task { await loadServiceCatalog() } }
                            .buttonStyle(.glass)
                            .disabled(!model.isOnline)
                    }
                    .multilineTextAlignment(.center)
                }
            }
            DeviceActivityView(model: model, entity: entity)
        }
        .frame(maxWidth: 480)
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity)
    }

    private func actionButton(_ action: DeviceAction, singleLine: Bool = false) -> some View {
        Button { send(action) } label: {
            Label {
                Text(action.title).multilineTextAlignment(.center)
            } icon: {
                Image(systemName: action.symbol)
            }
            .fixedSize(horizontal: singleLine, vertical: true)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .accessibilityIdentifier("\(action.service)-\(id)")
    }

    private func loadServiceCatalog() async {
        let session = model.sessionID
        serviceCatalogError = nil
        do {
            try await model.loadServiceCatalog()
        } catch {
            guard !Task.isCancelled, session == model.sessionID, !model.needsSignIn else { return }
            serviceCatalogError = error.localizedDescription
        }
    }

    private func send(_ action: DeviceAction) {
        Task { await model.send(action, to: id) }
    }
}

private struct PercentControl: View {
    let title: LocalizedStringKey
    let value: Int
    let identifier: String
    var updatesContinuously = false
    let submit: (Int) -> Void
    @State private var draft: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text((draft ?? Double(value)).rounded() / 100, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
            Slider(value: Binding(
                get: { draft ?? Double(value) },
                set: { newValue in
                    if !updatesContinuously, draft != nil { draft = newValue }
                    else { commit(newValue) }
                }
            ), in: 0...100, step: 1) { editing in
                guard !updatesContinuously else { return }
                if editing {
                    draft = Double(value)
                } else if let draft {
                    self.draft = nil
                    commit(draft)
                }
            }
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text((draft ?? Double(value)).rounded() / 100, format: .percent.precision(.fractionLength(0))))
            .accessibilityIdentifier(identifier)
        }
    }

    private func commit(_ proposed: Double) {
        let level = Int(proposed.rounded())
        if level != value { submit(level) }
    }
}
