import Foundation

struct EntityScope: Equatable, Sendable {
    var ids: Set<Entity.ID> = []
    var includesLights = false

    var isEmpty: Bool { ids.isEmpty && !includesLights }

    func contains(_ id: Entity.ID) -> Bool {
        ids.contains(id) || (includesLights && id.hasPrefix("light."))
    }
}

extension DashboardTab {
    var entityScope: EntityScope {
        var scope = EntityScope(includesLights: lightsOverview != nil)
        if let source = lightsOverview?.rule?.entityID { scope.ids.insert(source) }
        for section in sections {
            scope.ids.formUnion(section.badges)
            if let rules = section.visibility { scope.ids.formUnion(rules.values.lazy.map(\.entityID)) }
            for tile in section.tiles {
                switch tile {
                case let .entity(id):
                    scope.ids.insert(id)
                    if let mode = section.vacuumModeSources?[id] { scope.ids.insert(mode) }
                case let .progress(progress):
                    scope.ids.insert(progress.entityID)
                    if let start = progress.eta?.startEntityID { scope.ids.insert(start) }
                case .link: break
                }
            }
        }
        scope.ids.remove("")
        return scope
    }
}

struct CompactEntityBatch: Decodable, Sendable {
    struct State: Decodable, Sendable {
        let state: String
        let attributes: Entity.Attributes
        let lastChanged: TimeInterval

        private enum CodingKeys: String, CodingKey {
            case state = "s", attributes = "a", lastChanged = "lc"
        }

        func entity(id: Entity.ID) -> Entity {
            Entity(id: id, state: state, lastChanged: Date(timeIntervalSince1970: lastChanged), attributes: attributes)
        }
    }

    struct Change: Decodable, Sendable {
        struct Added: Decodable, Sendable {
            let state: String?
            let attributes: Entity.Attributes.Patch?
            let lastChanged: TimeInterval?

            private enum CodingKeys: String, CodingKey {
                case state = "s", attributes = "a", lastChanged = "lc"
            }
        }
        struct Removed: Decodable, Sendable {
            let attributes: [String]?
            private enum CodingKeys: String, CodingKey { case attributes = "a" }
        }

        let added: Added?
        let removed: Removed?

        private enum CodingKeys: String, CodingKey {
            case added = "+", removed = "-"
        }

        func apply(to old: Entity) -> Entity? {
            guard added?.state != nil || added?.lastChanged != nil || added?.attributes != nil || removed?.attributes != nil else {
                return nil
            }
            var attributes = old.attributes
            attributes.apply(added?.attributes, removing: removed?.attributes)
            let state = added?.state ?? old.state
            let changed = added?.lastChanged.map(Date.init(timeIntervalSince1970:)) ?? old.lastChanged
            guard state != old.state || changed != old.lastChanged || attributes != old.attributes else { return nil }
            return Entity(id: old.id, state: state, lastChanged: changed, attributes: attributes)
        }
    }

    let added: [Entity.ID: State]?
    let changed: [Entity.ID: Change]?
    let removed: [Entity.ID]?

    private enum CodingKeys: String, CodingKey {
        case added = "a", changed = "c", removed = "r"
    }
}
