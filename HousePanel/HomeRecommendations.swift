import Foundation

struct HomeRecommendationSources: Equatable {
    private(set) var printers: [Entity.ID: [Entity.ID]] = [:]
    private(set) var waste: Set<Entity.ID> = []

    var ids: Set<Entity.ID> {
        Set(printers.keys).union(printers.values.joined()).union(waste)
    }

    init() {}

    init(entities: some Sequence<Entity>) {
        let sensors = entities.filter { $0.domain == "sensor" || $0.domain == "calendar" }
        let ids = Set(sensors.map(\.id))
        // Integrations generally give the status and ETA entities a shared ID prefix.
        let statuses = ["_print_status", "_print_state", "_printer_status", "_printer_state",
                        "_current_state", "_printing", "_status", "_state"]
        let deadlines = ["_estimated_finish_time", "_print_end_time", "_estimated_end_time",
                         "_finish_time", "_end_time", "_print_end", "_remaining_time",
                         "_time_remaining", "_print_eta", "_eta"]
        for entity in sensors {
            let words = "\(entity.id) \(entity.name)".lowercased()
            let wasteTerms = ["trash", "garbage", "waste", "recycling", "abfall", "müll", "muell",
                              "gelber sack", "gelbe tonne", "biotonne", "papiertonne"]
            if wasteTerms.contains(where: words.contains) {
                waste.insert(entity.id)
            }
            guard entity.domain == "sensor",
                  let suffix = statuses.first(where: { entity.id.hasSuffix($0) }),
                  suffix.hasPrefix("_print") || ["print", "bambu", "octoprint", "prusa"]
                    .contains(where: words.contains) else { continue }
            let prefix = entity.id.dropLast(suffix.count)
            printers[entity.id] = deadlines.map { prefix + $0 }.filter(ids.contains)
        }
    }
}

struct AccessoryUse: Codable {
    var count = 0
    var lastUsed = Date.distantPast

    func isRecent(at date: Date) -> Bool {
        date.timeIntervalSince(lastUsed) < 30 * 86_400
    }
}

struct HomeRecommendation: Identifiable {
    let id: Entity.ID
    let reason: Reason

    enum Reason {
        case printing(Date?)
        case collection(days: Int)
        case lightOn
        case frequent
    }

    func subtitle(for entity: Entity, locale: Locale) -> String? {
        switch reason {
        case let .printing(deadline):
            let status = switch entity.state.lowercased() {
            case "paused", "pause": String(localized: "Paused", locale: locale)
            default: String(localized: "Printing", locale: locale)
            }
            guard let deadline else { return status }
            let time = deadline.formatted(.dateTime.hour().minute().locale(locale))
            return String(localized: "\(status) · ETA \(time)", locale: locale)
        case let .collection(days):
            return days == 0 ? String(localized: "Collection today", locale: locale)
                : String(localized: "Collection tomorrow", locale: locale)
        case .lightOn, .frequent:
            return nil
        }
    }

    static func ranked(entities: [Entity.ID: Entity], sources: HomeRecommendationSources,
                       usage: [Entity.ID: AccessoryUse], tab: DashboardTab, now: Date) -> [Self] {
        let pinned = Set(tab.sections.flatMap(\.entityIDs))
        let sorted = entities.values.filter { $0.isAvailable && !pinned.contains($0.id) }
            .sorted { $0.id < $1.id }
        var timely: [Self] = []
        var lights: [Self] = []
        var frequent: [Self] = []
        for entity in sorted {
            if let recommendation = Self.timely(for: entity, entities: entities, sources: sources, now: now) {
                timely.append(recommendation)
            } else if entity.kind == .light && entity.isOn {
                lights.append(Self(id: entity.id, reason: .lightOn))
            } else if let use = usage[entity.id], use.count >= 2, use.isRecent(at: now) {
                frequent.append(Self(id: entity.id, reason: .frequent))
            }
        }
        frequent.sort { lhs, rhs in
            guard let left = usage[lhs.id], let right = usage[rhs.id] else { return lhs.id < rhs.id }
            if left.count != right.count { return left.count > right.count }
            if left.lastUsed != right.lastUsed { return left.lastUsed > right.lastUsed }
            return lhs.id < rhs.id
        }
        lights.sort { (entities[$0.id]?.lastChanged ?? .distantPast) > (entities[$1.id]?.lastChanged ?? .distantPast) }
        let limit = 8
        let reserved = min(2, frequent.count, max(0, limit - timely.count))
        let relevant = Array((timely + lights).prefix(limit - reserved))
        return relevant + frequent.prefix(limit - relevant.count)
    }

    static func timely(for entity: Entity, entities: [Entity.ID: Entity],
                       sources: HomeRecommendationSources, now: Date) -> Self? {
        guard entity.isAvailable else { return nil }
        if let etaIDs = sources.printers[entity.id],
           ["printing", "running", "paused", "pause", "printing_from_sd"].contains(entity.state.lowercased()) {
            let deadline = etaIDs.lazy.compactMap { entities[$0].flatMap { eta(for: $0, now: now) } }.first
            return Self(id: entity.id, reason: .printing(deadline))
        }
        if sources.waste.contains(entity.id), let days = collectionDays(for: entity, now: now) {
            return Self(id: entity.id, reason: .collection(days: days))
        }
        return nil
    }

    private static func eta(for entity: Entity, now: Date) -> Date? {
        if let end = DashboardProgress.ETA.timestamp(entity.state), end > now { return end }
        guard let value = Double(entity.state), let unit = DashboardProgress.ETA.secondsPerUnit(entity.attributes.unit)
        else { return nil }
        let seconds = value * unit
        guard seconds.isFinite, seconds > 0 else { return nil }
        let end = (entity.lastChanged ?? now).addingTimeInterval(seconds)
        return end > now ? end : nil
    }

    private static func collectionDays(for entity: Entity, now: Date) -> Int? {
        switch entity.state.lowercased() {
        case "today", "heute": return 0
        case "tomorrow", "morgen": return 1
        default: break
        }
        let calendar = Calendar.current
        let value = entity.attributes.startTime ?? entity.state
        let date = DashboardProgress.ETA.timestamp(value) ?? localDate(value, calendar: calendar)
        if let date {
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                               to: calendar.startOfDay(for: date)).day
            return days == 0 || days == 1 ? days : nil
        }
        if let days = entity.attributes.daysUntilCollection {
            return days == 0 || days == 1 ? days : nil
        }
        if ["d", "day", "days", "Tage"].contains(entity.attributes.unit), let days = Int(entity.state) {
            return days == 0 || days == 1 ? days : nil
        }
        return nil
    }

    private static func localDate(_ value: String, calendar: Calendar) -> Date? {
        // Home Assistant calendar events also expose timezone-free local start times.
        let format: Date.FormatString
        switch value.count {
        case 10:
            format = "\(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits)"
        case 19:
            format = "\(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)"
        default:
            return nil
        }
        let style = Date.VerbatimFormatStyle(format: format, locale: Locale(identifier: "en_US_POSIX"),
                                             timeZone: calendar.timeZone, calendar: calendar)
        return try? style.parseStrategy.parse(value.replacingOccurrences(of: "T", with: " "))
    }
}
