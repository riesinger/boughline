import SwiftUI

struct VacuumModeControls: View {
    let model: HomeModel
    let vacuum: Entity
    let modeEntityID: Entity.ID?
    @State private var localizedOptions: [Entity.ID: [String: String]] = [:]

    private struct Lookup: Equatable {
        let session: UUID
        let entityIDs: [Entity.ID]
    }

    var body: some View {
        let select = modeEntityID.flatMap { model.entities[$0] }.flatMap { $0.domain == "select" ? $0 : nil }
        let lookup = Lookup(session: model.sessionID, entityIDs: [
            vacuum.supportsVacuumFanSpeed ? vacuum.id : nil, select?.id
        ].compactMap { $0 })
        VStack(spacing: 18) {
            if let modeEntityID {
                VacuumModeMenu(
                    title: "Cleaning mode",
                    identifier: "vacuum-select-mode",
                    kind: .cleaning,
                    labels: localizedOptions[modeEntityID] ?? [:],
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
                    title: "Suction power",
                    identifier: "vacuum-mode",
                    kind: .suction,
                    labels: localizedOptions[vacuum.id] ?? [:],
                    options: vacuum.attributes.fanSpeedList ?? [],
                    current: vacuum.attributes.fanSpeed,
                    available: model.isOnline && vacuum.isAvailable,
                    busy: model.isCommandPending(for: vacuum.id)
                ) { speed in
                    Task { await model.send(.fanSpeed(speed), to: vacuum.id) }
                }
            }
        }
        .task(id: lookup) {
            localizedOptions = [:]
            guard !lookup.entityIDs.isEmpty else { return }
            let language = Bundle.main.preferredLocalizations.first ?? "en"
            // Labels are optional; missing metadata or translations must not block device controls.
            guard let labels = try? await model.vacuumOptionLabels(for: lookup.entityIDs, language: language),
                  !Task.isCancelled, lookup.session == model.sessionID else { return }
            localizedOptions = labels
        }
    }
}

private struct VacuumModeMenu: View {
    let title: LocalizedStringKey
    let identifier: String
    let kind: VacuumOptionKind
    let labels: [String: String]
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
                            Text(verbatim: label(for: option))
                        } icon: {
                            Image(systemName: "checkmark")
                        }
                    } else {
                        Text(verbatim: label(for: option))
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

    private func label(for option: String) -> String {
        labels[option] ?? kind.fallbackLabel(for: option)
    }

    private func valueLabel(_ selection: String?) -> Text {
        if !available { return Text("Unavailable") }
        if options.isEmpty { return Text("No options available") }
        if let selection { return Text(verbatim: label(for: selection)) }
        return Text("Unknown")
    }
}
