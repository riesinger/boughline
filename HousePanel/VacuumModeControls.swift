import SwiftUI

struct VacuumModeControls: View {
    let model: HomeModel
    let vacuum: Entity
    let modeEntityID: Entity.ID?

    var body: some View {
        if let modeEntityID {
            let linkedEntity = model.entities[modeEntityID]
            let select = linkedEntity?.domain == "select" ? linkedEntity : nil
            VacuumModeMenu(
                title: "Cleaning mode",
                identifier: "vacuum-select-mode",
                options: select?.attributes.options ?? [],
                current: select?.state,
                available: model.isOnline && select?.isAvailable == true,
                busy: model.isCommandPending(for: modeEntityID)
            ) { option in
                Task { await model.send(.selectOption(option), to: modeEntityID) }
            }
        }
        if vacuum.supportsVacuumFanSpeed {
            VacuumModeMenu(
                title: modeEntityID == nil ? "Cleaning mode" : "Suction power",
                identifier: "vacuum-mode",
                options: vacuum.attributes.fanSpeedList ?? [],
                current: vacuum.attributes.fanSpeed,
                available: model.isOnline && vacuum.isAvailable,
                busy: model.isCommandPending(for: vacuum.id)
            ) { speed in
                Task { await model.send(.fanSpeed(speed), to: vacuum.id) }
            }
        }
    }
}

private struct VacuumModeMenu: View {
    let title: LocalizedStringKey
    let identifier: String
    let options: [String]
    let current: String?
    let available: Bool
    let busy: Bool
    let choose: (String) -> Void

    var body: some View {
        let selection = current.flatMap { options.contains($0) ? $0 : nil }
        let value = valueLabel(selection)
        Menu {
            ForEach(options, id: \.self) { option in
                Button { choose(option) } label: {
                    if selection == option {
                        Label {
                            Text(verbatim: option)
                        } icon: {
                            Image(systemName: "checkmark")
                        }
                    } else {
                        Text(verbatim: option)
                    }
                }
                .accessibilityAddTraits(selection == option ? .isSelected : [])
                .accessibilityIdentifier("\(identifier)-option-\(option)")
            }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline)
                    value.font(.body.weight(.semibold))
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .menuIndicator(.hidden)
        .menuOrder(.fixed)
        .disabled(!available || options.isEmpty || busy)
        .accessibilityLabel(Text(title))
        .accessibilityValue(value)
        .accessibilityIdentifier(identifier)
    }

    private func valueLabel(_ selection: String?) -> Text {
        if !available { return Text("Unavailable") }
        if options.isEmpty { return Text("No options available") }
        if let selection { return Text(verbatim: selection) }
        return Text("Unknown")
    }
}
