import Foundation

/// A Home Assistant sidebar panel, such as a dashboard, Energy, or Settings.
struct HomeAssistantPanel: Codable, Hashable, Identifiable, Sendable {
    let componentName: String
    let urlPath: String
    let title: String?
    let icon: String?
    let requireAdmin: Bool?
    let defaultVisible: Bool?
    let showInSidebar: Bool?
    /// Whether the legacy Overview dashboard has a configuration. Only meaningful for `lovelace`.
    let hasConfig: Bool

    var id: String { urlPath }
    var isDashboard: Bool { componentName == "lovelace" }

    init(componentName: String, urlPath: String, title: String?, icon: String?, requireAdmin: Bool? = nil,
         defaultVisible: Bool? = nil, showInSidebar: Bool? = nil, hasConfig: Bool = false) {
        self.componentName = componentName
        self.urlPath = urlPath
        self.title = title
        self.icon = icon
        self.requireAdmin = requireAdmin
        self.defaultVisible = defaultVisible
        self.showInSidebar = showInSidebar
        self.hasConfig = hasConfig
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        componentName = try container.decode(String.self, forKey: .componentName)
        urlPath = try container.decode(String.self, forKey: .urlPath)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        icon = try container.decodeIfPresent(String.self, forKey: .icon)
        requireAdmin = try container.decodeIfPresent(Bool.self, forKey: .requireAdmin)
        defaultVisible = try container.decodeIfPresent(Bool.self, forKey: .defaultVisible)
        showInSidebar = try container.decodeIfPresent(Bool.self, forKey: .showInSidebar)
        // Home Assistant sends the panel config; the cache stores only whether there was one.
        if let config = try? container.decodeIfPresent(JSONValue.self, forKey: .config) {
            hasConfig = config != .null
        } else {
            hasConfig = (try? container.decodeIfPresent(Bool.self, forKey: .hasConfig)) ?? false
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(componentName, forKey: .componentName)
        try container.encode(urlPath, forKey: .urlPath)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encodeIfPresent(icon, forKey: .icon)
        try container.encodeIfPresent(requireAdmin, forKey: .requireAdmin)
        try container.encodeIfPresent(defaultVisible, forKey: .defaultVisible)
        try container.encodeIfPresent(showInSidebar, forKey: .showInSidebar)
        try container.encode(hasConfig, forKey: .hasConfig)
    }

    private enum CodingKeys: String, CodingKey {
        case componentName = "component_name", urlPath = "url_path", title, icon, config
        case requireAdmin = "require_admin", defaultVisible = "default_visible", showInSidebar = "show_in_sidebar"
        case hasConfig = "has_config"
    }

    /// Mirrors the frontend sidebar: panels without a title are internal routes, and users can hide panels or enable
    /// ones that are hidden by default. The default panel always shows.
    func isInSidebar(_ sidebar: HomeAssistantSidebar, defaultPanel: String) -> Bool {
        if urlPath == defaultPanel { return true }
        guard title != nil, showInSidebar != false, !sidebar.hiddenPanels.contains(urlPath) else { return false }
        return defaultVisible != false || sidebar.panelOrder.contains(urlPath)
    }

    var displayTitle: String {
        // Built-in panel titles are frontend translation keys (`panel.<title>`), translated as Home Assistant does.
        if urlPath == "profile" { return String(localized: "Profile") }
        if urlPath == "lovelace", title == nil { return String(localized: "Overview") }
        switch title {
        case "home", "states": return String(localized: "Overview")
        case "energy": return String(localized: "Energy")
        case "map": return String(localized: "Map")
        case "logbook": return String(localized: "Activity")
        case "history": return String(localized: "History")
        case "config": return String(localized: "Settings")
        case "developer_tools": return String(localized: "Developer tools")
        case "media_browser": return String(localized: "Media")
        case "todo": return String(localized: "To-do lists")
        case "calendar": return String(localized: "Calendar")
        case "light": return String(localized: "Lights")
        case "security": return String(localized: "Security")
        case "climate": return String(localized: "Climate")
        case "maintenance": return String(localized: "Maintenance")
        case "apps": return String(localized: "Apps")
        default: return title ?? urlPath
        }
    }

    var symbol: String {
        switch componentName {
        case "energy": "bolt"
        case "map": "map"
        case "logbook": "list.bullet.rectangle"
        case "history": "chart.xyaxis.line"
        case "config": "gearshape"
        case "developer-tools": "hammer"
        case "media-browser": "play.rectangle"
        case "todo": "checklist"
        case "calendar": "calendar"
        case "profile": "person.crop.circle"
        case "home": "house"
        case "light": "lightbulb"
        case "security": "lock.shield"
        case "climate": "thermometer.medium"
        case "maintenance": "wrench.and.screwdriver"
        default: MaterialIcon.symbol(for: icon) ?? (isDashboard ? "rectangle.grid.2x2" : "square.dashed")
        }
    }
}

/// The signed-in user’s sidebar customization (`frontend/get_user_data`, key `sidebar`).
struct HomeAssistantSidebar: Codable, Sendable, Equatable {
    var panelOrder: [String] = []
    var hiddenPanels: [String] = []
}

/// The frontend’s default panel settings, from the user (`core`) and the system (`core`).
struct HomeAssistantFrontendSettings: Codable, Sendable, Equatable {
    var sidebar = HomeAssistantSidebar()
    var userDefaultPanel: String?
    var systemDefaultPanel: String?

