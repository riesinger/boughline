import Foundation

/// A card's `name` option. Besides plain text, Home Assistant accepts a list of parts, such as
/// `[{type: area}, {type: entity}]`, that it fills in from the entity, device, area and floor registries.
enum LovelaceName: Sendable, Hashable {
    enum Part: String, Sendable, Hashable {
        case entity, device, area, floor
        case parentDevice = "parent_device"
    }

    enum Item: Sendable, Hashable {
        case text(String)
        case part(Part)
    }

    case text(String)
    case items([Item])

    init?(_ raw: JSONValue?) {
        guard let raw else { return nil }
        if let text = raw.text {
            self = .text(text)
            return
        }
        let items = raw.list.compactMap { item -> Item? in
            switch item["type"]?.string {
            case "text": item["text"]?.text.map(Item.text)
            case let type?: Part(rawValue: type).map(Item.part)
            case nil: nil
            }
        }
        guard !items.isEmpty else { return nil }
        self = .items(items)
    }

    var needsRegistry: Bool {
        if case let .items(items) = self {
            return items.contains { if case .part = $0 { true } else { false } }
        }
        return false
    }

    /// The name as the frontend's `computeEntityNameDisplay` builds it. Parts fall back to the friendly name until the
    /// registries have loaded, so a configured name is never shown half-built.
    func resolve(for entity: Entity?, id: Entity.ID?, registry: NameRegistry?) -> String {
        switch self {
        case let .text(text): return text
        case let .items(items):
            let fallback = entity?.name ?? id ?? ""
            if !needsRegistry {
                return items.compactMap { if case let .text(text) = $0 { text } else { nil } }.joined(separator: " ")
            }
            guard let id, let registry, let parts = registry.parts(for: id, friendlyName: entity?.name) else { return fallback }
            // An entity without a name of its own is named after its device, unless the device is already shown.
            let useDevice = parts[.entity] == nil && !items.contains(.part(.device))
            let name = items.compactMap { item -> String? in
                switch item {
                case let .text(text): text
                case .part(.entity) where useDevice: parts[.device]
                case let .part(part): parts[part]
                }
            }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            return name.isEmpty ? fallback : name
        }
    }
}

/// The registry entries needed to name entities: their own names, devices, areas and floors.
struct NameRegistry: Sendable, Equatable {
    struct EntityEntry: Sendable, Equatable {
        let name: String?
        let device: String?
        let area: String?
    }

    struct Device: Sendable, Equatable {
        let name: String?
        let parent: String?
        let area: String?
    }

    struct Area: Sendable, Equatable {
        let name: String
        let floor: String?
    }

    var entities: [Entity.ID: EntityEntry?] = [:]
    var devices: [String: Device] = [:]
    var areas: [String: Area] = [:]
    var floors: [String: String] = [:]

    /// Nil until the entity was looked up.
    func parts(for id: Entity.ID, friendlyName: String?) -> [LovelaceName.Part: String]? {
        guard let lookup = entities[id] else { return nil }
        // Entities without a registry entry only have their friendly name.
        guard let entry = lookup else { return friendlyName.map { [.entity: $0] } ?? [:] }
        let device = entry.device.flatMap { devices[$0] }
        let parent = device?.parent.flatMap { devices[$0] }
        let area = (entry.area ?? device?.area).flatMap { areas[$0] }
        var parts: [LovelaceName.Part: String] = [:]
        parts[.entity] = entry.name
        parts[.device] = device?.name
        parts[.parentDevice] = parent?.name
        parts[.area] = area?.name
        parts[.floor] = area?.floor.flatMap { floors[$0] }
        return parts.filter { !$0.value.isEmpty }
    }
}

extension HomeAssistantClient {
    /// Registry entries for the given entities. Devices, areas and floors are loaded only when `includeContext` is set.
    func nameRegistry(for entityIDs: [Entity.ID], includeContext: Bool) async throws -> NameRegistry {
        try await withWebSocket { socket in
            var registry = NameRegistry()
            let entries = try await socket.request([Entity.ID: EntityEntry?].self,
                .init(type: "config/entity_registry/get_entries", id: 1, entityIDs: entityIDs))
            for id in entityIDs {
                registry.entities[id] = entries[id]??.value
            }
            guard includeContext else { return registry }
            let devices = try await socket.request([DeviceEntry].self, .init(type: "config/device_registry/list", id: 2))
            for device in devices {
                registry.devices[device.id] = .init(name: (device.nameByUser ?? device.name)?.trimmingCharacters(in: .whitespaces),
                                                    parent: device.parentDeviceID ?? device.viaDeviceID, area: device.areaID)
            }
            let areas = try await socket.request([AreaEntry].self, .init(type: "config/area_registry/list", id: 3))
            for area in areas {
                registry.areas[area.areaID] = .init(name: area.name.trimmingCharacters(in: .whitespaces), floor: area.floorID)
            }
            // Floors are newer than areas; older releases just don't name them.
            if let floors = try? await socket.request([FloorEntry].self, .init(type: "config/floor_registry/list", id: 4)) {
                for floor in floors { registry.floors[floor.floorID] = floor.name }
            }
            return registry
        }
    }
}

private struct EntityEntry: Decodable {
    let name: String?
    let originalName: String?
    let deviceID: String?
    let areaID: String?

    var value: NameRegistry.EntityEntry {
        let own = [name, originalName].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return .init(name: own, device: deviceID, area: areaID)
    }

    private enum CodingKeys: String, CodingKey {
        case name, originalName = "original_name", deviceID = "device_id", areaID = "area_id"
    }
}

private struct DeviceEntry: Decodable {
    let id: String
    let name: String?
    let nameByUser: String?
    let areaID: String?
    let viaDeviceID: String?
    let parentDeviceID: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, nameByUser = "name_by_user", areaID = "area_id", viaDeviceID = "via_device_id"
        case parentDeviceID = "parent_device_id"
    }
}

private struct AreaEntry: Decodable {
    let areaID: String
    let name: String
    let floorID: String?

    private enum CodingKeys: String, CodingKey {
        case areaID = "area_id", name, floorID = "floor_id"
    }
}

private struct FloorEntry: Decodable {
    let floorID: String
    let name: String

    private enum CodingKeys: String, CodingKey {
        case floorID = "floor_id", name
    }
}
