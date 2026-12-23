import Foundation

struct EntityServiceCatalog: Sendable {
    private let domains: [String: [String: Service]]

    init(data: Data) throws {
        guard let groups = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw HomeAssistantError.unexpectedResponse
        }
        var domains: [String: [String: Service]] = [:]
        for group in groups {
            guard let domain = group["domain"] as? String, Self.isSlug(domain),
                  let services = group["services"] as? [String: Any] else { continue }
            for (name, value) in services where Self.isSlug(name) {
                if let metadata = value as? [String: Any],
                   let service = Service(route: "\(domain).\(name)", metadata: metadata) {
                    domains[domain, default: [:]][name] = service
                }
            }
        }
        self.domains = domains
    }

    func actions(for entity: Entity) -> [EntityService] {
        guard let services = domains[entity.domain], Self.isEntityID(entity.id) else { return [] }
        return services.compactMap { name, service in service.action(name: name, for: entity) }
            .sorted { $0.service < $1.service }
    }

    func action(_ service: String, for entity: Entity) -> EntityService? {
        guard Self.isEntityID(entity.id) else { return nil }
        return domains[entity.domain]?[service]?.action(name: service, for: entity)
    }

    private static func isSlug(_ part: String) -> Bool {
        part.wholeMatch(of: #/[a-z0-9_]+/#) != nil
    }

    private static func isEntityID(_ id: String) -> Bool {
        id.wholeMatch(of: #/[a-z0-9_]+\.[a-z0-9_]+/#) != nil
    }

    private struct Service: Sendable {
        // Older catalogs may omit a target selector for these core entity services.
        private static let legacyEntityServices: Set<String> = [
            "button.press", "input_button.press", "scene.turn_on",
            "input_boolean.turn_on", "input_boolean.turn_off", "input_boolean.toggle",
            "switch.turn_on", "switch.turn_off", "switch.toggle"
        ]

        let title: String?
        let description: String?
        let fields: [Field]
        let target: [EntityFilter]

        init?(route: String, metadata: [String: Any]) {
            // Response-only actions cannot run as an ordinary device command.
            if let response = metadata["response"] as? [String: Any], response["optional"] as? Bool != true {
                return nil
            }
            let fields: [Field]
            if let rawFields = metadata["fields"] {
                guard let dictionary = rawFields as? [String: Any] else { return nil }
                fields = Field.read(dictionary)
            } else {
                fields = []
            }
            if let rawTarget = metadata["target"] {
                guard let target = rawTarget as? [String: Any],
                      target.keys.allSatisfy({ ["entity", "device", "primary_entities_only", "read_only"].contains($0) }),
                      target["primary_entities_only"].map({ $0 as? Bool == false }) ?? true,
                      target["read_only"].map({ $0 as? Bool == false }) ?? true else { return nil }
                if let entity = target["entity"] {
                    self.target = EntityFilter.alternatives(entity)
                } else if target["device"] == nil {
                    self.target = [EntityFilter([:])]
                } else {
                    return nil
                }
            } else if let legacyTarget = fields.first(where: { $0.id == "entity_id" })?.legacyTarget {
                target = legacyTarget
            } else if Self.legacyEntityServices.contains(route) {
                target = [EntityFilter([:])]
            } else {
                return nil
            }
            title = metadata["name"] as? String
            description = metadata["description"] as? String
            self.fields = fields
        }

        func action(name: String, for entity: Entity) -> EntityService? {
            guard target.contains(where: { $0.matches(entity) == true }) else { return nil }
            var parameters: [EntityService.Field] = []
            for field in fields where field.id != "entity_id" {
                if let filter = field.filter {
                    switch filter.matches(entity) {
                    case .some(false): continue
                    case nil:
                        if field.required { return nil }
                        continue
                    case .some(true): break
                    }
                }
                if field.canSelectTarget || EntityService.isTargetKey(field.id) {
                    if field.required { return nil }
                    continue
                }
                parameters.append(EntityService.Field(id: field.id, name: field.name, description: field.description,
                                                      example: field.example, required: field.required, plainText: field.plainText))
            }
            return EntityService(domain: entity.domain, service: name, entityID: entity.id,
                                 name: title, description: description, fields: parameters)
        }
    }

    private struct Field: Sendable {
        let id: String
        let name: String?
        let description: String?
        let example: String?
        let required: Bool
        let plainText: Bool
        let canSelectTarget: Bool
        let filter: EntityFilter?
        let legacyTarget: [EntityFilter]?

        static func read(_ fields: [String: Any]) -> [Self] {
            fields.keys.sorted().flatMap { id -> [Self] in
                guard let field = fields[id] as? [String: Any] else { return [] }
                if let inner = field["fields"] as? [String: Any] { return read(inner) }
                return [Self(id: id, field: field)]
            }
        }

        private init(id: String, field: [String: Any]) {
            self.id = id
            name = field["name"] as? String
            description = field["description"] as? String
            if let text = field["example"] as? String {
                example = text
            } else if let value = field["example"],
                      let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]) {
                example = String(decoding: data, as: UTF8.self)
            } else {
                example = nil
            }
            required = field["required"] as? Bool == true
            let selectors = field["selector"] as? [String: Any] ?? [:]
            plainText = selectors["text"] != nil && (selectors["text"] as? [String: Any])?["multiple"] as? Bool != true
            canSelectTarget = selectors.keys.contains { ["entity", "device", "area", "floor", "label", "target", "action"].contains($0) }
            filter = field["filter"].map { EntityFilter($0 as? [String: Any] ?? ["unknown": true]) }
            if let selector = selectors["entity"] {
                if let config = selector as? [String: Any] {
                    let properties = config.filter { !["multiple", "reorder", "read_only", "filter"].contains($0.key) }
                    let filters = config["filter"].map(EntityFilter.alternatives) ?? [EntityFilter([:])]
                    legacyTarget = filters.map { $0.requiring(EntityFilter(properties)) }
                } else {
                    legacyTarget = selector is NSNull ? [EntityFilter([:])] : []
                }
            } else {
                legacyTarget = nil
            }
        }
    }

    private struct EntityFilter: Sendable {
        private enum Rule: Sendable {
            case domain([String]), deviceClass([String]), unit([String]), features([Int])
            case include([String]), exclude([String]), unknown
        }

        private let rules: [Rule]

        init(_ properties: [String: Any]) {
            rules = properties.map { key, value in
                switch key {
                case "domain": Self.list(value).map(Rule.domain) ?? .unknown
                case "device_class": Self.list(value).map(Rule.deviceClass) ?? .unknown
                case "unit_of_measurement": Self.list(value).map(Rule.unit) ?? .unknown
                case "supported_features": Self.list(value).map(Rule.features) ?? .unknown
                case "include_entities": Self.list(value).map(Rule.include) ?? .unknown
                case "exclude_entities": Self.list(value).map(Rule.exclude) ?? .unknown
                default: .unknown
                }
            }
        }

        private init(rules: [Rule]) { self.rules = rules }

        func requiring(_ other: Self) -> Self { Self(rules: rules + other.rules) }

        static func alternatives(_ value: Any) -> [Self] {
            list(value)?.map { (properties: [String: Any]) in Self(properties) } ?? []
        }

        private static func list<T>(_ value: Any) -> [T]? {
            (value as? [T]) ?? (value as? T).map { [$0] }
        }

        func matches(_ entity: Entity) -> Bool? {
            var unknown = false
            for rule in rules {
                let matches: Bool = switch rule {
                case let .domain(values): values.contains(entity.domain)
                case let .deviceClass(values): entity.attributes.deviceClass.map(values.contains) == true
                case let .unit(values): entity.attributes.unit.map(values.contains) == true
                case let .features(values): values.contains { $0 > 0 && entity.attributes.features & $0 == $0 }
                case let .include(values): values.contains(entity.id)
                case let .exclude(values): !values.contains(entity.id)
                case .unknown: false
                }
                if case .unknown = rule { unknown = true }
                else if !matches { return false }
            }
            return unknown ? nil : true
        }
    }
}