    static let homePanel = "home"

    /// The panel Home Assistant opens first, resolved like `getDefaultPanel` in the frontend.
    func defaultPanel(in panels: [HomeAssistantPanel]) -> String {
        let paths = Set(panels.map(\.urlPath))
        var panel = [userDefaultPanel, systemDefaultPanel].compactMap { $0?.isEmpty == false ? $0 : nil }.first
            ?? Self.homePanel
        let hasLegacyOverview = panels.first { $0.urlPath == LovelaceStore.defaultDashboard }?.hasConfig == true
        if panel == LovelaceStore.defaultDashboard, !hasLegacyOverview, paths.contains(Self.homePanel) {
            panel = Self.homePanel
        }
        if paths.contains(panel) { return panel }
        // Older Home Assistant releases don't have the Home panel; their default is Overview.
        return paths.contains(Self.homePanel) ? Self.homePanel : LovelaceStore.defaultDashboard
    }
}

/// A view's background image, set in the frontend's view editor or as a CSS `background` string.
struct LovelaceBackground: Hashable, Sendable {
    /// A path on the server, a URL, or a `media-source://` ID.
    let image: String
    /// The image's opacity over the theme background, 0…1.
    let opacity: Double

    var isMediaSource: Bool { image.hasPrefix("media-source://") }

    init?(_ value: JSONValue) {
        switch value {
        case let .string(css):
            if css.hasPrefix("media-source://") {
                image = css
            } else if let match = css.firstMatch(of: #/url\(\s*['"]?([^'")]+?)['"]?\s*\)/#) {
                image = String(match.1)
            } else {
                return nil
            }
            opacity = 1
        case let .object(config):
            let source = config["image"]?.string ?? config["image"]?["media_content_id"]?.string
            guard let source, !source.isEmpty else { return nil }
            image = source
            // Like the frontend, 0 means unset.
            opacity = config["opacity"]?.number.flatMap { $0 > 0 ? min(100, $0) / 100 : nil } ?? 1
        default:
            return nil
        }
    }
}

struct HomeAssistantUser: Codable, Sendable, Equatable {
    let id: String
    let name: String?
    let isAdmin: Bool

    private enum CodingKeys: String, CodingKey {
        case id, name, isAdmin = "is_admin"
    }
}

/// A dashboard configuration. Strategy-generated dashboards are shown by the Home Assistant web frontend.
struct LovelaceDashboard: Sendable {
    let urlPath: String
    let title: String?
    let views: [LovelaceView]
    let isGenerated: Bool

