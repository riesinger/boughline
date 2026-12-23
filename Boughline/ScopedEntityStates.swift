import Foundation

struct EntityScope: Equatable, Sendable {
    var ids: Set<Entity.ID> = []
    /// Domains streamed in full, such as `person` for location conditions.
    var domains: Set<String> = []
    /// Core visibility conditions that Home Assistant evaluates while this scope is on screen.
    var conditions: [JSONValue] = []

    var isEmpty: Bool { ids.isEmpty && domains.isEmpty && conditions.isEmpty }
    var hasEntities: Bool { !ids.isEmpty || !domains.isEmpty }

    func contains(_ id: Entity.ID) -> Bool {
        ids.contains(id) || domains.contains(String(id.prefix { $0 != "." }))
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
