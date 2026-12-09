import SwiftUI
import UIKit

struct LightAppearanceControls: View {
    let entity: Entity
    let appearance: LightEditQueue.Setting?
    let edit: (LightEditQueue.Setting) -> Void

    var body: some View {
        if entity.supportsLightColor { colorControls }
        if let range = entity.colorTemperatureRange { temperatureControls(range) }
    }

    private var colorControls: some View {
        let selected: LightRGB? = switch appearance {
        case let .color(rgb): rgb
        case .temperature: nil
        default: entity.lightColor
        }
        return VStack(alignment: .leading, spacing: 10) {
            ColorPicker("Light color", selection: Binding(
                get: { selected?.color ?? .white },
                set: { if let rgb = LightRGB(color: $0) { edit(.color(rgb)) } }
            ), supportsOpacity: false)
            .accessibilityIdentifier("light-color-picker")

            HStack(spacing: 8) {
                ForEach(Self.swatches) { swatch in
                    Button {
                        edit(.color(swatch.rgb))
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
        }
        .padding(.top, 4)
    }

    private func temperatureControls(_ range: ClosedRange<Int>) -> some View {
        let initial = entity.attributes.colorTemperature ?? (range.lowerBound + (range.upperBound - range.lowerBound) / 2)
        let temperature = if case let .temperature(edited) = appearance { edited } else { initial }
        let kelvin = min(range.upperBound, max(range.lowerBound, temperature))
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
                set: { edit(.temperature(Int($0.rounded()))) }
            ), in: Double(range.lowerBound)...Double(range.upperBound), step: 1)
            .accessibilityLabel("White temperature")
            .accessibilityValue(Text(reading, format: format))
            .accessibilityIdentifier("light-temperature")
            HStack {
                Button("Warmest") { edit(.temperature(range.lowerBound)) }
                    .accessibilityIdentifier("light-warmest")
                Spacer()
                Button("Coolest") { edit(.temperature(range.upperBound)) }
                    .accessibilityIdentifier("light-coolest")
            }
            .buttonStyle(.glass)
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
