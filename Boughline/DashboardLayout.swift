import Foundation

struct Dashboard: Codable {
    var tabs: [DashboardTab] = [DashboardTab(defaultName: .home, icon: "house")]
    var selection: DashboardTab.ID?

    var selectedTab: DashboardTab? { tabs.first { $0.id == selection } ?? tabs.first }

    mutating func addEntity(_ id: String, as placement: DashboardEntityPlacement, to destination: DashboardDestination) -> Bool {
        guard let tab = tabs.firstIndex(where: { $0.id == destination.tabID }),
              let sectionID = destination.sectionID,
              let section = tabs[tab].sections.firstIndex(where: { $0.id == sectionID }),
              !tabs[tab].sections[section].contains(id, as: placement) else { return false }
        switch placement {
        case .control: tabs[tab].sections[section].tiles.append(.entity(id))
        case .badge: tabs[tab].sections[section].badges.append(id)
        }
        selection = destination.tabID
        return true
    }

    mutating func removeDanglingLinks() {
        let destinations = Set(tabs.flatMap { tab in
            [DashboardDestination(tabID: tab.id)] + tab.sections.map { DashboardDestination(tabID: tab.id, sectionID: $0.id) }
        })
        for tab in tabs.indices {
            for section in tabs[tab].sections.indices {
                tabs[tab].sections[section].removeLinks(notIn: destinations)
            }
        }
    }
}

enum DashboardEntityPlacement: Hashable {
    case control, badge
}

enum DashboardDefaultName: String, Codable {
    case home, accessories, newTab, newSection

    var title: String {
        switch self {
        case .home: String(localized: "Home")
        case .accessories: String(localized: "Accessories")
        case .newTab: String(localized: "New tab")
        case .newSection: String(localized: "New section")
        }
    }
}

struct DashboardTab: Codable, Identifiable {
    let id: UUID
    private var customName: String?
    private let defaultName: DashboardDefaultName
    var icon: String
    var sections: [DashboardSection]
    var lightsOverview: LightsOverviewOptions?

    var isHome: Bool { defaultName == .home }

    var name: String {
        get { customName ?? defaultName.title }
        set { if newValue != name { customName = newValue } }
    }

    init(defaultName: DashboardDefaultName, icon: String = "square.grid.2x2") {
        id = UUID()
        self.defaultName = defaultName
        self.icon = icon
        sections = [DashboardSection()]
    }

    private enum CodingKeys: String, CodingKey {
        case id, defaultName, icon, sections, lightsOverview
        case customName = "name"
    }
    private enum LegacyKeys: String, CodingKey { case badges, controls }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        customName = try values.decodeIfPresent(String.self, forKey: .customName)
        lightsOverview = try values.decodeIfPresent(LightsOverviewOptions.self, forKey: .lightsOverview)
        let symbol = try values.decode(String.self, forKey: .icon)
        defaultName = try values.decodeIfPresent(DashboardDefaultName.self, forKey: .defaultName)
            ?? (symbol == "home" || (symbol == "house" && customName == "Home") ? .home : .newTab)
        if let sections = try values.decodeIfPresent([DashboardSection].self, forKey: .sections) {
            icon = symbol
            self.sections = sections
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            let badges = try legacy.decode([String].self, forKey: .badges)
            let controls = try legacy.decode([String].self, forKey: .controls)
            icon = Self.legacyIcons[symbol] ?? symbol
            sections = [DashboardSection(badges: badges, tiles: controls.map(DashboardTile.entity))]
        }
    }

    private static let legacyIcons = [
        "home": "house", "rooms": "square.grid.2x2", "living": "sofa", "bedroom": "bed.double",
        "lights": "lightbulb", "cleaning": "robotic.vacuum", "shades": "blinds.horizontal.closed",
        "outside": "leaf", "readings": "waveform.path",
    ]
}

struct LightsOverviewOptions: Codable {
    var name: String?
    var rule: TileVisibility?

    static var title: String { String(localized: "Lights") }
}

struct DashboardSection: Codable, Identifiable {
    var id = UUID()
    var customName: String?
    var defaultName: DashboardDefaultName?
    var badges: [String] = []
    var tiles: [DashboardTile] = []
    var visibility: [DashboardTileKey: TileVisibility]?
    var tileNames: [DashboardTileKey: String]?
    var vacuumModeSources: [String: String]?

    private enum CodingKeys: String, CodingKey {
        case id, defaultName, badges, tiles, visibility, tileNames, vacuumModeSources
        case customName = "name"
    }

    var name: String {
        get { customName ?? (defaultName ?? .accessories).title }
        set { if newValue != name { customName = newValue } }
    }

    var isEmpty: Bool { badges.isEmpty && tiles.isEmpty }
    var entityIDs: Set<String> {
        Set(tiles.lazy.compactMap { tile in
            if case let .entity(id) = tile { id } else { nil }
        })
    }

    func contains(_ id: String, as placement: DashboardEntityPlacement) -> Bool {
        switch placement {
        case .control: tiles.contains(.entity(id))
        case .badge: badges.contains(id)
        }
    }

    mutating func removeSettings(for key: DashboardTileKey) {
        visibility?[key] = nil
        tileNames?[key] = nil
        if case let .tile(.entity(id)) = key { vacuumModeSources?[id] = nil }
    }

