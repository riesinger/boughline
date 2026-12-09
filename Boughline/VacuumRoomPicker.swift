import SwiftUI

struct VacuumRoomPicker: View {
    let model: HomeModel
    let id: Entity.ID
    @Environment(\.dismiss) private var dismiss
    @State private var phase = Phase.loading
    @State private var selection: [VacuumRoom.ID] = []
    @State private var attempt = 0

    private enum Phase {
        case loading, failed(String), loaded([VacuumRoom], session: UUID)
    }

    private struct LoadKey: Equatable {
        let attempt: Int
        let session: UUID
    }

    var body: some View {
        let key = LoadKey(attempt: attempt, session: model.sessionID)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                switch phase {
                case .loading:
                    ProgressView("Loading rooms…")
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("vacuum-rooms-loading")
                case let .failed(message):
                    ContentUnavailableView {
                        Label("Couldn’t load rooms", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Retry") { attempt += 1 }
                            .buttonStyle(.glass)
                            .accessibilityIdentifier("retry-vacuum-rooms")
                    }
                case let .loaded(rooms, _):
                    if rooms.isEmpty {
                        ContentUnavailableView("No mapped rooms", systemImage: "square.grid.2x2",
                                               description: Text("Map rooms to this vacuum in Home Assistant before cleaning them here."))
                            .accessibilityIdentifier("vacuum-rooms-empty")
                    } else {
                        Text("Tap rooms in the order you want to clean them.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        GlassEffectContainer(spacing: 8) {
                            LazyVStack(spacing: 8) {
                                ForEach(rooms) { room in roomButton(room) }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            if case let .loaded(rooms, session) = phase, !rooms.isEmpty {
                Button {
                    let action = DeviceAction.cleanRooms(selection)
                    dismiss()
                    Task {
                        guard model.sessionID == session else { return }
                        await model.send(action, to: id)
                    }
                } label: {
                    Label("Start cleaning", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(selection.isEmpty || !canClean(session: session))
                .accessibilityIdentifier("start-room-cleaning-\(id)")
                .frame(maxWidth: 480)
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
            }
        }
        .navigationTitle("Clean rooms")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: key) { await load(session: key.session) }
    }

    private func roomButton(_ room: VacuumRoom) -> some View {
        let order = selection.firstIndex(of: room.id)
        return Button {
            if let index = selection.firstIndex(of: room.id) { selection.remove(at: index) }
            else { selection.append(room.id) }
        } label: {
            HStack {
                Text(room.name)
                Spacer()
                if let order {
                    Text(order + 1, format: .number)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.tint)
                        .padding(6)
                        .background(Color.accentColor.opacity(0.15), in: Circle())
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "circle")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        }
        .buttonStyle(.glass)
        .accessibilityAddTraits(order == nil ? [] : .isSelected)
        .accessibilityValue(order.map { Text("Cleaning order \($0 + 1)") } ?? Text(verbatim: ""))
        .accessibilityIdentifier("vacuum-room-\(room.id)")
    }

    private func canClean(session: UUID) -> Bool {
        guard session == model.sessionID, model.isOnline, !model.pending.contains(id), let entity = model.entities[id] else { return false }
        return entity.isAvailable && entity.supportsRoomCleaning
    }

    private func load(session: UUID) async {
        phase = .loading
        selection.removeAll()
        do {
            let rooms = try await model.vacuumRooms(for: id)
            guard !Task.isCancelled, session == model.sessionID else { return }
            phase = .loaded(rooms, session: session)
        } catch {
            guard !Task.isCancelled, session == model.sessionID else { return }
            phase = .failed(error.localizedDescription)
        }
    }
}
