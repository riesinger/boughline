import SwiftUI

// MARK: Climate

/// Thermostat controls: target temperature, HVAC mode, preset and fan mode, named as Home Assistant names them.
struct ClimateControls: View {
    let model: HomeModel
    let entity: Entity
    @State private var draft: Setpoints?
    @Environment(\.locale) private var locale

    struct Setpoints: Equatable {
        var single: Double?
        var low: Double?
        var high: Double?
    }

    private var attributes: Entity.Attributes { entity.attributes }
    private var step: Double {
        attributes.number("target_temp_step") ?? (attributes.unit == "°F" ? 1 : 0.5)
    }
    private var range: ClosedRange<Double> {
        let lower = attributes.number("min_temp") ?? 7
        return lower...max(lower, attributes.number("max_temp") ?? 35)
    }
    private var current: Setpoints {
        Setpoints(single: attributes.number("temperature"), low: attributes.number("target_temp_low"),
                  high: attributes.number("target_temp_high"))
    }
    private var available: Bool { model.isOnline && entity.isAvailable && !model.isAssumed(entity.id) }

    var body: some View {
        let shown = draft ?? current
        VStack(spacing: 20) {
            VStack(spacing: 6) {
                if let single = shown.single {
                    stepper(single, label: Text("Target temperature"), identifier: "climate-target") { value in
                        var next = shown
                        next.single = value
                        draft = next
                    }
                } else if let low = shown.low, let high = shown.high {
                    HStack(spacing: 28) {
                        stepper(low, label: Text("Heat to"), identifier: "climate-low", compact: true) { value in
                            var next = shown
                            next.low = min(value, high)
                            draft = next
                        }
                        stepper(high, label: Text("Cool to"), identifier: "climate-high", compact: true) { value in
                            var next = shown
                            next.high = max(value, low)
                            draft = next
                        }
                    }
                }
                readings
            }
            .disabled(!available)
            if let modes = attributes.strings("hvac_modes"), !modes.isEmpty {
                modePicker(modes)
            }
            optionMenu(attribute: "preset_mode", options: "preset_modes", service: "set_preset_mode",
                       title: "Preset", identifier: "climate-preset")
            optionMenu(attribute: "fan_mode", options: "fan_modes", service: "set_fan_mode",
                       title: "Fan mode", identifier: "climate-fan")
            optionMenu(attribute: "swing_mode", options: "swing_modes", service: "set_swing_mode",
                       title: "Swing mode", identifier: "climate-swing")
        }
        // Like the frontend, send the target after a short pause so repeated taps become one change.
        .task(id: draft) {
            guard let draft, draft != current else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            var data: [String: JSONValue] = [:]
            if let single = draft.single, current.single != nil { data["temperature"] = .number(single) }
            if let low = draft.low, let high = draft.high, current.low != nil {
                data["target_temp_low"] = .number(low)
                data["target_temp_high"] = .number(high)
            }
            await model.callService("set_temperature", data: data, on: entity.id)
            self.draft = nil
        }
    }

    private func format(_ value: Double) -> String {
        let digits = step < 1 ? (step < 0.5 ? 2 : 1) : 0
        return value.formatted(.number.locale(locale).precision(.fractionLength(digits))) + "°"
    }

