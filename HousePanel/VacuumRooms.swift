import Foundation

struct VacuumRoom: Decodable, Identifiable, Sendable {
    let id: String
    let name: String

    private enum CodingKeys: String, CodingKey {
        case id = "area_id", name
    }
}

extension HomeAssistantClient {
    func vacuumRooms(for id: Entity.ID) async throws -> [VacuumRoom] {
        try await withWebSocket { socket in
            let entry = try await socket.request(RegistryEntry.self,
                .init(type: "config/entity_registry/get", id: 1, entityID: id), failure: .roomLookupFailed)
            guard let mapping = entry.options?.vacuum?.areaMapping, !mapping.isEmpty else { return [] }
            let rooms = try await socket.request([VacuumRoom].self,
                .init(type: "config/area_registry/list", id: 2), failure: .roomLookupFailed)
            return rooms.filter { mapping[$0.id]?.isEmpty == false }
        }
    }

    private struct RegistryEntry: Decodable {
        struct Options: Decodable {
            struct Vacuum: Decodable {
                let areaMapping: [String: [String]]?

                private enum CodingKeys: String, CodingKey {
                    case areaMapping = "area_mapping"
                }
            }
            let vacuum: Vacuum?
        }
        let options: Options?
    }
}
