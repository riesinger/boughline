import AuthenticationServices
import SwiftUI

struct ConnectionView: View {
    private enum Field { case homeURL, remoteURL, homeWiFi }
    private enum Operation { case signIn, remoteSignIn, remoteAccess, disconnect }

    let model: HomeModel
    let wifi: HomeWiFiAccess
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var browser
    @FocusState private var field: Field?
    @State private var address = ""
    @State private var remoteAddress = ""
    @State private var homeWiFi = ""
    @State private var waitingForWiFiPermission = false
    @State private var error: String?
    @State private var operation: Operation?
    @State private var confirmDisconnect = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Home URL", text: $address, prompt: Text(verbatim: "http://homeassistant.local:8123"))
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($field, equals: .homeURL)
                        .accessibilityIdentifier("server-url")
                } header: {
                    Text("Home URL")
                } footer: {
                    Text("Use HTTPS whenever possible. On local HTTP, sign-in credentials and tokens travel unencrypted.")
                }
                Section {
                    DisclosureGroup("Remote access") {
                        TextField("Remote URL", text: $remoteAddress)
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($field, equals: .remoteURL)
                            .accessibilityIdentifier("remote-url")
                        if hasRemoteAddress {
                            TextField("Home Wi-Fi name", text: $homeWiFi)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .focused($field, equals: .homeWiFi)
                                .accessibilityIdentifier("home-wifi-name")
                            Button("Use current Wi-Fi", systemImage: "wifi", action: selectCurrentWiFi)
                            if wifi.canRequestAccess {
                                Button("Allow Wi-Fi detection", systemImage: "location", action: wifi.requestAccess)
                            }
                        }
                        if model.server != nil, !model.needsSignIn, (try? ServerAddress.parse(address)) == model.server {
                            Button {
                                run(.remoteAccess) {
                                    try await model.saveRemoteAccess(address: remoteAddress, homeWiFi: homeWiFi)
                                }
                            } label: {
                                HStack {
                                    Text("Save remote access")
                                    Spacer()
                                    if operation == .remoteAccess { ProgressView() }
                                }
                            }
                            .disabled(remoteAddress == (model.remoteAccess?.url.absoluteString ?? "")
                                      && homeWiFi == (model.remoteAccess?.homeWiFi ?? ""))
                        }
                        Text("Enter an HTTPS URL for the same Home Assistant server. If you’re away, sign in using the remote URL. Add your home Wi-Fi name here at any time and allow Precise Location for automatic switching.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button { run(.signIn) { try await signIn(usingRemote: false) } } label: {
                        HStack {
                            Label(hasRemoteAddress ? LocalizedStringKey("Sign in using Home URL") : LocalizedStringKey("Sign in with Home Assistant"),
                                  systemImage: "person.crop.circle")
                            Spacer()
                            if operation == .signIn { ProgressView() }
                        }
                    }
                    .accessibilityIdentifier("sign-in")
                    if hasRemoteAddress {
                        Button { run(.remoteSignIn) { try await signIn(usingRemote: true) } } label: {
                            HStack {
                                Label("Sign in using Remote URL", systemImage: "globe")
                                Spacer()
                                if operation == .remoteSignIn { ProgressView() }
                            }
                        }
                        .accessibilityIdentifier("remote-sign-in")
                    }
                } footer: {
                    Text("Enter your password on your Home Assistant server, not in Boughline.")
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
        .onAppear {
            address = model.server?.absoluteString ?? ""
            remoteAddress = model.remoteAccess?.url.absoluteString ?? ""
            homeWiFi = model.remoteAccess?.homeWiFi ?? ""
        }
        .onChange(of: wifi.canRequestAccess) { _, canRequest in
            if !canRequest, waitingForWiFiPermission {
                waitingForWiFiPermission = false
                selectCurrentWiFi()
            }
        }
    }

    private var hasRemoteAddress: Bool {
        !remoteAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var offlineReason: String? {
        if case let .offline(reason) = model.link { return reason }
        return nil
    }

    private func selectCurrentWiFi() {
        error = nil
        if wifi.canRequestAccess {
            waitingForWiFiPermission = true
            wifi.requestAccess()
            return
        }
        Task {
            if wifi.hasPreciseAccess, let name = await wifi.currentName() {
                homeWiFi = name
            } else {
                error = RemoteAccessError.unavailableWiFi.localizedDescription
            }
        }
    }

    private func signIn(usingRemote: Bool) async throws {
        let home = try ServerAddress.parse(address)
        var remote = try RemoteAccess(address: remoteAddress, homeWiFi: homeWiFi)
        remote?.preferRemoteWithoutWiFi = usingRemote ? true : nil
        let endpoint = usingRemote ? remote?.url ?? home : home
        let authorization = try await HomeAssistantAuthorization.prepare(server: endpoint)
        let callback = try await browser.authenticate(
            using: authorization.url,
            callback: .customScheme(HomeAssistantAuthorization.callbackScheme),
            additionalHeaderFields: [:]
        )
        try await model.connect(authorization: authorization, callback: callback, home: home, remoteAccess: remote)
    }

    private func run(_ kind: Operation, perform: @escaping () async throws -> Void) {
        field = nil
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
