import Foundation

struct LightEditQueue {
    enum Setting: Equatable {
        case brightness(Int), color(LightRGB), temperature(Int)

        fileprivate var isBrightness: Bool {
            if case .brightness = self { return true }
            return false
        }

        var action: DeviceAction {
            switch self {
            case .brightness(0): .turnOff
            case let .brightness(value): .brightness(value)
            case let .color(rgb): .lightColor(rgb)
            case let .temperature(kelvin): .colorTemperature(kelvin)
            }
        }
    }

    struct Edit {
        let setting: Setting
        let due: ContinuousClock.Instant
    }

    private var brightness: Edit?
    // RGB and temperature are alternative ways to set the light's color, not independent settings.
    private var appearance: Edit?
    private var sending: Setting?

    var next: Edit? {
        if let brightness, let appearance { return brightness.due <= appearance.due ? brightness : appearance }
        return brightness ?? appearance
    }

    var brightnessValue: Int? {
        if case let .brightness(value) = brightness?.setting ?? sending { return value }
        return nil
    }

    var appearanceValue: Setting? {
        appearance?.setting ?? sending.flatMap { $0.isBrightness ? nil : $0 }
    }

    mutating func enqueue(_ setting: Setting, at now: ContinuousClock.Instant = .now) {
        let waiting = setting.isBrightness ? brightness : appearance
        guard (waiting?.setting ?? sending) != setting else { return }
        let edit = Edit(setting: setting, due: now.advanced(by: .milliseconds(50)))
        if setting.isBrightness { brightness = edit }
        else { appearance = edit }
    }

    mutating func begin(_ edit: Edit) {
        sending = edit.setting
        if edit.setting.isBrightness { brightness = nil }
        else { appearance = nil }
    }

    mutating func finish() { sending = nil }
}
