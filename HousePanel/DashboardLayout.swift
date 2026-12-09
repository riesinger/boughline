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
