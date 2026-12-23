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

struct Entity: Codable, Identifiable, Sendable, Equatable {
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

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(state, forKey: .state)
        try container.encode(attributes, forKey: .attributes)
        try container.encodeIfPresent(lastChanged.map { $0.formatted(.iso8601) }, forKey: .lastChanged)
    }

    /// All attributes as Home Assistant sent them, with typed accessors for the ones Boughline renders.
    struct Attributes: Codable, Equatable, Sendable {
        private(set) var values: [String: JSONValue]

        init(_ values: [String: JSONValue] = [:]) {
            self.values = values
        }

        init(from decoder: Decoder) throws {
            values = try decoder.singleValueContainer().decode([String: JSONValue].self)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(values)
        }

        subscript(key: String) -> JSONValue? { values[key] }

        func string(_ key: String) -> String? { values[key]?.string }
        func number(_ key: String) -> Double? {
            if case let .number(value) = values[key] { value } else { nil }
        }
        func integer(_ key: String) -> Int? { number(key).map { Int($0) } }
        func strings(_ key: String) -> [String]? { values[key]?.array?.compactMap(\.text) }

        var name: String? { string("friendly_name") }
        var icon: String? { string("icon") }
        var unit: String? { string("unit_of_measurement") }
        var userID: String? { string("user_id") }
        var deviceClass: String? { string("device_class") }
        var startTime: String? { string("start_time") }
        var daysUntilCollection: Int? { integer("daysTo") ?? values["daysTo"]?.string.flatMap { Int($0) } }
        var colorModes: [String]? { strings("supported_color_modes") }
        var rgbColor: [UInt8]? {
            values["rgb_color"]?.array?.compactMap { $0.number.map { UInt8(clamping: Int($0)) } }
        }
        var colorTemperature: Int? { integer("color_temp_kelvin") }
        var minimumColorTemperature: Int? { integer("min_color_temp_kelvin") }
        var maximumColorTemperature: Int? { integer("max_color_temp_kelvin") }
        var brightness: Int? { integer("brightness") }
        var position: Int? { integer("current_position") }
        var fanSpeed: String? { string("fan_speed") }
        var fanSpeedList: [String]? { strings("fan_speed_list") }
        var options: [String]? { strings("options") }
        var features: Int { integer("supported_features") ?? 0 }

        struct Patch: Decodable, Sendable {
            fileprivate let values: [String: JSONValue]

            init(from decoder: Decoder) throws {
                values = try decoder.singleValueContainer().decode([String: JSONValue].self)
            }
        }

        mutating func apply(_ patch: Patch?, removing removed: [String]?) {
            if let patch { values.merge(patch.values) { _, new in new } }
            for key in removed ?? [] { values[key] = nil }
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

    func value(locale: Locale, translations: StateTranslations) -> String {
        value(for: state, locale: locale, translations: translations)
    }

    /// Formats a state like the Home Assistant frontend: numbers in the user’s locale, other states by Home Assistant’s
    /// own translations, with built-in names until those have loaded.
    func value(for state: String, locale: Locale, translations: StateTranslations) -> String {
        if state != "unavailable", state != "unknown", let label = translations.label(for: state, of: self) {
            return label
        }
        let name: String? = switch state {
        case "on": String(localized: "On", locale: locale)
        case "off": String(localized: "Off", locale: locale)
        case "open": String(localized: "Open", locale: locale)
        case "closed": String(localized: "Closed", locale: locale)
        case "opening": String(localized: "Opening", locale: locale)
        case "closing": String(localized: "Closing", locale: locale)
        case "docked": String(localized: "Docked", locale: locale)
        case "idle": String(localized: "Idle", locale: locale)
        case "cleaning": String(localized: "Cleaning", locale: locale)
        case "paused": String(localized: "Paused", locale: locale)
        case "returning": String(localized: "Returning", locale: locale)
        case "error": String(localized: "Error", locale: locale)
        case "unavailable": String(localized: "Unavailable", locale: locale)
        case "unknown": String(localized: "Unknown", locale: locale)
        default: nil
        }
        let label: String
        if let name {
            label = name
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
            if hasFeature(1024), !cleaning { actions.append(.cleanSpot) }
            if hasFeature(512) { actions.append(.locate) }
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

    /// Relative luminance, 0…1.
    var luminance: Double {
        (0.2126 * Double(red) + 0.7152 * Double(green) + 0.0722 * Double(blue)) / 255
    }
}

enum DeviceAction: Hashable, Sendable {
    case turnOn, turnOff, brightness(Int), start, pause, stopVacuum, dock, locate, cleanSpot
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
        case .locate: "locate"
        case .cleanSpot: "clean_spot"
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
        case .locate: "Locate"
        case .cleanSpot: "Spot clean"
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
        case .locate: "speaker.wave.2"
        case .cleanSpot: "scope"
        case .cleanRooms: "square.grid.2x2"
        case .fanSpeed: "fan"
        case .selectOption: "list.bullet"
        case .open: "chevron.up"
        case .close: "chevron.down"
        case .position: "arrow.up.and.down"
        }
    }
}
