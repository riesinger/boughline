import SwiftUI

struct DashboardSyncView: View {
    private enum Confirmation: String, Identifiable {
        case local, server, imported
        var id: Self { self }

        var title: LocalizedStringKey {
            switch self {
            case .local: "Replace the dashboard on Home Assistant?"
            case .server: "Replace the dashboard on this device?"
            case .imported: "Import this dashboard?"
            }
        }
    }

    let model: HomeModel
    @Environment(\.dismiss) private var dismiss
    @State private var shareCode: String?
    @State private var importCode = ""
    @State private var confirmation: Confirmation?
    @State private var busy = false
    @State private var error: String?

    private var code: String { importCode.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if model.dashboardSync == nil {
                        Button("Enable sync", systemImage: "arrow.trianglehead.clockwise") {
                            run { try await model.enableDashboardSync() }
                        }
                    } else {
                        if model.dashboardConflict == nil {
                            Button("Sync now", systemImage: "arrow.clockwise") {
                                run { await model.syncDashboard() }
                            }
                        }
                        Button("Disable sync on this device", role: .destructive) {
                            model.disableDashboardSync()
                        }
                    }
                } header: {
                    Text("Sync")
                } footer: {
                    Text("Sync uses the House Panel integration and your Home Assistant account.")
                }

                if let conflict = model.dashboardConflict {
                    Section {
                        Button("Keep this device’s layout") { confirmation = .local }
                        if conflict.revision != nil {
                            Button("Use the layout from Home Assistant") { confirmation = .server }
                        }
                    } header: {
                        Text("Choose a dashboard layout")
                    }
                }

                Section {
                    Button("Create sharing code", systemImage: "person.badge.plus") {
                        run { shareCode = try await model.createDashboardShare() }
                    }
                    if let shareCode {
                        Text(verbatim: shareCode)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                        ShareLink(item: shareCode) { Label("Share code", systemImage: "square.and.arrow.up") }
                    }
                } header: {
                    Text("Share a copy")
                } footer: {
                    Text("A code works for one recipient on this server for one hour. Creating a code replaces your previous code.")
                }

                Section {
                    TextField("Dashboard code", text: $importCode)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .font(.system(.body, design: .monospaced))
                    Button("Import dashboard", systemImage: "square.and.arrow.down") {
                        confirmation = .imported
                    }
                    .disabled(code.count != 32)
                } header: {
                    Text("Accept a shared copy")
                }
                if let message = error ?? model.dashboardSyncError {
                    Section { Label(message, systemImage: "exclamationmark.triangle") }
                }
            }
            .disabled(busy)
            .overlay { if busy { ProgressView() } }
            .navigationTitle("Dashboard sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(busy)
                }
            }
            .confirmationDialog(confirmation?.title ?? "", isPresented: Binding(
                get: { confirmation != nil },
                set: { if !$0 { confirmation = nil } }
            ), titleVisibility: .visible, presenting: confirmation) { action in
                Button("Replace dashboard", role: .destructive) {
                    run {
                        switch action {
                        case .local: try model.resolveDashboardConflict(keepLocal: true)
                        case .server: try model.resolveDashboardConflict(keepLocal: false)
                        case .imported:
                            try await model.importDashboardShare(code)
                            importCode = ""
                        }
                        await model.syncDashboard()
                    }
                }
            } message: { action in
                if action == .imported {
                    Text("The shared copy replaces your current layout. If sync is enabled, the change also goes to your other devices.")
                }
            }
        }
        .interactiveDismissDisabled(busy)
    }

    private func run(_ operation: @escaping () async throws -> Void) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await operation() }
            catch { self.error = error.localizedDescription }
        }
    }
}