struct EntityService: Identifiable, Sendable {
    struct Field: Identifiable, Sendable {
        let id: String
        let name: String?
        let description: String?
        let example: String?
        let required: Bool
        let plainText: Bool
    }

    fileprivate let domain: String
    let service: String
    fileprivate let entityID: Entity.ID
    let name: String?
    let description: String?
    let fields: [Field]

    var id: String { "\(domain).\(service)" }
    var needsParameters: Bool { fields.contains(where: \.required) }

    func call(values: [String: String]) throws -> EntityServiceCall {
        var body: [String: Any] = ["entity_id": entityID]
        guard !values.keys.contains(where: Self.isTargetKey) else { throw HomeAssistantError.invalidActionParameters }
        guard values.keys.allSatisfy({ key in fields.contains { $0.id == key } }) else {
            throw HomeAssistantError.actionUnavailable
        }
        for field in fields {
            guard let input = values[field.id] else {
                if field.required { throw HomeAssistantError.actionParameterRequired(field.id) }
                continue
            }
            if field.plainText {
                body[field.id] = input
            } else {
                guard let value = try? JSONSerialization.jsonObject(with: Data(input.utf8), options: .fragmentsAllowed) else {
                    throw HomeAssistantError.invalidActionJSON(field.id)
                }
                guard !Self.containsTarget(value) else { throw HomeAssistantError.invalidActionParameters }
                body[field.id] = value
            }
        }
        return try EntityServiceCall(domain: domain, service: service, body: JSONSerialization.data(withJSONObject: body))
    }

    private static let targetKeys: Set<String> = [
        "target", "entity_id", "device_id", "area_id", "floor_id", "label_id", "exclude",
        "entity_ids", "device_ids", "area_ids", "floor_ids", "label_ids"
    ]

    fileprivate static func isTargetKey(_ key: String) -> Bool { targetKeys.contains(key.lowercased()) }

    private static func containsTarget(_ value: Any) -> Bool {
        if let object = value as? [String: Any] {
            return object.contains { isTargetKey($0.key) || containsTarget($0.value) }
        }
        return (value as? [Any])?.contains(where: containsTarget) ?? false
    }
}

struct EntityServiceCall: Sendable {
    let domain: String
    let service: String
    let body: Data

    fileprivate init(domain: String, service: String, body: Data) {
        self.domain = domain
        self.service = service
        self.body = body
    }

    /// An action from a dashboard card, such as `script.turn_on`, with its data and target.
    init(action: String, data: [String: JSONValue], target: [String: JSONValue]) throws {
        let parts = action.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, parts.allSatisfy({ $0.wholeMatch(of: #/[a-z0-9_]+/#) != nil }) else {
            throw HomeAssistantError.actionUnavailable
        }
        var body = data.mapValues(\.foundationValue)
        for (key, value) in target where ["entity_id", "device_id", "area_id", "floor_id", "label_id"].contains(key) {
            body[key] = value.foundationValue
        }
        guard JSONSerialization.isValidJSONObject(body) else { throw HomeAssistantError.invalidActionParameters }
        self.init(domain: parts[0], service: parts[1], body: try JSONSerialization.data(withJSONObject: body))
    }
}
