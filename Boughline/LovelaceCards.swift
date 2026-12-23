import SwiftUI

/// Shared context for rendering one dashboard view.
@MainActor
struct LovelaceRenderer {
    let model: HomeModel
    let user: HomeAssistantUser?
    let width: Double
    var maxColumns: Int? = nil
    var now = Date.now
    let run: (LovelaceAction, Entity.ID?, String) -> Void
    let openInWeb: () -> Void

    func context(host: Entity.ID? = nil) -> LovelaceCondition.Context {
        .init(entities: model.states, user: user, width: width, maxColumns: maxColumns, hostEntity: host, now: now,
              serverResults: model.conditionResults)
    }

    func visible(_ cards: [LovelaceCard]) -> [LovelaceCard] {
        cards.filter { card in
            if card.visibility.isEmpty, card.kind != .conditional { return true }
            let context = context(host: card.entity)
            guard card.visibility.allSatisfied(in: context) else { return false }
            return card.kind != .conditional || card.conditions.allSatisfied(in: context)
        }
    }

    func isVisible(_ conditions: [LovelaceCondition], host: Entity.ID? = nil) -> Bool {
        conditions.isEmpty || conditions.allSatisfied(in: context(host: host))
    }

    /// The last known state: live, or cached from an earlier launch until Home Assistant confirms it.
    func entity(_ id: Entity.ID?) -> Entity? {
        id.flatMap { model.states[$0] }
    }

    func isAssumed(_ id: Entity.ID) -> Bool { model.isAssumed(id) }

    /// Whether nothing is known about an entity yet because Home Assistant hasn't answered.
    var isWaiting: Bool { !(model.isOnline && model.hasStateSnapshot) }

    func name(_ raw: JSONValue?, entity: Entity?, id: Entity.ID?) -> String {
        LovelaceName(raw)?.resolve(for: entity, id: id, registry: model.nameRegistry) ?? entity?.name ?? id ?? ""
    }

    func state(_ entity: Entity, locale: Locale, summary: Bool = true) -> String {
        summary ? entity.summary(locale: locale, translations: model.stateTranslations)
            : entity.value(locale: locale, translations: model.stateTranslations)
    }
}

extension View {
    /// Cached states show until Home Assistant confirms them.
    func assumedState(_ assumed: Bool) -> some View {
        opacity(assumed ? 0.55 : 1)
            .accessibilityHint(assumed ? Text("Last known state") : Text(verbatim: ""))
    }
}

/// A placeholder in the shape of a tile while Home Assistant hasn't reported an entity yet.
struct LovelaceSkeletonCard: View {
    let name: String?
    var minHeight: Double = 76

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(.quaternary).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 6) {
                Text(name ?? "Accessory name").font(.subheadline.weight(.semibold))
                    .redacted(reason: name == nil ? .placeholder : [])
                Text("State").font(.caption).redacted(reason: .placeholder)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
        .lovelaceCardBackground()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name.map { Text($0) } ?? Text("Loading"))
        .accessibilityValue(Text("Loading"))
        .accessibilityIdentifier("skeleton")
    }
}

struct LovelaceCardView: View {
    let card: LovelaceCard
    let renderer: LovelaceRenderer

    var body: some View {
        switch card.kind {
        case .tile, .light: LovelaceTileCard(card: card, renderer: renderer)
        case .button: LovelaceButtonCard(card: card, renderer: renderer)
        case .entity, .sensor: LovelaceReadingCard(card: card, renderer: renderer)
        case .entities: LovelaceEntitiesCard(card: card, renderer: renderer)
        case .glance: LovelaceGlanceCard(card: card, renderer: renderer)
        case .heading: LovelaceHeadingCard(card: card, renderer: renderer)
        case .markdown: LovelaceMarkdownCard(card: card)
        case .verticalStack:
            VStack(spacing: 10) {
                ForEach(renderer.visible(card.children)) { LovelaceCardView(card: $0, renderer: renderer) }
            }
        case .horizontalStack:
            HStack(alignment: .top, spacing: 10) {
                ForEach(renderer.visible(card.children)) {
                    LovelaceCardView(card: $0, renderer: renderer).frame(maxWidth: .infinity)
                }
            }
        case .grid: LovelaceGridCard(card: card, renderer: renderer)
        case .conditional:
            ForEach(renderer.visible(card.children)) { LovelaceCardView(card: $0, renderer: renderer) }
        case .unsupported: LovelaceUnsupportedCard(type: card.type, open: renderer.openInWeb)
        }
    }
}

