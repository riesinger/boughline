import Foundation

enum EntityKind: Hashable, Sendable {
    case `switch`, light, vacuum, shade, information

    var symbol: String {
        switch self {
        case .switch: "powerplug"
        case .light: "lightbulb"
        case .vacuum: "robotic.vacuum"
        case .shade: "blinds.horizontal.closed"
        case .information: "waveform.path"
        }
    }
}

struct Entity: Decodable, Identifiable, Sendable {
    let id: String
    let state: String
    let lastChanged: String?
    let attributes: Attributes

    enum CodingKeys: String, CodingKey {
        case id = "entity_id"
        case state, attributes
        case lastChanged = "last_changed"
    }

    struct Attributes: Decodable, Sendable {
        let name: String?
        let unit: String?
        let userID: String?
        let deviceClass: String?
        let colorModes: [String]?
        let rgbColor: [UInt8]?
        let colorTemperature: Int?
        let minimumColorTemperature: Int?
        let maximumColorTemperature: Int?
        let brightness: Int?
        let position: Int?
        let fanSpeed: String?
        let fanSpeedList: [String]?
        let options: [String]?
        let features: Int

        private enum CodingKeys: String, CodingKey {
            case name = "friendly_name", unit = "unit_of_measurement", deviceClass = "device_class"
            case userID = "user_id"
            case colorModes = "supported_color_modes", brightness, position = "current_position"
            case rgbColor = "rgb_color", colorTemperature = "color_temp_kelvin"
            case minimumColorTemperature = "min_color_temp_kelvin", maximumColorTemperature = "max_color_temp_kelvin"
            case fanSpeed = "fan_speed", fanSpeedList = "fan_speed_list", options
            case features = "supported_features"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try? container.decode(String.self, forKey: .name)
            unit = try? container.decode(String.self, forKey: .unit)
            userID = try? container.decode(String.self, forKey: .userID)
            deviceClass = try? container.decode(String.self, forKey: .deviceClass)
            colorModes = try? container.decode([String].self, forKey: .colorModes)
            rgbColor = try? container.decode([UInt8].self, forKey: .rgbColor)
            colorTemperature = try? container.decode(Int.self, forKey: .colorTemperature)
            minimumColorTemperature = try? container.decode(Int.self, forKey: .minimumColorTemperature)
            maximumColorTemperature = try? container.decode(Int.self, forKey: .maximumColorTemperature)
            brightness = try? container.decode(Int.self, forKey: .brightness)
            position = try? container.decode(Int.self, forKey: .position)
            fanSpeed = try? container.decode(String.self, forKey: .fanSpeed)
            fanSpeedList = try? container.decode([String].self, forKey: .fanSpeedList)
            options = try? container.decode([String].self, forKey: .options)
            features = (try? container.decode(Int.self, forKey: .features)) ?? 0
        }
    }

    var domain: String { String(id.prefix(while: { $0 != "." })) }
    var name: String { attributes.name ?? id }
    var kind: EntityKind {
        switch domain {
        case "switch": .switch
        case "light": .light
        case "vacuum": .vacuum
        case "cover":
            switch attributes.deviceClass {
            case nil, "awning", "blind", "curtain", "shade", "shutter": .shade
            default: .information
            }
        default: .information
        }
    }
    var isAvailable: Bool { state != "unavailable" && state != "unknown" }
    var isOn: Bool { state == "on" }

    func value(locale: Locale) -> String {
        value(for: state, locale: locale)
    }

