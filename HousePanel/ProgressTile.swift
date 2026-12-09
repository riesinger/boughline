import SwiftUI

struct ProgressTile: View {
    let name: String
    let reading: DashboardProgress.Reading?
    let isETA: Bool
    @Environment(\.locale) private var locale
    @State private var now = Date.now

    var body: some View {
        switch reading {
        case let .numeric(fraction):
            card(summary: percent(fraction), fraction: fraction)
        case let .deadline(interval):
            let sample = DashboardProgress.sample(interval, at: now)
            countdown(seconds: sample.seconds, fraction: sample.fraction)
                .task(id: interval.end) { await updateTime(until: interval.end) }
        case let .remaining(seconds, fraction):
            countdown(seconds: seconds, fraction: fraction)
        case nil:
            card(summary: Text("No reading"), fraction: nil)
        }
    }

    private func updateTime(until end: Date) async {
        while !Task.isCancelled {
            now = .now
            let remaining = end.timeIntervalSince(now)
            guard remaining > 0 else { return }
            do { try await Task.sleep(for: .seconds(min(remaining, 1))) }
            catch { return }
        }
    }

    private func countdown(seconds: TimeInterval, fraction: Double) -> some View {
        let summary: Text
        if seconds > 0 {
            let time = Duration.seconds(seconds.rounded(.up)).formatted(
                .units(allowed: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2).locale(locale)
            )
            summary = Text("\(time) left")
        } else {
            summary = Text("ETA reached")
        }
        return card(summary: summary, fraction: fraction, spokenValue: Text("\(summary), \(percent(fraction))"))
    }

    private func percent(_ value: Double) -> Text {
        Text(value, format: .percent.precision(.fractionLength(0)))
    }

    private func card(summary: Text, fraction: Double?, spokenValue: Text? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(name).lineLimit(2)
            } icon: {
                Image(systemName: isETA ? "clock" : "chart.bar.xaxis").foregroundStyle(.tint)
            }
            .font(.subheadline.weight(.semibold))

            summary
                .font(.caption.weight(fraction == nil ? .regular : .semibold))
                .foregroundStyle(fraction == nil ? .secondary : .primary)
                .monospacedDigit()
            if let fraction { ProgressView(value: fraction) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: 22))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(spokenValue ?? summary)
        .accessibilityIdentifier("progress-tile")
    }
}