extension View {
    /// Liquid Glass. Active accessories turn bright, as in Apple Home. Interactive glass reacts to touches on tappable cards.
    func lovelaceCardBackground(active: Bool = false, interactive: Bool = false) -> some View {
        modifier(LovelaceGlassBackground(active: active, interactive: interactive))
    }
}

private struct LovelaceGlassBackground: ViewModifier {
    let active: Bool
    let interactive: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        content
            .environment(\.colorScheme, active ? .light : colorScheme)
            .background(active ? Color.white.opacity(0.92) : .clear, in: shape)
            .glassEffect(.regular.interactive(interactive), in: shape)
            .animation(.smooth(duration: 0.25), value: active)
    }
}

extension Entity {
    /// The color of an active accessory's icon, like the frontend's state colors. Lights use their own color.
    var activeColor: Color {
        switch domain {
        case "light":
            // Near-white light colors would vanish on a bright tile.
            if let rgb = lightColor, rgb.luminance < 0.85 { return rgb.color }
            return Color(red: 1, green: 0.75, blue: 0.05)
        case "fan", "humidifier": return .cyan
        case "cover", "valve": return .teal
        case "climate", "water_heater":
            return ["cool", "dry"].contains(state) || attributes.string("hvac_action") == "cooling" ? .blue : .orange
        case "media_player": return .pink
        case "lock", "alarm_control_panel": return .red
        case "vacuum": return .mint
        case "person", "device_tracker": return .green
        case "binary_sensor": return .orange
        default: return .accentColor
        }
    }

    /// Whether the frontend would show this entity in its active color.
    var isActive: Bool {
        guard isAvailable else { return false }
        switch domain {
        case "light", "switch", "fan", "input_boolean", "automation", "siren", "humidifier", "binary_sensor", "remote", "group":
            return state == "on"
        case "cover", "valve": return state != "closed"
        case "lock": return state != "locked"
        case "media_player": return state == "playing" || state == "on"
        case "vacuum": return state == "cleaning" || state == "returning"
        case "climate", "water_heater": return state != "off"
        case "person", "device_tracker": return state == "home"
        case "alarm_control_panel": return state != "disarmed"
        default: return false
        }
    }

    func summary(locale: Locale, translations: StateTranslations) -> String {
        let value = value(locale: locale, translations: translations)
        guard isOn, domain == "light", let brightness = brightnessPercent else { return value }
        let percent = (Double(brightness) / 100).formatted(.percent.locale(locale).precision(.fractionLength(0)))
        return "\(value) · \(percent)"
    }
}

private struct MissingEntityCard: View {
    let name: String
    let renderer: LovelaceRenderer

    var body: some View {
        if renderer.isWaiting {
            LovelaceSkeletonCard(name: nil)
        } else {
            VStack(alignment: .leading, spacing: 3) {
                Label(name, systemImage: "questionmark.circle")
                    .font(.subheadline.weight(.semibold))
                Text("Entity not found")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
            .lovelaceCardBackground()
        }
    }
}

private struct LovelaceTileCard: View {
    let card: LovelaceCard
    let renderer: LovelaceRenderer
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let id = card.entity, let entity = renderer.entity(id) {
            tile(entity)
        } else {
            MissingEntityCard(name: card.name ?? card.entity ?? card.type, renderer: renderer)
        }
    }

