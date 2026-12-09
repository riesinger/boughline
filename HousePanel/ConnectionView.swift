import AuthenticationServices
import SwiftUI

struct ConnectionView: View {
    private enum Operation { case signIn, accessToken, disconnect }

    let model: HomeModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var browser
    @FocusState private var editingAddress: Bool
    @State private var address = ""
    @State private var token = ""
    @State private var error: String?
    @State private var operation: Operation?
    @State private var useAccessToken = false
    @State private var confirmDisconnect = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Server URL", text: $address, prompt: Text(verbatim: "http://homeassistant.local:8123"))
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($editingAddress)
                        .accessibilityIdentifier("server-url")
                } header: {
                    Text("Home Assistant URL")
                } footer: {
                    Text("Use HTTPS whenever possible. On local HTTP, sign-in credentials and tokens travel unencrypted.")
                }
                Section {
                    Button { run(.signIn, perform: signIn) } label: {
                        HStack {
                            Label("Sign in with Home Assistant", systemImage: "person.crop.circle")
                            Spacer()
                            if operation == .signIn { ProgressView() }
                        }
                    }
                    .accessibilityIdentifier("sign-in")
                } footer: {
                    Text("Enter your password on your Home Assistant server, not in House Panel.")
                }
                Section {
                    DisclosureGroup("Use an access token", isExpanded: $useAccessToken) {
                        SecureField("Long-lived access token", text: $token)
                            .keyboardType(.asciiCapable)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("access-token")
                        Button { run(.accessToken) { try await model.connect(address: address, token: token) } } label: {
                            HStack {
                                Text(model.server == nil ? LocalizedStringKey("Connect") : LocalizedStringKey("Save connection"))
                                Spacer()
                                if operation == .accessToken { ProgressView() }
                            }
                        }
                    }
                } footer: {
                    if useAccessToken {
                        if model.hasManualToken {
                            Text("Leave this blank to keep the current token for this URL.")
                        } else {
                            Text("Create a long-lived access token under Profile → Security in Home Assistant.")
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
                        Text("Disconnecting signs you out on this device and keeps this server’s dashboard.")
                    }
                }
            }
            .disabled(operation != nil)
            .navigationTitle("Connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }.disabled(operation != nil)
                }
            }
            .confirmationDialog("Disconnect from Home Assistant?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) {
                    run(.disconnect, perform: model.disconnect)
                }
            }
        }
        .interactiveDismissDisabled(operation != nil)
        .onAppear { address = model.server?.absoluteString ?? "" }
    }

    private var offlineReason: String? {
        if case let .offline(reason) = model.link { return reason }
        return nil
    }

    private func signIn() async throws {
        let authorization = try await HomeAssistantAuthorization.prepare(address: address)
        let callback = try await browser.authenticate(
            using: authorization.url,
            callback: .customScheme(HomeAssistantAuthorization.callbackScheme),
            additionalHeaderFields: [:]
        )
        try await model.connect(authorization: authorization, callback: callback)
    }

    private func run(_ kind: Operation, perform: @escaping () async throws -> Void) {
        editingAddress = false
        operation = kind
        error = nil
        Task {
            defer { operation = nil }
            do {
                try await perform()
                dismiss()
            } catch let failure as ASWebAuthenticationSessionError where failure.code == .canceledLogin {
                // Closing the browser leaves the form intact for another attempt.
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
