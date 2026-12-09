import SwiftUI
import UIKit

struct TabIconPicker: View {
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var query = ""
    @State private var stagedName: String?
    @State private var results: (query: String, names: [String])?

    private static let columns = [GridItem(.adaptive(minimum: 54), spacing: 8)]
    private static let contentWidth: CGFloat = 680

    private var selectedName: String { stagedName ?? selection }

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if search.isEmpty {
                    Text("Suggested for home").font(.headline).accessibilityAddTraits(.isHeader)
                    symbolGrid(TabSymbolCatalog.suggestions)
                }
                if let results, results.query == search {
                    if search.isEmpty {
                        Text("More symbols").font(.headline).accessibilityAddTraits(.isHeader)
                        symbolGrid(results.names)
                    } else if results.names.isEmpty {
                        ContentUnavailableView.search(text: search)
                    } else {
                        symbolGrid(results.names)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: Self.contentWidth)
            .frame(maxWidth: .infinity)
        }
        .id(search)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) { preview }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search symbols")
        .navigationTitle("Tab icon")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: search) {
            let exact = Self.exactSymbol(for: search)
            let names = await TabSymbolCatalog.matches(search, exact: exact)
            guard !Task.isCancelled else { return }
            results = (search, names)
        }
    }

    private var preview: some View {
        let name = selectedName
        let symbol = UIImage(systemName: name)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            HStack(spacing: 12) {
                Group {
                    if let symbol {
                        SymbolGlyph(symbol: symbol)
                    } else {
                        Image(systemName: "questionmark")
                    }
                }
                .foregroundStyle(.tint)
                .frame(width: 52, height: 52)
                .background(Color.accentColor.opacity(0.14), in: .rect(cornerRadius: 12))
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Preview").font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: name).font(.subheadline).lineLimit(2)
                }
                .accessibilityElement(children: .combine)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button("Use symbol") {
                selection = name
                dismiss()
            }
            .buttonStyle(.glassProminent)
            .disabled(symbol == nil)
            .accessibilityIdentifier("use-symbol")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: Self.contentWidth)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }

    private func symbolGrid(_ names: [String]) -> some View {
        let selected = selectedName
        return LazyVGrid(columns: Self.columns, spacing: 8) {
            ForEach(names, id: \.self) { name in
                SymbolChoice(name: name, isSelected: name == selected) { stagedName = name }
            }
        }
    }

    private static func exactSymbol(for query: String) -> String? {
        guard !query.isEmpty, !query.contains(where: \.isWhitespace) else { return nil }
        if UIImage(systemName: query) != nil { return query }
        let lowercase = query.lowercased()
        return lowercase != query && UIImage(systemName: lowercase) != nil ? lowercase : nil
    }
}

private struct SymbolChoice: View {
    let name: String
    let isSelected: Bool
    let choose: () -> Void

    var body: some View {
        if let symbol = UIImage(systemName: name) {
            Button(action: choose) {
                SymbolGlyph(symbol: symbol)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .background(isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(.quaternary),
                                in: .rect(cornerRadius: 12))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: name))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("symbol-\(name)")
        }
    }
}

private struct SymbolGlyph: View {
    let symbol: UIImage

    var body: some View {
        Image(uiImage: symbol)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: 24, height: 24)
    }
}

private enum TabSymbolCatalog {
    static let suggestions = [
        "house.fill", "lightbulb.fill", "sofa.fill", "bed.double.fill", "door.left.hand.closed",
        "lock.fill", "video.fill", "fan.fill", "thermometer.medium", "drop.fill", "bolt.fill",
        "leaf.fill", "washer.fill", "robotic.vacuum", "wifi", "speaker.wave.2.fill",
    ]

    private static let names: [String] = {
        // Names from SF Symbols' name_availability metadata; UIKit supplies the glyphs.
        guard let url = Bundle.main.url(forResource: "SFSymbolNames", withExtension: "txt"),
              let catalog = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return catalog.split(whereSeparator: \.isNewline).map(String.init)
    }()

    private static let moreNames: [String] = {
        let suggested = Set(suggestions)
        return names.filter { !suggested.contains($0) }
    }()

    @concurrent static func matches(_ query: String, exact: String?) async -> [String] {
        guard !query.isEmpty else { return moreNames }
        let terms = query.lowercased().split { $0.isWhitespace || $0 == "." || $0 == "-" || $0 == "_" }
        guard !terms.isEmpty else { return exact.map { [$0] } ?? [] }

        // Put a supported exact name first, including symbols newer than this catalog.
        var matches: [String] = []
        if let exact { matches.append(exact) }
        for name in names {
            if Task.isCancelled { return [] }
            if name != exact && terms.allSatisfy({ name.contains($0) }) {
                matches.append(name)
            }
        }
        return matches
    }
}