    fileprivate mutating func removeLinks(notIn destinations: Set<DashboardDestination>) {
        func isDangling(_ tile: DashboardTile) -> Bool {
            if case let .link(destination) = tile { !destinations.contains(destination) } else { false }
        }
        func keep(_ key: DashboardTileKey) -> Bool {
            if case let .tile(tile) = key { !isDangling(tile) } else { true }
        }
        tiles.removeAll(where: isDangling)
        visibility = visibility?.filter { keep($0.key) }
        tileNames = tileNames?.filter { keep($0.key) }
    }
}

enum DashboardTile: Codable, Hashable, Identifiable {
    case entity(String)
    case link(DashboardDestination)
    case progress(DashboardProgress)

    var id: DashboardTileKey {
        if case let .progress(progress) = self { .progress(progress.id) } else { .tile(self) }
    }
}

enum DashboardTileKey: Codable, Hashable {
    case badge(String)
    case tile(DashboardTile)
    case progress(UUID)
}

struct DashboardProgress: Codable, Hashable {
    let id: UUID
    var entityID = ""
    var minimum = 0.0
    var maximum = 100.0
    var eta: ETA?

    struct ETA: Codable, Hashable {
        var windowMinutes = 60.0
        var startEntityID: String?

        static func validWindow(_ minutes: Double) -> Bool {
            let seconds = minutes * 60
            return seconds > 0 && seconds < Double(Int64.max)
        }

        static func timestamp(_ state: String) -> Date? {
            guard state.utf8.count >= 20 else { return nil }
            return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(state))
                ?? (try? Date.ISO8601FormatStyle().parse(state))
        }

        static func secondsPerUnit(_ unit: String?) -> Double? {
            switch unit {
            case "µs", "μs": 0.000001
            case "ms": 0.001
            case "s": 1
            case "min": 60
            case "h": 3_600
            case "d": 86_400
            default: nil
            }
        }
    }

    enum Reading {
        case numeric(Double)
        case deadline(DateInterval)
        case remaining(seconds: TimeInterval, fraction: Double)
    }

    func reading(for state: String, unit: String?, startState: String?) -> Reading? {
        guard let eta else { return fraction(for: state).map(Reading.numeric) }
        guard ETA.validWindow(eta.windowMinutes) else { return nil }
        let window = eta.windowMinutes * 60
        if let end = ETA.timestamp(state) {
            let start = startState.flatMap(ETA.timestamp).flatMap { $0 < end ? $0 : nil }
                ?? end.addingTimeInterval(-window)
            // Extremely small configured windows can round to the same Date.
            guard start < end else { return nil }
            return .deadline(DateInterval(start: start, end: end))
        }
        guard let value = Double(state), let scale = ETA.secondsPerUnit(unit) else { return nil }
        let seconds = value * scale
        guard seconds.isFinite, abs(seconds) < Double(Int64.max) else { return nil }
        let remaining = max(0, seconds)
        return .remaining(seconds: remaining, fraction: 1 - min(window, remaining) / window)
    }

    static func sample(_ interval: DateInterval, at now: Date) -> (seconds: TimeInterval, fraction: Double) {
        let remaining = max(0, interval.end.timeIntervalSince(now))
        return (remaining, 1 - min(interval.duration, remaining) / interval.duration)
    }

    static func validRange(_ minimum: Double, _ maximum: Double) -> Bool {
        maximum > minimum && (maximum - minimum).isFinite
    }

    private func fraction(for state: String) -> Double? {
        guard let value = Double(state), value.isFinite,
              Self.validRange(minimum, maximum) else { return nil }
        return (min(maximum, max(minimum, value)) - minimum) / (maximum - minimum)
    }
}

struct TileVisibility: Codable {
    enum Effect: String, Codable {
        case showWhen, hideWhen
    }

    enum Comparison: String, Codable, CaseIterable {
        case equals, differs, greater, less

        var title: String {
            switch self {
            case .equals: String(localized: "Is")
            case .differs: String(localized: "Is not")
            case .greater: String(localized: "Is above")
            case .less: String(localized: "Is below")
            }
        }

        func accepts(_ value: String) -> Bool {
            switch self {
            case .equals, .differs: !value.isEmpty
            case .greater, .less: Double(value)?.isFinite == true
            }
        }

        func matches(_ state: String, _ value: String) -> Bool {
            switch self {
            case .equals: return state == value
            case .differs: return state != value
            case .greater, .less:
                guard let actual = Double(state), actual.isFinite, let threshold = Double(value) else { return false }
                return self == .greater ? actual > threshold : actual < threshold
            }
        }
    }

    let effect: Effect
    let entityID: String
    let comparison: Comparison
    let value: String

    func isVisible(state: String?) -> Bool {
        let matches = state.map { comparison.matches($0, value) } ?? false
        return effect == .showWhen ? matches : !matches
    }
}

struct DashboardDestination: Codable, Hashable {
    let tabID: DashboardTab.ID
    var sectionID: DashboardSection.ID?

    func describe(in tabs: [DashboardTab]) -> (title: String, subtitle: String, symbol: String)? {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return nil }
        if let sectionID {
            guard let section = tab.sections.first(where: { $0.id == sectionID }) else { return nil }
            return (section.name, tab.name, "rectangle.grid.1x2")
        }
        return (tab.name, String(localized: "Tab"), tab.icon)
    }
}
