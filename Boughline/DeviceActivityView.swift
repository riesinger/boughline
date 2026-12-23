import SwiftUI

struct DeviceActivityView: View {
    let model: HomeModel
    let entity: Entity
    @Environment(\.locale) private var locale
    @State private var records: [DeviceActivity]?
    @State private var failed = false
    @State private var refresh = 0
    @State private var lastLoaded: Request?

    private struct Snapshot: Equatable {
        let session: UUID
        let state: String
        let lastChanged: Date?
    }

    private struct Request: Equatable {
        let snapshot: Snapshot
        let online: Bool
        let refresh: Int
    }

    var body: some View {
        let request = Request(snapshot: Snapshot(session: model.sessionID, state: entity.state,
                                                 lastChanged: entity.lastChanged),
                              online: model.isOnline, refresh: refresh)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Recent activity", systemImage: "clock")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if model.isOnline, !failed {
                    Button { refresh += 1 } label: {
                        Label("Refresh activity", systemImage: "arrow.clockwise")
                            .labelStyle(.iconOnly)
                            .font(.subheadline)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                }
            }
            if let records, !records.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(records.indices, id: \.self) { index in
                        if index != records.startIndex { Divider().padding(.horizontal, 12) }
                        row(records[index])
                            .accessibilityIdentifier("activity-row-\(index)")
                    }
                }
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
            } else if !failed && model.isOnline {
                if records == nil {
                    ProgressView("Loading activity…")
                        .font(.footnote)
                        .padding(.vertical, 8)
                } else {
                    caption("No activity recorded in the last 24 hours.")
                }
            }
            if failed || !model.isOnline {
                caption("Activity is unavailable.")
                if model.isOnline {
                    Button("Retry", systemImage: "arrow.clockwise") { refresh += 1 }
                        .buttonStyle(.glass)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: request) {
            guard request.online else { return }
            let changed = lastLoaded.map {
                $0.snapshot.session == request.snapshot.session && $0.snapshot != request.snapshot
                    && $0.refresh == request.refresh
            } ?? false
            // Give the Recorder's default commit interval time to pick up live state changes.
            if changed {
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
            }
            do {
                let recent = try await model.recentActivity(for: entity.id)
                guard !Task.isCancelled, request.snapshot.session == model.sessionID else { return }
                records = recent
                lastLoaded = request
                failed = false
                // Person entities name the users behind changes. Load them only when a record needs one.
                if model.catalog == nil, recent.contains(where: { $0.contextUserID != nil }) {
                    await model.discoverEntities()
                }
            } catch {
                guard !Task.isCancelled, request.snapshot.session == model.sessionID else { return }
                failed = true
            }
        }
    }

    private func caption(_ message: LocalizedStringKey) -> some View {
        Text(message)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.vertical, 8)
    }

    private func row(_ record: DeviceActivity) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let state = record.state.map { entity.value(for: $0, locale: locale, translations: model.stateTranslations) } ?? ""
            let date = record.date.formatted(.dateTime.month(.abbreviated).day().hour().minute().locale(locale))
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: state).font(.subheadline.weight(.semibold)).fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    Text(verbatim: date).font(.caption).foregroundStyle(.secondary).fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: state).font(.subheadline.weight(.semibold))
                    Text(verbatim: date).font(.caption).foregroundStyle(.secondary)
                }
            }
            Group {
                if let source = record.attribution(entities: model.catalog ?? model.entities, locale: locale, translations: model.stateTranslations) {
                    Text(verbatim: source)
                } else {
                    Text("Source not recorded")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}
