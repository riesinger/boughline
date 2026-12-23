import Foundation

/// Home Assistant’s own state names, such as “Zuhause” for a person at `home`, in the app’s language.
struct StateTranslations: Sendable, Equatable {
    /// `domain.device_class.state` and `domain._.state` from the `entity_component` category.
    fileprivate(set) var components: [String: String] = [:]
    /// `platform.domain.translation_key.state` from the `entity` category.
    fileprivate(set) var entities: [String: String] = [:]
    /// Entity ID → `platform.domain.translation_key` for entities whose integration names its states.
    fileprivate(set) var keys: [Entity.ID: String] = [:]

    func label(for state: String, of entity: Entity) -> String? {
        if let key = keys[entity.id], let label = entities["\(key).\(state)"] { return label }
        if let deviceClass = entity.attributes.deviceClass,
           let label = components["\(entity.domain).\(deviceClass).\(state)"] { return label }
        return components["\(entity.domain)._.\(state)"]
    }

    /// Home Assistant's name for an attribute value, such as a climate preset or fan mode.
    func label(for value: String, attribute: String, of entity: Entity) -> String? {
        if let key = keys[entity.id], let label = entities["\(key).@\(attribute).\(value)"] { return label }
        if let deviceClass = entity.attributes.deviceClass,
           let label = components["\(entity.domain).\(deviceClass).@\(attribute).\(value)"] { return label }
        return components["\(entity.domain)._.@\(attribute).\(value)"]
    }

    /// Like ``label(for:attribute:of:)``, falling back to a readable form of the raw value.
    func displayLabel(for value: String, attribute: String, of entity: Entity) -> String {
        if let label = label(for: value, attribute: attribute, of: entity) { return label }
        let words = value.split { $0 == "_" || $0 == "-" }.joined(separator: " ")
        guard value == value.lowercased(), let first = words.first else { return value }
        return first.uppercased() + words.dropFirst()
    }
}

extension HomeAssistantClient {
    /// State and attribute value names for every loaded domain. Attribute titles are dropped to keep the table small.
    func componentStateTranslations(language: String) async throws -> [String: String] {
        try await withWebSocket { socket in
            let reply = try await socket.request(TranslationResources.self, .init(
                type: "frontend/get_translations", id: 1, language: language, category: "entity_component"))
            return reply.resources.reduce(into: [:]) { result, item in
                // component.<domain>.entity_component.<device_class or _>.state.<state>
                // component.<domain>.entity_component.<device_class or _>.state_attributes.<attribute>.state.<value>
                let parts = item.key.split(separator: ".", omittingEmptySubsequences: false)
                guard parts.count >= 6, parts[0] == "component", parts[2] == "entity_component", !item.value.isEmpty else { return }
                if parts.count == 6, parts[4] == "state" {
                    result["\(parts[1]).\(parts[3]).\(parts[5])"] = item.value
                } else if parts.count == 8, parts[4] == "state_attributes", parts[6] == "state" {
                    result["\(parts[1]).\(parts[3]).@\(parts[5]).\(parts[7])"] = item.value
                }
            }
        }
    }

    /// Translation keys for the given entities and the state names their integrations provide.
    func entityStateTranslations(for entityIDs: [Entity.ID], language: String)
        async throws -> (keys: [Entity.ID: String?], labels: [String: String]) {
        try await withWebSocket { socket in
            let registry = try await socket.request([Entity.ID: RegistryEntry?].self,
                .init(type: "config/entity_registry/get_entries", id: 1, entityIDs: entityIDs))
            var keys: [Entity.ID: String?] = Dictionary(uniqueKeysWithValues: entityIDs.map { ($0, nil) })
            for (id, entry) in registry {
                guard let entry, let key = entry.translationKey else { continue }
                keys[id] = "\(entry.platform).\(id.prefix { $0 != "." }).\(key)"
            }
            let platforms = Set(registry.values.compactMap { $0?.translationKey == nil ? nil : $0?.platform })
            guard !platforms.isEmpty else { return (keys, [:]) }
            let reply = try await socket.request(TranslationResources.self, .init(
                type: "frontend/get_translations", id: 2, language: language, category: "entity", integration: platforms.sorted()))
            let labels: [String: String] = reply.resources.reduce(into: [:]) { result, item in
                // component.<platform>.entity.<domain>.<translation_key>.state.<state>
                // component.<platform>.entity.<domain>.<translation_key>.state_attributes.<attribute>.state.<value>
                let parts = item.key.split(separator: ".", omittingEmptySubsequences: false)
                guard parts.count >= 7, parts[0] == "component", parts[2] == "entity", !item.value.isEmpty else { return }
                if parts.count == 7, parts[5] == "state" {
                    result["\(parts[1]).\(parts[3]).\(parts[4]).\(parts[6])"] = item.value
                } else if parts.count == 9, parts[5] == "state_attributes", parts[7] == "state" {
                    result["\(parts[1]).\(parts[3]).\(parts[4]).@\(parts[6]).\(parts[8])"] = item.value
                }
            }
            return (keys, labels)
        }
    }
}

extension HomeModel {
    /// The language Home Assistant should use for state names: the one the app’s interface is shown in.
    nonisolated static var translationLanguage: String {
        Bundle.main.preferredLocalizations.first ?? "en"
    }
}

extension StateTranslations {
    mutating func merge(components: [String: String]) {
        self.components = components
    }

    mutating func merge(keys: [Entity.ID: String?], labels: [String: String]) {
        for (id, key) in keys { self.keys[id] = key }
        entities.merge(labels) { _, new in new }
    }
}

private struct RegistryEntry: Decodable {
    let platform: String
    let translationKey: String?

    private enum CodingKeys: String, CodingKey {
        case platform, translationKey = "translation_key"
    }
}

private struct TranslationResources: Decodable {
    let resources: [String: String]
}
