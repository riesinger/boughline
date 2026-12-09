import Foundation

extension HomeAssistantClient {
    func vacuumOptionLabels(for entityIDs: [Entity.ID], language: String) async throws -> [Entity.ID: [String: String]] {
        try await withWebSocket { socket in
            let registry = try await socket.request([Entity.ID: TranslationEntry?].self,
                .init(type: "config/entity_registry/get_entries", id: 1, entityIDs: entityIDs))
            let entries = registry.compactMapValues { $0 }
            let platforms = Set(entries.values.compactMap { $0.translationKey == nil ? nil : $0.platform })
            guard !platforms.isEmpty else { return [:] }
            let translations = try await socket.request(Translations.self,
                .init(type: "frontend/get_translations", id: 2, language: language,
                      category: "entity", integration: platforms.sorted()))
            return entries.reduce(into: [:]) { result, entry in
                let (id, metadata) = entry
                guard let key = metadata.translationKey else { return }
                let domain = id.prefix(while: { $0 != "." })
                let suffix = domain == "vacuum" ? "state_attributes.fan_speed.state" : "state"
                let prefix = "component.\(metadata.platform).entity.\(domain).\(key).\(suffix)."
                result[id] = translations.resources.reduce(into: [:]) { labels, item in
                    if item.key.hasPrefix(prefix), !item.value.isEmpty {
                        labels[String(item.key.dropFirst(prefix.count))] = item.value
                    }
                }
            }
        }
    }
}

private struct TranslationEntry: Decodable {
    let platform: String
    let translationKey: String?

    private enum CodingKeys: String, CodingKey {
        case platform, translationKey = "translation_key"
    }
}

private struct Translations: Decodable {
    let resources: [String: String]
}

enum VacuumOptionKind {
    case cleaning, suction

    func fallbackLabel(for option: String) -> String {
        let key = option.lowercased().split { "_- ".contains($0) }.joined(separator: " ")
        let label: String.LocalizationValue? = switch (self, key) {
        case (.cleaning, "vacuum"), (.cleaning, "vacuum only"), (.cleaning, "sweep"), (.cleaning, "sweep only"): "Vacuum only"
        case (.cleaning, "mop"), (.cleaning, "mop only"): "Mop only"
        case (.cleaning, "vac and mop"), (.cleaning, "vacuum and mop"), (.cleaning, "vacuum & mop"),
             (.cleaning, "mop and vacuum"), (.cleaning, "mop & vacuum"), (.cleaning, "sweep and mop"),
             (.cleaning, "both"): "Vacuum and mop"
        case (.cleaning, "vac followed by mop"), (.cleaning, "vacuum then mop"): "Vacuum then mop"
        case (.cleaning, "smart"), (.cleaning, "smart mode"): "Smart"
        case (.cleaning, "custom"): "Custom"
        case (.suction, "quiet"), (.suction, "silent"): "Quiet"
        case (.suction, "eco"): "Eco"
        case (.suction, "low"): "Low"
        case (.suction, "medium"): "Medium"
        case (.suction, "balanced"): "Balanced"
        case (.suction, "standard"), (.suction, "normal"): "Standard"
        case (.suction, "high"): "High"
        case (.suction, "strong"): "Strong"
        case (.suction, "turbo"): "Turbo"
        case (.suction, "turbo+"), (.suction, "turbo plus"): "Turbo+"
        case (.suction, "max"): "Max"
        case (.suction, "max+"), (.suction, "max plus"): "Max+"
        default: nil
        }
        if let label { return String(localized: label) }
        // Humanize machine-style identifiers; leave names with branding, units, or punctuation alone.
        guard option == option.lowercased(),
              option.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }),
              let first = key.first else { return option }
        return first.uppercased() + key.dropFirst()
    }
}