    private func stepper(_ value: Double, label: Text, identifier: String, compact: Bool = false,
                         set: @escaping (Double) -> Void) -> some View {
        func adjust(_ direction: Double) {
            let next = ((value + direction * step) / step).rounded() * step
            set(min(range.upperBound, max(range.lowerBound, next)))
        }
        return VStack(spacing: 4) {
            label.font(.subheadline).foregroundStyle(.secondary).accessibilityHidden(true)
            HStack(spacing: compact ? 10 : 22) {
                Button { adjust(-1) } label: {
                    Image(systemName: "minus").frame(width: 28, height: 28)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .disabled(value <= range.lowerBound)
                .accessibilityLabel(Text("Decrease"))
                .accessibilityIdentifier("\(identifier)-decrease")
                Text(verbatim: format(value))
                    .font(compact ? .largeTitle.weight(.semibold) : .system(size: 64, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: value))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .accessibilityLabel(label)
                    .accessibilityValue(Text(verbatim: format(value)))
                    .accessibilityAdjustableAction { direction in
                        adjust(direction == .increment ? 1 : -1)
                    }
                    .accessibilityIdentifier(identifier)
                Button { adjust(1) } label: {
                    Image(systemName: "plus").frame(width: 28, height: 28)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .disabled(value >= range.upperBound)
                .accessibilityLabel(Text("Increase"))
                .accessibilityIdentifier("\(identifier)-increase")
            }
            .accessibilityElement(children: .contain)
        }
    }

    @ViewBuilder
    private var readings: some View {
        let translations = model.stateTranslations
        let action = attributes.string("hvac_action").map {
            translations.displayLabel(for: $0, attribute: "hvac_action", of: entity)
        }
        let temperature = attributes.number("current_temperature").map { String(localized: "Now \(format($0))") }
        let humidity = attributes.number("current_humidity").map {
            ($0 / 100).formatted(.percent.locale(locale).precision(.fractionLength(0)))
        }
        let parts = [action, temperature, humidity].compactMap { $0 }
        if !parts.isEmpty {
            Text(verbatim: parts.joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("climate-readings")
        }
    }

    private func modePicker(_ modes: [String]) -> some View {
        let translations = model.stateTranslations
        return VStack(alignment: .leading, spacing: 8) {
            Text("Mode").font(.headline).accessibilityAddTraits(.isHeader)
            GlassEffectContainer(spacing: 8) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
                    ForEach(modes, id: \.self) { mode in
                        let selected = entity.state == mode
                        Button {
                            Task { await model.callService("set_hvac_mode", data: ["hvac_mode": .string(mode)], on: entity.id) }
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: Self.symbol(forMode: mode))
                                Text(verbatim: translations.label(for: mode, of: entity) ?? mode)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity, minHeight: 52)
                        }
                        .buttonStyle(selected ? AnyButtonStyle(.glassProminent) : AnyButtonStyle(.glass))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("climate-mode-\(mode)")
                    }
                }
            }
        }
        .disabled(!available || model.isCommandPending(for: entity.id))
    }

    static func symbol(forMode mode: String) -> String {
        switch mode {
        case "off": "power"
        case "heat": "flame"
        case "cool": "snowflake"
        case "heat_cool": "arrow.up.arrow.down"
        case "auto": "a.circle"
        case "dry": "drop"
        case "fan_only": "fan"
        default: "thermometer.medium"
        }
    }

    @ViewBuilder
    private func optionMenu(attribute: String, options key: String, service: String,
                            title: LocalizedStringKey, identifier: String) -> some View {
        if let options = attributes.strings(key), !options.isEmpty {
            let translations = model.stateTranslations
            OptionMenu(title: title, identifier: identifier, options: options, current: attributes.string(attribute),
                       label: { translations.displayLabel(for: $0, attribute: attribute, of: entity) },
                       available: available, busy: model.isCommandPending(for: entity.id)) { option in
                Task { await model.callService(service, data: [attribute: .string(option)], on: entity.id) }
            }
        }
    }
}

/// Lets a button switch between the glass styles.
private struct AnyButtonStyle: PrimitiveButtonStyle {
    private let make: (Configuration) -> AnyView

    init<Style: PrimitiveButtonStyle>(_ style: Style) {
        make = { AnyView(style.makeBody(configuration: $0)) }
    }

    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

// MARK: Options

/// A menu of options, such as a climate preset, showing the current one.
struct OptionMenu: View {
    let title: LocalizedStringKey
    let identifier: String
    let options: [String]
    let current: String?
    let label: (String) -> String
    let available: Bool
    let busy: Bool
    let choose: @MainActor @Sendable (String) -> Void

    var body: some View {
        let selection = current.flatMap { options.contains($0) ? $0 : nil }
        let value = selection.map { Text(verbatim: label($0)) } ?? Text("Unknown")
        Menu {
            Picker(selection: Binding(get: { selection ?? "" }, set: choose)) {
                ForEach(options, id: \.self) { option in
                    Text(verbatim: label(option)).tag(option)
                        .accessibilityIdentifier("\(identifier)-option-\(option)")
                }
            } label: {
                Text(title)
            }
            .pickerStyle(.inline)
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
        .disabled(!available || busy)
        .accessibilityLabel(Text(title))
        .accessibilityValue(value)
        .accessibilityIdentifier(identifier)
    }
}

/// The options of an `input_select` or `select`, as a list with the current one checked.
struct SelectControls: View {
    let model: HomeModel
    let entity: Entity

