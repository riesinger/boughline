import Foundation

extension HomeAssistantClient {
    func entityNames(for ids: [Entity.ID]) async throws -> [Entity.ID: String] {
        try await withWebSocket { socket in
            let entries = try await socket.request([Entity.ID: EntityRegistryName?].self,
                .init(type: "config/entity_registry/get_entries", id: 1, entityIDs: ids))
            return entries.compactMapValues { $0?.displayName }
        }
    }
}

private struct EntityRegistryName: Decodable, Sendable {
    let name: String?
    let originalName: String?

    private enum CodingKeys: String, CodingKey {
        case name
        case originalName = "original_name"
    }

    var displayName: String? {
        [name, originalName].compactMap { $0 }.first { !$0.isEmpty }
    }
}
