import Foundation

struct Dashboard: Codable {
    var tabs: [DashboardTab] = [DashboardTab(name: "Home", icon: "house")]
    var selection: DashboardTab.ID?

    var selectedTab: DashboardTab? { tabs.first { $0.id == selection } ?? tabs.first }

    mutating func removeDanglingLinks() {
        let destinations = Set(tabs.flatMap { tab in
            [DashboardDestination(tabID: tab.id)] + tab.sections.map { DashboardDestination(tabID: tab.id, sectionID: $0.id) }
        })
        for tab in tabs.indices {
            for section in tabs[tab].sections.indices {
                tabs[tab].sections[section].tiles.removeAll { tile in
                    guard case let .link(destination) = tile else { return false }
                    return !destinations.contains(destination)
                }
                tabs[tab].sections[section].visibility = tabs[tab].sections[section].visibility?.filter { target, _ in
                    if case let .tile(.link(destination)) = target { destinations.contains(destination) } else { true }
                }
            }
        }
    }
}

struct DashboardTab: Codable, Identifiable {
    let id: UUID
    var name: String
    var icon: String
    var sections: [DashboardSection]

    init(name: String, icon: String = "square.grid.2x2") {
        id = UUID()
        self.name = name
        self.icon = icon
        sections = [DashboardSection(name: "Accessories")]
    }

    private enum CodingKeys: String, CodingKey { case id, name, icon, sections }
    private enum LegacyKeys: String, CodingKey { case badges, controls }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        let symbol = try values.decode(String.self, forKey: .icon)
        if let sections = try values.decodeIfPresent([DashboardSection].self, forKey: .sections) {
            icon = symbol
            self.sections = sections
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            let badges = try legacy.decode([String].self, forKey: .badges)
            let controls = try legacy.decode([String].self, forKey: .controls)
            icon = Self.legacyIcons[symbol] ?? symbol
            sections = [DashboardSection(name: "Accessories", badges: badges, tiles: controls.map(DashboardTile.entity))]
        }
    }

    private static let legacyIcons = [
        "home": "house", "rooms": "square.grid.2x2", "living": "sofa", "bedroom": "bed.double",
        "lights": "lightbulb", "cleaning": "robotic.vacuum", "shades": "blinds.horizontal.closed",
        "outside": "leaf", "readings": "waveform.path",
    ]
}

struct DashboardSection: Codable, Identifiable {
    var id = UUID()
    var name: String
    var badges: [String] = []
    var tiles: [DashboardTile] = []
    var visibility: [TileVisibilityTarget: TileVisibility]?

    var isEmpty: Bool { badges.isEmpty && tiles.isEmpty }
    var entityIDs: Set<String> {
        Set(tiles.lazy.compactMap { tile in
            if case let .entity(id) = tile { id } else { nil }
        })
    }
}

enum DashboardTile: Codable, Hashable, Identifiable {
    case entity(String)
    case link(DashboardDestination)

    var id: Self { self }
}

enum TileVisibilityTarget: Codable, Hashable {
    case badge(String)
    case tile(DashboardTile)
}

struct TileVisibility: Codable {
    enum Effect: String, Codable {
        case showWhen, hideWhen
    }

    enum Comparison: String, Codable, CaseIterable {
        case equals, differs, greater, less

        var title: String {
            switch self {
            case .equals: "Is"
            case .differs: "Is not"
            case .greater: "Is above"
            case .less: "Is below"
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
        return (tab.name, "Tab", tab.icon)
    }
}