    init(urlPath: String, config: JSONValue?) {
        self.urlPath = urlPath
        title = config?["title"]?.string
        guard let config, config["strategy"] == nil, let views = config["views"]?.array else {
            isGenerated = true
            self.views = []
            return
        }
        isGenerated = false
        self.views = views.enumerated().map { LovelaceView(index: $0.offset, raw: $0.element) }
    }

    func visibleViews(for user: HomeAssistantUser?) -> [LovelaceView] {
        views.filter { !$0.isSubview && $0.isVisible(to: user) }
    }

    func view(matching component: String?) -> LovelaceView? {
        guard let component, !component.isEmpty else { return views.first }
        return views.first { $0.path == component } ?? Int(component).flatMap { index in
            views.indices.contains(index) ? views[index] : nil
        }
    }
}

struct LovelaceView: Identifiable, Sendable {
    let index: Int
    let raw: JSONValue

    var id: String { path ?? String(index) }
    var path: String? { raw["path"]?.text.flatMap { $0.isEmpty ? nil : $0 } }
    var title: String? { raw["title"]?.text }
    var icon: String? { raw["icon"]?.string }
    var isSubview: Bool { raw["subview"]?.bool == true }
    var maxColumns: Int { raw["max_columns"]?.number.map { max(1, min(10, Int($0))) } ?? 4 }

    /// Home Assistant uses masonry for views without a type.
    var type: String { raw["type"]?.string ?? "masonry" }

    var background: LovelaceBackground? { raw["background"].flatMap(LovelaceBackground.init) }

    var isNative: Bool {
        raw["strategy"] == nil && ["masonry", "sections", "panel", "sidebar"].contains(type)
    }

    func displayTitle(dashboard: LovelaceDashboard) -> String {
        title ?? path ?? (dashboard.views.count == 1 ? dashboard.title : nil) ?? String(localized: "Home")
    }

    func isVisible(to user: HomeAssistantUser?) -> Bool {
        switch raw["visible"] {
        case nil: return true
        case let .bool(visible): return visible
        case let .array(rules):
            guard let user else { return true }
            return rules.contains { $0["user"]?.string == user.id }
        default: return true
        }
    }

    var cards: [LovelaceCard] {
        (raw["cards"]?.array ?? []).enumerated().compactMap { offset, value in
            LovelaceCard(raw: value, id: "\(id).c\(offset)")
        }
    }

    var sections: [LovelaceSection] {
        (raw["sections"]?.array ?? []).enumerated().map { offset, value in
            LovelaceSection(raw: value, id: "\(id).s\(offset)")
        }
    }

    var badges: [LovelaceBadge] {
        (raw["badges"]?.array ?? []).enumerated().compactMap { offset, value in
            LovelaceBadge(raw: value, id: "\(id).b\(offset)")
        }
    }

    /// The entities that this view renders natively or uses for visibility, and the conditions Home Assistant evaluates.
    var entityScope: EntityScope {
        guard isNative else { return EntityScope() }
        var ids = Set<Entity.ID>()
        for badge in badges { ids.formUnion(badge.entityIDs) }
        for card in cards { ids.formUnion(card.entityIDs) }
        for section in sections {
            for card in section.cards { ids.formUnion(card.entityIDs) }
        }
        let conditions = LovelaceCondition.all(in: raw)
        ids.formUnion(conditions.entityIDs)
        var seen = Set<JSONValue>()
        let server = conditions.serverConditions.filter { seen.insert($0).inserted }
        return EntityScope(ids: ids, domains: conditions.domains, conditions: server)
    }

