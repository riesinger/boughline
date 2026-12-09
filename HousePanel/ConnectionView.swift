import SwiftUI

struct ConnectionView: View {
    let model: HomeModel
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var token = ""
    @State private var error: String?
    @State private var busy = false
    @State private var confirmDisconnect = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Server URL", text: $address, prompt: Text("http://homeassistant.local:8123"))
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("server-url")
                } header: {
                    Text("Home Assistant URL")
                } footer: {
                    Text("Use HTTPS when possible and always when connecting remotely. With local HTTP, the token travels unencrypted.")
                }
                Section {
                    SecureField("Long-lived access token", text: $token)
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("access-token")
                } header: {
                    Text("Access token")
                } footer: {
                    Text(model.server == nil
                         ? "In Home Assistant, open your profile → Security → Long-lived access tokens. Create a token and paste it here."
                         : "Leave this blank to keep your current token for this URL. For a different URL, enter its own token.")
                }
                Section {
                    Button(action: connect) {
                        HStack {
                            Text(model.server == nil ? "Connect" : "Save connection")
                            Spacer()
                            if busy { ProgressView() }
                        }
                    }
                }
                if let error = error ?? offlineReason {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .accessibilityIdentifier("connection-error")
                    }
                }
                if model.server != nil {
                    Section {
                        Button("Disconnect…", role: .destructive) { confirmDisconnect = true }
                    } footer: {
                        Text("Disconnecting removes the saved token but keeps this server's dashboard on this device.")
                    }
                }
            }
            .disabled(busy)
            .navigationTitle("Connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }.disabled(busy)
                }
            }
            .confirmationDialog("Disconnect from Home Assistant?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) {
                    do {
                        try model.disconnect()
                        dismiss()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onAppear { address = model.server?.absoluteString ?? "" }
    }

    private var offlineReason: String? {
        if case let .offline(reason) = model.link { return reason }
        return nil
    }

    private func connect() {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await model.connect(address: address, token: token)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
