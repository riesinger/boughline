import SwiftUI
import UIKit

/// Robot vacuums publish their map as an `image` or `camera` entity, usually on the vacuum's device:
/// Roborock, Ecovacs, Valetudo, Dreame, and the Xiaomi Cloud Map Extractor all do.
extension HomeAssistantClient {
    /// Image and camera entities on the vacuum's device. `list_for_display` is the compact registry the frontend uses.
    func vacuumMapCandidates(for id: Entity.ID) async throws -> [Entity.ID] {
        let registry = try await withWebSocket { socket in
            try await socket.request(DisplayRegistry.self, .init(type: "config/entity_registry/list_for_display", id: 1))
        }
        guard let device = registry.entities.first(where: { $0.id == id })?.device else { return [] }
        return registry.entities
            .filter { $0.device == device && ($0.id.hasPrefix("image.") || $0.id.hasPrefix("camera.")) }
            .map(\.id)
            // Images first: integrations use them for maps, while cameras may be the robot's own video.
            .sorted { ($0.hasPrefix("image.") ? 0 : 1, $0) < ($1.hasPrefix("image.") ? 0 : 1, $1) }
    }

    private struct DisplayRegistry: Decodable {
        struct Entry: Decodable {
            let id: Entity.ID
            let device: String?

            private enum CodingKeys: String, CodingKey {
                case id = "ei", device = "di"
            }
        }
        let entities: [Entry]
    }
}

extension LovelaceStore {
    /// Map entities that dashboard cards pair with a vacuum, such as `map` on the vacuum card
    /// or `map_source` on the Xiaomi vacuum map card.
    func vacuumMapHints(for id: Entity.ID) -> [Entity.ID] {
        var hints: [Entity.ID] = []
        func isMap(_ value: String?) -> Bool {
            guard let value else { return false }
            return (value.hasPrefix("camera.") || value.hasPrefix("image.")) && LovelaceCard.isEntityID(value)
        }
        func visit(_ value: JSONValue) {
            switch value {
            case let .object(object):
                if object["entity"]?.string == id {
                    for candidate in [object["map"]?.string, object["map_source"]?["camera"]?.string,
                                      object["map_source"]?["image"]?.string, object["map_entity"]?.string]
                    where isMap(candidate) && !hints.contains(candidate!) {
                        hints.append(candidate!)
                    }
                }
                object.values.forEach(visit)
            case let .array(values):
                values.forEach(visit)
            default:
                break
            }
        }
        for dashboard in dashboards.values {
            for view in dashboard.views { visit(view.raw) }
        }
        return hints
    }
}

/// The Xiaomi Cloud Map Extractor's robot position, in vacuum coordinates, with three points that map them to image pixels.
struct VacuumPosition: Equatable {
    let point: CGPoint
    let angle: Double?

    /// The robot's position relative to the image, 0…1 on both axes.
    static func relative(in entity: Entity, imageSize: CGSize) -> VacuumPosition? {
        guard imageSize.width > 0, imageSize.height > 0,
              let position = entity.attributes["vacuum_position"],
              let x = position["x"]?.number, let y = position["y"]?.number,
              let calibration = entity.attributes["calibration_points"]?.array, calibration.count >= 3 else { return nil }
        let points = calibration.prefix(3).compactMap { point -> (CGPoint, CGPoint)? in
            guard let vx = point["vacuum"]?["x"]?.number, let vy = point["vacuum"]?["y"]?.number,
                  let mx = point["map"]?["x"]?.number, let my = point["map"]?["y"]?.number else { return nil }
            return (CGPoint(x: vx, y: vy), CGPoint(x: mx, y: my))
        }
        guard points.count == 3, let pixel = affine(points, CGPoint(x: x, y: y)) else { return nil }
        let relative = CGPoint(x: pixel.x / imageSize.width, y: pixel.y / imageSize.height)
        guard (0...1).contains(relative.x), (0...1).contains(relative.y) else { return nil }
        return VacuumPosition(point: relative, angle: position["a"]?.number)
    }

    /// Solves the affine transform through three point pairs and applies it.
    private static func affine(_ pairs: [(CGPoint, CGPoint)], _ point: CGPoint) -> CGPoint? {
        let (p1, q1) = pairs[0], (p2, q2) = pairs[1], (p3, q3) = pairs[2]
        let det = (p1.x - p3.x) * (p2.y - p3.y) - (p2.x - p3.x) * (p1.y - p3.y)
        guard abs(det) > .ulpOfOne else { return nil }
        // Barycentric weights of the point in the vacuum triangle carry over to the map triangle.
        let w1 = ((p2.y - p3.y) * (point.x - p3.x) + (p3.x - p2.x) * (point.y - p3.y)) / det
        let w2 = ((p3.y - p1.y) * (point.x - p3.x) + (p1.x - p3.x) * (point.y - p3.y)) / det
        let w3 = 1 - w1 - w2
        return CGPoint(x: w1 * q1.x + w2 * q2.x + w3 * q3.x, y: w1 * q1.y + w2 * q2.y + w3 * q3.y)
    }
}

