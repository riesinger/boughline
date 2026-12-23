import SwiftUI

/// Renders a Home Assistant dashboard view natively.
struct LovelaceViewPage: View {
    let view: LovelaceView
    let model: HomeModel
    let user: HomeAssistantUser?
    let run: (LovelaceAction, Entity.ID?, String) -> Void
    let openInWeb: () -> Void
    let refresh: () async -> Void
    @State private var width = 390.0
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(WallpaperStore.self) private var wallpaper

    /// The view's own background from Home Assistant, otherwise the photo chosen on this device.
    private var backdrop: (image: UIImage, opacity: Double)? {
        if let background = view.background {
            return model.viewBackgrounds[background].map { ($0, background.opacity) }
        }
        return wallpaper.image.map { ($0, 1) }
    }

    var body: some View {
        if view.usesTime {
            // Time conditions change visibility without a state change.
            TimelineView(.everyMinute) { context in content(now: context.date) }
        } else {
            content(now: .now)
        }
    }

    private func content(now: Date) -> some View {
        let contentWidth = min(view.type == "panel" ? .infinity : 1400, max(0, width - 32))
        let renderer = LovelaceRenderer(model: model, user: user, width: width,
                                        maxColumns: view.type == "sections" ? sectionColumnCount(width: contentWidth) : nil,
                                        now: now, run: run, openInWeb: openInWeb)
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                badges(renderer)
                switch view.type {
                case "sections": sections(renderer, width: contentWidth)
                case "panel": panel(renderer)
                default: masonry(renderer, width: contentWidth)
                }
            }
            .frame(maxWidth: view.type == "panel" ? .infinity : 1400)
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
        .refreshable { await refresh() }
        .background { DashboardBackdrop(image: backdrop?.image, opacity: backdrop?.opacity ?? 1) }
        .onPhotoBackdrop(backdrop != nil)
        // Retry when the connection changes, for example from offline at launch.
        .task(id: BackgroundKey(background: view.background, endpoint: model.endpointRevision, session: model.sessionID)) {
            guard let background = view.background, model.viewBackgrounds[background] == nil else { return }
            _ = await model.loadBackground(background)
        }
    }

    @ViewBuilder
    private func badges(_ renderer: LovelaceRenderer) -> some View {
        let badges = view.badges.filter { renderer.isVisible($0.visibility, host: $0.entity) }
        if !badges.isEmpty {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(badges) { LovelaceBadgeView(badge: $0, renderer: renderer) }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .accessibilityLabel("Badges")
        }
    }

    private var isSingleColumn: Bool { typeSize.isAccessibilitySize }

    private func sectionColumnCount(width: Double) -> Int {
        isSingleColumn ? 1 : max(1, min(view.maxColumns, Int((width + 20) / 340)))
    }

    @ViewBuilder
    private func masonry(_ renderer: LovelaceRenderer, width: Double) -> some View {
        let cards = renderer.visible(view.cards)
        let count = isSingleColumn ? 1 : max(1, min(view.maxColumns, Int((width + 12) / 352)))
        if cards.isEmpty {
            emptyView
        } else {
            // Like the frontend, place each card in the currently shortest column.
            let columns = cards.reduce(into: Array(repeating: (size: 0, cards: [LovelaceCard]()), count: count)) { columns, card in
                let index = columns.indices.min { columns[$0].size < columns[$1].size } ?? 0
                columns[index].size += card.estimatedSize
                columns[index].cards.append(card)
            }
            HStack(alignment: .top, spacing: 12) {
                ForEach(columns.indices, id: \.self) { index in
                    LazyVStack(spacing: 10) {
                        ForEach(columns[index].cards) { LovelaceCardView(card: $0, renderer: renderer) }
                    }
                    .frame(maxWidth: .infinity, alignment: .top)
                }
            }
        }
    }

    @ViewBuilder
    private func sections(_ renderer: LovelaceRenderer, width: Double) -> some View {
        let sections = view.sections.filter { renderer.isVisible($0.visibility) }
        let count = sectionColumnCount(width: width)
        if sections.isEmpty {
            emptyView
        } else {
            let rows = sections.reduce(into: [[LovelaceSection]]()) { rows, section in
                let used = rows.last?.reduce(0) { $0 + min(count, $1.columnSpan) } ?? count
                if used + min(count, section.columnSpan) > count { rows.append([section]) } else { rows[rows.count - 1].append(section) }
            }
            let column = (width - 20 * Double(count - 1)) / Double(count)
            VStack(alignment: .leading, spacing: 24) {
                ForEach(rows.indices, id: \.self) { row in
                    HStack(alignment: .top, spacing: 20) {
                        ForEach(rows[row]) { section in
                            let span = Double(min(count, section.columnSpan))
                            SectionGrid(spacing: 10) {
                                ForEach(renderer.visible(section.cards)) { card in
                                    LovelaceCardView(card: card, renderer: renderer)
                                        .layoutValue(key: SectionColumns.self,
                                                     value: isSingleColumn ? 12 : card.sectionColumns)
                                }
                            }
                            .frame(width: max(0, column * span + 20 * (span - 1)))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder
    private func panel(_ renderer: LovelaceRenderer) -> some View {
        if let card = renderer.visible(view.cards).first {
            LovelaceCardView(card: card, renderer: renderer)
        } else {
            emptyView
        }
    }

    private var emptyView: some View {
        ContentUnavailableView("This view is empty", systemImage: "rectangle.dashed",
                               description: Text("Add cards to this view in Home Assistant."))
    }
}

private struct BackgroundKey: Hashable {
    let background: LovelaceBackground?
    let endpoint: Int
    let session: UUID
}

private struct SectionColumns: LayoutValueKey {
    static let defaultValue = 12
}

/// Places cards in rows of a 12-column grid, as in the frontend's sections view.
private struct SectionGrid: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 360
        let rows = arrange(width: width, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for item in row.items {
                subviews[item.index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                           proposal: ProposedViewSize(width: item.width, height: nil))
                x += item.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var items: [(index: Int, width: CGFloat)]
        var height: CGFloat
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var pending: [(index: Int, span: Int)] = []
        var used = 0
        func flush() {
            guard !pending.isEmpty else { return }
            var row = Row(items: [], height: 0)
            for item in pending {
                let itemWidth = max(0, (width + spacing) * CGFloat(item.span) / 12 - spacing)
                let size = subviews[item.index].sizeThatFits(ProposedViewSize(width: itemWidth, height: nil))
                row.items.append((item.index, itemWidth))
                row.height = max(row.height, size.height)
            }
            rows.append(row)
            pending = []
            used = 0
        }
        for index in subviews.indices {
            let span = max(1, min(12, subviews[index][SectionColumns.self]))
            if used + span > 12 { flush() }
            pending.append((index, span))
            used += span
        }
        flush()
        return rows
    }
}

private struct LovelaceBadgeView: View {
    let badge: LovelaceBadge
    let renderer: LovelaceRenderer
    @Environment(\.locale) private var locale

    var body: some View {
        let entity = renderer.entity(badge.entity)
        let name = renderer.name(badge.rawName, entity: entity, id: badge.entity)
        Button { renderer.run(badge.tapAction, badge.entity, name) } label: {
            HStack(spacing: 8) {
                if badge.showIcon {
                    EntityPicture(model: renderer.model, path: badge.showEntityPicture ? entity?.picturePath : nil, size: 28) {
                        Image(systemName: entity?.symbol(icon: badge.icon) ?? "questionmark.circle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(entity?.isActive == true ? AnyShapeStyle(entity?.activeColor ?? .accentColor) : AnyShapeStyle(.secondary))
                    }
                    .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 1) {
                    if badge.showName {
                        Text(name).font(.caption).foregroundStyle(.secondary)
                    }
                    if badge.showState {
                        Text(entity.map { renderer.state($0, locale: locale, summary: false) } ?? "—")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .assumedState(renderer.isAssumed(badge.entity))
                            .redacted(reason: entity == nil && renderer.isWaiting ? .placeholder : [])
                    }
                }
                .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(entity != nil && badge.tapAction.isInteractive), in: .capsule)
        .disabled(entity == nil || !badge.tapAction.isInteractive)
        .accessibilityLabel(name)
        .accessibilityValue(entity.map { renderer.state($0, locale: locale, summary: false) } ?? "")
        .accessibilityIdentifier("badge-\(badge.entity)")
    }
}

extension LovelaceCard {
    /// A rough height in rows, used to balance masonry columns.
    var estimatedSize: Int {
        switch kind {
        case .entities: rows.count + (title == nil ? 0 : 1)
        case .glance: 2 + (title == nil ? 0 : 1)
        case .tile, .heading, .entity, .sensor, .light: 1
        case .button: 2
        case .verticalStack: children.reduce(0) { $0 + $1.estimatedSize }
        case .horizontalStack: children.map(\.estimatedSize).max() ?? 1
        case .grid: (children.count + 2) / 3 * 2
        case .conditional: children.first?.estimatedSize ?? 1
        default: 3
        }
    }
}
