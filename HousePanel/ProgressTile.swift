import SwiftUI

struct ProgressTile: View {
    let name: String
    let fraction: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(name).lineLimit(2)
            } icon: {
                Image(systemName: "chart.bar.xaxis").foregroundStyle(.tint)
            }
            .font(.subheadline.weight(.semibold))

            if let fraction {
                Text(fraction, format: .percent.precision(.fractionLength(0)))
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                ProgressView(value: fraction)
            } else {
                Text("No reading")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: 22))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(fraction.map { Text($0, format: .percent.precision(.fractionLength(0))) } ?? Text("No reading"))
        .accessibilityIdentifier("progress-tile")
    }
}