    func value(for state: String, locale: Locale) -> String {
        let resource: LocalizedStringResource? = switch state {
        case "on": "On"
        case "off": "Off"
        case "open": "Open"
        case "closed": "Closed"
        case "opening": "Opening"
        case "closing": "Closing"
        case "docked": "Docked"
        case "idle": "Idle"
        case "cleaning": "Cleaning"
        case "paused": "Paused"
        case "returning": "Returning"
        case "error": "Error"
        case "unavailable": "Unavailable"
        case "unknown": "Unknown"
        default: nil
        }
        let label: String
        if var resource {
            resource.locale = locale
            label = String(localized: resource)
        } else if (domain == "sensor" || attributes.unit != nil),
                  state.utf8.count <= 38,
                  let reading = state.wholeMatch(of: #/-?[0-9]+(?:\.([0-9]+))?/#),
                  let number = Decimal(string: state, locale: Locale(identifier: "en_US_POSIX")) {
            label = number.formatted(.number.locale(locale)
                .precision(.fractionLength(reading.1?.count ?? 0)))
        } else {
            label = state
        }
        guard state != "unavailable", state != "unknown", let unit = attributes.unit, !unit.isEmpty else { return label }
        return "\(label)\u{00A0}\(unit)"
    }
    var badgeSymbol: String {
        switch attributes.deviceClass {
        case "temperature": "thermometer.medium"
        case "humidity", "moisture": "drop"
        case "battery": "battery.75percent"
        case "power", "energy": "bolt"
        case "illuminance": "sun.max"
        case "motion", "presence", "occupancy": "figure.walk"
        case "door": "door.left.hand.closed"
        case "window": "window.vertical.closed"
        default: kind.symbol
        }
    }

    var brightnessPercent: Int? {
        guard let modes = attributes.colorModes,
              modes.contains(where: { $0 != "onoff" && $0 != "unknown" }) else { return nil }
        if !isOn { return 0 }
        return attributes.brightness.map { Int((Double(min(255, max(0, $0))) / 2.55).rounded()) }
    }

    var supportsLightColor: Bool {
        kind == .light && attributes.colorModes?.contains(where: {
            switch $0 {
            case "hs", "xy", "rgb", "rgbw", "rgbww": true
            default: false
            }
        }) == true
    }

    var lightColor: LightRGB? {
        guard let rgb = attributes.rgbColor, rgb.count == 3 else { return nil }
        return LightRGB(red: rgb[0], green: rgb[1], blue: rgb[2])
    }

    var colorTemperatureRange: ClosedRange<Int>? {
        guard kind == .light, let modes = attributes.colorModes,
              modes.contains("color_temp") || modes.contains("rgbww") else { return nil }
        let lower = attributes.minimumColorTemperature ?? 2000
        let upper = attributes.maximumColorTemperature ?? 6535
        guard lower > 0, upper > lower else { return nil }
        return lower...upper
    }

    var shadePosition: Int? {
        guard kind == .shade, hasFeature(4) else { return nil }
        return attributes.position.map { min(100, max(0, $0)) }
    }

    var supportsRoomCleaning: Bool { kind == .vacuum && hasFeature(16384) }
    var supportsVacuumFanSpeed: Bool { kind == .vacuum && hasFeature(32) }

    var actions: [DeviceAction] {
        switch kind {
        case .vacuum:
            guard isAvailable else { return [] }
            let cleaning = state == "cleaning" || state == "on"
            var actions: [DeviceAction] = []
            if hasFeature(8192), !cleaning { actions.append(.start) }
            if hasFeature(4), cleaning { actions.append(.pause) }
            if hasFeature(16), state != "docked", state != "returning" { actions.append(.dock) }
            if hasFeature(8), state != "idle", state != "docked", state != "off" { actions.append(.stopVacuum) }
            return actions
        case .shade:
            var actions: [DeviceAction] = []
            if hasFeature(1) { actions.append(.open) }
            if hasFeature(8) { actions.append(.stopShade) }
            if hasFeature(2) { actions.append(.close) }
            return actions
        default: return []
        }
    }

    // Home Assistant reuses feature bits across domains.
    private func hasFeature(_ bit: Int) -> Bool { attributes.features & bit == bit }
}

struct LightRGB: Hashable, Sendable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8
}

enum DeviceAction: Hashable, Sendable {
    case turnOn, turnOff, brightness(Int), start, pause, stopVacuum, dock
    case lightColor(LightRGB), colorTemperature(Int)
    case cleanRooms([VacuumRoom.ID])
    case fanSpeed(String), selectOption(String)
    case open, close, stopShade, position(Int)

    var service: String {
        switch self {
        case .turnOn, .brightness, .lightColor, .colorTemperature: "turn_on"
        case .turnOff: "turn_off"
        case .start: "start"
        case .pause: "pause"
        case .stopVacuum: "stop"
        case .dock: "return_to_base"
        case .cleanRooms: "clean_area"
        case .fanSpeed: "set_fan_speed"
        case .selectOption: "select_option"
        case .open: "open_cover"
        case .close: "close_cover"
        case .stopShade: "stop_cover"
        case .position: "set_cover_position"
        }
    }
    var parameter: (String, Any)? {
        switch self {
        case let .brightness(value): ("brightness_pct", value)
        case let .lightColor(color): ("rgb_color", [color.red, color.green, color.blue])
        case let .colorTemperature(kelvin): ("color_temp_kelvin", kelvin)
        case let .position(value): ("position", value)
        case let .cleanRooms(ids): ("cleaning_area_id", ids)
        case let .fanSpeed(speed): ("fan_speed", speed)
        case let .selectOption(option): ("option", option)
        default: nil
        }
    }
    var title: LocalizedStringResource {
        switch self {
        case .turnOn: "Turn on"
        case .turnOff: "Turn off"
        case .brightness: "Set brightness"
        case .lightColor: "Light color"
        case .colorTemperature: "White temperature"
        case .start: "Start"
        case .pause: "Pause"
        case .stopVacuum, .stopShade: "Stop"
        case .dock: "Dock"
        case .cleanRooms: "Clean rooms"
        case .fanSpeed: "Suction power"
        case .selectOption: "Cleaning mode"
        case .open: LocalizedStringResource("Open (shade action)", defaultValue: "Open")
        case .close: "Close"
        case .position: "Set position"
        }
    }
    var symbol: String {
        switch self {
        case .turnOn, .turnOff: "power"
        case .brightness: "sun.max"
        case .lightColor: "paintpalette"
        case .colorTemperature: "thermometer.medium"
        case .start: "play.fill"
        case .pause: "pause.fill"
        case .stopVacuum, .stopShade: "stop.fill"
        case .dock: "arrow.uturn.down"
        case .cleanRooms: "square.grid.2x2"
        case .fanSpeed: "fan"
        case .selectOption: "list.bullet"
        case .open: "chevron.up"
        case .close: "chevron.down"
        case .position: "arrow.up.and.down"
        }
    }
}
