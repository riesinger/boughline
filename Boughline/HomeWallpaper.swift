import SwiftUI

struct HomeWallpaper: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let dark = colorScheme == .dark
        ZStack {
            if reduceTransparency {
                Color(uiColor: .systemGroupedBackground)
            } else {
                LinearGradient(
                    colors: dark
                        ? [Color(red: 0.15, green: 0.25, blue: 0.32), Color(red: 0.10, green: 0.15, blue: 0.18)]
                        : [Color(red: 0.80, green: 0.88, blue: 0.92), Color(red: 0.93, green: 0.95, blue: 0.93)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                EllipticalGradient(
                    colors: [dark ? Color(red: 0.40, green: 0.25, blue: 0.16) : Color(red: 0.95, green: 0.82, blue: 0.64), .clear],
                    center: .bottomTrailing, endRadiusFraction: 0.95
                )
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