    /// Entities whose cards compose their name from registry parts, such as the device or area.
    var structuredNameEntities: Set<Entity.ID> {
        guard isNative else { return [] }
        var ids = Set<Entity.ID>()
        func visit(_ value: JSONValue) {
            switch value {
            case let .object(object):
                if let name = LovelaceName(object["name"]), name.needsRegistry, let entity = object["entity"]?.string {
                    ids.insert(entity)
                }
                object.values.forEach(visit)
            case let .array(values): values.forEach(visit)
            default: break
            }
        }
        visit(raw)
        return ids
    }

    /// Whether a condition in this view depends on the time of day.
    var usesTime: Bool { LovelaceCondition.all(in: raw).usesTime }
}

struct LovelaceSection: Identifiable, Sendable {
    let raw: JSONValue
    let id: String

    var title: String? { raw["title"]?.text }
    var visibility: [LovelaceCondition] { LovelaceCondition.list(raw["visibility"]) }
    var columnSpan: Int { raw["column_span"]?.number.map { max(1, Int($0)) } ?? 1 }

    var cards: [LovelaceCard] {
        var cards = (raw["cards"]?.array ?? []).enumerated().compactMap { offset, value in
            LovelaceCard(raw: value, id: "\(id).c\(offset)")
        }
        // Sections created before heading cards store the title on the section.
        if let title, !title.isEmpty {
            cards.insert(LovelaceCard(heading: title, id: "\(id).title"), at: 0)
        }
        return cards
    }
}

struct LovelaceBadge: Identifiable, Sendable {
    let id: String
    let entity: Entity.ID
    let name: String?
    let rawName: JSONValue?
    let icon: String?
    let showName: Bool
    let showState: Bool
    let showIcon: Bool
    let showEntityPicture: Bool
    let visibility: [LovelaceCondition]
    let tapAction: LovelaceAction

    init?(raw: JSONValue, id: String) {
        self.id = id
        if let entity = raw.string {
            self.entity = entity
            name = nil
            rawName = nil
            icon = nil
            showName = true
            showState = true
            showIcon = true
            showEntityPicture = false
            visibility = []
            tapAction = .moreInfo(nil)
            return
        }
        let type = raw["type"]?.string ?? "entity"
        guard ["entity", "state-label"].contains(type), let entity = raw["entity"]?.string else { return nil }
        self.entity = entity
        name = raw["name"]?.text
        rawName = raw["name"]
        icon = raw["icon"]?.string
        showName = raw["show_name"]?.bool ?? false
        showState = raw["show_state"]?.bool ?? true
        showIcon = raw["show_icon"]?.bool ?? true
        showEntityPicture = raw["show_entity_picture"]?.bool ?? false
        visibility = LovelaceCondition.list(raw["visibility"])
        tapAction = LovelaceAction(raw["tap_action"], default: .moreInfo(nil))
    }

    var entityIDs: Set<Entity.ID> {
        Set([entity]).union(visibility.flatMap(\.entityIDs))
    }
}

struct LovelaceCard: Identifiable, Sendable {
    enum Kind: Sendable {
        case tile, entities, button, glance, heading, entity, sensor, light, markdown
        case verticalStack, horizontalStack, grid, conditional
        case unsupported
    }

    let raw: JSONValue
    let id: String

    init?(raw: JSONValue, id: String) {
        guard raw.object != nil else { return nil }
        self.raw = raw
        self.id = id
    }

    init(heading: String, id: String) {
        raw = .object(["type": .string("heading"), "heading": .string(heading)])
        self.id = id
    }

    var type: String { raw["type"]?.string ?? "" }

    var kind: Kind {
        switch type {
        case "tile": .tile
        case "entities": .entities
        case "button": .button
        case "glance": .glance
        case "heading": .heading
        case "entity" where raw["attribute"] == nil: .entity
        case "sensor": .sensor
        case "light": .light
        case "markdown" where !isTemplated(raw["content"]?.string ?? ""): .markdown
        case "vertical-stack": .verticalStack
        case "horizontal-stack": .horizontalStack
        case "grid": .grid
        case "conditional" where raw["card"]?.object != nil: .conditional
        default: .unsupported
        }
    }

