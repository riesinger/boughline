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
    let lastChanged: Date?
    let attributes: Attributes

    enum CodingKeys: String, CodingKey {
        case id = "entity_id"
        case state, attributes
        case lastChanged = "last_changed"
    }

    init(id: ID, state: String, lastChanged: Date?, attributes: Attributes) {
        self.id = id
        self.state = state
        self.lastChanged = lastChanged
        self.attributes = attributes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        state = try container.decode(String.self, forKey: .state)
        attributes = try container.decode(Attributes.self, forKey: .attributes)
        lastChanged = try container.decodeIfPresent(String.self, forKey: .lastChanged).flatMap {
            (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0))
                ?? (try? Date.ISO8601FormatStyle().parse($0))
        }
    }

    struct Attributes: Decodable, Equatable, Sendable {
        private(set) var name: String?
        private(set) var unit: String?
        private(set) var userID: String?
        private(set) var deviceClass: String?
        private(set) var startTime: String?
        private(set) var daysUntilCollection: Int?
        private(set) var colorModes: [String]?
        private(set) var rgbColor: [UInt8]?
        private(set) var colorTemperature: Int?
        private(set) var minimumColorTemperature: Int?
        private(set) var maximumColorTemperature: Int?
        private(set) var brightness: Int?
        private(set) var position: Int?
        private(set) var fanSpeed: String?
        private(set) var fanSpeedList: [String]?
        private(set) var options: [String]?
        private(set) var features: Int

        fileprivate enum CodingKeys: String, CodingKey {
            case name = "friendly_name", unit = "unit_of_measurement", deviceClass = "device_class"
            case userID = "user_id", startTime = "start_time"
            case daysUntilCollection = "daysTo"
            case colorModes = "supported_color_modes", brightness, position = "current_position"
            case rgbColor = "rgb_color", colorTemperature = "color_temp_kelvin"
            case minimumColorTemperature = "min_color_temp_kelvin", maximumColorTemperature = "max_color_temp_kelvin"
            case fanSpeed = "fan_speed", fanSpeedList = "fan_speed_list", options
            case features = "supported_features"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            func read<T: Decodable>(_ key: CodingKeys) -> T? { try? container.decodeIfPresent(T.self, forKey: key) }
            name = read(.name)
            unit = read(.unit)
            userID = read(.userID)
            deviceClass = read(.deviceClass)
            startTime = read(.startTime)
            daysUntilCollection = read(.daysUntilCollection) ?? (read(.daysUntilCollection) as String?).flatMap { Int($0) }
            colorModes = read(.colorModes)
            rgbColor = read(.rgbColor)
            colorTemperature = read(.colorTemperature)
            minimumColorTemperature = read(.minimumColorTemperature)
            maximumColorTemperature = read(.maximumColorTemperature)
            brightness = read(.brightness)
            position = read(.position)
            fanSpeed = read(.fanSpeed)
            fanSpeedList = read(.fanSpeedList)
            options = read(.options)
            features = read(.features) ?? 0
        }

        struct Patch: Decodable, Sendable {
            fileprivate let values: Attributes
            fileprivate let keys: [CodingKeys]

            init(from decoder: Decoder) throws {
                keys = try decoder.container(keyedBy: CodingKeys.self).allKeys
                values = try Attributes(from: decoder)
            }
        }

        mutating func apply(_ patch: Patch?, removing removed: [String]?) {
            if let patch {
                for key in patch.keys { set(key, from: patch.values) }
            }
            if let removed {
                for rawKey in removed {
                    if let key = CodingKeys(rawValue: rawKey) { set(key, from: nil) }
                }
            }
        }

        private mutating func set(_ key: CodingKeys, from values: Attributes?) {
            switch key {
            case .name: name = values?.name
            case .unit: unit = values?.unit
            case .userID: userID = values?.userID
            case .deviceClass: deviceClass = values?.deviceClass
            case .startTime: startTime = values?.startTime
            case .daysUntilCollection: daysUntilCollection = values?.daysUntilCollection
            case .colorModes: colorModes = values?.colorModes
            case .rgbColor: rgbColor = values?.rgbColor
            case .colorTemperature: colorTemperature = values?.colorTemperature
            case .minimumColorTemperature: minimumColorTemperature = values?.minimumColorTemperature
            case .maximumColorTemperature: maximumColorTemperature = values?.maximumColorTemperature
            case .brightness: brightness = values?.brightness
            case .position: position = values?.position
            case .fanSpeed: fanSpeed = values?.fanSpeed
            case .fanSpeedList: fanSpeedList = values?.fanSpeedList
            case .options: options = values?.options
            case .features: features = values?.features ?? 0
            }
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
