import SwiftUI

struct EntityBadge: View {
    let entity: Entity?
    let id: String
    let name: String
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: entity?.badgeSymbol ?? "questionmark.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(entity?.value(locale: locale) ?? "—")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
            }
            .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: 250)
        .background(.regularMaterial, in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("badge-\(id)")
    }
}

struct AccessoryTile: View {
    let entity: Entity
    let name: String
    let online: Bool
    let busy: Bool
    var subtitle: String? = nil
    let showDetail: () -> Void
    let send: (DeviceAction) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale

    private var hasPower: Bool { entity.kind == .switch || entity.kind == .light }
    private var canSend: Bool { online && entity.isAvailable && !busy }
    private var isActive: Bool { online && entity.isAvailable && entity.isOn }
    private var state: String {
        if let subtitle { return subtitle }
        let value = entity.value(locale: locale)
        guard entity.isOn, entity.kind == .light, let brightness = entity.brightnessPercent else { return value }
        let percent = (Double(brightness) / 100).formatted(.percent.locale(locale).precision(.fractionLength(0)))
        return "\(value) · \(percent)"
    }

    var body: some View {
        Group {
            if hasPower {
                HStack(spacing: 0) {
                    let action: DeviceAction = entity.isOn ? .turnOff : .turnOn
                    Button { send(action) } label: {
                        AccessoryIcon(symbol: entity.kind.symbol, active: isActive, busy: busy)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(entity.isOn ? Text("Turn off \(name)") : Text("Turn on \(name)"))
                    .accessibilityIdentifier("power-\(entity.id)")
                    .disabled(!canSend)
                    openButton { nameAndState }
                        .padding(.leading, 7)
                }
            } else {
                openButton {
                    HStack(spacing: 7) {
                        AccessoryIcon(symbol: entity.kind.symbol, active: false, busy: busy)
                        nameAndState
                    }
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .background(isActive ? AnyShapeStyle(Color(uiColor: .secondarySystemGroupedBackground))
                    : AnyShapeStyle(.regularMaterial), in: .rect(cornerRadius: 22))
    }

    private var nameAndState: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            Text(state)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
        }
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func openButton<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Button(action: showDetail) {
            label().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("accessory-\(entity.id)")
        .accessibilityLabel(name)
        .accessibilityValue(state)
        .accessibilityHint("Opens accessory controls")
    }
}

private struct AccessoryIcon: View {
    let symbol: String
    let active: Bool
    let busy: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var onAccent: Color { colorScheme == .dark ? .black : .white }

    var body: some View {
        Group {
            if busy {
                ProgressView()
                    .controlSize(.small)
                    .tint(active ? onAccent : .accentColor)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(active ? onAccent : .primary)
            }
        }
        .frame(width: 44, height: 44)
        .background(active ? Color.accentColor : Color.primary.opacity(0.08), in: .circle)
        .accessibilityHidden(true)
    }
}

struct AccessoryDetail: View {
    let model: HomeModel
    let id: Entity.ID
    let name: String?
    var modeEntityID: Entity.ID? = nil
    var addToDashboard: ((DashboardDestination, DashboardEntityPlacement) -> Void)? = nil
    @State private var serviceCatalogError: String? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    var body: some View {
        let entity = model.entities[id]
        NavigationStack {
            ScrollView {
                if let entity {
                    detail(entity)
                } else {
                    ContentUnavailableView("Entity not found", systemImage: "questionmark.circle")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let entity, let addToDashboard {
                    NavigationLink {
                        AddToDashboardView(model: model, entity: entity, add: addToDashboard)
                    } label: {
                        Label("Add to dashboard", systemImage: "plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("add-to-dashboard")
                    .frame(maxWidth: 480)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 8)
                }
            }
            .task(id: model.isOnline ? model.sessionID : nil) {
                if model.isOnline, addToDashboard != nil || entity?.kind == .information { await loadServiceCatalog() }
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
                AccessoryIcon(symbol: entity.kind.symbol, active: entity.isOn && model.isOnline, busy: busy)
                Text(entity.value(locale: locale))
                    .font(.title3.weight(.semibold))
                    .accessibilityIdentifier("detail-state-\(id)")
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
                if entity.kind == .light, let brightness = entity.brightnessPercent {
                    PercentControl(title: "Brightness", value: edits?.brightnessValue ?? brightness,
                                   identifier: "brightness-\(id)", updatesContinuously: true) {
                        model.editLight(.brightness($0), for: id)
                    }
                    .disabled(busy && edits == nil)
                }
                if entity.supportsLightColor || entity.colorTemperatureRange != nil {
                    LightAppearanceControls(entity: entity, appearance: edits?.appearanceValue) {
                        model.editLight($0, for: id)
                    }
                    .disabled(busy && edits == nil)
                }
                if let position = entity.shadePosition {
                    PercentControl(title: "Open position", value: position, identifier: "position-\(id)") {
                        send(.position($0))
                    }
                    .disabled(busy)
                }
            }
            .disabled(!model.isOnline || !entity.isAvailable)
            if entity.kind == .vacuum, entity.supportsVacuumFanSpeed || modeEntityID != nil {
                VacuumModeControls(model: model, vacuum: entity, modeEntityID: modeEntityID)
            }
            if addToDashboard != nil || entity.kind == .information {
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