    var entity: Entity.ID? { raw["entity"]?.string }
    /// Newer Home Assistant releases also accept structured names. Those fall back to the entity name.
    var name: String? { raw["name"]?.text }
    var title: String? { raw["title"]?.text }
    var icon: String? { raw["icon"]?.string }
    var color: String? { raw["color"]?.string }
    var visibility: [LovelaceCondition] { LovelaceCondition.list(raw["visibility"]) }

    var children: [LovelaceCard] {
        if kind == .conditional {
            return raw["card"].flatMap { LovelaceCard(raw: $0, id: "\(id).0") }.map { [$0] } ?? []
        }
        return (raw["cards"]?.array ?? []).enumerated().compactMap { offset, value in
            LovelaceCard(raw: value, id: "\(id).\(offset)")
        }
    }

    var conditions: [LovelaceCondition] { LovelaceCondition.list(raw["conditions"]) }

    var rows: [LovelaceEntityRow] {
        (raw["entities"]?.array ?? []).enumerated().compactMap { offset, value in
            LovelaceEntityRow(raw: value, id: "\(id).\(offset)")
        }
    }

    func action(_ key: String, default fallback: LovelaceAction) -> LovelaceAction {
        LovelaceAction(raw[key], default: fallback)
    }

    /// The width in a 12-column section, following Home Assistant's defaults for each card.
    var sectionColumns: Int {
        let options = raw["grid_options"]
        if let columns = options?["columns"] {
            if columns.string == "full" { return 12 }
            if let value = columns.number { return max(1, min(12, Int(value))) }
        }
        // Earlier section layouts use a four-column grid.
        if let legacy = raw["layout_options"]?["grid_columns"] {
            if legacy.string == "full" { return 12 }
            if let value = legacy.number { return max(1, min(12, Int(value) * 3)) }
        }
        switch kind {
        case .tile, .button, .entity, .sensor: return 6
        default: return 12
        }
    }

    var entityIDs: Set<Entity.ID> {
        var ids = Set(visibility.flatMap(\.entityIDs))
        switch kind {
        case .unsupported: return ids
        case .verticalStack, .horizontalStack, .grid, .conditional:
            ids.formUnion(conditions.flatMap(\.entityIDs))
            for child in children { ids.formUnion(child.entityIDs) }
        default:
            Self.collectEntityIDs(in: raw, key: nil, into: &ids)
        }
        return ids
    }

    private static func collectEntityIDs(in value: JSONValue, key: String?, into ids: inout Set<Entity.ID>) {
        switch value {
        case let .string(id) where key == "entity" || key == "entities":
            if isEntityID(id) { ids.insert(id) }
        case let .array(values):
            for value in values { collectEntityIDs(in: value, key: key, into: &ids) }
        case let .object(object):
            // This includes entities that a tap action opens.
            for (key, value) in object { collectEntityIDs(in: value, key: key, into: &ids) }
        default: break
        }
    }

    static func isEntityID(_ id: String) -> Bool {
        id.wholeMatch(of: #/[a-z0-9_]+\.[a-z0-9_]+/#) != nil
    }

    private func isTemplated(_ text: String) -> Bool {
        text.contains("{{") || text.contains("{%")
    }
}

struct LovelaceEntityRow: Identifiable, Sendable {
    enum Kind: Sendable {
        case entity(Entity.ID)
        case divider
        case section(String?)
        case link(title: String, url: String, icon: String?)
    }

    let id: String
    let kind: Kind
    let name: String?
    /// The `name` option, which may also be a list of name parts.
    let rawName: JSONValue?
    let icon: String?
    let tapAction: LovelaceAction?
    /// Conditional rows show only while their conditions are met.
    let visibility: [LovelaceCondition]

