import Foundation

/// Dashboard visibility conditions, evaluated like the Home Assistant frontend.
///
/// Screen, user, location, time and view-column conditions are client-side. Lovelace `state` and `numeric_state`
/// conditions are checked locally because the result is the same as Home Assistant's. Other core conditions, such as
/// `sun`, `zone`, `template` or a state that must hold `for` a while, are evaluated by Home Assistant through
/// `subscribe_condition`; until it reports, they are unknown and the content stays hidden.
indirect enum LovelaceCondition: Sendable, Hashable {
    enum Bound: Sendable, Hashable {
        case number(Double)
        case entity(Entity.ID)
    }

    case state(entity: Entity.ID?, attribute: String?, values: [String], negated: Bool)
    case numeric(entity: Entity.ID?, attribute: String?, above: Bound?, below: Bound?)
    case screen([[MediaFeature]])
    case user([String])
    case location(locations: [String]?, zones: [Entity.ID], away: Bool, activeZoneOnly: Bool)
    case time(after: Int?, before: Int?, weekdays: Set<Int>?)
    case viewColumns(minimum: Int?, maximum: Int?)
    case and([LovelaceCondition])
    case or([LovelaceCondition])
    case not([LovelaceCondition])
    /// A core condition that Home Assistant evaluates.
    case server(JSONValue)
    /// Incomplete configuration, which the frontend treats as not met.
    case never

    enum MediaFeature: Sendable, Hashable {
        case minimumWidth(Double), maximumWidth(Double), unsupported
    }

    struct Context {
        let entities: [Entity.ID: Entity]
        let user: HomeAssistantUser?
        let width: Double
        var maxColumns: Int? = nil
        /// The card's own entity, used by conditions without an entity.
        var hostEntity: Entity.ID? = nil
        var now = Date.now
        var serverResults: [JSONValue: Bool] = [:]
    }

    /// Every visibility and conditional-card condition in a view, badge, section or card configuration.
    static func all(in raw: JSONValue) -> [LovelaceCondition] {
        var result: [LovelaceCondition] = []
        func visit(_ value: JSONValue) {
            switch value {
            case let .object(object):
                if let visibility = object["visibility"] { result += list(visibility) }
                if object["type"]?.string == "conditional", let conditions = object["conditions"] { result += list(conditions) }
                for (key, child) in object where key != "visibility" && key != "conditions" { visit(child) }
            case let .array(values): values.forEach(visit)
            default: break
            }
        }
        visit(raw)
        return result
    }

    static func list(_ raw: JSONValue?) -> [LovelaceCondition] {
        (raw?.list ?? []).compactMap(LovelaceCondition.init)
    }

    /// Nil for conditions that are disabled, which Home Assistant skips.
    init?(_ raw: JSONValue) {
        if raw["enabled"]?.bool == false { return nil }
        let type = raw["condition"]?.string
        let hasCoreEntity = raw["entity_id"] != nil
        switch type {
        case nil where raw.object != nil:
            self = Self.lovelaceState(raw)
        case "state" where !hasCoreEntity:
            self = Self.lovelaceState(raw)
        case "numeric_state" where !hasCoreEntity:
            guard raw["above"] != nil || raw["below"] != nil else { self = .never; return }
            self = .numeric(entity: raw["entity"]?.string, attribute: raw["attribute"]?.string,
                            above: Self.bound(raw["above"]), below: Self.bound(raw["below"]))
        case "state" where Self.isSimpleCore(raw):
            // A core state condition on one entity without `for` or `match` gives the same result locally.
            self = .state(entity: raw["entity_id"]?.string, attribute: nil,
                          values: raw["state"]?.list.compactMap(\.text) ?? [], negated: false)
        case "screen":
            guard let query = raw["media_query"]?.string else { self = .never; return }
            self = .screen(Self.mediaQuery(query))
        case "user":
            guard let users = raw["users"] else { self = .never; return }
            self = .user(users.list.compactMap(\.string))
        case "location":
            let target = raw["target"]
            let zones = target?["entity_id"]?.list.compactMap(\.string) ?? []
            guard raw["locations"] != nil || target != nil || raw["away"]?.bool == true else { self = .never; return }
            self = .location(locations: raw["locations"]?.list.compactMap(\.string), zones: zones,
                             away: raw["away"]?.bool == true, activeZoneOnly: raw["match_mode"]?.string == "active_zone")
        case "time":
            let weekdays = raw["weekdays"]?.list.compactMap { $0.string.flatMap(Self.weekday) }
            let after = raw["after"]?.string.flatMap(Self.seconds)
            let before = raw["before"]?.string.flatMap(Self.seconds)
            guard after != nil || before != nil || weekdays?.isEmpty == false else { self = .never; return }
            self = .time(after: after, before: before, weekdays: weekdays.map(Set.init))
        case "view_columns":
            self = .viewColumns(minimum: raw["min"]?.number.map { Int($0) }, maximum: raw["max"]?.number.map { Int($0) })
        case "and": self = .and(Self.list(raw["conditions"]))
        case "or": self = .or(Self.list(raw["conditions"]))
        case "not": self = .not(Self.list(raw["conditions"]))
        default:
            self = .server(raw)
        }
    }

    private static func lovelaceState(_ raw: JSONValue) -> LovelaceCondition {
        let entity = raw["entity"]?.string
        if let state = raw["state"] {
            return .state(entity: entity, attribute: raw["attribute"]?.string, values: state.list.compactMap(\.text), negated: false)
        }
        if let state = raw["state_not"] {
            return .state(entity: entity, attribute: raw["attribute"]?.string, values: state.list.compactMap(\.text), negated: true)
        }
        return .never
    }

    private static func isSimpleCore(_ raw: JSONValue) -> Bool {
        raw["entity_id"]?.string != nil && raw["state"] != nil && raw["for"] == nil && raw["match"] == nil
            && raw["attribute"] == nil && raw["value_template"] == nil
    }

    private static func bound(_ raw: JSONValue?) -> Bound? {
        guard let raw, raw != .null else { return nil }
        if let number = raw.number { return .number(number) }
        if let id = raw.string, LovelaceCard.isEntityID(id) { return .entity(id) }
        return nil
    }

    /// Supports width features; comma-separated queries match if any part does.
    private static func mediaQuery(_ query: String) -> [[MediaFeature]] {
        query.split(separator: ",").map { part in
            part.matches(of: #/\(\s*([a-z-]+)\s*:\s*([0-9.]+)\s*px\s*\)/#).map { match in
                guard let value = Double(match.2) else { return .unsupported }
                switch match.1 {
                case "min-width": return .minimumWidth(value)
                case "max-width": return .maximumWidth(value)
                default: return .unsupported
                }
            }
        }
    }

    private static func weekday(_ name: String) -> Int? {
        // Calendar weekday numbers: Sunday is 1.
        ["sun": 1, "mon": 2, "tue": 3, "wed": 4, "thu": 5, "fri": 6, "sat": 7][name.lowercased()]
    }

    private static func seconds(_ time: String) -> Int? {
        let parts = time.split(separator: ":").map { Int($0) }
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0 != nil }) else { return nil }
        let values = parts.compactMap { $0 }
        guard (0...23).contains(values[0]), (0...59).contains(values[1]), values.count == 2 || (0...59).contains(values[2])
        else { return nil }
        return values[0] * 3600 + values[1] * 60 + (values.count == 3 ? values[2] : 0)
    }

    // MARK: Dependencies

    /// Entities the condition reads, so they stay in the live scope.
    var entityIDs: [Entity.ID] {
        switch self {
        case let .state(id, _, values, _):
            [id].compactMap { $0 } + values.filter(LovelaceCard.isEntityID)
        case let .numeric(id, _, above, below):
            [id].compactMap { $0 } + [above, below].compactMap { if case let .entity(id)? = $0 { id } else { nil } }
        case let .location(_, zones, _, _): zones
        case let .and(conditions), let .or(conditions), let .not(conditions): conditions.flatMap(\.entityIDs)
        default: []
        }
    }

    /// Domains to stream in full: the user's person entity is only known by its `user_id` attribute.
    var domains: Set<String> {
        switch self {
        case .location: ["person"]
        case let .and(conditions), let .or(conditions), let .not(conditions): conditions.reduce(into: []) { $0.formUnion($1.domains) }
        default: []
        }
    }

    /// Core conditions that Home Assistant evaluates for this tree.
    var serverConditions: [JSONValue] {
        switch self {
        case let .server(raw): [raw]
        case let .and(conditions), let .or(conditions), let .not(conditions): conditions.flatMap(\.serverConditions)
        default: []
        }
    }

    var usesTime: Bool {
        switch self {
        case .time: true
        case let .and(conditions), let .or(conditions), let .not(conditions): conditions.contains(where: \.usesTime)
        default: false
        }
    }

    // MARK: Evaluation

    /// Nil while Home Assistant hasn't reported a server condition yet.
    func evaluate(in context: Context) -> Bool? {
        switch self {
        case let .state(id, attribute, values, negated):
            let state = Self.value(of: id ?? context.hostEntity, attribute: attribute, in: context) ?? "unknown"
            // Comparison values may name entities whose state is compared instead.
            let expanded = values + values.compactMap { LovelaceCard.isEntityID($0) ? context.entities[$0]?.state : nil }
            return expanded.contains(state) != negated
        case let .numeric(id, attribute, above, below):
            guard let text = Self.value(of: id ?? context.hostEntity, attribute: attribute, in: context),
                  !text.trimmingCharacters(in: .whitespaces).isEmpty, let value = Double(text) else { return false }
            func resolve(_ bound: Bound?) -> Double? {
                switch bound {
                case let .number(number): number
                case let .entity(id): context.entities[id].flatMap { Double($0.state) }
                case nil: nil
                }
            }
            if let lower = resolve(above), value <= lower { return false }
            if let upper = resolve(below), value >= upper { return false }
            return true
        case let .screen(alternatives):
            return alternatives.contains { features in
                features.allSatisfy { feature in
                    switch feature {
                    case let .minimumWidth(width): context.width >= width
                    case let .maximumWidth(width): context.width <= width
                    case .unsupported: false
                    }
                }
            }
        case let .user(users):
            guard let user = context.user else { return false }
            return users.contains(user.id)
        case let .location(locations, zones, away, activeZoneOnly):
            return Self.location(locations: locations, zones: zones, away: away, activeZoneOnly: activeZoneOnly, in: context)
        case let .time(after, before, weekdays):
            let calendar = Calendar.current
            if let weekdays, !weekdays.isEmpty, !weekdays.contains(calendar.component(.weekday, from: context.now)) {
                return false
            }
            let parts = calendar.dateComponents([.hour, .minute, .second], from: context.now)
            let now = (parts.hour ?? 0) * 3600 + (parts.minute ?? 0) * 60 + (parts.second ?? 0)
            switch (after, before) {
            case let (after?, before?) where before < after: return now >= after || now <= before
            case let (after?, before?): return now >= after && now <= before
            case let (after?, nil): return now >= after
            case let (nil, before?): return now <= before
            case (nil, nil): return true
            }
        case let .viewColumns(minimum, maximum):
            guard let columns = context.maxColumns else { return true }
            if let minimum, columns < minimum { return false }
            if let maximum, columns > maximum { return false }
            return true
        case let .and(conditions): return conditions.evaluate(in: context)
        case let .or(conditions):
            var unknown = false
            for condition in conditions {
                switch condition.evaluate(in: context) {
                case true?: return true
                case nil: unknown = true
                case false?: break
                }
            }
            return conditions.isEmpty ? true : (unknown ? nil : false)
        case let .not(conditions):
            // True unless any child is met.
            var unknown = false
            for condition in conditions {
                switch condition.evaluate(in: context) {
                case true?: return false
                case nil: unknown = true
                case false?: break
                }
            }
            return unknown ? nil : true
        case let .server(raw): return context.serverResults[raw]
        case .never: return false
        }
    }

    private static func value(of id: Entity.ID?, attribute: String?, in context: Context) -> String? {
        guard let id, let entity = context.entities[id] else { return nil }
        guard let attribute else { return entity.state }
        return entity.attributes[attribute].flatMap { $0 == .null ? nil : ($0.text ?? $0.foundationDescription) }
    }

    private static func location(locations: [String]?, zones: [Entity.ID], away: Bool, activeZoneOnly: Bool,
                                 in context: Context) -> Bool {
        guard let user = context.user,
              let person = context.entities.values.first(where: { $0.domain == "person" && $0.attributes.userID == user.id })
        else { return false }
        if locations?.contains(person.state) == true { return true }
        if away, person.state == "not_home" { return true }
        guard !zones.isEmpty else { return false }
        func activeState(_ zone: Entity.ID) -> String? {
            guard let entity = context.entities[zone], entity.attributes["passive"]?.bool != true else { return nil }
            return zone == "zone.home" ? "home" : entity.attributes.name
        }
        let inZones = person.attributes.strings("in_zones") ?? []
        if inZones.isEmpty {
            return person.state != "not_home" && zones.contains { activeState($0) == person.state }
        }
        if activeZoneOnly {
            guard let active = inZones.first(where: { activeState($0) == person.state }) else { return false }
            return zones.contains(active)
        }
        return inZones.contains { zones.contains($0) }
    }
}

extension Array where Element == LovelaceCondition {
    /// Every condition must be met. Nil while a server condition is pending and none is known to fail.
    func evaluate(in context: LovelaceCondition.Context) -> Bool? {
        var unknown = false
        for condition in self {
            switch condition.evaluate(in: context) {
            case false?: return false
            case nil: unknown = true
            case true?: break
            }
        }
        return unknown ? nil : true
    }

    /// Hidden while unknown, like the frontend before Home Assistant replies.
    func allSatisfied(in context: LovelaceCondition.Context) -> Bool {
        isEmpty || evaluate(in: context) == true
    }

    var entityIDs: [Entity.ID] { flatMap(\.entityIDs) }
    var domains: Set<String> { reduce(into: []) { $0.formUnion($1.domains) } }
    var serverConditions: [JSONValue] { flatMap(\.serverConditions) }
    var usesTime: Bool { contains(where: \.usesTime) }
}

private extension JSONValue {
    /// Attribute values compared as text, like `String(value)` in the frontend.
    var foundationDescription: String? {
        switch self {
        case .array, .object:
            (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) }
        default: nil
        }
    }
}
