import SwiftUI

struct LightsOverviewBadge: View {
    let model: HomeModel
    let name: String

    var body: some View {
        let count = model.lightsOnCount
        let countText = model.isOnline ? Text("\(count) lights on") : Text("—")
        let status = unavailableStatus
        Button {
            Task { await model.turnOffAllLights() }
        } label: {
            HStack(spacing: 8) {
                if model.isTurningOffAllLights {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: count > 0 && model.isOnline ? "lightbulb.fill" : "lightbulb")
                        .foregroundStyle(count > 0 && model.isOnline ? Color.accentColor : Color.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.caption).foregroundStyle(.secondary)
                    countText.font(.subheadline.weight(.semibold)).monospacedDigit()
                }
                if model.isOnline {
                    Image(systemName: "power")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
        }
        .buttonStyle(.glass)
        .disabled(!model.canTurnOffAllLights)
        .accessibilityLabel(Text(name))
        .accessibilityValue(countText)
        .accessibilityHint(Text(status ?? "Switches off all lights."))
        .accessibilityIdentifier("lights-overview")
    }

    private var unavailableStatus: LocalizedStringKey? {
        if model.isTurningOffAllLights { return "Switching off all lights…" }
        switch model.link {
        case .checking: return "Waiting for Home Assistant"
        case .offline: return "Offline"
        case .online: return model.canTurnOffAllLights ? nil : "Waiting for a light command…"
        }
    }
}
