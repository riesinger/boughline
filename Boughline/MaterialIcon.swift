import Foundation

/// Maps Home Assistant's Material Design icon names to SF Symbols.
enum MaterialIcon {
    static func symbol(for icon: String?) -> String? {
        guard let icon else { return nil }
        let name = icon.split(separator: ":", maxSplits: 1).last.map(String.init) ?? icon
        if let symbol = symbols[name] { return symbol }
        // Variants like `lightbulb-outline` or `lightbulb-on` share their base symbol.
        for suffix in ["-outline", "-variant", "-on", "-off", "-circle", "-box"] where name.hasSuffix(suffix) {
            if let symbol = symbols[String(name.dropLast(suffix.count))] { return symbol }
        }
        return nil
    }

    private static let symbols: [String: String] = [
        "home": "house", "home-assistant": "house", "view-dashboard": "rectangle.grid.2x2",
        "sofa": "sofa", "bed": "bed.double", "bed-king": "bed.double", "bed-empty": "bed.double",
        "silverware-fork-knife": "fork.knife", "stove": "stove", "fridge": "refrigerator",
        "shower": "shower", "bathtub": "bathtub", "toilet": "toilet", "desk": "desktopcomputer",
        "garage": "door.garage.closed", "garage-open": "door.garage.open", "tree": "tree", "flower": "camera.macro",
        "lightbulb": "lightbulb", "lightbulb-group": "lightbulb.2", "ceiling-light": "light.recessed",
        "floor-lamp": "lamp.floor", "lamp": "lamp.table", "desk-lamp": "lamp.desk", "led-strip": "light.strip.2",
        "power": "power", "power-plug": "powerplug", "power-socket-eu": "poweroutlet.type.f", "toggle-switch": "switch.2",
        "fan": "fan", "air-conditioner": "air.conditioner.horizontal", "air-purifier": "air.purifier",
        "thermometer": "thermometer.medium", "thermostat": "thermometer.medium", "water-percent": "humidity",
        "water": "drop", "weather-sunny": "sun.max", "weather-night": "moon", "weather-cloudy": "cloud",
        "weather-rainy": "cloud.rain", "weather-partly-cloudy": "cloud.sun", "snowflake": "snowflake",
        "fire": "flame", "radiator": "heater.vertical", "heat-wave": "heat.waves",
        "flash": "bolt", "lightning-bolt": "bolt", "solar-power": "sun.max", "battery": "battery.75percent",
        "battery-charging": "battery.100percent.bolt", "car": "car", "car-electric": "car", "ev-station": "ev.charger",
        "robot-vacuum": "robotic.vacuum", "robot-mower": "leaf", "washing-machine": "washer", "tumble-dryer": "dryer",
        "dishwasher": "dishwasher", "coffee": "cup.and.saucer", "kettle": "takeoutbag.and.cup.and.straw",
        "television": "tv", "television-classic": "tv", "speaker": "hifispeaker", "music": "music.note",
        "play": "play.fill", "pause": "pause.fill", "cast": "tv.and.mediabox", "printer": "printer", "printer-3d": "printer",
        "door": "door.left.hand.closed", "door-open": "door.left.hand.open", "window-closed": "window.vertical.closed",
        "window-open": "window.vertical.open", "blinds": "blinds.horizontal.closed", "blinds-open": "blinds.horizontal.open",
        "window-shutter": "blinds.horizontal.closed", "curtains": "curtains.closed", "lock": "lock", "lock-open": "lock.open",
        "shield-home": "shield", "shield": "shield", "cctv": "video", "camera": "camera", "doorbell": "bell",
        "bell": "bell", "motion-sensor": "sensor", "run": "figure.walk", "walk": "figure.walk",
        "account": "person", "account-multiple": "person.2", "human": "figure.stand",
        "calendar": "calendar", "clock": "clock", "timer": "timer", "alarm": "alarm", "trash-can": "trash",
        "delete": "trash", "recycle": "arrow.3.trianglepath", "cog": "gearshape", "tools": "wrench.and.screwdriver",
        "information": "info.circle", "alert": "exclamationmark.triangle", "check": "checkmark", "close": "xmark",
        "wifi": "wifi", "router-wireless": "wifi.router", "server": "server.rack", "cellphone": "iphone",
        "laptop": "laptopcomputer", "monitor": "display", "gauge": "gauge.with.dots.needle.33percent",
        "chart-line": "chart.xyaxis.line", "map": "map", "map-marker": "mappin", "earth": "globe",
        "package-variant": "shippingbox", "cart": "cart", "plant": "leaf", "sprinkler": "sprinkler.and.droplets",
        "pool": "figure.pool.swim", "dog": "dog", "cat": "cat", "paw": "pawprint", "baby": "figure.and.child.holdinghands",
        "gamepad-variant": "gamecontroller", "book": "book", "school": "graduationcap", "briefcase": "briefcase",
        "star": "star", "heart": "heart", "palette": "paintpalette", "script": "scroll", "script-text": "scroll",
        "palette-swatch": "swatchpalette", "gesture-tap-button": "hand.tap", "button-pointer": "hand.tap",
        "remote": "av.remote", "led-on": "lightbulb.led", "molecule-co2": "carbon.dioxide.cloud", "air-filter": "aqi.medium",
    ]
}

extension Entity {
    /// The symbol for a dashboard card, preferring configured and entity icons.
    func symbol(icon: String?) -> String {
        MaterialIcon.symbol(for: icon) ?? MaterialIcon.symbol(for: attributes.icon) ?? domainSymbol
    }

    var domainSymbol: String {
        switch domain {
        case "light": "lightbulb"
        case "switch": "powerplug"
        case "fan": "fan"
        case "climate": "thermometer.medium"
        case "lock": state == "unlocked" ? "lock.open" : "lock"
        case "media_player": "hifispeaker"
        case "person", "device_tracker": "person"
        case "scene": "sparkles"
        case "script": "scroll"
        case "automation": "gearshape.2"
        case "button", "input_button": "hand.tap"
        case "input_boolean": "switch.2"
        case "input_select", "select": "list.bullet"
        case "input_number", "number": "slider.horizontal.3"
        case "camera": "video"
        case "weather": "cloud.sun"
        case "sun": "sun.max"
        case "alarm_control_panel": "shield"
        case "binary_sensor":
            switch attributes.deviceClass {
            case "door", "garage_door": isOn ? "door.left.hand.open" : "door.left.hand.closed"
            case "window": isOn ? "window.vertical.open" : "window.vertical.closed"
            default: badgeSymbol
            }
        case "cover":
            switch attributes.deviceClass {
            case "garage": state == "open" ? "door.garage.open" : "door.garage.closed"
            case "door", "gate": "door.left.hand.closed"
            default: state == "open" ? "blinds.horizontal.open" : "blinds.horizontal.closed"
            }
        default: badgeSymbol
        }
    }

    /// Domains that Home Assistant's frontend toggles from a tile icon.
    var isToggleable: Bool {
        ["light", "switch", "fan", "input_boolean", "automation", "siren", "humidifier", "group"].contains(domain)
    }
}