/// The vacuum's current map in its more-info sheet.
struct VacuumMapView: View {
    let model: HomeModel
    let vacuum: Entity
    @State private var selection: Entity.ID?
    @State private var image: UIImage?
    @State private var loadedID: Entity.ID?
    @Environment(\.locale) private var locale

    private var candidates: [Entity.ID] { model.vacuumMaps[vacuum.id] ?? [] }

    /// The chosen map, otherwise the most recently updated one: multi-floor robots update the current floor's map.
    private var mapID: Entity.ID? {
        if let selection, candidates.contains(selection) { return selection }
        return candidates.max { lhs, rhs in
            let dates = [lhs, rhs].map { (model.entities[$0] ?? model.states[$0])?.updatedDate ?? .distantPast }
            return dates[0] < dates[1] || (dates[0] == dates[1] && candidates.firstIndex(of: lhs)! > candidates.firstIndex(of: rhs)!)
        }
    }

    var body: some View {
        if let mapID {
            let map = model.entities[mapID] ?? model.states[mapID]
            VStack(alignment: .leading, spacing: 8) {
                if candidates.count > 1 {
                    Picker("Cleaning map", selection: Binding(get: { mapID }, set: { selection = $0 })) {
                        ForEach(candidates, id: \.self) { id in
                            Text(verbatim: (model.entities[id] ?? model.states[id])?.name ?? id).tag(id)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("vacuum-map-picker")
                }
                mapImage(map)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: image == nil ? 200 : nil)
                    .background(.quaternary.opacity(image == nil ? 1 : 0), in: .rect(cornerRadius: 22))
                    .clipShape(.rect(cornerRadius: 22, style: .continuous))
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(Text("Cleaning map"))
                    .accessibilityIdentifier("vacuum-map")
            }
            .task(id: MapLoadKey(id: mapID, picture: map?.picturePath, state: map?.state)) {
                await load(mapID, picture: map?.picturePath)
            }
            .task(id: CameraRefreshKey(id: mapID, active: mapID.hasPrefix("camera.") && vacuum.isActive)) {
                // Camera maps don't report changes. Like the frontend, refresh their stills every 10 seconds.
                guard mapID.hasPrefix("camera."), vacuum.isActive else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(10)) } catch { return }
                    let picture = (model.entities[mapID] ?? model.states[mapID])?.picturePath
                    await load(mapID, picture: picture, reload: true)
                }
            }
        }
    }

    @ViewBuilder
    private func mapImage(_ map: Entity?) -> some View {
        if let image, loadedID == mapID {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .accessibilityHidden(true)
                .overlay {
                    if let map, let position = VacuumPosition.relative(
                        in: map, imageSize: CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)) {
                        GeometryReader { proxy in
                            RobotMarker(angle: position.angle)
                                .position(x: position.point.x * proxy.size.width, y: position.point.y * proxy.size.height)
                        }
                    }
                }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func load(_ id: Entity.ID, picture: String?, reload: Bool = false) async {
        let key = "vacuum-map|\(id)"
        if loadedID != id {
            image = nil
            // The last map shows right away, also offline.
            if let cached = await model.loadPicture("", maxPixelSize: 4096, cacheKey: key), !Task.isCancelled {
                image = cached
                loadedID = id
            }
        }
        guard let picture, model.isOnline else { return }
        if let fresh = await model.loadPicture(picture, maxPixelSize: 4096, cacheKey: key, reload: true), !Task.isCancelled {
            image = fresh
            loadedID = id
        }
    }

    private struct MapLoadKey: Hashable {
        let id: Entity.ID
        let picture: String?
        let state: String?
    }

    private struct CameraRefreshKey: Hashable {
        let id: Entity.ID
        let active: Bool
    }
}

/// Marks the robot on maps that report its position.
private struct RobotMarker: View {
    let angle: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.accentColor.opacity(0.25))
                .frame(width: 34, height: 34)
                .scaleEffect(pulse ? 1.25 : 0.85)
            Circle()
                .fill(Color.accentColor)
                .stroke(.white, lineWidth: 2.5)
                .frame(width: 16, height: 16)
            if let angle {
                Image(systemName: "arrowtriangle.up.fill")
                    .font(.system(size: 7))
                    .foregroundStyle(.white)
                    .rotationEffect(.degrees(angle))
            }
        }
        .shadow(color: .black.opacity(0.3), radius: 3)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { pulse = true }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Robot position"))
        .accessibilityIdentifier("vacuum-position")
    }
}

private extension Entity {
    /// Image entities report their last update as their state.
    var updatedDate: Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(state))
            ?? (try? Date.ISO8601FormatStyle().parse(state))
            ?? lastChanged
    }
}