    var body: some View {
        let options = entity.attributes.options ?? []
        let available = model.isOnline && entity.isAvailable && !model.isAssumed(entity.id)
        let busy = model.isCommandPending(for: entity.id)
        VStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.element) { offset, option in
                if offset > 0 { Divider().padding(.leading, 16) }
                let selected = entity.state == option
                Button {
                    guard !selected else { return }
                    Task { await model.callService("select_option", data: ["option": .string(option)], on: entity.id) }
                } label: {
                    HStack(spacing: 12) {
                        // Helper options are user-supplied; select entities can have translated options.
                        Text(verbatim: model.stateTranslations.label(for: option, of: entity) ?? option)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if selected {
                            Image(systemName: "checkmark")
                                .fontWeight(.semibold)
                                .foregroundStyle(.tint)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("option-\(option)")
            }
        }
        .background(.regularMaterial, in: .rect(cornerRadius: 22))
        .disabled(!available || busy)
        .overlay {
            if options.isEmpty {
                Text("No options available").foregroundStyle(.secondary).padding()
            }
        }
    }
}

// MARK: Lights

/// A large brightness bar. Horizontal drags set the level; vertical ones are left alone so the sheet still scrolls.
struct BrightnessControl: View {
    let value: Int
    let tint: Color
    let identifier: String
    let submit: (Int) -> Void
    @State private var draft: Double?
    @State private var direction: Axis?

    var body: some View {
        let shown = draft ?? Double(value)
        let percent = Text(shown.rounded() / 100, format: .percent.precision(.fractionLength(0)))
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Rectangle().fill(.quaternary)
                Rectangle()
                    .fill(tint.gradient)
                    .frame(width: width * shown / 100)
                HStack {
                    Image(systemName: shown > 0 ? "lightbulb.fill" : "lightbulb")
                    Text("Brightness")
                    Spacer()
                    percent.monospacedDigit().contentTransition(.numericText(value: shown))
                }
                .font(.headline)
                .foregroundStyle(shown > 15 ? AnyShapeStyle(.black.opacity(0.7)) : AnyShapeStyle(.primary))
                .padding(.horizontal, 20)
            }
            .clipShape(.rect(cornerRadius: 24))
            .contentShape(.rect(cornerRadius: 24))
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { gesture in
                        if direction == nil {
                            let horizontal = abs(gesture.translation.width) > abs(gesture.translation.height)
                            direction = horizontal ? .horizontal : .vertical
                        }
                        guard direction == .horizontal else { return }
                        draft = min(100, max(0, gesture.location.x / width * 100)).rounded()
                    }
                    .onEnded { _ in
                        if direction == .horizontal, let draft { commit(draft) }
                        draft = nil
                        direction = nil
                    }
            )
        }
        .frame(height: 64)
        .accessibilityElement(children: .ignore)
        // Tests and VoiceOver see a standard slider.
        .accessibilityRepresentation {
            Slider(value: Binding(get: { shown }, set: { commit($0) }), in: 0...100, step: 1) {
                Text("Brightness")
            }
            .accessibilityValue(percent)
        }
        .accessibilityIdentifier(identifier)
    }

    private func commit(_ proposed: Double) {
        let level = Int(proposed.rounded())
        if level != value { submit(level) }
    }
}

/// The light's effects, such as “Rainbow”, from its `effect_list`.
struct LightEffectMenu: View {
    let model: HomeModel
    let entity: Entity

    var body: some View {
        if let effects = entity.attributes.strings("effect_list"), !effects.isEmpty {
            let translations = model.stateTranslations
            OptionMenu(title: "Effect", identifier: "light-effect", options: effects,
                       current: entity.attributes.string("effect"),
                       label: { translations.label(for: $0, attribute: "effect", of: entity) ?? $0 },
                       available: model.isOnline && entity.isAvailable && !model.isAssumed(entity.id),
                       busy: model.isCommandPending(for: entity.id)) { effect in
                Task { await model.callService("turn_on", data: ["effect": .string(effect)], on: entity.id) }
            }
        }
    }
}

// MARK: Vacuum

/// Battery and status details that vacuums report as attributes.
struct VacuumStatus: View {
    let model: HomeModel
    let entity: Entity
    @Environment(\.locale) private var locale

    var body: some View {
        let battery = entity.attributes.number("battery_level")
        let status = entity.attributes.string("status")
        if battery != nil || status != nil {
            HStack(spacing: 16) {
                if let battery {
                    Label {
                        Text((battery / 100).formatted(.percent.locale(locale).precision(.fractionLength(0))))
                            .monospacedDigit()
                    } icon: {
                        Image(systemName: Self.batterySymbol(battery, charging: entity.state == "docked"))
                    }
                    .accessibilityLabel(Text("Battery"))
                    .accessibilityValue(Text((battery / 100).formatted(.percent.locale(locale).precision(.fractionLength(0)))))
                    .accessibilityIdentifier("vacuum-battery")
                }
                if let status, !status.isEmpty {
                    // Integrations report this as free text.
                    Text(verbatim: status).lineLimit(2)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    static func batterySymbol(_ level: Double, charging: Bool) -> String {
        if charging { return "battery.100percent.bolt" }
        switch level {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}
