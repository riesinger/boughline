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
        let label: String? = switch (self, key) {
        case (.cleaning, "vacuum"), (.cleaning, "vacuum only"), (.cleaning, "sweep"), (.cleaning, "sweep only"): String(localized: "Vacuum only")
        case (.cleaning, "mop"), (.cleaning, "mop only"): String(localized: "Mop only")
        case (.cleaning, "vac and mop"), (.cleaning, "vacuum and mop"), (.cleaning, "vacuum & mop"),
             (.cleaning, "mop and vacuum"), (.cleaning, "mop & vacuum"), (.cleaning, "sweep and mop"),
             (.cleaning, "both"): String(localized: "Vacuum and mop")
        case (.cleaning, "vac followed by mop"), (.cleaning, "vacuum then mop"): String(localized: "Vacuum then mop")
        case (.cleaning, "smart"), (.cleaning, "smart mode"): String(localized: "Smart")
        case (.cleaning, "custom"): String(localized: "Custom")
        case (.suction, "quiet"), (.suction, "silent"): String(localized: "Quiet")
        case (.suction, "eco"): String(localized: "Eco")
        case (.suction, "low"): String(localized: "Low")
        case (.suction, "medium"): String(localized: "Medium")
        case (.suction, "balanced"): String(localized: "Balanced")
        case (.suction, "standard"), (.suction, "normal"): String(localized: "Standard")
        case (.suction, "high"): String(localized: "High")
        case (.suction, "strong"): String(localized: "Strong")
        case (.suction, "turbo"): String(localized: "Turbo")
        case (.suction, "max"): String(localized: "Max")
        default: nil
        }
        if let label { return label }
        // “Max+” and “Turbo+” build on the base level's name.
        switch (self, key) {
        case (.suction, "turbo+"), (.suction, "turbo plus"): return String(localized: "Turbo") + "+"
        case (.suction, "max+"), (.suction, "max plus"): return String(localized: "Max") + "+"
        default: break
        }
        // Humanize machine-style identifiers; leave names with branding, units, or punctuation alone.
        guard option == option.lowercased(),
              option.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }),
              let first = key.first else { return option }
        return first.uppercased() + key.dropFirst()
    }
}