    init?(raw: JSONValue, id: String) {
        self.id = id
        if let entity = raw.string {
            kind = .entity(entity)
            name = nil
            rawName = nil
            icon = nil
            tapAction = nil
            visibility = []
            return
        }
        if raw["type"]?.string == "conditional", let row = raw["row"], let inner = LovelaceEntityRow(raw: row, id: id) {
            kind = inner.kind
            name = inner.name
            rawName = inner.rawName
            icon = inner.icon
            tapAction = inner.tapAction
            visibility = LovelaceCondition.list(raw["conditions"]) + inner.visibility
            return
        }
        rawName = raw["name"]
        visibility = LovelaceCondition.list(raw["visibility"])
        name = raw["name"]?.text
        icon = raw["icon"]?.string
        tapAction = raw["tap_action"].map { LovelaceAction($0, default: .moreInfo(nil)) }
        switch raw["type"]?.string {
        case "divider": kind = .divider
        case "section": kind = .section(raw["label"]?.text)
        case "weblink":
            guard let url = raw["url"]?.string else { return nil }
            kind = .link(title: name ?? url, url: url, icon: icon)
        case nil:
            guard let entity = raw["entity"]?.string else { return nil }
            kind = .entity(entity)
        default:
            // Attribute, button, and custom rows still show the entity when one is set.
            guard let entity = raw["entity"]?.string else { return nil }
            kind = .entity(entity)
        }
    }
}

struct LovelaceAction: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case moreInfo(Entity.ID?)
        case toggle
        case navigate(String)
        case url(String)
        case perform(action: String, data: [String: JSONValue], target: [String: JSONValue])
        case none
        case unsupported
    }

    let kind: Kind
    /// Text to confirm before running the action. Empty text uses a generic question.
    let confirmation: String?

    static func moreInfo(_ entity: Entity.ID?) -> Self { Self(kind: .moreInfo(entity), confirmation: nil) }
    static let toggle = Self(kind: .toggle, confirmation: nil)
    static let none = Self(kind: .none, confirmation: nil)
    static func navigate(_ path: String) -> Self { Self(kind: .navigate(path), confirmation: nil) }

    private init(kind: Kind, confirmation: String?) {
        self.kind = kind
        self.confirmation = confirmation
    }

    init(_ raw: JSONValue?, default fallback: LovelaceAction) {
        guard let raw, let action = raw["action"]?.string else {
            self = fallback
            return
        }
        switch raw["confirmation"] {
        case .bool(true): confirmation = ""
        case let .object(options): confirmation = options["text"]?.text ?? ""
        default: confirmation = nil
        }
        switch action {
        case "more-info": kind = .moreInfo(raw["entity"]?.string)
        case "toggle": kind = .toggle
        case "navigate": kind = raw["navigation_path"]?.string.map(Kind.navigate) ?? .none
        case "url": kind = raw["url_path"]?.string.map(Kind.url) ?? .none
        case "perform-action", "call-service":
            if let service = (raw["perform_action"] ?? raw["service"])?.string {
                kind = .perform(action: service, data: (raw["data"] ?? raw["service_data"])?.object ?? [:],
                                target: raw["target"]?.object ?? [:])
            } else {
                kind = .none
            }
        case "none": kind = .none
        default: kind = .unsupported
        }
    }

    var isInteractive: Bool {
        switch kind {
        case .none, .unsupported: false
        default: true
        }
    }
}

/// A frontend route such as `/lovelace/kitchen` or `/config/integrations`.
struct HomeAssistantRoute: Hashable, Sendable {
    let panel: String
    let subpath: String?

    init?(path: String) {
        guard path.hasPrefix("/") else { return nil }
        let trimmed = path.split(separator: "#", maxSplits: 1).first.map(String.init) ?? path
        let pathOnly = trimmed.split(separator: "?", maxSplits: 1).first.map(String.init) ?? trimmed
        let parts = pathOnly.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let first = parts.first else { return nil }
        panel = first
        subpath = parts.count > 1 ? parts.dropFirst().joined(separator: "/") : nil
        self.path = trimmed
    }

    /// The path including the query, for the web frontend.
    let path: String
}
