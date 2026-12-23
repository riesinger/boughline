import Foundation

struct DeviceActivity: Decodable, Sendable {
    let entityID: Entity.ID?
    let state: String?
    let when: TimeInterval
    let contextName: String?
    let contextDomain: String?
    let contextService: String?
    let contextEntityID: Entity.ID?
    let contextState: String?
    let contextUserID: String?

    var date: Date { Date(timeIntervalSince1970: when) }

    private enum CodingKeys: String, CodingKey {
        case entityID = "entity_id", state, when
        case contextName = "context_name", contextDomain = "context_domain", contextService = "context_service"
        case contextEntityID = "context_entity_id", contextState = "context_state", contextUserID = "context_user_id"
    }

    func attribution(entities: [Entity.ID: Entity], locale: Locale, translations: StateTranslations) -> String? {
        let source = contextName ?? contextEntityID.map { entities[$0]?.name ?? $0 }
        if let source, contextDomain == "automation" { return String(localized: "Automation: \(source)") }
        if let source, contextDomain == "script" { return String(localized: "Script: \(source)") }
        if let source, let contextState {
            let state = contextEntityID.flatMap { entities[$0]?.value(for: contextState, locale: locale, translations: translations) } ?? contextState
            return String(localized: "Triggered by \(source) (\(state))")
        }
        if let contextUserID,
           let person = entities.values.first(where: { $0.id.hasPrefix("person.") && $0.attributes.userID == contextUserID }) {
            return String(localized: "Changed by \(person.name)")
        }
        if let source { return String(localized: "Triggered by \(source)") }
        if let service = contextService {
            let action: String = switch service {
            case "turn_on": String(localized: "Turn on")
            case "turn_off": String(localized: "Turn off")
            case "start": String(localized: "Start")
            case "pause": String(localized: "Pause")
            case "stop": String(localized: "Stop")
            case "return_to_base": String(localized: "Dock")
            default: service.replacingOccurrences(of: "_", with: " ").capitalized(with: locale)
            }
            return String(localized: "Action: \(action)")
        }
        if contextUserID != nil { return String(localized: "Changed by a Home Assistant user") }
        return nil
    }
}

extension HomeAssistantClient {
    func recentActivity(for id: Entity.ID) async throws -> [DeviceActivity] {
        let start = Date.now.addingTimeInterval(-86_400).formatted(.iso8601)
        return try await withWebSocket { socket in
            let records = try await socket.request([DeviceActivity].self,
                .init(type: "logbook/get_events", id: 1, entityIDs: [id], startTime: start))
            // Logbook also returns non-state events. Don't show those or attribute-only updates.
            return Array(records.reversed().lazy.filter { $0.entityID == id && $0.state != nil }.prefix(5))
        }
    }
}
