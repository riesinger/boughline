import SwiftUI
import UIKit

struct LightAppearanceControls: View {
    let entity: Entity
    let send: (DeviceAction) -> Void
    @State private var draftColor: LightRGB?
    @State private var draftTemperature: Int?

    var body: some View {
        if entity.supportsLightColor { colorControls }
        if let range = entity.colorTemperatureRange { temperatureControls(range) }
    }

    private var colorControls: some View {
        let selected = draftColor ?? entity.lightColor
        return VStack(alignment: .leading, spacing: 10) {
            ColorPicker("Light color", selection: Binding(
                get: { selected?.color ?? .white },
                set: { if let rgb = LightRGB(color: $0) { draftColor = rgb } }
            ), supportsOpacity: false)
            .accessibilityIdentifier("light-color-picker")

            HStack(spacing: 8) {
                ForEach(Self.swatches) { swatch in
                    Button {
                        draftColor = swatch.rgb
                    } label: {
                        Circle()
                            .fill(swatch.rgb.color)
                            .overlay { Circle().strokeBorder(.primary.opacity(0.15), lineWidth: 1) }
                            .padding(5)
                            .frame(width: 44, height: 44)
                            .overlay {
                                if selected == swatch.rgb { Circle().strokeBorder(.primary, lineWidth: 2) }
                            }
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(swatch.name))
                    .accessibilityAddTraits(selected == swatch.rgb ? .isSelected : [])
                    .accessibilityIdentifier("light-swatch-\(swatch.id)")
                }
            }
            Button("Apply color", systemImage: "paintpalette") {
                guard let draftColor else { return }
                send(.lightColor(draftColor))
                self.draftColor = nil
            }
            .buttonStyle(.glass)
            .disabled(draftColor == nil)
            .accessibilityIdentifier("apply-light-color")
        }
        .padding(.top, 4)
    }

    private func temperatureControls(_ range: ClosedRange<Int>) -> some View {
        let initial = entity.attributes.colorTemperature ?? (range.lowerBound + (range.upperBound - range.lowerBound) / 2)
        let kelvin = min(range.upperBound, max(range.lowerBound, draftTemperature ?? initial))
        let reading = Measurement(value: Double(kelvin), unit: UnitTemperature.kelvin)
        let format: Measurement<UnitTemperature>.FormatStyle = .measurement(width: .abbreviated, usage: .asProvided)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("White temperature")
                Spacer()
                Text(reading, format: format).monospacedDigit().foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
            Slider(value: Binding(
                get: { Double(kelvin) },
                set: { draftTemperature = Int($0.rounded()) }
            ), in: Double(range.lowerBound)...Double(range.upperBound), step: 1)
            .accessibilityLabel("White temperature")
            .accessibilityValue(Text(reading, format: format))
            .accessibilityIdentifier("light-temperature")
            HStack {
                Button("Warmest") { draftTemperature = range.lowerBound }
                    .accessibilityIdentifier("light-warmest")
                Spacer()
                Button("Coolest") { draftTemperature = range.upperBound }
                    .accessibilityIdentifier("light-coolest")
            }
            .buttonStyle(.glass)
            Button("Apply temperature", systemImage: "thermometer.medium") {
                send(.colorTemperature(kelvin))
                draftTemperature = nil
            }
            .buttonStyle(.glass)
            .disabled(draftTemperature == nil)
            .accessibilityIdentifier("apply-light-temperature")
        }
        .padding(.top, 4)
    }

    private struct Swatch: Identifiable {
        let id: String
        let name: LocalizedStringResource
        let rgb: LightRGB
    }

    private static let swatches = [
        Swatch(id: "red", name: "Red", rgb: LightRGB(red: 255, green: 56, blue: 60)),
        Swatch(id: "amber", name: "Amber", rgb: LightRGB(red: 255, green: 165, blue: 39)),
        Swatch(id: "green", name: "Green", rgb: LightRGB(red: 48, green: 209, blue: 88)),
        Swatch(id: "blue", name: "Blue", rgb: LightRGB(red: 45, green: 125, blue: 255)),
        Swatch(id: "purple", name: "Purple", rgb: LightRGB(red: 175, green: 82, blue: 255)),
    ]
}

private extension LightRGB {
    static let srgb = CGColorSpace(name: CGColorSpace.sRGB)

    var color: Color {
        Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
    }

    init?(color: Color) {
        guard let space = Self.srgb,
              let components = UIColor(color).cgColor.converted(to: space, intent: .relativeColorimetric, options: nil)?.components else { return nil }
        func byte(_ value: CGFloat) -> UInt8 { UInt8((min(1, max(0, value)) * 255).rounded()) }
        self.init(red: byte(components[0]), green: byte(components[1]), blue: byte(components[2]))
    }
}