    private func tile(_ entity: Entity) -> some View {
        let model = renderer.model
        let name = renderer.name(card.raw["name"], entity: entity, id: entity.id)
        let tap = card.action("tap_action", default: .moreInfo(nil))
        let iconTap = card.action("icon_tap_action", default: entity.isToggleable ? .toggle : .moreInfo(nil))
        let busy = model.isCommandPending(for: entity.id)
        // Cached states can't be toggled until Home Assistant confirms them.
        let canSend = model.isOnline && entity.isAvailable && !busy && !model.isAssumed(entity.id)
        let active = model.isOnline && entity.isActive
        let state = card.raw["hide_state"]?.bool == true ? nil : renderer.state(entity, locale: locale)
        let assumed = renderer.isAssumed(entity.id)
        return HStack(spacing: 7) {
            // Like the frontend, tiles show the entity picture only when the card asks for it.
            let picture = card.raw["show_entity_picture"]?.bool == true && !busy ? entity.picturePath : nil
            let icon = EntityPicture(model: model, path: picture) {
                AccessoryIcon(symbol: entity.symbol(icon: card.icon), active: active, busy: busy, color: entity.activeColor)
            }
            if iconTap == tap {
                icon
            } else {
                Button { renderer.run(iconTap, entity.id, name) } label: {
                    icon.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!iconTap.isInteractive || (iconTap.kind == .toggle && !canSend))
                .accessibilityLabel(iconTap.kind == .toggle
                                    ? (entity.isOn ? Text("Turn off \(name)") : Text("Turn on \(name)")) : Text(name))
                .accessibilityIdentifier(iconTap.kind == .toggle ? "power-\(entity.id)" : "icon-\(entity.id)")
            }
            Button { renderer.run(tap, entity.id, name) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    if let state {
                        Text(state)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                            .assumedState(assumed)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!tap.isInteractive)
            .accessibilityIdentifier("accessory-\(entity.id)")
            .accessibilityLabel(name)
            .accessibilityValue(state ?? "")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .lovelaceCardBackground(active: active, interactive: true)
    }
}

private struct LovelaceButtonCard: View {
    let card: LovelaceCard
    let renderer: LovelaceRenderer
    @Environment(\.locale) private var locale

    var body: some View {
        let entity = renderer.entity(card.entity)
        let name = card.raw["name"] == nil && entity == nil ? "" : renderer.name(card.raw["name"], entity: entity, id: card.entity)
        let defaultTap: LovelaceAction = if let entity {
            entity.isToggleable || ["scene", "script", "button", "input_button", "lock"].contains(entity.domain) ? .toggle : .moreInfo(nil)
        } else { .none }
        let tap = card.action("tap_action", default: defaultTap)
        let active = renderer.model.isOnline && entity?.isActive == true
        let symbol = entity?.symbol(icon: card.icon) ?? MaterialIcon.symbol(for: card.icon) ?? "hand.tap"
        Button { renderer.run(tap, card.entity, name) } label: {
            VStack(spacing: 8) {
                if card.raw["show_icon"]?.bool ?? true {
                    Image(systemName: symbol)
                        .font(.title)
                        .foregroundStyle(active ? AnyShapeStyle(entity?.activeColor ?? .accentColor) : AnyShapeStyle(.primary))
                        .frame(height: 36)
                }
                if card.raw["show_name"]?.bool ?? true, !name.isEmpty {
                    Text(name).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
                }
                if card.raw["show_state"]?.bool == true, let entity {
                    Text(renderer.state(entity, locale: locale)).font(.caption).foregroundStyle(.secondary)
                        .assumedState(renderer.isAssumed(entity.id))
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 100)
            .contentShape(.rect(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .disabled(!tap.isInteractive || (card.entity != nil && entity == nil))
        .lovelaceCardBackground(active: active, interactive: tap.isInteractive)
        .accessibilityLabel(name)
        .accessibilityValue(entity.map { renderer.state($0, locale: locale) } ?? "")
        .accessibilityIdentifier("button-card-\(card.entity ?? card.id)")
    }
}

/// The entity and sensor cards show one large reading.
private struct LovelaceReadingCard: View {
    let card: LovelaceCard
    let renderer: LovelaceRenderer
    @Environment(\.locale) private var locale

    var body: some View {
        if let id = card.entity, let entity = renderer.entity(id) {
            let name = renderer.name(card.raw["name"], entity: entity, id: id)
            let tap = card.action("tap_action", default: .moreInfo(nil))
            Button { renderer.run(tap, id, name) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        Image(systemName: entity.symbol(icon: card.icon))
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                    }
                    Text(renderer.state(entity, locale: locale, summary: false))
                        .assumedState(renderer.isAssumed(id))
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                }
                .padding(12)
                .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
                .contentShape(.rect(cornerRadius: 22))
            }
            .buttonStyle(.plain)
            .disabled(!tap.isInteractive)
            .lovelaceCardBackground(interactive: tap.isInteractive)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("reading-\(id)")
        } else {
            MissingEntityCard(name: card.name ?? card.entity ?? card.type, renderer: renderer)
        }
    }
}

private struct LovelaceEntitiesCard: View {
    let card: LovelaceCard
    let renderer: LovelaceRenderer
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title = card.title, !title.isEmpty {
                Text(title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 6)
            }
            ForEach(card.rows) { row in
                switch row.kind {
                case let .entity(id): entityRow(id, row: row)
                case .divider: Divider().padding(.vertical, 6)
                case let .section(label):
                    if let label {
                        Text(label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 10)
                            .padding(.bottom, 2)
                    } else {
                        Divider().padding(.vertical, 6)
                    }
                case let .link(title, url, icon):
                    Button {
                        if url.hasPrefix("/") { renderer.run(.navigate(url), nil, title) }
                        else if let target = URL(string: url) { openURL(target) }
                    } label: {
                        Label(title, systemImage: MaterialIcon.symbol(for: icon) ?? "link")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lovelaceCardBackground()
    }

    @ViewBuilder
    private func entityRow(_ id: Entity.ID, row: LovelaceEntityRow) -> some View {
        let model = renderer.model
        if !renderer.isVisible(row.visibility, host: id) {
            EmptyView()
        } else if let entity = renderer.entity(id) {
            let name = renderer.name(row.rawName, entity: entity, id: id)
            let tap = row.tapAction ?? .moreInfo(nil)
            let busy = model.isCommandPending(for: id)
            HStack(spacing: 12) {
                Button { renderer.run(tap, id, name) } label: {
                    HStack(spacing: 12) {
                        // Rows show entity pictures unless the row sets its own icon, like the frontend's state badge.
                        EntityPicture(model: model, path: row.icon == nil ? entity.picturePath : nil, size: 32) {
                            Image(systemName: entity.symbol(icon: row.icon))
                                .font(.body.weight(.medium))
                                .foregroundStyle(entity.isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        }
                        .frame(width: 32)
                        .accessibilityHidden(true)
                        Text(name)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !entity.isToggleable || !entity.isAvailable {
                            Text(renderer.state(entity, locale: locale))
                                .assumedState(renderer.isAssumed(id))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!tap.isInteractive)
                .accessibilityIdentifier("row-\(id)")
                .accessibilityLabel(name)
                .accessibilityValue(renderer.state(entity, locale: locale))
                if entity.isToggleable, entity.isAvailable {
                    if busy {
                        ProgressView().controlSize(.small)
                    } else {
                        Toggle(name, isOn: Binding(
                            get: { entity.isOn },
                            set: { _ in renderer.run(.toggle, id, name) }
                        ))
                        .labelsHidden()
                        .disabled(!model.isOnline || renderer.isAssumed(id))
                        .accessibilityIdentifier("toggle-\(id)")
                    }
                }
            }
        } else if renderer.isWaiting {
            Text(row.name ?? "Accessory name")
                .redacted(reason: .placeholder)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .accessibilityLabel(Text("Loading"))
        } else {
            Label(row.name ?? id, systemImage: "questionmark.circle")
                .foregroundStyle(.secondary)
                .frame(minHeight: 44)
        }
    }
}

private struct LovelaceGlanceCard: View {
    let card: LovelaceCard
    let renderer: LovelaceRenderer
    @Environment(\.locale) private var locale

    var body: some View {
        let rows = card.rows
        let columns = card.raw["columns"]?.number.map { max(1, Int($0)) } ?? min(5, max(1, rows.count))
        VStack(alignment: .leading, spacing: 10) {
            if let title = card.title, !title.isEmpty {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 12) {
                ForEach(rows) { row in
                    if case let .entity(id) = row.kind {
                        item(id, row: row)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lovelaceCardBackground()
    }

    private func item(_ id: Entity.ID, row: LovelaceEntityRow) -> some View {
        let entity = renderer.entity(id)
        let name = renderer.name(row.rawName, entity: entity, id: id)
        return Button { renderer.run(row.tapAction ?? .moreInfo(nil), id, name) } label: {
            VStack(spacing: 4) {
                if card.raw["show_name"]?.bool ?? true {
                    Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center)
                }
                if card.raw["show_icon"]?.bool ?? true {
                    EntityPicture(model: renderer.model, path: row.icon == nil ? entity?.picturePath : nil, size: 36) {
                        Image(systemName: entity?.symbol(icon: row.icon) ?? "questionmark.circle")
                            .font(.title3)
                            .foregroundStyle(entity?.isActive == true ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    }
                }
                if card.raw["show_state"]?.bool ?? true {
                    Text(entity.map { renderer.state($0, locale: locale, summary: false) } ?? "—")
                        .font(.caption.weight(.semibold)).monospacedDigit()
                        .assumedState(renderer.isAssumed(id))
                        .redacted(reason: entity == nil && renderer.isWaiting ? .placeholder : [])
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(entity == nil)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("glance-\(id)")
    }
}

private struct LovelaceHeadingCard: View {
    let card: LovelaceCard
    let renderer: LovelaceRenderer
    @Environment(\.locale) private var locale

    var body: some View {
        let title = card.raw["heading"]?.text ?? ""
        let subtitle = card.raw["heading_style"]?.string == "subtitle"
        let tap = card.action("tap_action", default: .none)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            let label = HStack(spacing: 6) {
                if let symbol = MaterialIcon.symbol(for: card.icon) {
                    Image(systemName: symbol).accessibilityHidden(true)
                }
                Text(title)
                if tap.isInteractive {
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .font(subtitle ? .headline : .title2.bold())
            .foregroundStyle(subtitle ? .secondary : .primary)
            if tap.isInteractive {
                Button { renderer.run(tap, nil, title) } label: { label }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(.isHeader)
            } else {
                label
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 8)
            ForEach(Array(headingEntities.enumerated()), id: \.offset) { _, item in
                if let entity = renderer.entity(item.entity), renderer.isVisible(item.visibility, host: item.entity) {
                    Button { renderer.run(item.tap, entity.id, entity.name) } label: {
                        HStack(spacing: 4) {
                            if item.showIcon {
                                Image(systemName: entity.symbol(icon: item.icon)).accessibilityHidden(true)
                            }
                            if item.showState {
                                Text(renderer.state(entity, locale: locale, summary: false)).monospacedDigit()
                                    .assumedState(renderer.isAssumed(entity.id))
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(entity.name)
                    .accessibilityValue(renderer.state(entity, locale: locale, summary: false))
                }
            }
        }
        .padding(.top, subtitle ? 4 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private struct HeadingEntity {
        let entity: Entity.ID
        let icon: String?
        let showIcon: Bool
        let showState: Bool
        let visibility: [LovelaceCondition]
        let tap: LovelaceAction
    }

    private var headingEntities: [HeadingEntity] {
        ((card.raw["badges"] ?? card.raw["entities"])?.array ?? []).compactMap { value in
            if let id = value.string {
                return HeadingEntity(entity: id, icon: nil, showIcon: true, showState: true, visibility: [], tap: .moreInfo(nil))
            }
            guard let id = value["entity"]?.string else { return nil }
            return HeadingEntity(entity: id, icon: value["icon"]?.string,
                                 showIcon: value["show_icon"]?.bool ?? true, showState: value["show_state"]?.bool ?? true,
                                 visibility: LovelaceCondition.list(value["visibility"]),
                                 tap: LovelaceAction(value["tap_action"], default: .moreInfo(nil)))
        }
    }
}

private struct LovelaceMarkdownCard: View {
    let card: LovelaceCard

    var body: some View {
        let content = card.raw["content"]?.string ?? ""
        let text = (try? AttributedString(markdown: content, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(content)
        VStack(alignment: .leading, spacing: 6) {
            if let title = card.title, !title.isEmpty {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            }
            Text(text)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lovelaceCardBackground()
    }
}

private struct LovelaceGridCard: View {
    let card: LovelaceCard
    let renderer: LovelaceRenderer
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let columns = typeSize.isAccessibilitySize ? 1 : card.raw["columns"]?.number.map { max(1, min(6, Int($0))) } ?? 3
        VStack(alignment: .leading, spacing: 10) {
            if let title = card.title, !title.isEmpty {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: columns), spacing: 10) {
                ForEach(renderer.visible(card.children)) { LovelaceCardView(card: $0, renderer: renderer) }
            }
        }
    }
}

private struct LovelaceUnsupportedCard: View {
    let type: String
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(verbatim: type.isEmpty ? "card" : type)
                    .font(.subheadline.weight(.semibold).monospaced())
                    .lineLimit(1)
            } icon: {
                Image(systemName: "square.dashed").foregroundStyle(.secondary)
            }
            Text("This card isn’t available in Boughline yet.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Open in Home Assistant", systemImage: "safari", action: open)
                .buttonStyle(.glass)
                .controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .lovelaceCardBackground()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("unsupported-card")
    }
}
