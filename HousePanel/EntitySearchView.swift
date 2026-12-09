import SwiftUI

struct EntitySearchView: View {
    let model: HomeModel
    let openAccessory: (Entity.ID) -> Void
    @Environment(\.locale) private var locale
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let results = entities(matching: term)

        NavigationStack {
            List {
                Section {
                    ForEach(results) { entity in
                        result(entity)
                    }
                } header: {
                    if term.isEmpty, !results.isEmpty { Text("All entities") }
                }
            }
            .overlay {
                if results.isEmpty {
                    if model.entities.isEmpty {
                        if model.isOnline {
                            ContentUnavailableView("No entities available", systemImage: "tray")
                        } else {
                            ContentUnavailableView("Waiting for Home Assistant", systemImage: "house")
                        }
                    } else {
                        ContentUnavailableView.search(text: term)
                    }
                }
            }
            .navigationTitle("Search")
            .scrollDismissesKeyboard(.interactively)
            .searchFocused($searchFocused)
            .onSubmit(of: .search) { searchFocused = false }
            .refreshable { await model.refresh() }
        }
        .searchable(text: $query, prompt: "Name or entity ID")
    }

    private func entities(matching term: String) -> [Entity] {
        model.entities.values.lazy
            .filter { term.isEmpty || $0.name.localizedStandardContains(term) || $0.id.localizedStandardContains(term) }
            .sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }

    private func result(_ entity: Entity) -> some View {
        let state = entity.value(locale: locale)
        return Button {
            searchFocused = false
            openAccessory(entity.id)
        } label: {
            LabeledContent {
                Text(state)
                    .foregroundStyle(.secondary)
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entity.name)
                        Text(entity.id)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: entity.badgeSymbol)
                        .foregroundStyle(.tint)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entity.name)
        .accessibilityValue(Text(verbatim: "\(state), \(entity.id)"))
        .accessibilityIdentifier("search-entity-\(entity.id)")
    }
}
