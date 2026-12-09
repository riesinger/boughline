import SwiftUI

struct EntityBadge: View {
    let entity: Entity?
    let id: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(entity?.name ?? id, systemImage: entity?.badgeSymbol ?? "questionmark.circle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Panel.mist)
                .lineLimit(2)
            Text(entity?.value ?? "—")
                .font(.system(.title3, design: .rounded, weight: .semibold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(12)
        .background(Panel.surface, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("badge-\(id)")
    }
}

struct EntityCard: View {
    let entity: Entity
    let online: Bool
    let busy: Bool
    let send: (DeviceAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: entity.kind.symbol)
                    .foregroundStyle(entity.isOn ? Panel.amber : Panel.mist)
                    .frame(width: 40, height: 40)
                    .background(Panel.ink, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entity.name).font(.headline)
                    Text(entity.value)
                        .font(.subheadline)
                        .foregroundStyle(Panel.mist)
                        .accessibilityIdentifier("state-\(entity.id)")
                }
                Spacer(minLength: 0)
                if busy { ProgressView().accessibilityLabel("Sending command") }
                if entity.kind == .switch || entity.kind == .light {
                    let action: DeviceAction = entity.isOn ? .turnOff : .turnOn
                    Button { send(action) } label: {
                        Label(action.title, systemImage: action.symbol)
                            .labelStyle(.iconOnly)
                            .font(.body.weight(.semibold))
                            .frame(width: 44, height: 44)
                            .foregroundStyle(entity.isOn ? Panel.ink : Panel.text)
                            .background(entity.isOn ? Panel.amber : Panel.ink, in: Circle())
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(action.title) \(entity.name)")
                    .accessibilityIdentifier("power-\(entity.id)")
                }
            }
            let actions = entity.actions
            if !actions.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack { actionButtons(actions) }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading) { actionButtons(actions) }
                }
            }
            if entity.kind == .light, let brightness = entity.brightnessPercent {
                PercentControl(title: "Brightness", value: brightness) {
                    send($0 == 0 ? .turnOff : .brightness($0))
                }
                .accessibilityIdentifier("brightness-\(entity.id)")
            }
            if let position = entity.shadePosition {
                PercentControl(title: "Open position", value: position) { send(.position($0)) }
                    .accessibilityIdentifier("position-\(entity.id)")
            }
        }
        .disabled(!online || !entity.isAvailable || busy)
        .padding(14)
        .background(Panel.surface, in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .contain)
    }

    private func actionButtons(_ actions: [DeviceAction]) -> some View {
        ForEach(actions, id: \.self) { action in
            Button(action.title, systemImage: action.symbol) { send(action) }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel("\(action.title) \(entity.name)")
                .accessibilityIdentifier("\(action.service)-\(entity.id)")
        }
    }
}

private struct PercentControl: View {
    let title: String
    let value: Int
    let submit: (Int) -> Void
    @State private var draft: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int((draft ?? Double(value)).rounded()))%")
                    .monospacedDigit()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Panel.mist)
            .accessibilityHidden(true)
            Slider(value: Binding(
                get: { draft ?? Double(value) },
                set: { newValue in
                    if draft != nil { draft = newValue }
                    else { commit(newValue) }
                }
            ), in: 0...100, step: 1) {
                Text(title)
            } onEditingChanged: { editing in
                if editing {
                    draft = Double(value)
                } else if let draft {
                    self.draft = nil
                    commit(draft)
                }
            }
        }
    }

    private func commit(_ proposed: Double) {
        let level = Int(proposed.rounded())
        if level != value { submit(level) }
    }
}
